package ecs

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"

// >---------------------------------------------------------------- World Merge

/* See merge. */
world_merge :: proc(dst, src: ^World($K), remap: []Thing) -> bool {
	return merge_worlds(dst, src, remap, nil, false)
}

/* See merge. */
world_merge_with_history :: proc(
	dst, src: ^World($K),
	remap: []Thing,
	history: ^History(K),
) -> bool {
	return merge_worlds(dst, src, remap, history, true)
}

// >------------------------------------------------------------------ Internals

/*
Merges `src` into `dst`, logging into `history` when LOG is set. Things first, so every part and
link has its dst thing, then parts kind by kind, then links in pre-order. A part holding Things is
copied into `scratch` first and its Things remapped there, by offset or by walking its type.
*/
@(private = "file")
merge_worlds :: proc(
	dst, src: ^World($K),
	remap: []Thing,
	history: ^History(K),
	$LOG: bool,
) -> bool {
	assert(dst != src, "Cannot merge a world into itself.")
	slots := thing_pool_count_slots(&src.thing_pool)
	fmt.assertf(
		len(remap) >= slots,
		"Merge remap has %v entries, the source world needs %v.",
		len(remap),
		slots,
	)
	assert_merge_kinds(dst, src)

	if thing_pool_count_room(&dst.thing_pool) < thing_pool_count_alive(&src.thing_pool) {
		return false
	}

	scratch := alloc_merge_scratch(src, dst.part_pool.allocator)
	defer delete(scratch, dst.part_pool.allocator)

	mem.zero_slice(remap[:slots])
	it := thing_pool_iter_alive(&src.thing_pool)
	for thing in thing_iter(&it) {
		when LOG {
			remap[thing.idx] = world_spawn_with_history(dst, history)
		} else {
			remap[thing.idx] = world_spawn(dst)
		}
	}

	for kind in src.part_pool.registered {
		set := &src.part_pool.sets[kind]
		for i in 0 ..< set.parts_count {
			to := remap[set.things[i].idx]
			part := parts_get_unchecked(set, i)

			switch set.thing_layout {
			case .None:
			case .Offsets:
				mem.copy(raw_data(scratch), part, set.part_size)
				for offset in set.thing_offsets {
					remap_thing_at(src, remap, uintptr(&scratch[offset]))
				}
				part = raw_data(scratch)
			case .Unions:
				mem.copy(raw_data(scratch), part, set.part_size)
				info := type_info_of(src.part_pool.types[kind])
				remap_things_in(src, remap, info, uintptr(raw_data(scratch)))
				part = raw_data(scratch)
			}

			when LOG {
				set_raw_with_history(dst, to, kind, part, history)
			} else {
				set_raw(dst, to, kind, part)
			}
		}
	}

	for kind in src.hierarchy_pool.registered {
		set := &src.hierarchy_pool.sets[kind]

		roots := hierarchy_set_iter_roots(set)
		for root in hierarchy_children_iter(&roots) {
			sub := hierarchy_set_iter_subtree(set, root)
			for thing in hierarchy_subtree_iter(&sub) {
				if thing == root do continue

				child := remap[thing.idx]
				parent := remap[set.nodes[thing.idx].parent.idx]

				when LOG {
					link_with_history(dst, kind, child, parent, history)
				} else {
					hierarchy_set_attach(&dst.hierarchy_pool.sets[kind], child, parent)
				}
			}
		}
	}

	return true
}

@(private = "file", disabled = ODIN_DISABLE_ASSERT)
assert_merge_kinds :: proc(dst, src: ^World($K), loc := #caller_location) {
	for kind in src.part_pool.registered {
		type := src.part_pool.types[kind]
		fmt.assertf(
			part_pool_is_registered(&dst.part_pool, kind),
			"Cannot merge: part kind %v is not registered in the destination world.",
			kind,
			loc = loc,
		)
		fmt.assertf(
			dst.part_pool.types[kind] == type,
			"Cannot merge: part kind %v is a %v in the destination world, not a %v.",
			kind,
			dst.part_pool.types[kind],
			type,
			loc = loc,
		)
	}

	for kind in src.hierarchy_pool.registered {
		fmt.assertf(
			hierarchy_pool_is_registered(&dst.hierarchy_pool, kind),
			"Cannot merge: hierarchy kind %v is not registered in the destination world.",
			kind,
			loc = loc,
		)
	}
}

/*
Allocates scratch for one part of the biggest src kind holding Things, aligned for any of them.

Returns nil if no src kind holds a Thing.

Panics:
- if the allocation fails.
*/
@(private = "file")
alloc_merge_scratch :: proc(src: ^World($K), allocator: mem.Allocator) -> []byte {
	size, align := 0, 1
	for kind in src.part_pool.registered {
		set := &src.part_pool.sets[kind]
		if set.thing_layout == .None do continue

		size = max(size, set.part_size)
		align = max(align, set.part_align)
	}
	if size == 0 do return nil

	scratch, err := mem.alloc_bytes_non_zeroed(size, align, allocator)
	if err != nil do panic("Failed to allocate memory for merge.")
	return scratch
}

/*
Remaps every Thing the value of the type at `data` holds inline. A union only has its active variant
walked, and a fixed capacity array its first `len` elements, so stale bytes are never read as one.
*/
@(private = "file")
remap_things_in :: proc(src: ^World($K), remap: []Thing, info: ^runtime.Type_Info, data: uintptr) {
	if info.id == Thing {
		remap_thing_at(src, remap, data)
		return
	}
	if !type_has_thing(info) do return

	#partial switch v in info.variant {
	case runtime.Type_Info_Named:
		remap_things_in(src, remap, v.base, data)
	case runtime.Type_Info_Struct:
		for i in 0 ..< v.field_count {
			remap_things_in(src, remap, v.types[i], data + v.offsets[i])
		}
	case runtime.Type_Info_Union:
		if variant := union_variant(v, data); variant != nil {
			remap_things_in(src, remap, variant, data)
		}
	case runtime.Type_Info_Array:
		for i in 0 ..< v.count {
			remap_things_in(src, remap, v.elem, data + uintptr(i * v.elem_size))
		}
	case runtime.Type_Info_Enumerated_Array:
		for i in 0 ..< v.count {
			remap_things_in(src, remap, v.elem, data + uintptr(i * v.elem_size))
		}
	case runtime.Type_Info_Fixed_Capacity_Dynamic_Array:
		count := intrinsics.unaligned_load((^int)(data + v.len_offset))
		for i in 0 ..< clamp(count, 0, v.capacity) {
			remap_things_in(src, remap, v.elem, data + uintptr(i * v.elem_size))
		}
	}
}

/* Overwrites the src Thing at `at` with its dst thing, see remap_thing. Reads and writes unaligned. */
@(private = "file")
remap_thing_at :: proc(src: ^World($K), remap: []Thing, at: uintptr) {
	thing := intrinsics.unaligned_load((^Thing)(at))
	intrinsics.unaligned_store((^Thing)(at), remap_thing(src, remap, thing))
}

/* Maps a Thing held by a src part to its dst thing. A thing not alive in `src` maps to THING_NIL. */
@(private = "file")
remap_thing :: proc(src: ^World($K), remap: []Thing, thing: Thing) -> Thing {
	if !thing_pool_is_alive(&src.thing_pool, thing) do return THING_NIL
	return remap[thing.idx]
}
