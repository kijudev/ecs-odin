package ecs

import "base:intrinsics"
import "core:fmt"

// >-------------------------------------------------------- Constants and Types

/*
What a system gets to work with. It can touch things, parts, hierarchies, dirty marks and stashes,
but cannot register kinds, apply commands, rebuild hierarchies, clear dirty marks or
init/destroy/reset the world.

A restricted stuff checks `access`: every proc taking a stuff asserts that the kinds it touches
are declared in its `reads` or `writes`. An unrestricted one, like what `stuff_make_unrestricted`
gives, has full access.

Systems record deferred changes into `Commands` kept in a stash, which an exclusive system applies.
*/
Stuff :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	world:         ^World(K),
	access:        Access(K),
	is_restricted: bool,
}

// >---------------------------------------------------------------------- Stuff

/*
Makes a stuff for the world with full access. Systems get one from the world when they run, limited
to what they declared.
*/
stuff_make_unrestricted :: proc(world: ^World($K)) -> Stuff(K) {
	return Stuff(K){world = world}
}

/* Makes a stuff for the world limited to `access`, the way a running system gets one. */
stuff_make_restricted :: proc(world: ^World($K), access: Access(K)) -> Stuff(K) {
	return Stuff(K){world = world, access = access, is_restricted = true}
}

// >--------------------------------------------------------------- Stuff Things

/* See spawn. */
stuff_spawn :: proc(stuff: Stuff($K)) -> Thing {
	return world_spawn(stuff.world)
}

/* See kill. */
stuff_kill :: proc(stuff: Stuff($K), thing: Thing) -> bool {
	assert_kills(stuff, thing)
	return world_kill(stuff.world, thing)
}

/* See kill_tree. */
stuff_kill_tree :: proc(stuff: Stuff($K), kind: K, thing: Thing) -> bool {
	stuff_assert_writes(stuff, kind)
	assert_kills_tree(stuff, kind, thing)
	return world_kill_tree(stuff.world, kind, thing)
}

/* See is_alive. */
stuff_is_alive :: proc(stuff: Stuff($K), thing: Thing) -> bool {
	return world_is_alive(stuff.world, thing)
}

/* See count_alive. */
stuff_count_alive :: proc(stuff: Stuff($K)) -> int {
	return world_count_alive(stuff.world)
}

/* See count_free. */
stuff_count_free :: proc(stuff: Stuff($K)) -> int {
	return world_count_free(stuff.world)
}

/* See count_slots. */
stuff_count_slots :: proc(stuff: Stuff($K)) -> int {
	return world_count_slots(stuff.world)
}

/* See iter_alive. */
stuff_iter_alive :: proc(stuff: Stuff($K)) -> Thing_Iter {
	return world_iter_alive(stuff.world)
}

/* See get_part_kinds. */
stuff_get_part_kinds :: proc(stuff: Stuff($K), thing: Thing) -> bit_set[K] {
	kinds := world_get_part_kinds(stuff.world, thing)
	if stuff.is_restricted do kinds &= stuff.access.reads | stuff.access.writes
	return kinds
}

/* See get_hierarchy_kinds. */
stuff_get_hierarchy_kinds :: proc(stuff: Stuff($K), thing: Thing) -> bit_set[K] {
	kinds := world_get_hierarchy_kinds(stuff.world, thing)
	if stuff.is_restricted do kinds &= stuff.access.reads | stuff.access.writes
	return kinds
}

// >---------------------------------------------------------------- Stuff Parts

/* See has_part. */
stuff_has_part :: proc(stuff: Stuff($K), thing: Thing, kind: K) -> bool {
	stuff_assert_reads(stuff, kind)
	return world_has_part(stuff.world, thing, kind)
}

/* See get_part. */
stuff_get_part :: proc(stuff: Stuff($K), thing: Thing, kind: K, $T: typeid) -> (T, bool) {
	stuff_assert_reads(stuff, kind)
	return world_get_part(stuff.world, thing, kind, T)
}

/* See write_part. */
stuff_write_part :: proc(stuff: Stuff($K), thing: Thing, kind: K, $T: typeid) -> ^T {
	stuff_assert_writes(stuff, kind)
	return world_write_part(stuff.world, thing, kind, T)
}

/* See get_parts. */
stuff_get_parts :: proc(stuff: Stuff($K), kind: K, $T: typeid) -> []T {
	stuff_assert_reads(stuff, kind)
	return world_get_parts(stuff.world, kind, T)
}

/* See write_parts. */
stuff_write_parts :: proc(stuff: Stuff($K), kind: K, $T: typeid) -> []T {
	stuff_assert_writes(stuff, kind)
	return world_write_parts(stuff.world, kind, T)
}

/* See get_things. */
stuff_get_things :: proc(stuff: Stuff($K), kind: K) -> []Thing {
	stuff_assert_reads(stuff, kind)
	return world_get_things(stuff.world, kind)
}

/* See count_parts. */
stuff_count_parts :: proc(stuff: Stuff($K), kind: K) -> int {
	stuff_assert_reads(stuff, kind)
	return world_count_parts(stuff.world, kind)
}

/* See set_part. */
stuff_set_zero :: proc(stuff: Stuff($K), thing: Thing, kind: K) -> bool {
	stuff_assert_writes(stuff, kind)
	return world_set_zero(stuff.world, thing, kind)
}

/* See set_part. */
stuff_set_value :: proc(
	stuff: Stuff($K),
	thing: Thing,
	kind: K,
	part: $T,
) -> bool where !intrinsics.type_is_pointer(T),
	T !=
	typeid {
	stuff_assert_writes(stuff, kind)
	return world_set_value(stuff.world, thing, kind, part)
}

/* See remove_part. */
stuff_remove_part :: proc(stuff: Stuff($K), thing: Thing, kind: K) -> bool {
	stuff_assert_writes(stuff, kind)
	return world_remove_part(stuff.world, thing, kind)
}

/* See sort_parts_by_key. */
stuff_sort_parts_by_key :: proc(
	stuff: Stuff($K),
	kind: K,
	$T: typeid,
	key: proc(part: T) -> $Key,
) where intrinsics.type_is_ordered(Key) {
	stuff_assert_writes(stuff, kind)
	world_sort_parts_by_key(stuff.world, kind, T, key)
}

/* See is_sorted. */
stuff_is_sorted :: proc(stuff: Stuff($K), kind: K) -> bool {
	stuff_assert_reads(stuff, kind)
	return world_is_sorted(stuff.world, kind)
}

/* See sort_parts_by_depth. */
stuff_sort_parts_by_depth :: proc(stuff: Stuff($K), kind: K, hierarchy: K) {
	stuff_assert_writes(stuff, kind)
	stuff_assert_reads(stuff, hierarchy)
	world_sort_parts_by_depth(stuff.world, kind, hierarchy)
}

/* See sort_parts_by. */
stuff_sort_parts_by :: proc(stuff: Stuff($K), kind: K, $T: typeid, less: proc(a, b: T) -> bool) {
	stuff_assert_writes(stuff, kind)
	world_sort_parts_by(stuff.world, kind, T, less)
}

// >------------------------------------------------------------ Stuff Hierarchy

/* See attach. */
stuff_attach :: proc(stuff: Stuff($K), kind: K, child, parent: Thing) -> bool {
	stuff_assert_writes(stuff, kind)
	return world_attach(stuff.world, kind, child, parent)
}

/* See detach. */
stuff_detach :: proc(stuff: Stuff($K), kind: K, child: Thing) -> bool {
	stuff_assert_writes(stuff, kind)
	return world_detach(stuff.world, kind, child)
}

/* See get_parent. */
stuff_get_parent :: proc(stuff: Stuff($K), kind: K, child: Thing) -> Thing {
	stuff_assert_reads(stuff, kind)
	return world_get_parent(stuff.world, kind, child)
}

/* See get_first_child. */
stuff_get_first_child :: proc(stuff: Stuff($K), kind: K, parent: Thing) -> Thing {
	stuff_assert_reads(stuff, kind)
	return world_get_first_child(stuff.world, kind, parent)
}

/* See get_next_sibling. */
stuff_get_next_sibling :: proc(stuff: Stuff($K), kind: K, child: Thing) -> Thing {
	stuff_assert_reads(stuff, kind)
	return world_get_next_sibling(stuff.world, kind, child)
}

/* See iter_children. */
stuff_iter_children :: proc(stuff: Stuff($K), kind: K, parent: Thing) -> Hierarchy_Children_Iter {
	stuff_assert_reads(stuff, kind)
	return world_iter_children(stuff.world, kind, parent)
}

/* See iter_roots. */
stuff_iter_roots :: proc(stuff: Stuff($K), kind: K) -> Hierarchy_Children_Iter {
	stuff_assert_reads(stuff, kind)
	return world_iter_roots(stuff.world, kind)
}

/* See is_ancestor. */
stuff_is_ancestor :: proc(stuff: Stuff($K), kind: K, ancestor, thing: Thing) -> bool {
	stuff_assert_reads(stuff, kind)
	return world_is_ancestor(stuff.world, kind, ancestor, thing)
}

/* See get_hierarchy_order. */
stuff_get_hierarchy_order :: proc(stuff: Stuff($K), kind: K) -> []Thing {
	stuff_assert_reads(stuff, kind)
	return world_get_hierarchy_order(stuff.world, kind)
}

/* See get_hierarchy_depths. */
stuff_get_hierarchy_depths :: proc(stuff: Stuff($K), kind: K) -> []Hierarchy_Depth {
	stuff_assert_reads(stuff, kind)
	return world_get_hierarchy_depths(stuff.world, kind)
}

/* See get_hierarchy_ends. */
stuff_get_hierarchy_ends :: proc(stuff: Stuff($K), kind: K) -> []Hierarchy_Pos {
	stuff_assert_reads(stuff, kind)
	return world_get_hierarchy_ends(stuff.world, kind)
}

/* See get_subtree. */
stuff_get_subtree :: proc(stuff: Stuff($K), kind: K, thing: Thing) -> []Thing {
	stuff_assert_reads(stuff, kind)
	return world_get_subtree(stuff.world, kind, thing)
}

// >---------------------------------------------------------------- Stuff Dirty

/* See dirty. */
stuff_dirty :: proc(stuff: Stuff($K), thing: Thing, kind: K) -> bool {
	stuff_assert_writes(stuff, kind)
	return world_dirty(stuff.world, thing, kind)
}

/* See is_dirty. */
stuff_is_dirty :: proc(stuff: Stuff($K), thing: Thing, kind: K) -> bool {
	stuff_assert_reads(stuff, kind)
	return world_is_dirty(stuff.world, thing, kind)
}

/* See dirty. */
stuff_dirty_kind :: proc(stuff: Stuff($K), kind: K) {
	stuff_assert_writes(stuff, kind)
	world_dirty_kind(stuff.world, kind)
}

/* See is_dirty. */
stuff_is_dirty_kind :: proc(stuff: Stuff($K), kind: K) -> bool {
	stuff_assert_reads(stuff, kind)
	return world_is_dirty_kind(stuff.world, kind)
}

/* See iter_dirty. */
stuff_iter_dirty :: proc(stuff: Stuff($K), kind: K) -> Dirty_Iter {
	stuff_assert_reads(stuff, kind)
	return world_iter_dirty(stuff.world, kind)
}

// >-------------------------------------------------------------- Stuff Stashes

/* See get_stash. */
stuff_get_stash :: proc(stuff: Stuff($K), kind: K, $T: typeid) -> T {
	stuff_assert_reads(stuff, kind)
	return world_get_stash(stuff.world, kind, T)
}

/* See write_stash. */
stuff_write_stash :: proc(stuff: Stuff($K), kind: K, $T: typeid) -> ^T {
	stuff_assert_writes(stuff, kind)
	return world_write_stash(stuff.world, kind, T)
}

/* See set_stash. */
stuff_set_stash :: proc(stuff: Stuff($K), kind: K, stash: $T) where !intrinsics.type_is_pointer(T),
	T != typeid {
	stuff_assert_writes(stuff, kind)
	world_set_stash(stuff.world, kind, stash)
}

// >-------------------------------------------------------------- Stuff History

/* See spawn. */
stuff_spawn_with_history :: proc(stuff: Stuff($K), history: ^History(K)) -> Thing {
	return world_spawn_with_history(stuff.world, history)
}

/* See kill. */
stuff_kill_with_history :: proc(stuff: Stuff($K), thing: Thing, history: ^History(K)) -> bool {
	assert_kills(stuff, thing)
	return world_kill_with_history(stuff.world, thing, history)
}

/* See kill_tree. */
stuff_kill_tree_with_history :: proc(
	stuff: Stuff($K),
	kind: K,
	thing: Thing,
	history: ^History(K),
) -> bool {
	stuff_assert_writes(stuff, kind)
	assert_kills_tree(stuff, kind, thing)
	return world_kill_tree_with_history(stuff.world, kind, thing, history)
}

/* See set_part. */
stuff_set_zero_with_history :: proc(
	stuff: Stuff($K),
	thing: Thing,
	kind: K,
	history: ^History(K),
) -> bool {
	stuff_assert_writes(stuff, kind)
	return world_set_zero_with_history(stuff.world, thing, kind, history)
}

/* See set_part. */
stuff_set_value_with_history :: proc(
	stuff: Stuff($K),
	thing: Thing,
	kind: K,
	part: $T,
	history: ^History(K),
) -> bool where !intrinsics.type_is_pointer(T),
	T !=
	typeid {
	stuff_assert_writes(stuff, kind)
	return world_set_value_with_history(stuff.world, thing, kind, part, history)
}

/* See remove_part. */
stuff_remove_part_with_history :: proc(
	stuff: Stuff($K),
	thing: Thing,
	kind: K,
	history: ^History(K),
) -> bool {
	stuff_assert_writes(stuff, kind)
	return world_remove_part_with_history(stuff.world, thing, kind, history)
}

/* See attach. */
stuff_attach_with_history :: proc(
	stuff: Stuff($K),
	kind: K,
	child, parent: Thing,
	history: ^History(K),
) -> bool {
	stuff_assert_writes(stuff, kind)
	return world_attach_with_history(stuff.world, kind, child, parent, history)
}

/* See detach. */
stuff_detach_with_history :: proc(
	stuff: Stuff($K),
	kind: K,
	child: Thing,
	history: ^History(K),
) -> bool {
	stuff_assert_writes(stuff, kind)
	return world_detach_with_history(stuff.world, kind, child, history)
}

/* See set_stash. */
stuff_set_stash_with_history :: proc(
	stuff: Stuff($K),
	kind: K,
	stash: $T,
	history: ^History(K),
) where !intrinsics.type_is_pointer(T),
	T !=
	typeid {
	stuff_assert_writes(stuff, kind)
	world_set_stash_with_history(stuff.world, kind, stash, history)
}

// >------------------------------------------------------------------ Internals

@(private, disabled = ODIN_DISABLE_ASSERT)
stuff_assert_reads :: proc(stuff: Stuff($K), kind: K, loc := #caller_location) {
	if !stuff.is_restricted do return
	access := stuff.access

	fmt.assertf(
		kind in access.reads || kind in access.writes,
		"System %v reads %v without declaring it.",
		access.name,
		kind,
		loc = loc,
	)
}

@(private, disabled = ODIN_DISABLE_ASSERT)
stuff_assert_writes :: proc(stuff: Stuff($K), kind: K, loc := #caller_location) {
	if !stuff.is_restricted do return
	access := stuff.access

	fmt.assertf(
		kind in access.writes,
		"System %v writes %v without declaring it in writes.",
		access.name,
		kind,
		loc = loc,
	)
}

@(private = "file", disabled = ODIN_DISABLE_ASSERT)
assert_kills :: proc(stuff: Stuff($K), thing: Thing, loc := #caller_location) {
	access := stuff.access
	world := stuff.world
	if !stuff.is_restricted || !thing_pool_is_alive(&world.thing_pool, thing) do return

	archetype := archetype_pool_get(&world.archetype_pool, thing)
	for kind in archetype - access.writes {
		fmt.assertf(
			false,
			"System %v kills thing %v with part %v without declaring it in writes.",
			access.name,
			thing.idx,
			kind,
			loc = loc,
		)
	}

	pool := &world.hierarchy_pool
	for kind in pool.registered - access.writes {
		fmt.assertf(
			!hierarchy_set_has(&pool.sets[kind], thing),
			"System %v kills thing %v in hierarchy %v without declaring it in writes.",
			access.name,
			thing.idx,
			kind,
			loc = loc,
		)
	}
}

@(private = "file", disabled = ODIN_DISABLE_ASSERT)
assert_kills_tree :: proc(stuff: Stuff($K), kind: K, thing: Thing, loc := #caller_location) {
	world := stuff.world
	if !stuff.is_restricted || !thing_pool_is_alive(&world.thing_pool, thing) do return

	it := hierarchy_set_iter_subtree(hierarchy_pool_get_set(&world.hierarchy_pool, kind), thing)
	for tree_thing in hierarchy_subtree_iter(&it) do assert_kills(stuff, tree_thing, loc)
}
