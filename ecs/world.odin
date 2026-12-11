package ecs

import "base:intrinsics"
import "core:fmt"
import "core:mem"


// >-------------------------------------------------------- Constants and Types

@(private = "file")
DEPTH_KEY_DEPTH_SHIFT :: PART_SET_SLOT_BITS + THING_IDX_BITS

#assert(DEPTH_KEY_DEPTH_SHIFT + 8 * size_of(Hierarchy_Depth) <= 64)

/*
Everything the ECS keeps: things, their parts and hierarchies, which parts were written, stashes,
deferred commands and scheduled systems.
`K` is the one enum of part, stash and hierarchy kinds.
*/
World :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	thing_pool:     Thing_Pool,
	archetype_pool: Archetype_Pool(K),
	hierarchy_pool: Hierarchy_Pool(K),
	dirty_pool:     Dirty_Pool(K),
	cmd_buffer:     Cmd_Buffer(K),
	part_pool:      Part_Pool(K),
	stash_pool:     Stash_Pool(K),
	system_pool:    System_Pool(K),
}

/*
How to size and allocate a world. A zero field takes its default: the matching
`*_DEFAULT_CAPACITY` constant, or `context.allocator` for an allocator.

`static_allocator` gets everything sized here: the thing, archetype, stash and system pools, the
set of every registered hierarchy and the bits of every dirty-tracked kind. It allocates only during setup, in `world_init` and the
`world_register_*` procs, and frees only in `world_destroy`, so an arena fits.
`dynamic_allocator` gets everything that grows with use: the part sets and their sort scratch, the
dirty lists and the command buffer. It
allocates, resizes and frees during play.
*/
World_Params :: struct {
	capacity:           int,
	stash_capacity:     int,
	system_capacity:    int,
	cmd_capacity:       int,
	cmd_parts_capacity: int,
	static_allocator:   mem.Allocator,
	dynamic_allocator:  mem.Allocator,
}

// >---------------------------------------------------------------- World Setup

/*
Initializes the world, sized and allocated by `params`. See World_Params.

`capacity` caps the number of things and sizes every hierarchy registered later,
`stash_capacity` the bytes of all stashes together and `system_capacity` the scheduled systems,
sync points included. `cmd_capacity` and `cmd_parts_capacity` are only the starting room of the
command buffer, it grows past them.

Asserts:
- `capacity` is between THING_POOL_MIN_CAPACITY and THING_POOL_MAX_CAPACITY.
- `stash_capacity` and `system_capacity` are not negative.
- `cmd_capacity` is not negative.
- `cmd_parts_capacity` is between 0 and CMD_BUFFER_MAX_PARTS_CAPACITY.
*/
world_init :: proc(world: ^World($K), params := World_Params{}) {
	params := params

	if params.capacity == 0 do params.capacity = THING_POOL_DEFAULT_CAPACITY
	if params.stash_capacity == 0 do params.stash_capacity = STASH_POOL_DEFAULT_CAPACITY
	if params.system_capacity == 0 do params.system_capacity = SYSTEM_POOL_DEFAULT_CAPACITY
	if params.cmd_capacity == 0 do params.cmd_capacity = CMD_BUFFER_DEFAULT_CAPACITY
	if params.cmd_parts_capacity == 0 do params.cmd_parts_capacity = CMD_BUFFER_DEFAULT_PARTS_CAPACITY
	if params.static_allocator.procedure == nil do params.static_allocator = context.allocator
	if params.dynamic_allocator.procedure == nil do params.dynamic_allocator = context.allocator

	thing_pool_init(&world.thing_pool, params.capacity, params.static_allocator)
	archetype_pool_init(&world.archetype_pool, params.capacity, params.static_allocator)
	hierarchy_pool_init(&world.hierarchy_pool, params.capacity, params.static_allocator)
	dirty_pool_init(
		&world.dirty_pool,
		params.capacity,
		params.static_allocator,
		params.dynamic_allocator,
	)
	stash_pool_init(&world.stash_pool, params.stash_capacity, params.static_allocator)
	system_pool_init(&world.system_pool, params.system_capacity, params.static_allocator)

	part_pool_init(&world.part_pool, params.dynamic_allocator)
	cmd_buffer_init(
		&world.cmd_buffer,
		params.cmd_capacity,
		params.cmd_parts_capacity,
		params.dynamic_allocator,
	)
}

/*
Runs `destroy` on every part and stash, frees every pool and zeroes the world.
*/
world_destroy :: proc(world: ^World($K)) {
	thing_pool_destroy(&world.thing_pool)
	archetype_pool_destroy(&world.archetype_pool)
	hierarchy_pool_destroy(&world.hierarchy_pool)
	dirty_pool_destroy(&world.dirty_pool)
	cmd_buffer_destroy(&world.cmd_buffer)
	part_pool_destroy(&world.part_pool)
	stash_pool_destroy(&world.stash_pool)
	system_pool_destroy(&world.system_pool)

	world^ = World(K){}
}

/*
Kills every thing, empties every hierarchy, zeroes every stash and drops the commands recorded with
the `_later` procs without applying them. `destroy` runs on every part and stash. Registrations
and scheduled systems are kept.
*/
world_reset :: proc(world: ^World($K)) {
	thing_pool_reset(&world.thing_pool)
	archetype_pool_reset(&world.archetype_pool)
	hierarchy_pool_reset(&world.hierarchy_pool)
	dirty_pool_reset(&world.dirty_pool)
	cmd_buffer_reset(&world.cmd_buffer)
	part_pool_reset(&world.part_pool)
	stash_pool_reset(&world.stash_pool)
}

/*
Registers `kind` as a part of type `T`. `destroy` runs on a part whenever the world drops it:
on remove, overwrite, kill, reset and destroy.

Asserts:
- `kind` is not registered yet, as a part, a stash or a hierarchy.
*/
world_register_part :: proc(
	world: ^World($K),
	kind: K,
	$T: typeid,
	destroy: proc(part: rawptr) = nil,
) {
	assert_kind_free(world, kind)
	part_pool_register(&world.part_pool, kind, T, destroy)
}

/* Checks whether `kind` is registered as a part. */
world_is_part_registered :: proc(world: ^World($K), kind: K) -> bool {
	return part_pool_is_registered(&world.part_pool, kind)
}

/* See is_sorted. */
world_is_sorted :: proc(world: ^World($K), kind: K) -> bool {
	part_pool_assert_registered(&world.part_pool, kind)
	return world.part_pool.sets[kind].is_sorted
}

// >--------------------------------------------------------------- World Things

/* See spawn. */
world_spawn :: proc(world: ^World($K)) -> Thing {
	return thing_pool_spawn(&world.thing_pool)
}

/* See kill_now. */
world_kill_now :: proc(world: ^World($K), thing: Thing) -> bool {
	if !thing_pool_is_alive(&world.thing_pool, thing) do return false

	for kind in archetype_pool_get(&world.archetype_pool, thing) {
		part_pool_remove_unchecked(&world.part_pool, thing, kind)
	}

	archetype_pool_remove_all(&world.archetype_pool, thing)
	hierarchy_pool_remove_all(&world.hierarchy_pool, thing)
	dirty_pool_remove_all(&world.dirty_pool, thing)
	thing_pool_kill_unchecked(&world.thing_pool, thing)
	return true
}

/* See kill_tree_now. */
world_kill_tree_now :: proc(world: ^World($K), kind: K, thing: Thing) -> bool {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, thing) do return false

	cur := thing
	for {
		for {
			child := hierarchy_set_first_child(set, cur)
			if child == THING_NIL do break
			cur = child
		}

		if cur == thing do break

		parent := hierarchy_set_parent(set, cur)
		world_kill_now(world, cur)
		cur = parent
	}

	world_kill_now(world, thing)
	return true
}

/* See is_alive. */
world_is_alive :: proc(world: ^World($K), thing: Thing) -> bool {
	return thing_pool_is_alive(&world.thing_pool, thing)
}

/* See count_alive. */
world_count_alive :: proc(world: ^World($K)) -> int {
	return thing_pool_count_alive(&world.thing_pool)
}

/* See count_free. */
world_count_free :: proc(world: ^World($K)) -> int {
	return thing_pool_count_free(&world.thing_pool)
}

/* See iter_alive. */
world_iter_alive :: proc(world: ^World($K)) -> Thing_Iter {
	return thing_pool_iter_alive(&world.thing_pool)
}

/* See get_part_kinds. */
world_get_part_kinds :: proc(world: ^World($K), thing: Thing) -> bit_set[K] {
	if !thing_pool_is_alive(&world.thing_pool, thing) do return {}
	return archetype_pool_get(&world.archetype_pool, thing)
}

/* See get_hierarchy_kinds. */
world_get_hierarchy_kinds :: proc(world: ^World($K), thing: Thing) -> bit_set[K] {
	pool := &world.hierarchy_pool
	kinds: bit_set[K]
	for kind in pool.registered {
		if hierarchy_set_contains(&pool.sets[kind], thing) do kinds += {kind}
	}

	return kinds
}

// >---------------------------------------------------------------- World Parts

/* See has_part. */
world_has_part :: proc(world: ^World($K), thing: Thing, kind: K) -> bool {
	return part_pool_has(&world.part_pool, thing, kind)
}

/* See get_part. */
world_get_part :: proc(world: ^World($K), thing: Thing, kind: K, $T: typeid) -> (T, bool) {
	part := part_pool_get(&world.part_pool, thing, kind, T)
	if part == nil do return {}, false

	return part^, true
}

/* See write_part. */
world_write_part :: proc(world: ^World($K), thing: Thing, kind: K, $T: typeid) -> ^T {
	return part_pool_get(&world.part_pool, thing, kind, T)
}

/* See get_parts. */
world_get_parts :: proc(world: ^World($K), kind: K, $T: typeid) -> []T {
	return part_pool_get_parts(&world.part_pool, kind, T)
}

/* See write_parts. */
world_write_parts :: proc(world: ^World($K), kind: K, $T: typeid) -> []T {
	return part_pool_get_parts(&world.part_pool, kind, T)
}

/* See get_things. */
world_get_things :: proc(world: ^World($K), kind: K) -> []Thing {
	return part_pool_get_things(&world.part_pool, kind)
}

/* See count_parts. */
world_count_parts :: proc(world: ^World($K), kind: K) -> int {
	return part_pool_count_parts(&world.part_pool, kind)
}

/* See add_now. */
world_add_now :: proc(world: ^World($K), thing: Thing, kind: K) -> bool {
	return add_raw(world, thing, kind, nil) != nil
}

/* See add_now. */
world_add_value_now :: proc(
	world: ^World($K),
	thing: Thing,
	kind: K,
	part: $T,
) -> ^T where !intrinsics.type_is_pointer(T),
	T !=
	typeid {
	part_pool_assert_type(&world.part_pool, kind, T)
	part := part

	return cast(^T)add_raw(world, thing, kind, &part)
}

/* See set_now. */
world_set_now :: proc(
	world: ^World($K),
	thing: Thing,
	kind: K,
	part: $T,
) -> bool where !intrinsics.type_is_pointer(T),
	T !=
	typeid {
	part_pool_assert_type(&world.part_pool, kind, T)
	part := part

	return set_raw(world, thing, kind, &part)
}

/* See remove_now. */
world_remove_now :: proc(world: ^World($K), thing: Thing, kind: K) -> bool {
	if !part_pool_remove(&world.part_pool, thing, kind) do return false

	archetype_pool_remove(&world.archetype_pool, thing, kind)
	return true
}

/* See sort_parts_by_key. */
world_sort_parts_by_key :: proc(
	world: ^World($K),
	kind: K,
	$T: typeid,
	key: proc(part: T) -> $Key,
) where intrinsics.type_is_ordered(Key) {
	part_pool_assert_type(&world.part_pool, kind, T)
	part_set_sort_by_key(&world.part_pool.sets[kind], T, key)
}

/* See sort_parts_by_depth. */
world_sort_parts_by_depth :: proc(world: ^World($K), kind: K, hierarchy: K) {
	part_pool_assert_registered(&world.part_pool, kind)
	tree := hierarchy_pool_get_set(&world.hierarchy_pool, hierarchy)
	hierarchy_set_assert_fresh(tree)

	set := &world.part_pool.sets[kind]
	things := part_set_get_things(set)
	keys := part_set_get_sort_keys(set, len(things))

	// Depth, then thing idx, then the slot it came from.
	max_depth: Hierarchy_Depth
	for thing, slot in things {
		depth, _ := hierarchy_set_depth(tree, thing)
		max_depth = max(max_depth, depth)

		keys[slot] =
			u64(depth) << DEPTH_KEY_DEPTH_SHIFT | u64(thing.idx) << PART_SET_SLOT_BITS | u64(slot)
	}

	depth_bits := uint(8 * size_of(max_depth)) - uint(intrinsics.count_leading_zeros(max_depth))
	part_set_sort_packed(set, DEPTH_KEY_DEPTH_SHIFT + depth_bits)
}

/* See sort_parts_by. */
world_sort_parts_by :: proc(world: ^World($K), kind: K, $T: typeid, less: proc(a, b: T) -> bool) {
	part_pool_assert_type(&world.part_pool, kind, T)
	part_set_sort_by(&world.part_pool.sets[kind], T, less)
}

// >---------------------------------------------------------------- World Dirty

/*
Starts tracking whether `kind` was written since the last `world_clear_dirty`.

For a part, it tracks which things had it written. Costs `capacity / 8` bytes up front plus a list
that grows to the most things marked between clears. Writes the world does itself mark a thing:
`add_now`, `set_now` and the applied `add_later`/`set_later`. Writes through a pointer from
`write_part` or `write_parts` mark nothing, call `dirty` for those.

For a stash, it is one flag, set by `dirty`. Costs nothing.

Asserts:
- `kind` is a registered part or stash.
- `kind` is not tracked yet.
*/
world_register_dirty :: proc(world: ^World($K), kind: K) {
	if stash_pool_is_registered(&world.stash_pool, kind) {
		dirty_pool_register_stash(&world.dirty_pool, kind)
		return
	}

	fmt.assertf(
		part_pool_is_registered(&world.part_pool, kind),
		"Kind %v has to be registered as a part or a stash to track it as dirty.",
		kind,
	)
	dirty_pool_register(&world.dirty_pool, kind)
}

/* Checks whether `kind` is tracked as dirty. */
world_is_dirty_registered :: proc(world: ^World($K), kind: K) -> bool {
	return dirty_pool_is_registered(&world.dirty_pool, kind)
}

/* See dirty. */
world_dirty :: proc(world: ^World($K), thing: Thing, kind: K) -> bool {
	set := dirty_pool_get_set(&world.dirty_pool, kind)
	if !part_pool_has(&world.part_pool, thing, kind) do return false

	dirty_set_mark(set, thing, part_pool_count_parts(&world.part_pool, kind))
	return true
}

/* See is_dirty. */
world_is_dirty :: proc(world: ^World($K), thing: Thing, kind: K) -> bool {
	set := dirty_pool_get_set(&world.dirty_pool, kind)
	if !part_pool_has(&world.part_pool, thing, kind) do return false

	return dirty_set_has(set, thing)
}

/* See dirty. */
world_dirty_kind :: proc(world: ^World($K), kind: K) {
	if stash_pool_is_registered(&world.stash_pool, kind) {
		dirty_pool_get_stash(&world.dirty_pool, kind)^ = true
		return
	}

	dirty_set_mark_all(dirty_pool_get_set(&world.dirty_pool, kind))
}

/* See is_dirty. */
world_is_kind_dirty :: proc(world: ^World($K), kind: K) -> bool {
	if stash_pool_is_registered(&world.stash_pool, kind) {
		return dirty_pool_get_stash(&world.dirty_pool, kind)^
	}

	if hierarchy_pool_is_registered(&world.hierarchy_pool, kind) {
		return hierarchy_set_is_dirty(hierarchy_pool_get_set(&world.hierarchy_pool, kind))
	}

	return dirty_set_has_any(dirty_pool_get_set(&world.dirty_pool, kind))
}

/* See iter_dirty. */
world_iter_dirty :: proc(world: ^World($K), kind: K) -> Dirty_Iter {
	set := dirty_pool_get_set(&world.dirty_pool, kind)
	return dirty_iter_make(set, &world.part_pool.sets[kind])
}

/*
Unmarks every thing of `kind`, or the stash. Call it right after the last system that reads the marks: marks
made between that system and the clear are lost. There is one set of marks per kind, so two
readers at different rates can't both rely on it.

Asserts:
- `kind` is tracked, see `world_register_dirty`.
*/
world_clear_dirty :: proc(world: ^World($K), kind: K) {
	pool := &world.dirty_pool
	if kind in pool.stash_registered {
		pool.stashes[kind] = false
		return
	}

	dirty_set_clear(dirty_pool_get_set(pool, kind))
}

/* Unmarks every tracked part and stash, see `world_clear_dirty`. */
world_clear_dirties :: proc(world: ^World($K)) {
	dirty_pool_reset(&world.dirty_pool)
}

// >-------------------------------------------------------------- World Stashes

/*
Registers `kind` as a stash of type `T`. The stash starts zeroed. `destroy` runs on it on reset
and destroy.

Asserts:
- `kind` is not registered yet, as a part, a stash or a hierarchy.

Panics:
- the stash doesn't fit in the remaining stash capacity.
*/
world_register_stash :: proc(
	world: ^World($K),
	kind: K,
	$T: typeid,
	destroy: proc(stash: rawptr) = nil,
) {
	assert_kind_free(world, kind)
	stash_pool_register(&world.stash_pool, kind, T, destroy)
}

/* Checks whether `kind` is registered as a stash. */
world_is_stash_registered :: proc(world: ^World($K), kind: K) -> bool {
	return stash_pool_is_registered(&world.stash_pool, kind)
}

/* See get_stash. */
world_get_stash :: proc(world: ^World($K), kind: K, $T: typeid) -> T {
	return stash_pool_get(&world.stash_pool, kind, T)^
}

/* See write_stash. */
world_write_stash :: proc(world: ^World($K), kind: K, $T: typeid) -> ^T {
	return stash_pool_get(&world.stash_pool, kind, T)
}

// >------------------------------------------------------------ World Hierarchy

/*
Registers `kind` as a hierarchy: one tree structure over things, with room for every thing the
world can hold. Several kinds make several independent hierarchies. Put the kind in a system's
`reads` or `writes` like a part kind to order systems that touch it.

Asserts:
- `kind` is not registered yet, as a part, a stash or a hierarchy.
*/
world_register_hierarchy :: proc(world: ^World($K), kind: K) {
	assert_kind_free(world, kind)
	hierarchy_pool_register(&world.hierarchy_pool, kind)
}

/* Checks whether `kind` is registered as a hierarchy. */
world_is_hierarchy_registered :: proc(world: ^World($K), kind: K) -> bool {
	return hierarchy_pool_is_registered(&world.hierarchy_pool, kind)
}

/* See attach_now. */
world_attach_now :: proc(world: ^World($K), kind: K, child, parent: Thing) -> bool {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, child) do return false
	if !thing_pool_is_alive(&world.thing_pool, parent) do return false

	hierarchy_set_attach(set, child, parent)
	return true
}

/* See detach_now. */
world_detach_now :: proc(world: ^World($K), kind: K, child: Thing) -> bool {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, child) do return false

	return hierarchy_set_detach(set, child)
}

/* See get_parent. */
world_get_parent :: proc(world: ^World($K), kind: K, child: Thing) -> Thing {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, child) do return THING_NIL

	return hierarchy_set_parent(set, child)
}

/* See get_first_child. */
world_get_first_child :: proc(world: ^World($K), kind: K, parent: Thing) -> Thing {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, parent) do return THING_NIL

	return hierarchy_set_first_child(set, parent)
}

/* See get_next_sibling. */
world_get_next_sibling :: proc(world: ^World($K), kind: K, child: Thing) -> Thing {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, child) do return THING_NIL

	return hierarchy_set_next_sibling(set, child)
}

/* See iter_children. */
world_iter_children :: proc(world: ^World($K), kind: K, parent: Thing) -> Hierarchy_Children_Iter {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, parent) do return Hierarchy_Children_Iter{set = set}

	return hierarchy_set_iter_children(set, parent)
}

/* See iter_roots. */
world_iter_roots :: proc(world: ^World($K), kind: K) -> Hierarchy_Children_Iter {
	return hierarchy_set_iter_roots(hierarchy_pool_get_set(&world.hierarchy_pool, kind))
}

/* See is_ancestor. */
world_is_ancestor :: proc(world: ^World($K), kind: K, ancestor, thing: Thing) -> bool {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, ancestor) do return false
	if !thing_pool_is_alive(&world.thing_pool, thing) do return false

	return hierarchy_set_is_ancestor(set, ancestor, thing)
}

/* See get_hierarchy_order. */
world_get_hierarchy_order :: proc(world: ^World($K), kind: K) -> []Thing {
	return hierarchy_set_order(hierarchy_pool_get_set(&world.hierarchy_pool, kind))
}

/* See get_hierarchy_depths. */
world_get_hierarchy_depths :: proc(world: ^World($K), kind: K) -> []Hierarchy_Depth {
	return hierarchy_set_depths(hierarchy_pool_get_set(&world.hierarchy_pool, kind))
}

/* See get_hierarchy_ends. */
world_get_hierarchy_ends :: proc(world: ^World($K), kind: K) -> []Hierarchy_Pos {
	return hierarchy_set_ends(hierarchy_pool_get_set(&world.hierarchy_pool, kind))
}

/* See get_subtree. */
world_get_subtree :: proc(world: ^World($K), kind: K, thing: Thing) -> []Thing {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, thing) do return nil

	return hierarchy_set_subtree(set, thing)
}

/*
Flattens the hierarchy of `kind` into the order that `get_hierarchy_order`,
`get_hierarchy_depths`, `get_hierarchy_ends`, `get_subtree` and `is_ancestor` read. Nothing calls
it on its own, so call it wherever the main loop needs those to be up to date. See
hierarchy_set_rebuild.

Asserts:
- `kind` is a registered hierarchy.
- No thing is deeper than HIERARCHY_MAX_DEPTH.
*/
world_rebuild_hierarchy :: proc(world: ^World($K), kind: K) {
	hierarchy_set_rebuild(hierarchy_pool_get_set(&world.hierarchy_pool, kind))
}

/*
Rebuilds every registered hierarchy, see `world_rebuild_hierarchy`.

Asserts:
- No thing is deeper than HIERARCHY_MAX_DEPTH.
*/
world_rebuild_hierarchies :: proc(world: ^World($K)) {
	pool := &world.hierarchy_pool
	for kind in pool.registered do hierarchy_set_rebuild(&pool.sets[kind])
}

// >------------------------------------------------------------- World Commands

/* See kill_later. */
world_kill_later :: proc(world: ^World($K), thing: Thing) {
	if thing == THING_NIL do return
	cmd_buffer_record_kill(&world.cmd_buffer, thing)
}

/* See kill_tree_later. */
world_kill_tree_later :: proc(world: ^World($K), kind: K, thing: Thing) {
	hierarchy_pool_assert_registered(&world.hierarchy_pool, kind)
	if thing == THING_NIL do return

	cmd_buffer_record_kill_tree(&world.cmd_buffer, kind, thing)
}

/* See attach_later. */
world_attach_later :: proc(world: ^World($K), kind: K, child, parent: Thing) {
	hierarchy_pool_assert_registered(&world.hierarchy_pool, kind)
	if child == THING_NIL || parent == THING_NIL do return

	fmt.assertf(
		child.idx != parent.idx,
		"Hierarchy thing %v can't be attached to itself.",
		child.idx,
	)
	cmd_buffer_record_attach(&world.cmd_buffer, kind, child, parent)
}

/* See detach_later. */
world_detach_later :: proc(world: ^World($K), kind: K, child: Thing) {
	hierarchy_pool_assert_registered(&world.hierarchy_pool, kind)
	if child == THING_NIL do return

	cmd_buffer_record_detach(&world.cmd_buffer, kind, child)
}

/* See add_later. */
world_add_later :: proc(world: ^World($K), thing: Thing, kind: K) {
	part_pool_assert_registered(&world.part_pool, kind)
	if thing == THING_NIL do return

	cmd_buffer_record_add(&world.cmd_buffer, thing, kind)
}

/* See add_later. */
world_add_value_later :: proc(
	world: ^World($K),
	thing: Thing,
	kind: K,
	part: $T,
) where !intrinsics.type_is_pointer(T),
	T !=
	typeid {
	part_pool_assert_type(&world.part_pool, kind, T)
	if thing == THING_NIL do return

	part := part
	cmd_buffer_record_add(&world.cmd_buffer, thing, kind, &part, size_of(T))
}

/* See set_later. */
world_set_later :: proc(
	world: ^World($K),
	thing: Thing,
	kind: K,
	part: $T,
) where !intrinsics.type_is_pointer(T),
	T !=
	typeid {
	part_pool_assert_type(&world.part_pool, kind, T)
	if thing == THING_NIL do return

	part := part
	cmd_buffer_record_set(&world.cmd_buffer, thing, kind, &part, size_of(T))
}

/* See remove_later. */
world_remove_later :: proc(world: ^World($K), thing: Thing, kind: K) {
	part_pool_assert_registered(&world.part_pool, kind)
	if thing == THING_NIL do return

	cmd_buffer_record_remove(&world.cmd_buffer, thing, kind)
}

/* Counts the commands recorded with the `_later` procs and not applied yet. */
world_count_cmds :: proc(world: ^World($K)) -> int {
	return len(world.cmd_buffer.cmds)
}

/*
Applies the commands recorded with the `_later` procs in record order, then clears them.
*/
world_apply :: proc(world: ^World($K)) {
	apply_cmds(world, &world.cmd_buffer)
	cmd_buffer_reset(&world.cmd_buffer)
}

/*
Applies a buffer recorded outside the world in record order. The buffer is left untouched, so
it can be applied to several worlds; resetting it is up to the caller.

Asserts:
- `buffer` is not the world's own buffer, use `world_apply` for that.
- every part kind in the buffer is a registered part, and recorded values match its type's size.
- every hierarchy kind in the buffer is a registered hierarchy.
*/
world_apply_buffer :: proc(world: ^World($K), buffer: ^Cmd_Buffer(K)) {
	assert(buffer != &world.cmd_buffer, "Use world_apply to apply the world's own buffer.")
	apply_cmds(world, buffer)
}

// >-------------------------------------------------------------- World Systems

/*
Schedules a system under `name`, with the kinds it reads and writes. Part, stash and hierarchy
kinds all count. Systems whose kinds conflict run in schedule order, nothing checks that a system
only touches what it declared.

Asserts:
- `system` is not nil.
- `name` is not empty.
- the world has fewer systems than `system_capacity`.
*/
world_schedule :: proc(
	world: ^World($K),
	system: proc(stuff: Stuff(K)),
	name: string,
	reads: bit_set[K],
	writes: bit_set[K],
) {
	system_pool_schedule(&world.system_pool, system, name, reads, writes)
}

/*
Schedules a system that writes every kind, so it runs alone: after every system scheduled before
it and before every system scheduled after it. Schedule any system that reaches into
`stuff.world` this way, the scheduler only orders what is declared.

Asserts:
- `system` is not nil.
- `name` is not empty.
- the world has fewer systems than `system_capacity`.
*/
world_schedule_exclusive :: proc(world: ^World($K), system: proc(stuff: Stuff(K)), name: string) {
	writes: bit_set[K]
	for kind in K do writes += {kind}
	system_pool_schedule(&world.system_pool, system, name, {}, writes)
}

/*
Schedules a sync point that does nothing: every system scheduled before it runs before every
system scheduled after it. See world_schedule_exclusive.

Asserts:
- `name` is not empty.
- the world has fewer systems than `system_capacity`.
*/
world_schedule_barrier :: proc(world: ^World($K), name: string) {
	system: proc(stuff: Stuff(K)) = barrier_system
	world_schedule_exclusive(world, system, name)
}

/*
Schedules a sync point that applies the commands recorded so far with `world_apply`, so systems
scheduled after it see them. See world_schedule_exclusive.

Asserts:
- `name` is not empty.
- the world has fewer systems than `system_capacity`.
*/
world_schedule_apply :: proc(world: ^World($K), name: string) {
	system: proc(stuff: Stuff(K)) = apply_system
	world_schedule_exclusive(world, system, name)
}

/* Counts the scheduled systems. */
world_count_systems :: proc(world: ^World($K)) -> int {
	return system_pool_count_systems(&world.system_pool)
}

/*
Runs every system once on this thread, ordered by their conflicts. Commands are applied only by
apply systems or `world_apply`. The graph is rebuilt first when systems were scheduled since the
last run.
*/
world_run_sync :: proc(world: ^World($K)) {
	pool := &world.system_pool
	if pool.graph.system_count != pool.count do system_pool_build_graph(pool)
	system_pool_run_sync(pool, stuff_make_unrestricted(world))
}

// >------------------------------------------------------------------ Internals

/* Adds the part or overwrites the one the thing has, `nil` zeroes it. */
@(private = "file")
add_raw :: proc(world: ^World($K), thing: Thing, kind: K, part: rawptr) -> rawptr {
	part_pool_assert_registered(&world.part_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, thing) do return nil

	result := part_pool_set_raw(&world.part_pool, thing, kind, part)
	archetype_pool_insert(&world.archetype_pool, thing, kind)
	mark_written(world, thing, kind)

	return result
}

/* Overwrites the part the thing has. False if it is dead or doesn't have it. */
@(private = "file")
set_raw :: proc(world: ^World($K), thing: Thing, kind: K, part: rawptr) -> bool {
	if !part_pool_has(&world.part_pool, thing, kind) do return false

	part_pool_set_raw(&world.part_pool, thing, kind, part)
	mark_written(world, thing, kind)

	return true
}

@(private = "file")
apply_cmds :: proc(world: ^World($K), buffer: ^Cmd_Buffer(K)) {
	for cmd in buffer.cmds {
		switch c in cmd {
		case Cmd_Kill:
			world_kill_now(world, c.thing)

		case Cmd_Add(K):
			if c.size == 0 {
				add_raw(world, c.thing, c.kind, nil)
				continue
			}

			assert_cmd_size(world, c.kind, c.size)
			bytes := cmd_buffer_get_bytes(buffer, c.offset, c.size)
			add_raw(world, c.thing, c.kind, raw_data(bytes))

		case Cmd_Set(K):
			assert_cmd_size(world, c.kind, c.size)

			bytes := cmd_buffer_get_bytes(buffer, c.offset, c.size)
			set_raw(world, c.thing, c.kind, raw_data(bytes))

		case Cmd_Remove(K):
			world_remove_now(world, c.thing, c.kind)

		case Cmd_Attach(K):
			set := hierarchy_pool_get_set(&world.hierarchy_pool, c.kind)
			if !thing_pool_is_alive(&world.thing_pool, c.child) do continue
			if !thing_pool_is_alive(&world.thing_pool, c.parent) do continue
			if !hierarchy_set_can_attach(set, c.child, c.parent) do continue

			hierarchy_set_attach(set, c.child, c.parent)

		case Cmd_Detach(K):
			world_detach_now(world, c.kind, c.child)

		case Cmd_Kill_Tree(K):
			world_kill_tree_now(world, c.kind, c.thing)
		}
	}
}

/* Marks the thing dirty after a write of `kind`, if it is tracked. Needs the thing to have the part. */
@(private = "file")
mark_written :: #force_inline proc(world: ^World($K), thing: Thing, kind: K) {
	dirty_pool_on_write(&world.dirty_pool, thing, kind, world.part_pool.sets[kind].parts_count)
}

@(private = "file", disabled = ODIN_DISABLE_ASSERT)
assert_kind_free :: proc(world: ^World($K), kind: K, loc := #caller_location) {
	role: string
	switch {
	case part_pool_is_registered(&world.part_pool, kind):
		role = "a part"
	case stash_pool_is_registered(&world.stash_pool, kind):
		role = "a stash"
	case hierarchy_pool_is_registered(&world.hierarchy_pool, kind):
		role = "a hierarchy"
	case:
		return
	}

	fmt.assertf(false, "Kind %v is already registered as %v.", kind, role, loc = loc)
}

@(private = "file")
assert_cmd_size :: proc(world: ^World($K), kind: K, size: Cmd_Size) {
	part_pool_assert_registered(&world.part_pool, kind)
	assert(
		int(size) == world.part_pool.sets[kind].part_size,
		"Command part size does not match the registered part type.",
	)
}

@(private = "file")
barrier_system :: proc(stuff: Stuff($K)) {}

@(private = "file")
apply_system :: proc(stuff: Stuff($K)) {
	world_apply(stuff.world)
}
