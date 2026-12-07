package ecs

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:slice"

// >-------------------------------------------------------- Constants and Types

/*
What sorting one part kind needs, kept between sorts. `things` and `parts_data` are spares that
get swapped with the part set's own on every sort, see part_set_permute. `order` and `keys` are
scratch: the new slot order and the keys it was sorted by, typed only during a sort.
*/
Sort_Buffer :: struct {
	things:     []Thing,
	parts_data: []byte,
	order:      []Part_Idx,
	keys:       []byte,
}

/*
Holds a Sort_Buffer per sortable part kind. Nothing is allocated until a kind is sorted, then the
buffers grow with its part set and stay allocated.

The spares end up owned by the part set and the other way around, so `allocator` has to be the
one the part sets use, the world passes the same dynamic allocator to both.
*/
Sort_Pool :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	buffers:    [K]Sort_Buffer,
	registered: bit_set[K],
	allocator:  mem.Allocator,
}

@(private = "file")
Sort_Pair :: struct($Key: typeid) {
	key: Key,
	idx: Part_Idx,
}

@(private = "file")
Sort_Zero_Sized: byte

@(private = "file")
Sort_Less_Data :: struct($T: typeid) {
	parts: []T,
	less:  proc(a, b: T) -> bool,
}

// >------------------------------------------------------------------ Sort_Pool

/*
Initializes the pool with no kinds registered. Nothing is allocated here. `allocator` has to be
the part sets' allocator, see Sort_Pool.
*/
sort_pool_init :: proc(pool: ^Sort_Pool($K), allocator: mem.Allocator = context.allocator) {
	pool^ = Sort_Pool(K) {
		allocator = allocator,
	}
}

/* Frees every buffer with the allocator the pool was initialized with and zeroes the pool. */
sort_pool_destroy :: proc(pool: ^Sort_Pool($K)) {
	for kind in pool.registered {
		buffer := &pool.buffers[kind]
		delete(buffer.things, pool.allocator)
		delete(buffer.parts_data, pool.allocator)
		delete(buffer.order, pool.allocator)
		delete(buffer.keys, pool.allocator)
	}

	pool^ = Sort_Pool(K){}
}

/*
Makes `kind` sortable. Nothing is allocated until its first sort.

Asserts:
- `kind` is not registered yet.
*/
sort_pool_register :: proc(pool: ^Sort_Pool($K), kind: K) {
	fmt.assertf(kind not_in pool.registered, "Sort kind %v is already registered.", kind)
	pool.registered += {kind}
}

/* Checks whether `kind` is sortable. */
sort_pool_is_registered :: proc(pool: ^Sort_Pool($K), kind: K) -> bool {
	return kind in pool.registered
}

/* Asserts that `kind` is sortable, reporting `loc`. Disabled with ODIN_DISABLE_ASSERT. */
@(disabled = ODIN_DISABLE_ASSERT)
sort_pool_assert_registered :: proc(pool: ^Sort_Pool($K), kind: K, loc := #caller_location) {
	fmt.assertf(kind in pool.registered, "Sort kind %v is not registered.", kind, loc = loc)
}

/*
Reorders `set`, the part set of `kind`, so the part at slot `order[i]` moves to slot `i`, see
part_set_permute. Grows the spares of `kind` to the set's capacity first.

Asserts:
- `kind` is sortable.
- `set` uses the pool's allocator.
- `order` is valid, see part_set_permute.
*/
sort_pool_permute :: proc(pool: ^Sort_Pool($K), kind: K, set: ^Part_Set, order: []Part_Idx) {
	buffer := get_buffer(pool, kind, set)
	fit_spares(buffer, set, pool.allocator)
	part_set_permute(set, order, &buffer.things, &buffer.parts_data)
}

/*
Sorts `set`, the part set of `kind`, by the key `key` gives for each part, smallest first. Keys
are computed once per part. The sort is not stable, but the same parts in the same order always
sort the same way.

Asserts:
- `kind` is sortable.
- `set` uses the pool's allocator.
- `T` has the size of the set's parts.
*/
sort_pool_sort_by_key :: proc(
	pool: ^Sort_Pool($K),
	kind: K,
	set: ^Part_Set,
	$T: typeid,
	key: proc(part: T) -> $Key,
) where intrinsics.type_is_ordered(Key) {
	buffer := get_buffer(pool, kind, set)
	parts := typed_parts(set, T)

	pairs := cast_scratch(&buffer.keys, len(parts), Sort_Pair(Key), pool.allocator)
	for &pair, idx in pairs do pair = {key(parts[idx]), Part_Idx(idx)}

	slice.sort_by(pairs, proc(a, b: Sort_Pair(Key)) -> bool {return a.key < b.key})

	order := fit_order(buffer, len(parts), pool.allocator)
	for pair, idx in pairs do order[idx] = pair.idx

	sort_pool_permute(pool, kind, set, order)
}

/*
Sorts `set`, the part set of `kind`, so `less` holds between every part and the ones after it.
`less` runs on the parts in place, prefer sort_pool_sort_by_key when the key is cheap to store.
The sort is not stable, but the same parts in the same order always sort the same way.

Asserts:
- `kind` is sortable.
- `set` uses the pool's allocator.
- `T` has the size of the set's parts.
*/
sort_pool_sort_by :: proc(
	pool: ^Sort_Pool($K),
	kind: K,
	set: ^Part_Set,
	$T: typeid,
	less: proc(a, b: T) -> bool,
) {
	buffer := get_buffer(pool, kind, set)
	parts := typed_parts(set, T)

	order := fit_order(buffer, len(parts), pool.allocator)
	for &entry, idx in order do entry = Part_Idx(idx)

	data := Sort_Less_Data(T){parts, less}
	slice.sort_by_with_data(order, proc(a, b: Part_Idx, user_data: rawptr) -> bool {
			data := cast(^Sort_Less_Data(T))user_data
			return data.less(data.parts[a], data.parts[b])
		}, &data)

	sort_pool_permute(pool, kind, set, order)
}

// >------------------------------------------------------------------ Internals

@(private = "file")
get_buffer :: proc(
	pool: ^Sort_Pool($K),
	kind: K,
	set: ^Part_Set,
	loc := #caller_location,
) -> ^Sort_Buffer {
	sort_pool_assert_registered(pool, kind, loc)
	fmt.assertf(
		set.allocator == pool.allocator,
		"Sort kind %v has to use the allocator of its part set.",
		kind,
		loc = loc,
	)

	return &pool.buffers[kind]
}

@(private = "file")
typed_parts :: proc(set: ^Part_Set, $T: typeid) -> []T {
	fmt.assertf(
		size_of(T) == set.part_size,
		"Cannot sort parts of %v bytes as %v.",
		set.part_size,
		typeid_of(T),
	)

	// Zero-sized parts have no data, any non-nil address will do.
	data := raw_data(set.parts_data)
	if size_of(T) == 0 do data = &Sort_Zero_Sized

	return ([^]T)(data)[:set.parts_size]
}

@(private = "file")
fit_spares :: proc(buffer: ^Sort_Buffer, set: ^Part_Set, allocator: mem.Allocator) {
	// Capacity only grows and the gather overwrites everything, so there is nothing to keep.
	if len(buffer.things) != set.parts_capacity {
		delete(buffer.things, allocator)

		things, err := make([]Thing, set.parts_capacity, allocator)
		if err != nil do panic("Failed to allocate memory for sort buffer.")
		buffer.things = things
	}

	size := set.parts_capacity * set.part_size
	if len(buffer.parts_data) != size {
		delete(buffer.parts_data, allocator)

		data, err := mem.alloc_bytes_non_zeroed(size, set.part_align, allocator)
		if err != nil do panic("Failed to allocate memory for sort buffer.")
		buffer.parts_data = data
	}
}

@(private = "file")
fit_order :: proc(buffer: ^Sort_Buffer, count: int, allocator: mem.Allocator) -> []Part_Idx {
	if len(buffer.order) < count {
		delete(buffer.order, allocator)

		order, err := make([]Part_Idx, grown_len(len(buffer.order), count), allocator)
		if err != nil do panic("Failed to allocate memory for sort buffer.")
		buffer.order = order
	}

	return buffer.order[:count]
}

@(private = "file")
cast_scratch :: proc(scratch: ^[]byte, count: int, $E: typeid, allocator: mem.Allocator) -> []E {
	#assert(align_of(E) <= SORT_KEYS_ALIGN, "Sort keys are aligned to SORT_KEYS_ALIGN.")

	size := count * size_of(E)
	if len(scratch) < size {
		delete(scratch^, allocator)

		data, err := mem.alloc_bytes_non_zeroed(
			grown_len(len(scratch), size),
			SORT_KEYS_ALIGN,
			allocator,
		)
		if err != nil do panic("Failed to allocate memory for sort buffer.")
		scratch^ = data
	}

	return ([^]E)(raw_data(scratch^))[:count]
}

@(private = "file")
grown_len :: proc(old_len: int, needed: int) -> int {
	new_len := max(old_len, 1)
	for new_len < needed do new_len *= 2
	return new_len
}
