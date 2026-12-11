package ecs_tests

import "core:mem"
import "core:testing"

import ecs "../ecs"

Dirty_Pool :: ecs.Dirty_Pool(Kind)

@(private = "file")
CAPACITY :: ecs.DIRTY_SET_MIN_CAPACITY

// Position and Velocity are tracked, Tag is a part that isn't.
@(private = "file")
make_dirty_world :: proc(world: ^World, allocator := context.allocator) {
	init_test_world(world, allocator)
	ecs.world_register_part(world, .Position, Position)
	ecs.world_register_part(world, .Velocity, Velocity)
	ecs.world_register_part(world, .Tag, Tag)
	ecs.world_register_stash(world, .Time, Time)
	ecs.world_register_hierarchy(world, .Transform)
	ecs.world_register_dirty(world, .Position)
	ecs.world_register_dirty(world, .Velocity)
}

// Collects what the iterator yields.
@(private = "file")
collect_dirty :: proc(it: ^ecs.Dirty_Iter) -> [dynamic; 16]ecs.Thing {
	things: [dynamic; 16]ecs.Thing
	for thing in ecs.iter(it) do append(&things, thing)
	return things
}

@(private = "file")
dirty_things :: proc(world: ^World, kind: Kind) -> [dynamic; 16]ecs.Thing {
	it := ecs.iter_dirty(world, kind)
	return collect_dirty(&it)
}

// Spawns things with every tracked part and clears them, so marking a few later stays below the
// part count and keeps the kind on its list instead of switching to all.
@(private = "file")
spawn_clean :: proc(world: ^World, count: int) {
	for _ in 0 ..< count {
		thing := ecs.spawn(world)
		ecs.set_now(world, thing, .Position, Position{})
		ecs.set_now(world, thing, .Velocity, Velocity{})
	}
	ecs.world_clear_dirties(world)
}

@(private = "file")
is_all :: proc(world: ^World, kind: Kind) -> bool {
	return ecs.dirty_set_is_all(ecs.dirty_pool_get_set(&world.dirty_pool, kind))
}

// >------------------------------------------------------------------ Dirty_Set

@(test)
dirty_set_allocates_only_the_bits :: proc(t: ^testing.T) {
	static_track, dynamic_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&static_track, context.allocator)
	mem.tracking_allocator_init(&dynamic_track, context.allocator)
	defer mem.tracking_allocator_destroy(&static_track)
	defer mem.tracking_allocator_destroy(&dynamic_track)

	set: ecs.Dirty_Set
	ecs.dirty_set_init(
		&set,
		100,
		mem.tracking_allocator(&static_track),
		mem.tracking_allocator(&dynamic_track),
	)

	// One bit per thing, rounded up to whole words.
	testing.expect_value(t, len(set.bits), 2)
	testing.expect_value(t, len(static_track.allocation_map), 1)
	testing.expect_value(t, len(dynamic_track.allocation_map), 0)

	ecs.dirty_set_mark(&set, ecs.thing_make(99))
	testing.expect_value(t, len(dynamic_track.allocation_map), 1)

	ecs.dirty_set_destroy(&set)
	testing.expect_value(t, len(static_track.allocation_map), 0)
	testing.expect_value(t, len(dynamic_track.allocation_map), 0)
	testing.expect_value(t, len(static_track.bad_free_array), 0)
	testing.expect_value(t, len(dynamic_track.bad_free_array), 0)
}

@(test)
dirty_set_mark_lists_a_thing_once :: proc(t: ^testing.T) {
	set: ecs.Dirty_Set
	ecs.dirty_set_init(&set, CAPACITY)
	defer ecs.dirty_set_destroy(&set)

	a, b := ecs.thing_make(1), ecs.thing_make(63)
	ecs.dirty_set_mark(&set, a)
	ecs.dirty_set_mark(&set, b)
	ecs.dirty_set_mark(&set, a)

	testing.expect(t, ecs.dirty_set_has(&set, a))
	testing.expect(t, ecs.dirty_set_has(&set, b))
	testing.expect(t, !ecs.dirty_set_has(&set, ecs.thing_make(2)))
	testing.expect_value(t, len(ecs.dirty_set_get_things(&set)), 2)
}

@(test)
dirty_set_clear_unmarks_and_keeps_memory :: proc(t: ^testing.T) {
	set: ecs.Dirty_Set
	ecs.dirty_set_init(&set, CAPACITY)
	defer ecs.dirty_set_destroy(&set)

	for i in 1 ..= 10 do ecs.dirty_set_mark(&set, ecs.thing_make(ecs.Thing_Idx(i)))
	reserved := cap(set.things)
	ecs.dirty_set_mark_all(&set)
	ecs.dirty_set_clear(&set)

	testing.expect(t, !ecs.dirty_set_is_all(&set))
	testing.expect_value(t, len(ecs.dirty_set_get_things(&set)), 0)
	testing.expect_value(t, cap(set.things), reserved)
	for word in set.bits do testing.expect_value(t, word, 0)
}

@(test)
dirty_set_mark_all_covers_everything_without_listing :: proc(t: ^testing.T) {
	set: ecs.Dirty_Set
	ecs.dirty_set_init(&set, CAPACITY)
	defer ecs.dirty_set_destroy(&set)

	ecs.dirty_set_mark_all(&set)
	ecs.dirty_set_mark(&set, ecs.thing_make(1))

	testing.expect(t, ecs.dirty_set_is_all(&set))
	testing.expect(t, ecs.dirty_set_has(&set, ecs.thing_make(5)))
	testing.expect_value(t, len(ecs.dirty_set_get_things(&set)), 0)
}

@(test)
dirty_set_remove_lets_a_reused_slot_be_listed :: proc(t: ^testing.T) {
	set: ecs.Dirty_Set
	ecs.dirty_set_init(&set, CAPACITY)
	defer ecs.dirty_set_destroy(&set)

	old, reused := ecs.thing_make(5, 0), ecs.thing_make(5, 1)
	ecs.dirty_set_mark(&set, old)
	ecs.dirty_set_remove(&set, old)
	testing.expect(t, !ecs.dirty_set_has(&set, old))

	ecs.dirty_set_mark(&set, reused)
	things := ecs.dirty_set_get_things(&set)
	if testing.expect_value(t, len(things), 2) {
		testing.expect_value(t, things[0], old)
		testing.expect_value(t, things[1], reused)
	}
}

// >----------------------------------------------------------------- Dirty_Pool

@(test)
dirty_pool_allocates_on_register :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	pool: Dirty_Pool
	allocator := mem.tracking_allocator(&track)
	ecs.dirty_pool_init(&pool, CAPACITY, allocator, allocator)
	testing.expect_value(t, len(track.allocation_map), 0)

	ecs.dirty_pool_register(&pool, .Position)
	testing.expect(t, ecs.dirty_pool_is_registered(&pool, .Position))
	testing.expect(t, !ecs.dirty_pool_is_registered(&pool, .Velocity))
	testing.expect(t, len(track.allocation_map) > 0)

	ecs.dirty_pool_on_write(&pool, ecs.thing_make(1), .Position)
	ecs.dirty_pool_destroy(&pool)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect(t, !ecs.dirty_pool_is_registered(&pool, .Position))
}

@(test)
dirty_pool_on_write_ignores_untracked_kinds :: proc(t: ^testing.T) {
	pool: Dirty_Pool
	ecs.dirty_pool_init(&pool, CAPACITY)
	defer ecs.dirty_pool_destroy(&pool)
	ecs.dirty_pool_register(&pool, .Position)

	// Without the guard these would index the unallocated bits, or set all on an untracked set.
	ecs.dirty_pool_on_write(&pool, ecs.thing_make(1), .Velocity)
	ecs.dirty_pool_on_write_all(&pool, .Velocity)
	testing.expect(t, !pool.sets[.Velocity].all)

	ecs.dirty_pool_on_write(&pool, ecs.thing_make(1), .Position)
	testing.expect(
		t,
		ecs.dirty_set_has(ecs.dirty_pool_get_set(&pool, .Position), ecs.thing_make(1)),
	)
}

@(test)
dirty_pool_remove_all_and_reset_unmark_every_set :: proc(t: ^testing.T) {
	pool: Dirty_Pool
	ecs.dirty_pool_init(&pool, CAPACITY)
	defer ecs.dirty_pool_destroy(&pool)
	ecs.dirty_pool_register(&pool, .Position)
	ecs.dirty_pool_register(&pool, .Velocity)
	position := ecs.dirty_pool_get_set(&pool, .Position)
	velocity := ecs.dirty_pool_get_set(&pool, .Velocity)

	a, b := ecs.thing_make(1), ecs.thing_make(2)
	for thing in ([]ecs.Thing{a, b}) {
		ecs.dirty_pool_on_write(&pool, thing, .Position)
		ecs.dirty_pool_on_write(&pool, thing, .Velocity)
	}

	ecs.dirty_pool_remove_all(&pool, a)
	testing.expect(t, !ecs.dirty_set_has(position, a))
	testing.expect(t, !ecs.dirty_set_has(velocity, a))
	testing.expect(t, ecs.dirty_set_has(position, b))

	ecs.dirty_pool_reset(&pool)
	testing.expect(t, ecs.dirty_pool_is_registered(&pool, .Position))
	testing.expect(t, !ecs.dirty_set_has(position, b))
	testing.expect(t, !ecs.dirty_set_has(velocity, b))
}

// >---------------------------------------------------------------- World Marks

@(test)
writes_mark_and_reads_do_not :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c, d := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.set_now(&world, a, .Velocity, Velocity{})
	ecs.add_now(&world, b, .Velocity)
	ecs.set_now(&world, c, .Velocity, Velocity{})
	ecs.add_now(&world, d, .Tag)
	ecs.world_clear_dirties(&world)

	_, _ = ecs.get_part(&world, a, .Velocity, Velocity)
	_ = ecs.get_parts(&world, .Velocity, Velocity)
	testing.expect_value(t, len(dirty_things(&world, .Velocity)), 0)

	ecs.write_part(&world, c, .Velocity, Velocity).x = 1
	ecs.set_now(&world, a, .Velocity, Velocity{2, 2})
	ecs.add_now(&world, d, .Velocity)
	testing.expect(t, ecs.write_part(&world, b, .Position, Position) == nil)

	things := dirty_things(&world, .Velocity)
	if testing.expect_value(t, len(things), 3) {
		testing.expect_value(t, things[0], c)
		testing.expect_value(t, things[1], a)
		testing.expect_value(t, things[2], d)
	}
	testing.expect(t, !ecs.is_dirty(&world, b, .Velocity))

	// is_dirty and the iterator both filter by the part, so look at the raw list.
	position := ecs.dirty_pool_get_set(&world.dirty_pool, .Position)
	testing.expect_value(t, len(ecs.dirty_set_get_things(position)), 0)
}

@(test)
write_parts_marks_the_whole_kind :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.set_now(&world, a, .Position, Position{})
	ecs.set_now(&world, a, .Velocity, Velocity{})
	ecs.set_now(&world, b, .Position, Position{})
	ecs.world_clear_dirties(&world)

	_ = ecs.write_parts(&world, .Position, Position)
	testing.expect(t, ecs.is_dirty(&world, a, .Position))
	testing.expect(t, ecs.is_dirty(&world, b, .Position))
	testing.expect(t, !ecs.is_dirty(&world, a, .Velocity), "other kinds stay clean")

	things := dirty_things(&world, .Position)
	if testing.expect_value(t, len(things), 2) {
		testing.expect_value(t, things[0], a)
		testing.expect_value(t, things[1], b)
	}

	ecs.world_clear_dirty(&world, .Position)
	testing.expect(t, !ecs.is_dirty(&world, a, .Position))
}

@(test)
applied_commands_mark :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c, d := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.set_now(&world, c, .Position, Position{})
	ecs.world_clear_dirty(&world, .Position)

	ecs.set_later(&world, a, .Position, Position{1, 1})
	ecs.add_later(&world, b, .Position)
	ecs.write_later(&world, c, .Position, Position{2, 2})
	ecs.write_later(&world, d, .Position, Position{2, 2})
	testing.expect_value(t, len(dirty_things(&world, .Position)), 0)

	ecs.world_apply(&world)
	testing.expect(t, ecs.is_dirty(&world, a, .Position))
	testing.expect(t, ecs.is_dirty(&world, b, .Position))
	testing.expect(t, ecs.is_dirty(&world, c, .Position))

	// A skipped write marks nothing.
	testing.expect(t, !ecs.is_dirty(&world, d, .Position))
	testing.expect_value(t, len(dirty_things(&world, .Position)), 3)
}

@(test)
query_writes_mark_only_the_things_written :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	for thing in ([]ecs.Thing{a, b}) {
		ecs.set_now(&world, thing, .Position, Position{})
		ecs.set_now(&world, thing, .Velocity, Velocity{})
	}
	ecs.attach_now(&world, .Transform, b, a)
	ecs.world_rebuild_hierarchy(&world, .Transform)
	ecs.world_clear_dirties(&world)

	query := ecs.query_make(&world, {.Position, .Velocity}, {})
	for thing in ecs.iter(&query) {
		_ = ecs.get_part(&query, .Velocity, Velocity)
		if thing == a do ecs.write_part(&query, .Position, Position).x = 1
	}

	hierarchy_query := ecs.hierarchy_query_make(&world, .Transform, {.Velocity}, {})
	for thing in ecs.iter(&hierarchy_query) {
		if thing == b do ecs.write_part(&hierarchy_query, .Velocity, Velocity).x = 1
	}

	testing.expect(t, ecs.is_dirty(&world, a, .Position))
	testing.expect(t, !ecs.is_dirty(&world, b, .Position))
	testing.expect(t, !ecs.is_dirty(&world, a, .Velocity))
	testing.expect(t, ecs.is_dirty(&world, b, .Velocity))
}

@(test)
mark_dirty_marks_without_writing :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.set_now(&world, a, .Position, Position{})
	ecs.world_clear_dirties(&world)

	testing.expect(t, ecs.mark_dirty(&world, a, .Position))
	testing.expect(t, ecs.is_dirty(&world, a, .Position))
	testing.expect(t, !ecs.mark_dirty(&world, b, .Position), "b has no Position")

	ecs.kill_now(&world, a)
	testing.expect(t, !ecs.mark_dirty(&world, a, .Position), "a is dead")
}

// >--------------------------------------------------------------- World Things

@(test)
iter_dirty_skips_killed_and_removed_things :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	spawn_clean(&world, 8)

	a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	for thing in ([]ecs.Thing{a, b, c}) do ecs.set_now(&world, thing, .Position, Position{})

	ecs.kill_now(&world, a)
	ecs.remove_now(&world, b, .Position)

	testing.expect(t, !is_all(&world, .Position), "the list has to be walked")
	things := dirty_things(&world, .Position)
	if testing.expect_value(t, len(things), 1) {
		testing.expect_value(t, things[0], c)
	}
	testing.expect(t, !ecs.is_dirty(&world, b, .Position))
}

@(test)
iter_dirty_all_walks_the_sorted_set :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	for x in ([]f32{3, 1, 2}) do ecs.set_now(&world, ecs.spawn(&world), .Position, Position{x, 0})
	ecs.world_clear_dirties(&world)
	_ = ecs.write_parts(&world, .Position, Position)
	testing.expect(t, is_all(&world, .Position))

	ecs.sort_parts_by_key(&world, .Position, Position, proc(part: Position) -> f32 {return part.x})
	things := dirty_things(&world, .Position)
	expect_things(t, things[:], ecs.get_things(&world, .Position))
}

@(test)
kill_tree_now_unmarks_the_whole_subtree :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	spawn_clean(&world, 8)

	root, child, grandchild, other :=
		ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, child, root)
	ecs.attach_now(&world, .Transform, grandchild, child)
	for thing in ([]ecs.Thing{root, child, grandchild, other}) {
		ecs.set_now(&world, thing, .Position, Position{})
	}

	ecs.kill_tree_now(&world, .Transform, root)

	things := dirty_things(&world, .Position)
	expect_things(t, things[:], {other})
	testing.expect(t, !ecs.is_dirty(&world, grandchild, .Position))
}

@(test)
readding_a_part_lists_the_thing_once :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	spawn_clean(&world, 8)

	a := ecs.spawn(&world)
	ecs.set_now(&world, a, .Position, Position{})
	ecs.remove_now(&world, a, .Position)
	ecs.set_now(&world, a, .Position, Position{})
	ecs.write_part(&world, a, .Position, Position).x = 1

	testing.expect(t, !is_all(&world, .Position), "the list has to be walked")
	things := dirty_things(&world, .Position)
	if testing.expect_value(t, len(things), 1) {
		testing.expect_value(t, things[0], a)
	}
}

@(test)
a_reused_slot_starts_clean :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	spawn_clean(&world, 8)

	old := ecs.spawn(&world)
	ecs.set_now(&world, old, .Position, Position{})
	ecs.kill_now(&world, old)

	reused := ecs.spawn(&world)
	testing.expect_value(t, reused.idx, old.idx)

	ecs.set_now(&world, reused, .Position, Position{})
	testing.expect(t, !is_all(&world, .Position), "the list has to be walked")
	things := dirty_things(&world, .Position)
	if testing.expect_value(t, len(things), 1) {
		testing.expect_value(t, things[0], reused)
	}
}

@(test)
iter_dirty_visits_things_marked_while_iterating :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	things: [20]ecs.Thing
	for &thing in things {
		thing = ecs.spawn(&world)
		ecs.set_now(&world, thing, .Position, Position{})
	}
	ecs.world_clear_dirties(&world)
	ecs.mark_dirty(&world, things[0], .Position)

	// Each visit marks the next thing, growing the list under the iterator.
	visited := 0
	it := ecs.iter_dirty(&world, .Position)
	for thing in ecs.iter(&it) {
		testing.expect_value(t, thing, things[visited])
		visited += 1
		if visited < len(things) do ecs.write_part(&world, things[visited], .Position, Position).x = 1
	}
	testing.expect_value(t, visited, len(things))
}

@(test)
marking_every_part_switches_to_all :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	for thing in ([]ecs.Thing{a, b, c}) do ecs.set_now(&world, thing, .Position, Position{})
	ecs.world_clear_dirties(&world)

	ecs.write_part(&world, a, .Position, Position).x = 1
	ecs.mark_dirty(&world, b, .Position)
	testing.expect(t, !is_all(&world, .Position))

	ecs.write_part(&world, c, .Position, Position).x = 1
	testing.expect(t, is_all(&world, .Position))
	testing.expect_value(t, len(dirty_things(&world, .Position)), 3)
}

@(test)
unmarked_and_unchecked_writes_do_not_mark :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	spawn_clean(&world, 2)

	things := ecs.get_things(&world, .Position)
	a, b := things[0], things[1]
	ecs.write_part_unmarked(&world, a, .Position, Position).x = 1
	ecs.write_part_unchecked(&world, b, .Position, Position).x = 1
	_ = ecs.write_parts_unmarked(&world, .Velocity, Velocity)
	_ = ecs.write_parts_unchecked(&world, .Velocity, Velocity)

	query := ecs.query_make(&world, {.Position}, {})
	for _ in ecs.iter(&query) {
		ecs.write_part_unmarked(&query, .Position, Position).y = 1
		ecs.write_part_unchecked(&query, .Position, Position).y = 2
	}

	testing.expect_value(t, len(dirty_things(&world, .Position)), 0)
	testing.expect_value(t, len(dirty_things(&world, .Velocity)), 0)
	expect_part(t, &world, a, .Position, Position{1, 2})
}

// >--------------------------------------------------------------------- Access

@(private = "file")
dirty_reader_system :: proc(stuff: Stuff) {
	it := ecs.iter_dirty(stuff, .Position)
	for thing in ecs.iter(&it) do append(&system_log, int(thing.idx))
	for thing in ecs.get_things(stuff, .Position) {
		if ecs.is_dirty(stuff, thing, .Position) do append(&system_log, 100 + int(thing.idx))
	}
}

@(private = "file")
dirty_marker_system :: proc(stuff: Stuff) {
	ecs.mark_dirty(stuff, ecs.get_things(stuff, .Position)[2], .Position)
}

@(test)
systems_read_and_mark_with_declared_access :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	// Few enough marks that the set keeps a list instead of switching to all.
	spawn_clean(&world, 8)
	marked := int(ecs.get_things(&world, .Position)[2].idx)

	ecs.world_schedule(&world, dirty_marker_system, "dirty_marker_system", {}, {.Position})
	ecs.world_schedule(&world, dirty_reader_system, "dirty_reader_system", {.Position}, {})
	clear(&system_log)
	ecs.world_run_sync(&world)

	testing.expect(t, !is_all(&world, .Position))
	if testing.expect_value(t, len(system_log), 2) {
		testing.expect_value(t, system_log[0], marked)
		testing.expect_value(t, system_log[1], 100 + marked)
	}
}

@(test)
mark_dirty_without_writes_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_dirty_world(&world, allocator)
	spawn_clean(&world, 3)
	ecs.world_schedule(&world, dirty_marker_system, "sys", {.Position}, {})

	testing.expect_assert_message(t, "System sys writes Position without declaring it in writes.")
	ecs.world_run_sync(&world)
	testing.fail_now(t, "The call did not assert.")
}

@(private = "file")
dirty_unchecked_system :: proc(stuff: Stuff) {
	for thing in ecs.get_things(stuff, .Velocity) {
		ecs.write_part_unchecked(stuff, thing, .Position, Position).x = 7
	}
	_ = ecs.write_parts_unchecked(stuff, .Position, Position)
	append(&system_log, 51)
}

@(private = "file")
dirty_unmarked_system :: proc(stuff: Stuff) {
	_ = ecs.write_parts_unmarked(stuff, .Position, Position)
}

@(test)
write_unchecked_skips_the_access_check :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	spawn_clean(&world, 2)

	// Only reads Velocity, writes Position anyway.
	ecs.world_schedule(&world, dirty_unchecked_system, "dirty_unchecked_system", {.Velocity}, {})
	clear(&system_log)
	ecs.world_run_sync(&world)

	testing.expect_value(t, system_log_count(51), 1)
	testing.expect_value(t, len(dirty_things(&world, .Position)), 0)
	expect_part(t, &world, ecs.get_things(&world, .Position)[0], .Position, Position{7, 0})
}

@(test)
write_unmarked_still_checks_access :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_dirty_world(&world, allocator)
	ecs.world_schedule(&world, dirty_unmarked_system, "sys", {.Position}, {})

	testing.expect_assert_message(t, "System sys writes Position without declaring it in writes.")
	ecs.world_run_sync(&world)
	testing.fail_now(t, "The call did not assert.")
}

// >---------------------------------------------------------------------- Stashes

@(test)
write_stash_marks_a_tracked_stash :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_dirty(&world, .Time)
	testing.expect(t, ecs.world_is_dirty_registered(&world, .Time))

	_ = ecs.get_stash(&world, .Time, Time)
	testing.expect(t, !ecs.is_dirty(&world, .Time), "reads don't mark")

	ecs.write_stash(&world, .Time, Time).delta = 1
	testing.expect(t, ecs.is_dirty(&world, .Time))

	ecs.world_clear_dirty(&world, .Time)
	testing.expect(t, !ecs.is_dirty(&world, .Time))

	ecs.mark_dirty(&world, .Time)
	testing.expect(t, ecs.is_dirty(&world, .Time))
}

@(test)
a_stash_starts_clean_when_registered :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)

	ecs.write_stash(&world, .Time, Time).delta = 1
	ecs.world_register_dirty(&world, .Time)
	testing.expect(t, !ecs.is_dirty(&world, .Time), "writes before registering don't count")
}

@(test)
unmarked_and_unchecked_stash_writes_do_not_mark :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_dirty(&world, .Time)

	ecs.write_stash_unmarked(&world, .Time, Time).delta = 1
	ecs.write_stash_unchecked(&world, .Time, Time).delta += 1

	testing.expect(t, !ecs.is_dirty(&world, .Time))
	testing.expect_value(t, ecs.get_stash(&world, .Time, Time).delta, 2)
}

@(test)
clears_and_reset_cover_parts_and_stashes :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_dirty(&world, .Time)

	a := ecs.spawn(&world)
	ecs.set_now(&world, a, .Position, Position{})
	ecs.set_now(&world, a, .Velocity, Velocity{})
	ecs.write_stash(&world, .Time, Time).delta = 1

	// Clearing one kind leaves the others, parts and stashes alike.
	ecs.world_clear_dirty(&world, .Position)
	testing.expect(t, !ecs.is_dirty(&world, a, .Position))
	testing.expect(t, ecs.is_dirty(&world, a, .Velocity))
	testing.expect(t, ecs.is_dirty(&world, .Time))
	ecs.set_now(&world, a, .Position, Position{})
	ecs.world_clear_dirty(&world, .Time)
	testing.expect(t, ecs.is_dirty(&world, a, .Position))

	ecs.write_stash(&world, .Time, Time).delta = 2
	ecs.world_clear_dirties(&world)
	testing.expect(t, !ecs.is_dirty(&world, .Time))
	testing.expect(t, !ecs.is_dirty(&world, a, .Position))

	// The reset kills a, which keeps its entry in the list, so look at the raw list.
	ecs.set_now(&world, a, .Position, Position{})
	ecs.write_stash(&world, .Time, Time).delta = 3
	ecs.world_reset(&world)
	position := ecs.dirty_pool_get_set(&world.dirty_pool, .Position)
	testing.expect(t, ecs.world_is_dirty_registered(&world, .Position))
	testing.expect(t, ecs.world_is_dirty_registered(&world, .Time))
	testing.expect_value(t, len(ecs.dirty_set_get_things(position)), 0)
	testing.expect(t, !ecs.is_dirty(&world, .Time))
}

@(private = "file")
stash_reader_system :: proc(stuff: Stuff) {
	if ecs.is_dirty(stuff, .Time) do append(&system_log, 60)
}

@(private = "file")
stash_marker_system :: proc(stuff: Stuff) {
	ecs.mark_dirty(stuff, .Time)
}

@(private = "file")
stash_unchecked_system :: proc(stuff: Stuff) {
	ecs.write_stash_unchecked(stuff, .Time, Time).delta = 5
	append(&system_log, 61)
}

@(private = "file")
stash_unmarked_system :: proc(stuff: Stuff) {
	ecs.write_stash_unmarked(stuff, .Time, Time).delta = 5
}

@(test)
systems_read_and_mark_stashes_with_declared_access :: proc(t: ^testing.T) {
	world: World
	make_dirty_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_dirty(&world, .Time)

	ecs.world_schedule(&world, stash_unchecked_system, "stash_unchecked_system", {}, {})
	ecs.world_schedule(&world, stash_marker_system, "stash_marker_system", {}, {.Time})
	ecs.world_schedule(&world, stash_reader_system, "stash_reader_system", {.Time}, {})
	clear(&system_log)
	ecs.world_run_sync(&world)

	testing.expect_value(t, system_log_count(61), 1)
	testing.expect_value(t, system_log_count(60), 1)
	testing.expect_value(t, ecs.get_stash(&world, .Time, Time).delta, 5)
}

@(test)
write_stash_unmarked_still_checks_access :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_dirty_world(&world, allocator)
	ecs.world_schedule(&world, stash_unmarked_system, "sys", {.Time}, {})

	testing.expect_assert_message(t, "System sys writes Time without declaring it in writes.")
	ecs.world_run_sync(&world)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
is_dirty_on_an_untracked_stash_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_dirty_world(&world, allocator)

	testing.expect_assert_message(t, "Dirty kind Time is not registered.")
	ecs.is_dirty(&world, .Time)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
register_dirty_stash_twice_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_dirty_world(&world, allocator)
	ecs.world_register_dirty(&world, .Time)

	testing.expect_assert_message(t, "Dirty kind Time is already registered.")
	ecs.world_register_dirty(&world, .Time)
	testing.fail_now(t, "The call did not assert.")
}

// >------------------------------------------------------------------- Failures

@(test)
register_dirty_on_a_hierarchy_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_dirty_world(&world, allocator)

	testing.expect_assert_message(
		t,
		"Kind Transform has to be registered as a part or a stash to track it as dirty.",
	)
	ecs.world_register_dirty(&world, .Transform)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
register_dirty_twice_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_dirty_world(&world, allocator)

	testing.expect_assert_message(t, "Dirty kind Position is already registered.")
	ecs.world_register_dirty(&world, .Position)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
is_dirty_on_an_untracked_kind_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_dirty_world(&world, allocator)
	a := ecs.spawn(&world)

	testing.expect_assert_message(t, "Dirty kind Tag is not registered.")
	ecs.is_dirty(&world, a, .Tag)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
dirty_set_mark_nil_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	set: ecs.Dirty_Set
	ecs.dirty_set_init(&set, CAPACITY, allocator, allocator)

	testing.expect_assert_message(t, "Dirty thing can't be THING_NIL.")
	ecs.dirty_set_mark(&set, ecs.THING_NIL)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
dirty_set_mark_out_of_range_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	set: ecs.Dirty_Set
	ecs.dirty_set_init(&set, CAPACITY, allocator, allocator)

	testing.expect_assert_message(t, "Dirty thing idx 64 is out of range, the capacity is 64.")
	ecs.dirty_set_mark(&set, ecs.thing_make(64))
	testing.fail_now(t, "The call did not assert.")
}

@(test)
dirty_set_init_bad_capacity_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	set: ecs.Dirty_Set
	testing.expect_assert_message(t, "Dirty set capacity has to be between 64 and 1048576, got 0.")
	ecs.dirty_set_init(&set, 0)
	testing.fail_now(t, "The call did not assert.")
}
