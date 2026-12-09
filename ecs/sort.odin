package ecs

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:slice"

// >-------------------------------------------------------- Constants and Types

/* The mask of the slot in a key of part_set_sort_packed. */
SORT_PACKED_SLOT_MASK :: 1 << PART_SET_SLOT_BITS - 1

@(private = "file")
Sort_Pair :: struct($Key: typeid) {
	key: Key,
	idx: Part_Idx,
}

@(private = "file")
Sort_Less_Data :: struct($T: typeid) {
	parts: []T,
	less:  proc(a, b: T) -> bool,
}

// >------------------------------------------------------------------- Part_Set

/*
Sorts the set by the key `key` gives for each part, smallest first. Keys are computed once per
part. The sort is not stable, but the same parts in the same order always sort the same way.

Asserts:
- `T` has the size of the set's parts.
*/
part_set_sort_by_key :: proc(
	set: ^Part_Set,
	$T: typeid,
	key: proc(part: T) -> $Key,
) where intrinsics.type_is_ordered(Key) {
	parts := parts_typed(set, T)

	pairs := cast_scratch(set, len(parts), Sort_Pair(Key))
	for &pair, idx in pairs do pair = {key(parts[idx]), Part_Idx(idx)}

	slice.sort_by(pairs, proc(a, b: Sort_Pair(Key)) -> bool {return a.key < b.key})

	order := fit_order(set, len(parts))
	for pair, idx in pairs do order[idx] = pair.idx

	part_set_permute(set, order)
}

/*
Sorts the set so `less` holds between every part and the ones after it. `less` runs on the parts
in place, prefer part_set_sort_by_key when the key is cheap to store. The sort is not stable, but
the same parts in the same order always sort the same way.

Asserts:
- `T` has the size of the set's parts.
*/
part_set_sort_by :: proc(set: ^Part_Set, $T: typeid, less: proc(a, b: T) -> bool) {
	parts := parts_typed(set, T)

	order := fit_order(set, len(parts))
	for &entry, idx in order do entry = Part_Idx(idx)

	data := Sort_Less_Data(T){parts, less}
	slice.sort_by_with_data(order, proc(a, b: Part_Idx, user_data: rawptr) -> bool {
			data := cast(^Sort_Less_Data(T))user_data
			return data.less(data.parts[a], data.parts[b])
		}, &data)

	part_set_permute(set, order)
}

/*
Gets room for `count` packed keys, to fill and then sort with part_set_sort_packed. Every key
holds its slot in the low PART_SET_SLOT_BITS bits and what to sort by above them.

The slice is valid until the next sort of the set.
*/
part_set_get_sort_keys :: proc(set: ^Part_Set, count: int) -> []u64 {
	// The second half is the scratch of the radix sort.
	return cast_scratch(set, 2 * count, u64)[:count]
}

/*
Sorts the set by the keys filled in from part_set_get_sort_keys, comparing their bits from
PART_SET_SLOT_BITS up to `high_bit`. The keys have to be unique, which the slots in them make sure
of. Uses a radix sort, so it costs a few linear passes.

Asserts:
- the keys were got for as many parts as the set has.
- `high_bit` is between PART_SET_SLOT_BITS and 64.
*/
part_set_sort_packed :: proc(set: ^Part_Set, high_bit: uint) {
	n := set.parts_count
	fmt.assertf(
		len(set.sort_keys) >= 2 * n * size_of(u64),
		"Part set has no sort keys for its %v parts, get them first.",
		n,
	)

	all := ([^]u64)(raw_data(set.sort_keys))[:2 * n]
	sorted := radix_sort_keys(all[:n], all[n:], PART_SET_SLOT_BITS, high_bit)

	order := fit_order(set, n)
	for key, idx in sorted do order[idx] = Part_Idx(key & SORT_PACKED_SLOT_MASK)

	part_set_permute(set, order)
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

	// The last digit may be narrower than 8 bits when the range ends mid-byte.
	masks: [8]u64
	for pass in 0 ..< passes do masks[pass] = 0xFF
	masks[passes - 1] = (u64(1) << ((high_bit - low_bit - 1) % 8 + 1)) - 1

	// Every histogram in one read pass.
	counts: [8][256]u32
	for key in keys {
		for pass in 0 ..< passes {
			counts[pass][(key >> (low_bit + uint(pass) * 8)) & masks[pass]] += 1
		}
	}

	src, dst := keys, scratch[:n]
	for pass in 0 ..< passes {
		shift := low_bit + uint(pass) * 8
		mask := masks[pass]
		count := &counts[pass]
		if count[(src[0] >> shift) & mask] == u32(n) do continue

		offset: u32
		for &c in count {
			c, offset = offset, offset + c
		}

		for key in src {
			digit := (key >> shift) & mask
			dst[count[digit]] = key
			count[digit] += 1
		}

		src, dst = dst, src
	}

	return src
}

// >------------------------------------------------------------------ Internals

@(private = "file")
fit_order :: proc(set: ^Part_Set, count: int) -> []Part_Idx {
	if len(set.sort_order) < count {
		delete(set.sort_order, set.allocator)

		order, err := make([]Part_Idx, grown_capacity(len(set.sort_order), count), set.allocator)
		if err != nil do panic("Failed to allocate memory for part set.")
		set.sort_order = order
	}

	return set.sort_order[:count]
}

@(private = "file")
cast_scratch :: proc(set: ^Part_Set, count: int, $E: typeid) -> []E {
	#assert(align_of(E) <= SORT_KEYS_ALIGN, "Sort keys are aligned to SORT_KEYS_ALIGN.")

	size := count * size_of(E)
	if len(set.sort_keys) < size {
		delete(set.sort_keys, set.allocator)

		data, err := mem.alloc_bytes_non_zeroed(
			grown_capacity(len(set.sort_keys), size),
			SORT_KEYS_ALIGN,
			set.allocator,
		)
		if err != nil do panic("Failed to allocate memory for part set.")
		set.sort_keys = data
	}

	return ([^]E)(raw_data(set.sort_keys))[:count]
}
