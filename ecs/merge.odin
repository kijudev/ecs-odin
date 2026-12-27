package ecs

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
link has its dst thing, then parts kind by kind, then links in pre-order.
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
		fmt.assertf(
			!type_has_thing(type_info_of(type)),
			"Cannot merge: part kind %v holds a Thing, which merge doesn't remap.",
			kind,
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
Checks whether a value of the type holds a Thing inline: in nested structs, arrays and union
variants. What pointers, slices and maps point to is not part of the value, so it is not checked.
*/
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
