package ecs

import "base:intrinsics"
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
copied into `scratch` first and its Things remapped there.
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

			if len(set.thing_offsets) > 0 {
				mem.copy(raw_data(scratch), part, set.part_size)
				for offset in set.thing_offsets {
					at := (^Thing)(&scratch[offset])
					thing := intrinsics.unaligned_load(at)
					intrinsics.unaligned_store(at, remap_thing(src, remap, thing))
				}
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
		fmt.assertf(
			!src.part_pool.sets[kind].thing_in_union,
			"Cannot merge: part kind %v holds a Thing in a union, which merge can't remap.",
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
		if len(set.thing_offsets) == 0 do continue

		size = max(size, set.part_size)
		align = max(align, set.part_align)
	}
	if size == 0 do return nil

	scratch, err := mem.alloc_bytes_non_zeroed(size, align, allocator)
	if err != nil do panic("Failed to allocate memory for merge.")
	return scratch
}

/* Maps a Thing held by a src part to its dst thing. A thing not alive in `src` maps to THING_NIL. */
@(private = "file")
remap_thing :: proc(src: ^World($K), remap: []Thing, thing: Thing) -> Thing {
	if !thing_pool_is_alive(&src.thing_pool, thing) do return THING_NIL
	return remap[thing.idx]
}
