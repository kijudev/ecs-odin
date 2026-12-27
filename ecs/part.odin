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
and cleared whenever a part is added or removed. `thing_offsets` locates every Thing a part holds
inline, for merge to remap; `thing_in_union` is set if one sits in a union, where no offset finds it.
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
	thing_offsets:  []uintptr,
	thing_in_union: bool,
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
Initializes the set for parts of the type described by `part_info`. Only the offsets of the Things
the part type holds are allocated here, the parts wait for the first insert.

Asserts:
- `part_info` is not nil.

Panics:
- if allocating the Thing offsets fails.
*/
part_set_init :: proc(
	set: ^Part_Set,
	part_info: ^runtime.Type_Info,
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
		allocator      = allocator,
	}

	paged_array_init(&set.indices, allocator)

	count := 0
	set.thing_in_union = !collect_thing_offsets(part_info, 0, nil, &count)
	if !set.thing_in_union && count > 0 {
		offsets, err := make([]uintptr, count, allocator)
		if err != nil do panic("Failed to allocate memory for part set.")
		set.thing_offsets = offsets
		count = 0
		collect_thing_offsets(part_info, 0, set.thing_offsets, &count)
	}
}

/* Frees the set with the allocator it was initialized with and zeroes it. */
part_set_destroy :: proc(set: ^Part_Set) {
	paged_array_destroy(&set.indices)

	delete(set.things, set.allocator)
	delete(set.parts_data, set.allocator)
	delete(set.spare_things, set.allocator)
	delete(set.spare_parts, set.allocator)
	delete(set.sort_order, set.allocator)
	delete(set.sort_keys, set.allocator)
	delete(set.thing_offsets, set.allocator)
	set^ = Part_Set{}
}

/* Removes every part, keeping the allocated memory. */
part_set_reset :: proc(set: ^Part_Set) {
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
Inserts a copy of the part, or overwrites the one the thing already has. A nil `part` zeroes it. `part` must not point into the set (unchecked).

Asserts:
- `thing` is not THING_NIL.
- no other thing with the same `idx` has a part in the set.
- the set is not full, when the part is new.
*/
part_set_insert :: proc(set: ^Part_Set, thing: Thing, part: rawptr = nil) {
	assert(thing != THING_NIL, "Cannot insert a part for THING_NIL.")

	dst: rawptr
	entry := paged_array_get(&set.indices, int(thing.idx))
	if entry != 0 {
		idx := int(entry - 1)
		fmt.assertf(
			set.things[idx] == thing,
			"Cannot insert a part: slot %v belongs to gen %v, not gen %v.",
			thing.idx,
			set.things[idx].gen,
			thing.gen,
		)

		dst = parts_get_unchecked(set, idx)
	} else {
		assert(set.parts_count < PART_SET_MAX_CAPACITY, "Part set is full.")

		idx := set.parts_count
		parts_ensure_capacity(set, idx + 1)
		set.parts_count += 1

		set.things[idx] = thing
		paged_array_set(&set.indices, int(thing.idx), Part_Idx(idx + 1))
		set.is_sorted = false
		dst = parts_get_unchecked(set, idx)
	}

	if set.part_size == 0 do return
	if part != nil {
		mem.copy(dst, part, set.part_size)
	} else {
		mem.zero(dst, set.part_size)
	}
}

/*
Removes the thing's part.

Returns false if the thing doesn't have the part.
*/
part_set_remove :: proc(set: ^Part_Set, thing: Thing) -> bool {
	if !part_set_has(set, thing) do return false

	part_set_remove_unchecked(set, thing)
	return true
}

/*
Removes the thing's part without checking it. The thing has to have the part.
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
Registers `kind` as a part of type `T`.

Asserts:
- `kind` is not registered yet.
*/
part_pool_register :: proc(pool: ^Part_Pool($K), kind: K, $T: typeid) {
	fmt.assertf(kind not_in pool.registered, "Part kind %v is already registered.", kind)

	pool.types[kind] = T
	pool.registered += {kind}

	part_set_init(&pool.sets[kind], type_info_of(T), pool.allocator)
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

Asserts:
- `kind` is registered.
- `thing` is not THING_NIL.
- no other thing with the same `idx` has a part of this kind.
*/
part_pool_insert :: proc(pool: ^Part_Pool($K), thing: Thing, kind: K, part: rawptr) {
	part_pool_assert_registered(pool, kind)
	part_set_insert(&pool.sets[kind], thing, part)
}

/*
Removes the thing's part.

Returns false if the thing doesn't have the part.

Asserts:
- `kind` is registered.
*/
part_pool_remove :: proc(pool: ^Part_Pool($K), thing: Thing, kind: K) -> bool {
	part_pool_assert_registered(pool, kind)
	return part_set_remove(&pool.sets[kind], thing)
}

/*
Removes the thing's part without checking it. The thing has to have the part.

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
parts_remove_swap :: proc(set: ^Part_Set, target_idx: int) {
	last_idx := set.parts_count - 1

	target := parts_get_unchecked(set, target_idx)
	last := parts_get_unchecked(set, last_idx)

	if target_idx != last_idx do mem.copy(target, last, set.part_size)

	set.parts_count -= 1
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

/*
Walks a value of the type placed at `offset` and writes the offset of every Thing it holds inline:
in nested structs and arrays, every element of a fixed capacity array included. All are counted in
`count`, only the first `len(offsets)` written, so a nil `offsets` just counts. What pointers,
slices and maps point to is not part of the value, so it is skipped.

Returns false if a Thing sits in a union or raw union, where its offset depends on the variant.
*/
@(private)
collect_thing_offsets :: proc(
	info: ^runtime.Type_Info,
	offset: uintptr,
	offsets: []uintptr,
	count: ^int,
) -> bool {
	if info.id == Thing {
		if count^ < len(offsets) do offsets[count^] = offset
		count^ += 1
		return true
	}

	#partial switch v in info.variant {
	case runtime.Type_Info_Named:
		return collect_thing_offsets(v.base, offset, offsets, count)
	case runtime.Type_Info_Struct:
		if .raw_union in v.flags do return !type_has_thing(info)
		for i in 0 ..< v.field_count {
			collect_thing_offsets(v.types[i], offset + v.offsets[i], offsets, count) or_return
		}
	case runtime.Type_Info_Union:
		return !type_has_thing(info)
	case runtime.Type_Info_Array:
		return collect_elem_thing_offsets(v.elem, v.elem_size, v.count, offset, offsets, count)
	case runtime.Type_Info_Enumerated_Array:
		return collect_elem_thing_offsets(v.elem, v.elem_size, v.count, offset, offsets, count)
	case runtime.Type_Info_Fixed_Capacity_Dynamic_Array:
		return collect_elem_thing_offsets(v.elem, v.elem_size, v.capacity, offset, offsets, count)
	}

	return true
}

/* collect_thing_offsets for each of `elem_count` elements, skipping element types without a Thing. */
@(private = "file")
collect_elem_thing_offsets :: proc(
	elem: ^runtime.Type_Info,
	elem_size: int,
	elem_count: int,
	offset: uintptr,
	offsets: []uintptr,
	count: ^int,
) -> bool {
	if !type_has_thing(elem) do return true

	for i in 0 ..< elem_count {
		elem_offset := offset + uintptr(i * elem_size)
		collect_thing_offsets(elem, elem_offset, offsets, count) or_return
	}

	return true
}

/* Checks whether a value of the type holds a Thing inline, union variants included. */
@(private = "file")
type_has_thing :: proc(info: ^runtime.Type_Info) -> bool {
	if info.id == Thing do return true

	#partial switch v in info.variant {
	case runtime.Type_Info_Named:
		return type_has_thing(v.base)
	case runtime.Type_Info_Struct:
		for i in 0 ..< v.field_count {
			if type_has_thing(v.types[i]) do return true
		}
	case runtime.Type_Info_Union:
		for variant in v.variants {
			if type_has_thing(variant) do return true
		}
	case runtime.Type_Info_Array:
		return type_has_thing(v.elem)
	case runtime.Type_Info_Enumerated_Array:
		return type_has_thing(v.elem)
	case runtime.Type_Info_Fixed_Capacity_Dynamic_Array:
		return type_has_thing(v.elem)
	}

	return false
}
