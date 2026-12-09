package ecs

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"

// >-------------------------------------------------------- Constants and Types

Part_Idx :: u32
Part_Set_Indices :: Paged_Array(Part_Idx, PART_SET_PAGE_COUNT, PART_SET_PAGE_SIZE)

/*
Stores the parts of one kind as a sparse set: `indices` maps `thing.idx` to a slot in the packed
`things` and `parts_data` arrays. The part type is erased, only its size and alignment are kept.
Removing moves the last part into the hole, so the order of parts changes; part_set_permute
reorders them on purpose, gathering into `spare_things` and `spare_parts` and swapping them in.
The sorts in sort.odin keep their scratch in `sort_order` and `sort_keys` between sorts. The spares
and the scratch are only allocated by the first permute or sort. `is_sorted` is set by a permute
and cleared whenever a part is added or removed.
*/
Part_Set :: struct {
	part_size:      int,
	part_align:     int,
	indices:        Part_Set_Indices,
	things:         []Thing,
	parts_data:     []byte,
	parts_capacity: int,
	parts_count:    int,
	spare_things:   []Thing,
	spare_parts:    []byte,
	sort_order:     []Part_Idx,
	sort_keys:      []byte,
	is_sorted:      bool,
	destroy_proc:   proc(part: rawptr),
	allocator:      mem.Allocator,
}

/*
Holds a part set per kind, plus the type each kind was registered with. A kind has to be
registered before use.
*/
Part_Pool :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	sets:       [K]Part_Set,
	types:      [K]typeid,
	registered: bit_set[K],
	allocator:  mem.Allocator,
}

@(private = "file")
Part_Zero_Sized: byte

// >------------------------------------------------------------------- Part_Set

/*
Initializes the set for parts of the type described by `part_info`. `destroy` runs on a part
whenever the set drops it: on remove, overwrite, reset and destroy. Nothing is allocated until
the first insert.

Asserts:
- `part_info` is not nil.
*/
part_set_init :: proc(
	set: ^Part_Set,
	part_info: ^runtime.Type_Info,
	destroy: proc(part: rawptr) = nil,
	allocator: mem.Allocator = context.allocator,
) {
	assert(part_info != nil, "Part set needs the part type info.")

	set^ = Part_Set {
		part_size      = part_info.size,
		part_align     = part_info.align,
		indices        = {},
		things         = nil,
		parts_data     = nil,
		parts_capacity = 0,
		parts_count    = 0,
		spare_things   = nil,
		spare_parts    = nil,
		sort_order     = nil,
		sort_keys      = nil,
		is_sorted      = false,
		destroy_proc   = destroy,
		allocator      = allocator,
	}

	paged_array_init(&set.indices, allocator)
}

/*
Runs `destroy` on every part, frees the set with the allocator it was initialized with and
zeroes it.
*/
part_set_destroy :: proc(set: ^Part_Set) {
	parts_destroy_all(set)
	paged_array_destroy(&set.indices)

	delete(set.things, set.allocator)
	delete(set.parts_data, set.allocator)
	delete(set.spare_things, set.allocator)
	delete(set.spare_parts, set.allocator)
	delete(set.sort_order, set.allocator)
	delete(set.sort_keys, set.allocator)
	set^ = Part_Set{}
}

/* Runs `destroy` on every part and removes them all, keeping the allocated memory. */
part_set_reset :: proc(set: ^Part_Set) {
	parts_destroy_all(set)
	paged_array_reset(&set.indices)
	set.parts_count = 0
	set.is_sorted = false
}

/*
Checks whether the thing has a part in the set.

Returns false for a stale thing whose slot was reused.
*/
part_set_has :: proc(set: ^Part_Set, thing: Thing) -> bool {
	_, ok := dense_idx(set, thing)
	return ok
}

/*
Gets the thing's part.

Returns nil if the thing doesn't have the part. The pointer is valid until the set gains, loses or
reorders parts.
*/
part_set_get :: proc(set: ^Part_Set, thing: Thing) -> rawptr {
	idx, ok := dense_idx(set, thing)
	if !ok do return nil

	return parts_get_unchecked(set, idx)
}

/*
Gets the thing's part without checking it. The thing has to have the part, otherwise the pointer
is garbage.

The pointer is valid until the set gains, loses or reorders parts.
*/
part_set_get_unchecked :: #force_inline proc(set: ^Part_Set, thing: Thing) -> rawptr {
	return parts_get_unchecked(set, dense_idx_unchecked(set, thing))
}

/*
Inserts a copy of the part, or overwrites the one the thing already has. A nil `part` inserts a
zeroed one. `destroy` runs on the overwritten part, unless `part` points to it.

Returns a pointer to the part in the set, valid until the set gains, loses or reorders parts.

Asserts:
- `thing` is not THING_NIL.
- no other thing with the same `idx` has a part in the set.
- the set is not full, when the part is new.
*/
part_set_insert :: proc(set: ^Part_Set, thing: Thing, part: rawptr = nil) -> rawptr {
	assert(thing != THING_NIL, "Cannot insert a part for THING_NIL.")

	entry := paged_array_get(&set.indices, int(thing.idx))
	if entry == 0 do return part_set_insert_unchecked(set, thing, part)

	idx := int(entry - 1)
	fmt.assertf(
		set.things[idx] == thing,
		"Cannot insert a part: slot %v belongs to gen %v, not gen %v.",
		thing.idx,
		set.things[idx].gen,
		thing.gen,
	)

	result := parts_get_unchecked(set, idx)
	if result == part do return result

	if set.destroy_proc != nil do set.destroy_proc(result)
	parts_write(set, result, part)

	return result
}

/*
Inserts a copy of the part without checking whether the thing already has one. A nil `part`
inserts a zeroed one. No thing with the same `idx` may have a part in the set, otherwise its part
is left orphaned.

Returns a pointer to the part in the set, valid until the set gains, loses or reorders parts.

Asserts:
- `thing` is not THING_NIL.
- the set is not full.
*/
part_set_insert_unchecked :: proc(set: ^Part_Set, thing: Thing, part: rawptr = nil) -> rawptr {
	assert(thing != THING_NIL, "Cannot insert a part for THING_NIL.")
	assert(set.parts_count < PART_SET_MAX_CAPACITY, "Part set is full.")

	idx := set.parts_count
	result := parts_append(set, part)

	set.things[idx] = thing
	paged_array_set(&set.indices, int(thing.idx), Part_Idx(idx + 1))
	set.is_sorted = false

	return result
}

/*
Removes the thing's part and runs `destroy` on it.

Returns false if the thing doesn't have the part.
*/
part_set_remove :: proc(set: ^Part_Set, thing: Thing) -> bool {
	if !part_set_has(set, thing) do return false

	part_set_remove_unchecked(set, thing)
	return true
}

/*
Removes the thing's part without checking it and runs `destroy` on it. The thing has to have the
part.
*/
part_set_remove_unchecked :: proc(set: ^Part_Set, thing: Thing) {
	idx := dense_idx_unchecked(set, thing)
	last_idx := set.parts_count - 1

	if idx != last_idx {
		moved := set.things[last_idx]
		set.things[idx] = moved
		paged_array_set_unchecked(&set.indices, int(moved.idx), Part_Idx(idx + 1))
	}

	paged_array_set_unchecked(&set.indices, int(thing.idx), 0)
	parts_remove_swap(set, idx)
	set.is_sorted = false
}

/*
Gets every thing that has a part in the set, in the same order as the parts.

The slice is valid until the set gains, loses or reorders parts.
*/
part_set_get_things :: proc(set: ^Part_Set) -> []Thing {
	return set.things[:set.parts_count]
}

/*
Reorders the parts so the part at slot `order[i]` moves to slot `i`. Gathers the things and parts
into the spares, swaps them with the set's own and rewrites the indices, so every part is copied
once. `order` has to be a permutation, duplicates are not caught and lose parts.

The first permute, and the first after the set grew, allocates the spares: a second copy of the
things and parts, kept until destroy.

Asserts:
- `order` has one entry per part, each less than the part count.
*/
part_set_permute :: proc(set: ^Part_Set, order: []Part_Idx) {
	fmt.assertf(
		len(order) == set.parts_count,
		"Part set permutation has %v entries, the set has %v parts.",
		len(order),
		set.parts_count,
	)

	spares_fit(set)

	size := set.part_size
	for src, dst in order {
		fmt.assertf(
			int(src) < set.parts_count,
			"Part set permutation entry %v is out of range, the set has %v parts.",
			src,
			set.parts_count,
		)

		set.spare_things[dst] = set.things[src]
		if size > 0 {
			copy(set.spare_parts[dst * size:][:size], set.parts_data[int(src) * size:][:size])
		}
	}

	set.things, set.spare_things = set.spare_things, set.things
	set.parts_data, set.spare_parts = set.spare_parts, set.parts_data

	for thing, idx in set.things[:set.parts_count] {
		paged_array_set_unchecked(&set.indices, int(thing.idx), Part_Idx(idx + 1))
	}
	set.is_sorted = true
}

// >------------------------------------------------------------------ Part_Pool

/* Initializes the pool with no kinds registered. Nothing is allocated here. */
part_pool_init :: proc(pool: ^Part_Pool($K), allocator: mem.Allocator = context.allocator) {
	pool^ = Part_Pool(K) {
		allocator = allocator,
	}
}

/* Destroys the set of every registered kind and zeroes the pool. */
part_pool_destroy :: proc(pool: ^Part_Pool($K)) {
	for kind in pool.registered {
		part_set_destroy(&pool.sets[kind])
	}

	pool^ = Part_Pool(K){}
}

/* Resets the set of every registered kind. The kinds stay registered. */
part_pool_reset :: proc(pool: ^Part_Pool($K)) {
	for kind in pool.registered {
		part_set_reset(&pool.sets[kind])
	}
}

/*
Registers `kind` as a part of type `T`. `destroy` runs on a part whenever the pool drops it: on
remove, overwrite, reset and destroy.

Asserts:
- `kind` is not registered yet.
*/
part_pool_register :: proc(
	pool: ^Part_Pool($K),
	kind: K,
	$T: typeid,
	destroy: proc(part: rawptr) = nil,
) {
	fmt.assertf(kind not_in pool.registered, "Part kind %v is already registered.", kind)

	pool.types[kind] = T
	pool.registered += {kind}

	part_set_init(&pool.sets[kind], type_info_of(T), destroy, pool.allocator)
}

/* Checks whether `kind` is registered. */
part_pool_is_registered :: proc(pool: ^Part_Pool($K), kind: K) -> bool {
	return kind in pool.registered
}

/* Asserts that `kind` is registered, reporting `loc`. Disabled with ODIN_DISABLE_ASSERT. */
@(disabled = ODIN_DISABLE_ASSERT)
part_pool_assert_registered :: proc(pool: ^Part_Pool($K), kind: K, loc := #caller_location) {
	fmt.assertf(kind in pool.registered, "Part kind %v is not registered.", kind, loc = loc)
}

/*
Asserts that `kind` is registered with type `T`, reporting `loc`. Disabled with
ODIN_DISABLE_ASSERT.
*/
@(disabled = ODIN_DISABLE_ASSERT)
part_pool_assert_type :: proc(pool: ^Part_Pool($K), kind: K, $T: typeid, loc := #caller_location) {
	part_pool_assert_registered(pool, kind, loc)
	fmt.assertf(
		pool.types[kind] == T,
		"Part kind %v is a %v, not a %v.",
		kind,
		pool.types[kind],
		typeid_of(T),
		loc = loc,
	)
}

/*
Counts the things that have a part of this kind.

Asserts:
- `kind` is registered.
*/
part_pool_count_parts :: proc(pool: ^Part_Pool($K), kind: K) -> int {
	part_pool_assert_registered(pool, kind)
	return pool.sets[kind].parts_count
}

/*
Checks whether the thing has the part.

Returns false for a stale thing whose slot was reused.

Asserts:
- `kind` is registered.
*/
part_pool_has :: proc(pool: ^Part_Pool($K), thing: Thing, kind: K) -> bool {
	part_pool_assert_registered(pool, kind)
	return part_set_has(&pool.sets[kind], thing)
}

/*
Gets the thing's part.

Returns nil if the thing doesn't have the part. The pointer is valid until a part of this kind
is inserted, removed or sorted.

Asserts:
- `kind` is registered.
- `T` is the type `kind` was registered with.
*/
part_pool_get :: proc(pool: ^Part_Pool($K), thing: Thing, kind: K, $T: typeid) -> ^T {
	part_pool_assert_type(pool, kind, T)
	return cast(^T)part_set_get(&pool.sets[kind], thing)
}

/*
Gets the thing's part without checking it. The thing has to have the part, otherwise the pointer
is garbage.

The pointer is valid until a part of this kind is inserted, removed or sorted.

Asserts:
- `kind` is registered.
- `T` is the type `kind` was registered with.
*/
part_pool_get_unchecked :: proc(
	pool: ^Part_Pool($K),
	thing: Thing,
	kind: K,
	$T: typeid,
) -> ^T #no_bounds_check {
	part_pool_assert_type(pool, kind, T)
	return cast(^T)part_set_get_unchecked(&pool.sets[kind], thing)
}

/*
Gets every part of this kind, packed, in the same order as `part_pool_get_things`.

The slice is valid until a part of this kind is inserted, removed or sorted.

Asserts:
- `kind` is registered.
- `T` is the type `kind` was registered with.
*/
part_pool_get_parts :: proc(pool: ^Part_Pool($K), kind: K, $T: typeid) -> []T {
	part_pool_assert_type(pool, kind, T)
	return parts_typed(&pool.sets[kind], T)
}

/*
Gets every thing that has a part of this kind, in the same order as `part_pool_get_parts`.

The slice is valid until a part of this kind is inserted, removed or sorted.

Asserts:
- `kind` is registered.
*/
part_pool_get_things :: proc(pool: ^Part_Pool($K), kind: K) -> []Thing {
	part_pool_assert_registered(pool, kind)
	return part_set_get_things(&pool.sets[kind])
}

/*
Inserts a copy of the part `part` points to, or overwrites the one the thing already has. A nil
`part` zeroes it. The pool can't check the type, so `part` has to point to a value of the
registered type, or be nil. See part_set_insert.

Returns a pointer to the part in the pool, valid until a part of this kind is inserted, removed or
sorted.

Asserts:
- `kind` is registered.
- `thing` is not THING_NIL.
- no other thing with the same `idx` has a part of this kind.
*/
part_pool_set_raw :: proc(pool: ^Part_Pool($K), thing: Thing, kind: K, part: rawptr) -> rawptr {
	part_pool_assert_registered(pool, kind)
	return part_set_insert(&pool.sets[kind], thing, part)
}

/*
Removes the thing's part and runs `destroy` on it.

Returns false if the thing doesn't have the part.

Asserts:
- `kind` is registered.
*/
part_pool_remove :: proc(pool: ^Part_Pool($K), thing: Thing, kind: K) -> bool {
	part_pool_assert_registered(pool, kind)
	return part_set_remove(&pool.sets[kind], thing)
}

/*
Removes the thing's part without checking it and runs `destroy` on it. The thing has to have the
part.

Asserts:
- `kind` is registered.
*/
part_pool_remove_unchecked :: proc(pool: ^Part_Pool($K), thing: Thing, kind: K) {
	part_pool_assert_registered(pool, kind)
	part_set_remove_unchecked(&pool.sets[kind], thing)
}

// >------------------------------------------------------------------ Internals

@(private = "file")
dense_idx :: proc(set: ^Part_Set, thing: Thing) -> (int, bool) {
	entry := paged_array_get(&set.indices, int(thing.idx))
	if entry == 0 do return 0, false

	idx := int(entry - 1)
	return idx, set.things[idx] == thing
}

@(private = "file")
dense_idx_unchecked :: #force_inline proc(set: ^Part_Set, thing: Thing) -> int {
	return int(paged_array_get_unchecked(&set.indices, int(thing.idx)) - 1)
}

@(private = "file")
parts_destroy_all :: proc(set: ^Part_Set) {
	if set.destroy_proc == nil do return

	for i in 0 ..< set.parts_count {
		part := parts_get_unchecked(set, i)
		set.destroy_proc(part)
	}
}

@(private = "file")
parts_remove_swap :: proc(set: ^Part_Set, target_idx: int) {
	last_idx := set.parts_count - 1

	target := parts_get_unchecked(set, target_idx)
	last := parts_get_unchecked(set, last_idx)

	if set.destroy_proc != nil do set.destroy_proc(target)
	if target_idx != last_idx do mem.copy(target, last, set.part_size)

	set.parts_count -= 1
}

@(private = "file")
parts_append :: proc(set: ^Part_Set, part: rawptr) -> rawptr {
	// `part` may point into this set, which growing would move.
	data := uintptr(raw_data(set.parts_data))
	in_pool :=
		part != nil && uintptr(part) >= data && uintptr(part) < data + uintptr(len(set.parts_data))
	offset := uintptr(part) - data

	result := parts_allocate(set)

	src := part
	if in_pool do src = rawptr(uintptr(raw_data(set.parts_data)) + offset)
	parts_write(set, result, src)

	return result
}

@(private = "file")
parts_allocate :: proc(set: ^Part_Set) -> rawptr {
	parts_ensure_capacity(set, set.parts_count + 1)

	part := parts_get_unchecked(set, set.parts_count)
	set.parts_count += 1

	return part
}

@(private = "file")
parts_write :: proc(set: ^Part_Set, dst: rawptr, src: rawptr) {
	if set.part_size == 0 do return

	if src != nil {
		mem.copy(dst, src, set.part_size)
	} else {
		mem.zero(dst, set.part_size)
	}
}

/*
Gets the part at dense index `idx` without checking it, the same index as in
`part_set_get_things`. Used by queries, which already know where they are in the set.
*/
@(private)
parts_get_unchecked :: #force_inline proc(set: ^Part_Set, idx: int) -> rawptr {
	if intrinsics.unlikely(set.part_size == 0) do return &Part_Zero_Sized

	offset := uintptr(idx * set.part_size)
	return rawptr(uintptr(raw_data(set.parts_data)) + offset)
}

@(private = "file")
spares_fit :: proc(set: ^Part_Set) {
	// Capacity only grows and the gather overwrites everything, so there is nothing to keep.
	if len(set.spare_things) != set.parts_capacity {
		delete(set.spare_things, set.allocator)

		things, err := make([]Thing, set.parts_capacity, set.allocator)
		if err != nil do panic("Failed to allocate memory for part set.")
		set.spare_things = things
	}

	size := set.parts_capacity * set.part_size
	if len(set.spare_parts) != size {
		delete(set.spare_parts, set.allocator)

		data, err := mem.alloc_bytes_non_zeroed(size, set.part_align, set.allocator)
		if err != nil do panic("Failed to allocate memory for part set.")
		set.spare_parts = data
	}
}

@(private = "file")
parts_ensure_capacity :: proc(set: ^Part_Set, capacity: int) {
	if capacity <= set.parts_capacity do return

	new_capacity := grown_capacity(set.parts_capacity, capacity)

	things, things_err := make([]Thing, new_capacity, set.allocator)
	if things_err != nil do panic("Failed to allocate memory for part set.")

	copy(things, set.things[:set.parts_count])
	delete(set.things, set.allocator)
	set.things = things

	if set.part_size > 0 {
		data, data_err := mem.resize_bytes(
			set.parts_data,
			new_capacity * set.part_size,
			set.part_align,
			set.allocator,
		)
		if data_err != nil do panic("Failed to allocate memory for part set.")

		set.parts_data = data
	}

	set.parts_capacity = new_capacity
}

/* Gets the parts as a slice of `T`. Zero-sized parts get a non-nil address. */
@(private)
parts_typed :: proc(set: ^Part_Set, $T: typeid) -> []T {
	fmt.assertf(
		size_of(T) == set.part_size,
		"Part set holds parts of %v bytes, not %v.",
		set.part_size,
		typeid_of(T),
	)

	data := raw_data(set.parts_data)
	if size_of(T) == 0 do data = &Part_Zero_Sized

	return ([^]T)(data)[:set.parts_count]
}

/* Doubles `capacity`, starting from 1, until it holds `needed`. */
@(private)
grown_capacity :: proc(capacity: int, needed: int) -> int {
	new_capacity := max(capacity, 1)
	for new_capacity < needed do new_capacity *= 2
	return new_capacity
}
