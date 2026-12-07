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

// The packed key of sort_pool_sort_by_depth: depth, then thing idx, then the slot it came from.
@(private = "file")
DEPTH_KEY_IDX_SHIFT :: PART_SET_SLOT_BITS

@(private = "file")
DEPTH_KEY_DEPTH_SHIFT :: DEPTH_KEY_IDX_SHIFT + THING_IDX_BITS

@(private = "file")
DEPTH_KEY_SLOT_MASK :: 1 << PART_SET_SLOT_BITS - 1

#assert(DEPTH_KEY_DEPTH_SHIFT + 8 * size_of(Hierarchy_Depth) <= 64)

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

/*
Sorts `set`, the part set of `kind`, by the depth of each thing in `hierarchy`, then by thing idx.
Things outside the hierarchy count as depth 0, like roots. Parents always come before their
children. Uses a radix sort over the packed keys, so it costs a few linear passes.

Asserts:
- `kind` is sortable.
- `set` uses the pool's allocator.
- `hierarchy` didn't change since its last rebuild.
*/
sort_pool_sort_by_depth :: proc(
	pool: ^Sort_Pool($K),
	kind: K,
	set: ^Part_Set,
	hierarchy: ^Hierarchy_Set,
) {
	buffer := get_buffer(pool, kind, set)
	hierarchy_set_assert_fresh(hierarchy)

	things := part_set_get_things(set)
	n := len(things)
	all := cast_scratch(&buffer.keys, 2 * n, u64, pool.allocator)
	keys, scratch := all[:n], all[n:]

	max_depth: Hierarchy_Depth
	for thing, slot in things {
		depth, _ := hierarchy_set_depth(hierarchy, thing)
		max_depth = max(max_depth, depth)

		keys[slot] =
			u64(depth) << DEPTH_KEY_DEPTH_SHIFT | u64(thing.idx) << DEPTH_KEY_IDX_SHIFT | u64(slot)
	}

	depth_bits := uint(8 * size_of(max_depth)) - uint(intrinsics.count_leading_zeros(max_depth))
	sorted := radix_sort_keys(
		keys,
		scratch,
		DEPTH_KEY_IDX_SHIFT,
		DEPTH_KEY_DEPTH_SHIFT + depth_bits,
	)

	order := fit_order(buffer, n, pool.allocator)
	for key, idx in sorted do order[idx] = Part_Idx(key & DEPTH_KEY_SLOT_MASK)

	sort_pool_permute(pool, kind, set, order)
}

// >----------------------------------------------------------------- Radix sort

/*
Sorts `keys` by their bits from `low_bit` up to `high_bit`, smallest first, with an LSD radix sort
of 8 bits per pass, ping-ponging with `scratch`. The bits outside the range are carried along
without being compared, and keys equal in the range keep their order. A pass whose digit is the
same in every key is skipped, so only the bits that actually differ cost anything.

Returns the sorted keys, which are either `keys` or the start of `scratch`.

Asserts:
- `scratch` is at least as long as `keys`.
- `low_bit` <= `high_bit` <= 64.
*/
radix_sort_keys :: proc(keys, scratch: []u64, low_bit, high_bit: uint) -> []u64 {
	fmt.assertf(
		len(scratch) >= len(keys),
		"Radix sort scratch holds %v keys, it needs %v.",
		len(scratch),
		len(keys),
	)
	fmt.assertf(
		low_bit <= high_bit && high_bit <= 64,
		"Radix sort bits %v to %v are out of range.",
		low_bit,
		high_bit,
	)

	n := len(keys)
	passes := int((high_bit - low_bit + 7) / 8)
	if n < 2 || passes == 0 do return keys

	// Every histogram in one read pass.
	counts: [8][256]u32
	for key in keys {
		for pass in 0 ..< passes {
			counts[pass][(key >> (low_bit + uint(pass) * 8)) & 0xFF] += 1
		}
	}

	src, dst := keys, scratch[:n]
	for pass in 0 ..< passes {
		shift := low_bit + uint(pass) * 8
		count := &counts[pass]
		if count[(src[0] >> shift) & 0xFF] == u32(n) do continue

		offset: u32
		for &c in count {
			c, offset = offset, offset + c
		}

		for key in src {
			digit := (key >> shift) & 0xFF
			dst[count[digit]] = key
			count[digit] += 1
		}

		src, dst = dst, src
	}

	return src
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
