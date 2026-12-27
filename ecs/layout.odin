package ecs

import "base:intrinsics"
import "base:runtime"
import "core:reflect"

// >-------------------------------------------------------- Constants and Types

/*
How the Things a part type holds inline are found:
- None: it holds none.
- Offsets: at fixed offsets, see collect_thing_offsets.
- Unions: some sit in a tagged union, so the active variant decides, see union_variant.
*/
Thing_Layout :: enum u8 {
	None,
	Offsets,
	Unions,
}

// >------------------------------------------------------------------ Internals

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
@(private)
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

/* Checks whether a value of the type holds a Thing inline somewhere in a raw union. */
@(private)
type_has_thing_in_raw_union :: proc(info: ^runtime.Type_Info) -> bool {
	#partial switch v in info.variant {
	case runtime.Type_Info_Named:
		return type_has_thing_in_raw_union(v.base)
	case runtime.Type_Info_Struct:
		if .raw_union in v.flags do return type_has_thing(info)
		for i in 0 ..< v.field_count {
			if type_has_thing_in_raw_union(v.types[i]) do return true
		}
	case runtime.Type_Info_Union:
		for variant in v.variants {
			if type_has_thing_in_raw_union(variant) do return true
		}
	case runtime.Type_Info_Array:
		return type_has_thing_in_raw_union(v.elem)
	case runtime.Type_Info_Enumerated_Array:
		return type_has_thing_in_raw_union(v.elem)
	case runtime.Type_Info_Fixed_Capacity_Dynamic_Array:
		return type_has_thing_in_raw_union(v.elem)
	}

	return false
}

/*
Gets the type of the active variant of the union value at `data`. Every variant sits at `data`
itself. Reads unaligned, so the union can sit in a packed struct.

Returns nil for a nil union, or a tag that names no variant.
*/
@(private)
union_variant :: proc(info: runtime.Type_Info_Union, data: uintptr) -> ^runtime.Type_Info {
	if reflect.type_info_union_is_pure_maybe(info) {
		pointer := intrinsics.unaligned_load((^rawptr)(data))
		return info.variants[0] if pointer != nil else nil
	}

	at := data + info.tag_offset
	tag: int
	switch info.tag_type.size {
	case 1:
		tag = int(intrinsics.unaligned_load((^u8)(at)))
	case 2:
		tag = int(intrinsics.unaligned_load((^u16)(at)))
	case 4:
		tag = int(intrinsics.unaligned_load((^u32)(at)))
	case 8:
		tag = int(intrinsics.unaligned_load((^u64)(at)))
	case:
		return nil
	}

	i := tag if info.no_nil else tag - 1
	if i < 0 || i >= len(info.variants) do return nil
	return info.variants[i]
}
