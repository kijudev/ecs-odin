package ecs_tests

import "core:mem"
import "core:testing"

import ecs "../ecs"

@(private = "file")
make_world :: proc(world: ^World, allocator := context.allocator) {
	init_test_world(world, allocator)
	ecs.world_register_part(world, .Position, Position)
	ecs.world_register_part(world, .Velocity, Velocity, count_destroyed)
	ecs.world_register_part(world, .Tag, Tag)
	ecs.world_register_part(world, .Target, Position)
	ecs.world_register_hierarchy(world, .Transform)
}

// >------------------------------------------------------------------ Lifecycle

@(test)
static_allocator_is_only_used_in_setup_and_destroy :: proc(t: ^testing.T) {
	static_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&static_track, context.allocator)
	defer mem.tracking_allocator_destroy(&static_track)

	dynamic_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&dynamic_track, context.allocator)
	defer mem.tracking_allocator_destroy(&dynamic_track)

	// Anything that bypasses both allocators panics.
	context.allocator = mem.panic_allocator()

	world: World
	ecs.world_init(
		&world,
		{
			capacity = ecs.THING_POOL_MIN_CAPACITY,
			static_allocator = mem.tracking_allocator(&static_track),
			dynamic_allocator = mem.tracking_allocator(&dynamic_track),
		},
	)
	ecs.world_register_part(&world, .Position, Position)
	ecs.world_register_part(&world, .Velocity, Velocity)
	ecs.world_register_stash(&world, .Time, Time)
	ecs.world_register_hierarchy(&world, .Transform)
	ecs.world_schedule(&world, system_a, "system_a", {}, {.Position})

	static_allocated := static_track.total_memory_allocated
	static_frees := static_track.total_free_count
	dynamic_allocations := dynamic_track.total_allocation_count

	// Grow the part sets, their pages and the command buffer past their first allocation, and
	// change the hierarchy.
	root := ecs.world_spawn(&world)
	for _ in 0 ..< 32 {
		thing := ecs.world_spawn(&world)
		ecs.add_now(&world, thing, .Position, Position{1, 2})
		ecs.add_later(&world, thing, .Velocity, Velocity{3, 4})
		ecs.attach_later(&world, .Transform, thing, root)
	}
	clear(&system_log)
	ecs.world_run_sync(&world)
	ecs.world_apply(&world)
	ecs.world_rebuild_hierarchies(&world)
	testing.expect_value(t, ecs.world_count_parts(&world, .Velocity), 32)
	testing.expect_value(t, len(ecs.get_hierarchy_order(&world, .Transform)), 33)

	testing.expect_value(t, static_track.total_memory_allocated, static_allocated)
	testing.expect_value(t, static_track.total_free_count, static_frees)
	testing.expect(t, dynamic_track.total_allocation_count > dynamic_allocations)

	ecs.world_destroy(&world)
	testing.expect_value(t, len(static_track.allocation_map), 0)
	testing.expect_value(t, len(static_track.bad_free_array), 0)
	testing.expect_value(t, len(dynamic_track.allocation_map), 0)
	testing.expect_value(t, len(dynamic_track.bad_free_array), 0)
}

@(test)
init_fills_zero_params_with_defaults :: proc(t: ^testing.T) {
	world: World
	ecs.world_init(&world, {system_capacity = 8})
	defer ecs.world_destroy(&world)

	testing.expect_value(t, len(world.thing_pool.slots), ecs.THING_POOL_DEFAULT_CAPACITY)
	testing.expect_value(t, len(world.archetype_pool.slots), ecs.THING_POOL_DEFAULT_CAPACITY)
	testing.expect_value(t, len(world.stash_pool.stashes_data), ecs.STASH_POOL_DEFAULT_CAPACITY)
	testing.expect_value(t, cap(world.cmd_buffer.cmds), ecs.CMD_BUFFER_DEFAULT_CAPACITY)
	testing.expect_value(t, cap(world.cmd_buffer.parts), ecs.CMD_BUFFER_DEFAULT_PARTS_CAPACITY)
	testing.expect(t, world.thing_pool.allocator == context.allocator)
	testing.expect(t, world.part_pool.allocator == context.allocator)

	// A field that is set is kept.
	testing.expect_value(t, world.system_pool.capacity, 8)
}

@(test)
destroy_destroys_parts_and_stashes :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	ecs.world_register_stash(&world, .Time, Time, count_destroyed_time)
	destroyed_count = 0
	destroyed_stashes = {}

	vel := Velocity{1, 1}
	ecs.add_now(&world, ecs.world_spawn(&world), .Velocity, vel)
	ecs.add_now(&world, ecs.world_spawn(&world), .Velocity, vel)
	ecs.world_destroy(&world)

	testing.expect_value(t, destroyed_count, 2)
	testing.expect_value(t, destroyed_stashes[.Time], 1)
}

@(test)
reset_kills_everything_keeps_registrations :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.add_now(&world, thing, .Position, Position{1, 2})
	ecs.world_reset(&world)

	testing.expect(t, !ecs.world_is_alive(&world, thing))
	testing.expect_value(t, ecs.world_count_alive(&world), 0)
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 0)
	testing.expect(t, ecs.world_is_part_registered(&world, .Position))

	// A reused idx must not inherit the old archetype, which a filtered query would see.
	again := ecs.world_spawn(&world)
	testing.expect_value(t, again.idx, thing.idx)
	ecs.world_add_now(&world, again, .Tag)
	query := ecs.query_make(&world, {.Tag}, {.Position})
	got, ok := ecs.iter(&query)
	testing.expect(t, ok)
	testing.expect_value(t, got, again)
}

// >--------------------------------------------------------------------- Things

@(test)
world_iter_alive_visits_every_alive_thing :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	things: [8]ecs.Thing
	for &thing in things do thing = ecs.spawn(&world)
	ecs.kill_now(&world, things[1])
	ecs.kill_now(&world, things[6])
	reused := ecs.spawn(&world)

	visited: [dynamic]ecs.Thing
	defer delete(visited)
	it := ecs.iter_alive(&world)
	for thing in ecs.iter(&it) {
		testing.expect(t, ecs.is_alive(&world, thing))
		append(&visited, thing)
	}

	testing.expect_value(t, len(visited), ecs.count_alive(&world))
	testing.expect_value(t, len(visited), 7)
	for thing in visited do testing.expect(t, thing != things[1] && thing != things[6])
	found := false
	for thing in visited do found ||= thing == reused
	testing.expect(t, found)
}

@(test)
world_get_part_kinds_follows_parts :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.spawn(&world)
	testing.expect_value(t, ecs.get_part_kinds(&world, thing), bit_set[Kind]{})

	ecs.add_now(&world, thing, .Position, Position{})
	ecs.add_now(&world, thing, .Tag, Tag{})
	testing.expect_value(t, ecs.get_part_kinds(&world, thing), bit_set[Kind]{.Position, .Tag})

	ecs.remove_now(&world, thing, .Position)
	testing.expect_value(t, ecs.get_part_kinds(&world, thing), bit_set[Kind]{.Tag})

	// Hierarchy membership is not a part kind.
	parent := ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, thing, parent)
	testing.expect_value(t, ecs.get_part_kinds(&world, thing), bit_set[Kind]{.Tag})
}

@(test)
world_get_part_kinds_is_empty_for_dead_and_stale_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	stale := ecs.spawn(&world)
	ecs.kill_now(&world, stale)
	testing.expect_value(t, ecs.get_part_kinds(&world, stale), bit_set[Kind]{})

	// The reused slot has parts, the stale thing must not see them.
	reused := ecs.spawn(&world)
	testing.expect_value(t, reused.idx, stale.idx)
	ecs.add_now(&world, reused, .Position, Position{})
	testing.expect_value(t, ecs.get_part_kinds(&world, reused), bit_set[Kind]{.Position})
	testing.expect_value(t, ecs.get_part_kinds(&world, stale), bit_set[Kind]{})
	testing.expect_value(t, ecs.get_part_kinds(&world, ecs.THING_NIL), bit_set[Kind]{})
}

@(test)
world_get_hierarchy_kinds_follows_membership :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_hierarchy(&world, .Inside)

	parent, child, other := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, child), bit_set[Kind]{})

	ecs.attach_now(&world, .Transform, child, parent)
	ecs.attach_now(&world, .Inside, child, other)
	testing.expect_value(
		t,
		ecs.get_hierarchy_kinds(&world, child),
		bit_set[Kind]{.Transform, .Inside},
	)
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, parent), bit_set[Kind]{.Transform})
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, other), bit_set[Kind]{.Inside})

	// Part kinds are not hierarchy kinds.
	ecs.add_now(&world, child, .Position, Position{})
	testing.expect_value(
		t,
		ecs.get_hierarchy_kinds(&world, child),
		bit_set[Kind]{.Transform, .Inside},
	)

	// Detaching drops both the child and the root left without children.
	ecs.detach_now(&world, .Transform, child)
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, child), bit_set[Kind]{.Inside})
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, parent), bit_set[Kind]{})
}

@(test)
world_get_hierarchy_kinds_is_empty_for_dead_and_stale_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	root := ecs.spawn(&world)
	stale := ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, stale, root)
	ecs.kill_now(&world, stale)
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, stale), bit_set[Kind]{})

	// The reused slot is in the hierarchy, the stale thing must not be.
	reused := ecs.spawn(&world)
	testing.expect_value(t, reused.idx, stale.idx)
	ecs.attach_now(&world, .Transform, reused, root)
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, reused), bit_set[Kind]{.Transform})
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, stale), bit_set[Kind]{})
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, ecs.THING_NIL), bit_set[Kind]{})
}

// >---------------------------------------------------------------------- Parts

@(test)
add_now_and_get_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.add_now(&world, thing, .Position, Position{1, 2})

	testing.expect(t, ecs.world_has_part(&world, thing, .Position))
	testing.expect(t, !ecs.world_has_part(&world, thing, .Velocity))
	expect_part(t, &world, thing, .Position, Position{1, 2})
	_, has_velocity := ecs.world_get_part(&world, thing, .Velocity, Velocity)
	testing.expect(t, !has_velocity)
}

@(test)
remove_now_removes_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	other := ecs.world_spawn(&world)
	ecs.add_now(&world, thing, .Position, Position{1, 2})
	ecs.add_now(&world, thing, .Tag, Tag{})
	ecs.add_now(&world, other, .Position, Position{3, 4})

	testing.expect(t, ecs.world_remove_now(&world, thing, .Position))
	testing.expect(t, !ecs.world_remove_now(&world, thing, .Position))
	testing.expect(t, !ecs.world_has_part(&world, thing, .Position))
	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))

	// Killing after a remove must not remove the part again, which would hit the other thing's.
	ecs.world_kill_now(&world, thing)
	testing.expect_value(t, ecs.world_count_parts(&world, .Tag), 0)
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 1)
	expect_part(t, &world, other, .Position, Position{3, 4})
}

@(test)
kill_now_removes_all_parts :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	destroyed_count = 0

	a := ecs.world_spawn(&world)
	b := ecs.world_spawn(&world)
	ecs.add_now(&world, a, .Position, Position{1, 1})
	ecs.add_now(&world, a, .Velocity, Velocity{1, 1})
	ecs.add_now(&world, b, .Position, Position{2, 2})

	testing.expect(t, ecs.world_kill_now(&world, a))

	testing.expect(t, !ecs.world_is_alive(&world, a))
	testing.expect_value(t, destroyed_count, 1)
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 1)
	testing.expect_value(t, ecs.world_count_parts(&world, .Velocity), 0)
	expect_part(t, &world, b, .Position, Position{2, 2})

	// Reused idx starts with no parts.
	c := ecs.world_spawn(&world)
	testing.expect_value(t, c.idx, a.idx)
	testing.expect(t, !ecs.world_has_part(&world, c, .Position))
	testing.expect(t, !ecs.world_has_part(&world, c, .Velocity))
}

@(test)
kill_now_fails_for_dead_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	old := ecs.world_spawn(&world)
	testing.expect(t, ecs.world_kill_now(&world, old))
	testing.expect(t, !ecs.world_kill_now(&world, old))

	// A stale thing must not kill the thing reusing its idx.
	new := ecs.world_spawn(&world)
	ecs.add_now(&world, new, .Position, Position{1, 2})
	testing.expect(t, !ecs.world_kill_now(&world, old))
	testing.expect(t, ecs.world_is_alive(&world, new))
	testing.expect(t, ecs.world_has_part(&world, new, .Position))

	testing.expect(t, !ecs.world_kill_now(&world, ecs.THING_NIL))
}

@(test)
add_now_on_dead_thing_returns_nil :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	old := ecs.world_spawn(&world)
	ecs.world_kill_now(&world, old)
	new := ecs.world_spawn(&world)

	testing.expect(t, ecs.add_now(&world, old, .Position, Position{1, 2}) == nil)
	testing.expect(t, ecs.add_now(&world, ecs.THING_NIL, .Position, Position{}) == nil)
	testing.expect(t, !ecs.world_add_now(&world, old, .Tag))
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 0)
	testing.expect_value(t, ecs.world_count_parts(&world, .Tag), 0)
	testing.expect(t, !ecs.world_has_part(&world, new, .Position))
}

@(test)
add_now_inserts_zeroed_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	testing.expect(t, ecs.world_add_now(&world, thing, .Tag))
	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))

	ecs.add_now(&world, thing, .Position, Position{1, 2})
	testing.expect(t, ecs.world_add_now(&world, thing, .Position))
	expect_part(t, &world, thing, .Position, Position{})
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 1)

	// Killing removes added parts like any other.
	ecs.world_kill_now(&world, thing)
	testing.expect_value(t, ecs.world_count_parts(&world, .Tag), 0)
}

@(test)
set_now_overwrites_without_adding :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	destroyed_count = 0

	thing := ecs.world_spawn(&world)
	ecs.add_now(&world, thing, .Velocity, Velocity{1, 2})
	testing.expect(t, ecs.set_now(&world, thing, .Velocity, Velocity{3, 4}))
	expect_part(t, &world, thing, .Velocity, Velocity{3, 4})
	testing.expect_value(t, destroyed_count, 1)

	// A missing part stays missing.
	testing.expect(t, !ecs.set_now(&world, thing, .Position, Position{1, 2}))
	testing.expect_value(t, ecs.world_get_part_kinds(&world, thing), bit_set[Kind]{.Velocity})
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 0)
}

@(test)
set_now_skips_dead_stale_and_nil_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	old := ecs.world_spawn(&world)
	ecs.add_now(&world, old, .Position, Position{1, 2})
	ecs.world_kill_now(&world, old)
	new := ecs.world_spawn(&world)
	testing.expect_value(t, new.idx, old.idx)
	ecs.add_now(&world, new, .Position, Position{5, 6})

	testing.expect(t, !ecs.set_now(&world, old, .Position, Position{7, 8}))
	testing.expect(t, !ecs.set_now(&world, ecs.THING_NIL, .Position, Position{7, 8}))
	expect_part(t, &world, new, .Position, Position{5, 6})
}

// >------------------------------------------------------------------- Commands

@(test)
later_waits_for_apply :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	doomed := ecs.world_spawn(&world)
	ecs.add_now(&world, doomed, .Position, Position{3, 4})
	ecs.add_later(&world, thing, .Position, Position{1, 2})
	ecs.world_add_later(&world, thing, .Tag)
	ecs.world_kill_later(&world, doomed)

	testing.expect_value(t, ecs.world_count_cmds(&world), 3)
	testing.expect(t, !ecs.world_has_part(&world, thing, .Position))
	testing.expect(t, !ecs.world_has_part(&world, thing, .Tag))
	testing.expect(t, ecs.world_is_alive(&world, doomed))

	ecs.world_apply(&world)

	testing.expect_value(t, ecs.world_count_cmds(&world), 0)
	expect_part(t, &world, thing, .Position, Position{1, 2})
	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))
	testing.expect(t, !ecs.world_is_alive(&world, doomed))
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 1)
}

@(test)
later_supports_zero_sized_parts :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.add_later(&world, thing, .Tag, Tag{})
	ecs.world_apply(&world)

	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))
}

@(test)
remove_later_removes_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.add_now(&world, thing, .Position, Position{1, 2})
	ecs.add_now(&world, thing, .Tag, Tag{})

	ecs.world_remove_later(&world, thing, .Position)
	testing.expect(t, ecs.world_has_part(&world, thing, .Position))

	ecs.world_apply(&world)
	testing.expect(t, !ecs.world_has_part(&world, thing, .Position))
	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))

	// Removing a missing part is skipped.
	ecs.world_remove_later(&world, thing, .Position)
	ecs.world_apply(&world)
	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))
}

@(test)
set_later_overwrites_existing_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	destroyed_count = 0

	thing := ecs.world_spawn(&world)
	ecs.add_now(&world, thing, .Velocity, Velocity{1, 2})
	ecs.set_later(&world, thing, .Velocity, Velocity{3, 4})
	expect_part(t, &world, thing, .Velocity, Velocity{1, 2})

	ecs.world_apply(&world)

	expect_part(t, &world, thing, .Velocity, Velocity{3, 4})
	testing.expect_value(t, destroyed_count, 1)
	testing.expect_value(t, ecs.world_count_parts(&world, .Velocity), 1)
}

@(test)
set_later_never_adds_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.add_now(&world, thing, .Tag, Tag{})
	ecs.set_later(&world, thing, .Position, Position{1, 2})
	ecs.world_apply(&world)

	testing.expect(t, !ecs.world_has_part(&world, thing, .Position))
	testing.expect_value(t, ecs.world_get_part_kinds(&world, thing), bit_set[Kind]{.Tag})
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 0)
}

@(test)
set_later_after_remove_is_skipped :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	written := ecs.world_spawn(&world)
	set := ecs.world_spawn(&world)
	for thing in ([]ecs.Thing{written, set}) {
		ecs.add_now(&world, thing, .Position, Position{1, 2})
		ecs.world_remove_later(&world, thing, .Position)
	}

	// The set sees the part removed by then, the add puts it back.
	ecs.set_later(&world, written, .Position, Position{3, 4})
	ecs.add_later(&world, set, .Position, Position{3, 4})
	ecs.world_apply(&world)

	testing.expect(t, !ecs.world_has_part(&world, written, .Position))
	expect_part(t, &world, set, .Position, Position{3, 4})
}

@(test)
set_later_skips_dead_stale_and_nil_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	doomed := ecs.world_spawn(&world)
	ecs.add_now(&world, doomed, .Position, Position{1, 2})
	ecs.world_kill_later(&world, doomed)
	ecs.set_later(&world, doomed, .Position, Position{3, 4})

	// A stale handle must not write to the thing that reused its idx.
	old := ecs.world_spawn(&world)
	ecs.world_kill_now(&world, old)
	new := ecs.world_spawn(&world)
	testing.expect_value(t, new.idx, old.idx)
	ecs.add_now(&world, new, .Position, Position{5, 6})
	ecs.set_later(&world, old, .Position, Position{7, 8})

	// THING_NIL is never recorded.
	ecs.set_later(&world, ecs.THING_NIL, .Position, Position{1, 2})
	testing.expect_value(t, ecs.world_count_cmds(&world), 3)

	ecs.world_apply(&world)

	testing.expect(t, !ecs.world_is_alive(&world, doomed))
	expect_part(t, &world, new, .Position, Position{5, 6})
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 1)
}

@(test)
apply_keeps_record_order :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a := ecs.world_spawn(&world)
	b := ecs.world_spawn(&world)

	// Set then kill: the set happens, then the kill removes it.
	ecs.add_later(&world, a, .Position, Position{1, 2})
	ecs.world_kill_later(&world, a)

	// Kill then set: the set is skipped, the thing is dead by then.
	ecs.world_kill_later(&world, b)
	ecs.add_later(&world, b, .Position, Position{3, 4})

	// Set twice: the last one wins.
	c := ecs.world_spawn(&world)
	ecs.add_later(&world, c, .Position, Position{5, 6})
	ecs.add_later(&world, c, .Position, Position{7, 8})

	ecs.world_apply(&world)

	testing.expect(t, !ecs.world_is_alive(&world, a))
	testing.expect(t, !ecs.world_is_alive(&world, b))
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 1)
	expect_part(t, &world, c, .Position, Position{7, 8})
}

@(test)
later_skips_stale_and_nil_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	old := ecs.world_spawn(&world)
	ecs.world_kill_now(&world, old)
	new := ecs.world_spawn(&world)

	ecs.add_later(&world, old, .Position, Position{1, 2})
	ecs.world_add_later(&world, old, .Tag)
	ecs.world_kill_later(&world, old)

	// THING_NIL is never recorded.
	ecs.add_later(&world, ecs.THING_NIL, .Position, Position{1, 2})
	ecs.world_kill_later(&world, ecs.THING_NIL)
	testing.expect_value(t, ecs.world_count_cmds(&world), 3)

	ecs.world_apply(&world)

	testing.expect(t, ecs.world_is_alive(&world, new))
	testing.expect(t, !ecs.world_has_part(&world, new, .Position))
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 0)
	testing.expect_value(t, ecs.world_count_parts(&world, .Tag), 0)
}

@(test)
reset_drops_recorded_cmds :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.add_later(&world, thing, .Position, Position{1, 2})
	ecs.world_reset(&world)

	testing.expect_value(t, ecs.world_count_cmds(&world), 0)

	again := ecs.world_spawn(&world)
	ecs.world_apply(&world)
	testing.expect(t, !ecs.world_has_part(&world, again, .Position))
}

@(test)
apply_buffer_applies_and_keeps_buffer :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer)
	defer ecs.cmd_buffer_destroy(&buffer)

	a := ecs.world_spawn(&world)
	b := ecs.world_spawn(&world)
	ecs.add_now(&world, b, .Tag, Tag{})

	position := Position{1, 2}
	ecs.cmd_buffer_record_add(&buffer, a, .Position, &position, size_of(Position))
	ecs.cmd_buffer_record_add(&buffer, a, .Velocity)
	ecs.cmd_buffer_record_remove(&buffer, b, .Tag)

	ecs.world_apply_buffer(&world, &buffer)

	expect_part(t, &world, a, .Position, Position{1, 2})
	expect_part(t, &world, a, .Velocity, Velocity{})
	testing.expect(t, !ecs.world_has_part(&world, b, .Tag))
	testing.expect_value(t, len(buffer.cmds), 3)
	testing.expect_value(t, ecs.world_count_cmds(&world), 0)
}

@(test)
apply_buffer_replays_into_many_worlds :: proc(t: ^testing.T) {
	first, second: World
	make_world(&first)
	defer ecs.world_destroy(&first)
	make_world(&second)
	defer ecs.world_destroy(&second)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer)
	defer ecs.cmd_buffer_destroy(&buffer)

	// Worlds spawned the same way hand out the same things.
	thing := ecs.world_spawn(&first)
	testing.expect_value(t, ecs.world_spawn(&second), thing)

	position := Position{1, 2}
	ecs.cmd_buffer_record_add(&buffer, thing, .Position, &position, size_of(Position))

	ecs.world_apply_buffer(&first, &buffer)
	ecs.world_apply_buffer(&second, &buffer)

	expect_part(t, &first, thing, .Position, Position{1, 2})
	expect_part(t, &second, thing, .Position, Position{1, 2})
}

@(test)
apply_buffer_leaves_own_cmds_pending :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer)
	defer ecs.cmd_buffer_destroy(&buffer)

	thing := ecs.world_spawn(&world)
	ecs.world_add_later(&world, thing, .Tag)
	ecs.cmd_buffer_record_add(&buffer, thing, .Position)

	ecs.world_apply_buffer(&world, &buffer)

	testing.expect(t, ecs.world_has_part(&world, thing, .Position))
	testing.expect(t, !ecs.world_has_part(&world, thing, .Tag))
	testing.expect_value(t, ecs.world_count_cmds(&world), 1)
}

// >-------------------------------------------------------------------- Stashes

@(test)
register_stash_and_get :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	testing.expect(t, !ecs.world_is_stash_registered(&world, .Time))
	ecs.world_register_stash(&world, .Time, Time)
	testing.expect(t, ecs.world_is_stash_registered(&world, .Time))

	testing.expect_value(t, ecs.world_get_stash(&world, .Time, Time), Time{})

	ecs.world_write_stash(&world, .Time, Time).delta = 0.5
	testing.expect_value(t, ecs.world_get_stash(&world, .Time, Time), Time{0.5, 0})
}

@(test)
reset_zeroes_stashes_keeps_registrations :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	ecs.world_register_stash(&world, .Time, Time, count_destroyed_time)
	ecs.world_register_stash(&world, .Gravity, f32)
	ecs.world_write_stash(&world, .Time, Time)^ = {1, 2}
	ecs.world_write_stash(&world, .Gravity, f32)^ = 9.81

	destroyed_stashes = {}
	ecs.world_reset(&world)

	testing.expect_value(t, destroyed_stashes[.Time], 1)
	testing.expect(t, ecs.world_is_stash_registered(&world, .Time))
	testing.expect(t, ecs.world_is_stash_registered(&world, .Gravity))
	testing.expect_value(t, ecs.world_get_stash(&world, .Time, Time), Time{})
	testing.expect_value(t, ecs.world_get_stash(&world, .Gravity, f32), 0)
}

// >-------------------------------------------------------------------- Systems

// The thing the command systems below work on.
@(private = "file", thread_local)
system_target: ecs.Thing

@(private = "file")
tag_later_system :: proc(stuff: Stuff) {
	append(&system_log, 10)
	ecs.add_later(stuff, system_target, .Tag)
}

@(private = "file")
check_tag_system :: proc(stuff: Stuff) {
	append(&system_log, ecs.has_part(stuff, system_target, .Tag) ? 11 : 12)
}

@(test)
barrier_orders_unrelated_systems :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	// Without the barrier b would run first, nothing else orders them.
	ecs.world_schedule(&world, system_a, "system_a", {}, {.Position})
	ecs.world_schedule_barrier(&world, "barrier")
	ecs.world_schedule(&world, system_b, "system_b", {}, {.Velocity})
	testing.expect_value(t, ecs.world_count_systems(&world), 3)

	clear(&system_log)
	ecs.world_run_sync(&world)

	testing.expect_value(t, len(system_log), 2)
	testing.expect(t, system_log_index(0) < system_log_index(1), "a before b")
}

@(test)
exclusive_system_runs_alone :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	// c declares nothing itself, only being exclusive orders it between a and b.
	ecs.world_schedule(&world, system_a, "system_a", {}, {.Position})
	ecs.world_schedule_exclusive(&world, system_c, "system_c")
	ecs.world_schedule(&world, system_b, "system_b", {}, {.Velocity})

	clear(&system_log)
	ecs.world_run_sync(&world)

	testing.expect_value(t, len(system_log), 3)
	testing.expect(t, system_log_index(0) < system_log_index(2), "a before c")
	testing.expect(t, system_log_index(2) < system_log_index(1), "c before b")
}

@(test)
run_orders_systems_on_stashes :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_stash(&world, .Time, Time)

	// Without a conflict b would run first, the stash kind is the only thing ordering them.
	ecs.world_schedule(&world, system_a, "system_a", {}, {.Time})
	ecs.world_schedule(&world, system_b, "system_b", {.Time}, {})

	clear(&system_log)
	ecs.world_run_sync(&world)

	testing.expect_value(t, len(system_log), 2)
	testing.expect(t, system_log_index(0) < system_log_index(1), "a before b")
}

@(test)
run_leaves_cmds_for_apply :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	system_target = ecs.world_spawn(&world)
	ecs.world_schedule(&world, tag_later_system, "tag_later_system", {}, {.Tag})
	ecs.world_schedule(&world, check_tag_system, "check_tag_system", {.Tag}, {})

	clear(&system_log)
	ecs.world_run_sync(&world)

	// Not applied during the run, only by the explicit apply.
	testing.expect_value(t, len(system_log), 2)
	testing.expect_value(t, system_log_count(10), 1)
	testing.expect_value(t, system_log_count(12), 1)
	testing.expect_value(t, ecs.world_count_cmds(&world), 1)
	testing.expect(t, !ecs.world_has_part(&world, system_target, .Tag))

	ecs.world_apply(&world)
	testing.expect_value(t, ecs.world_count_cmds(&world), 0)
	testing.expect(t, ecs.world_has_part(&world, system_target, .Tag))
}

@(test)
apply_system_flushes_mid_run :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	system_target = ecs.world_spawn(&world)
	ecs.world_schedule(&world, tag_later_system, "tag_later_system", {}, {.Tag})
	ecs.world_schedule_apply(&world, "apply")
	ecs.world_schedule(&world, check_tag_system, "check_tag_system", {.Tag}, {})
	ecs.world_schedule(&world, tag_later_system, "tag_later_system", {}, {.Tag})

	clear(&system_log)
	ecs.world_run_sync(&world)

	// The check sees the tag, the command recorded after the apply waits for the next one.
	if testing.expect_value(t, len(system_log), 3) {
		testing.expect_value(t, system_log[0], 10)
		testing.expect_value(t, system_log[1], 11)
		testing.expect_value(t, system_log[2], 10)
	}
	testing.expect_value(t, ecs.world_count_cmds(&world), 1)
}

@(test)
schedule_after_run_rebuilds_the_graph :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	ecs.world_schedule(&world, system_a, "system_a", {}, {.Position})
	ecs.world_run_sync(&world)

	ecs.world_schedule(&world, system_b, "system_b", {.Position}, {})
	clear(&system_log)
	ecs.world_run_sync(&world)

	testing.expect_value(t, len(system_log), 2)
	testing.expect(t, system_log_index(0) < system_log_index(1))
}

@(test)
reset_keeps_scheduled_systems :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	ecs.world_schedule(&world, system_a, "system_a", {}, {})
	ecs.world_reset(&world)
	testing.expect_value(t, ecs.world_count_systems(&world), 1)

	clear(&system_log)
	ecs.world_run_sync(&world)
	testing.expect_value(t, system_log_count(0), 1)
}

// >------------------------------------------------------------------ Hierarchy

@(private = "file")
collect_iter :: proc(it: ^ecs.Hierarchy_Children_Iter, buffer: []ecs.Thing) -> []ecs.Thing {
	n := 0
	for thing in ecs.iter(it) {
		buffer[n] = thing
		n += 1
	}
	return buffer[:n]
}

@(test)
attach_now_links_live_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	testing.expect(t, ecs.attach_now(&world, .Transform, b, a))
	testing.expect(t, ecs.attach_now(&world, .Transform, c, a))

	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), a)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, a), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, a), b)
	testing.expect_value(t, ecs.get_next_sibling(&world, .Transform, b), c)
	testing.expect_value(t, ecs.get_next_sibling(&world, .Transform, c), ecs.THING_NIL)

	buffer: [4]ecs.Thing
	children := ecs.iter_children(&world, .Transform, a)
	expect_things(t, collect_iter(&children, buffer[:]), {b, c})
	roots := ecs.iter_roots(&world, .Transform)
	expect_things(t, collect_iter(&roots, buffer[:]), {a})
}

@(test)
attach_now_dead_thing_returns_false :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.kill_now(&world, b)

	testing.expect(t, !ecs.attach_now(&world, .Transform, b, a))
	testing.expect(t, !ecs.attach_now(&world, .Transform, a, b))
	testing.expect(t, !ecs.attach_now(&world, .Transform, ecs.THING_NIL, a))
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, a), ecs.THING_NIL)
	testing.expect(t, !ecs.is_dirty(&world, .Transform))
}

@(test)
detach_now_prunes_lonely_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, b, a)
	ecs.attach_now(&world, .Transform, c, b)

	// b keeps c, so it becomes a root. a has no children left, so it drops out.
	testing.expect(t, ecs.detach_now(&world, .Transform, b))
	testing.expect(t, !ecs.detach_now(&world, .Transform, b))
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, b), c)

	buffer: [4]ecs.Thing
	roots := ecs.iter_roots(&world, .Transform)
	expect_things(t, collect_iter(&roots, buffer[:]), {b})

	ecs.kill_now(&world, a)
	testing.expect(t, !ecs.detach_now(&world, .Transform, a))
}

@(test)
kill_tree_now_kills_the_subtree_only :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	//   a
	//   ├─ b
	//   │  ├─ c
	//   │  │  ├─ d
	//   │  │  └─ e
	//   │  └─ f
	//   └─ g
	things: [7]ecs.Thing
	for &thing in things do thing = ecs.spawn(&world)
	a, b, c, d, e, f, g :=
		things[0], things[1], things[2], things[3], things[4], things[5], things[6]
	ecs.attach_now(&world, .Transform, b, a)
	ecs.attach_now(&world, .Transform, c, b)
	ecs.attach_now(&world, .Transform, d, c)
	ecs.attach_now(&world, .Transform, e, c)
	ecs.attach_now(&world, .Transform, f, b)
	ecs.attach_now(&world, .Transform, g, a)
	for thing in things do ecs.add_now(&world, thing, .Velocity, Velocity{})

	destroyed_count = 0
	testing.expect(t, ecs.kill_tree_now(&world, .Transform, b))
	ecs.world_rebuild_hierarchy(&world, .Transform)

	for thing in ([]ecs.Thing{b, c, d, e, f}) do testing.expect(t, !ecs.is_alive(&world, thing))
	testing.expect_value(t, ecs.count_alive(&world), 2)
	testing.expect_value(t, ecs.count_parts(&world, .Velocity), 2)
	testing.expect_value(t, destroyed_count, 5)
	expect_things(t, ecs.get_hierarchy_order(&world, .Transform), {a, g})

	testing.expect(t, !ecs.kill_tree_now(&world, .Transform, b))
}

@(test)
kill_tree_now_without_hierarchy_kills_the_thing :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	testing.expect(t, ecs.kill_tree_now(&world, .Transform, a))

	testing.expect(t, !ecs.is_alive(&world, a))
	testing.expect(t, ecs.is_alive(&world, b))
}

@(test)
rebuild_hierarchy_is_explicit :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c, d := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, b, a)
	ecs.attach_now(&world, .Transform, c, b)
	ecs.attach_now(&world, .Transform, d, a)

	testing.expect(t, ecs.is_dirty(&world, .Transform))

	ecs.world_rebuild_hierarchy(&world, .Transform)

	testing.expect(t, !ecs.is_dirty(&world, .Transform))
	expect_things(t, ecs.get_hierarchy_order(&world, .Transform), {a, b, c, d})
	expect_things(t, ecs.get_subtree(&world, .Transform, b), {b, c})

	depths := ecs.get_hierarchy_depths(&world, .Transform)
	ends := ecs.get_hierarchy_ends(&world, .Transform)
	want_depths := []ecs.Hierarchy_Depth{0, 1, 2, 1}
	want_ends := []ecs.Hierarchy_Pos{4, 3, 3, 4}
	if testing.expect_value(t, len(depths), 4) && testing.expect_value(t, len(ends), 4) {
		for i in 0 ..< 4 {
			testing.expect_value(t, depths[i], want_depths[i])
			testing.expect_value(t, ends[i], want_ends[i])
		}
	}

	testing.expect(t, ecs.is_ancestor(&world, .Transform, a, c))
	testing.expect(t, !ecs.is_ancestor(&world, .Transform, b, d))
}

@(test)
hierarchy_reads_skip_killed_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, b, a)
	ecs.world_rebuild_hierarchy(&world, .Transform)
	ecs.kill_now(&world, b)

	// The links are current right away.
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	buffer: [4]ecs.Thing
	children := ecs.iter_children(&world, .Transform, b)
	testing.expect_value(t, len(collect_iter(&children, buffer[:])), 0)

	// The order only after a rebuild.
	ecs.world_rebuild_hierarchy(&world, .Transform)
	testing.expect_value(t, len(ecs.get_hierarchy_order(&world, .Transform)), 0)
	testing.expect(t, ecs.get_subtree(&world, .Transform, b) == nil)
	testing.expect(t, !ecs.is_ancestor(&world, .Transform, a, b))
}

@(test)
hierarchy_ignores_stale_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.kill_now(&world, b)

	// e reuses the slot of b with a newer gen and is linked, so b must never reach the pool.
	e, x := ecs.spawn(&world), ecs.spawn(&world)
	testing.expect_value(t, e.idx, b.idx)
	ecs.attach_now(&world, .Transform, x, e)
	ecs.attach_now(&world, .Transform, e, a)
	ecs.world_rebuild_hierarchy(&world, .Transform)

	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_next_sibling(&world, .Transform, b), ecs.THING_NIL)
	testing.expect(t, ecs.get_subtree(&world, .Transform, b) == nil)
	testing.expect(t, !ecs.is_ancestor(&world, .Transform, b, x))
	testing.expect(t, !ecs.is_ancestor(&world, .Transform, a, b))
	testing.expect(t, !ecs.detach_now(&world, .Transform, b))
	testing.expect(t, !ecs.attach_now(&world, .Transform, b, a))
	testing.expect(t, !ecs.kill_tree_now(&world, .Transform, b))

	buffer: [4]ecs.Thing
	children := ecs.iter_children(&world, .Transform, b)
	testing.expect_value(t, len(collect_iter(&children, buffer[:])), 0)

	ecs.attach_later(&world, .Transform, b, a)
	ecs.detach_later(&world, .Transform, b)
	ecs.kill_tree_later(&world, .Transform, b)
	ecs.world_apply(&world)

	testing.expect(t, ecs.is_alive(&world, e))
	testing.expect_value(t, ecs.get_parent(&world, .Transform, e), a)
}

@(test)
hierarchy_later_cmds_wait_for_apply :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c, d := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_later(&world, .Transform, b, a)
	ecs.attach_later(&world, .Transform, c, b)
	ecs.attach_later(&world, .Transform, d, a)
	ecs.detach_later(&world, .Transform, d)
	ecs.attach_later(&world, .Transform, ecs.THING_NIL, a)
	ecs.attach_later(&world, .Transform, a, ecs.THING_NIL)
	ecs.detach_later(&world, .Transform, ecs.THING_NIL)
	ecs.kill_tree_later(&world, .Transform, ecs.THING_NIL)

	testing.expect_value(t, ecs.world_count_cmds(&world), 4)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)

	ecs.world_apply(&world)

	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), a)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, c), b)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, d), ecs.THING_NIL)

	// The tree is collected on apply, so a child attached after recording is killed too.
	ecs.kill_tree_later(&world, .Transform, b)
	ecs.attach_now(&world, .Transform, d, c)
	ecs.world_apply(&world)

	for thing in ([]ecs.Thing{b, c, d}) do testing.expect(t, !ecs.is_alive(&world, thing))
	testing.expect(t, ecs.is_alive(&world, a))
}

@(test)
attach_later_skips_cycles_and_dead_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)

	// Both are fine when recorded, the second one would close a cycle when applied.
	ecs.attach_later(&world, .Transform, a, b)
	ecs.attach_later(&world, .Transform, b, a)
	ecs.attach_later(&world, .Transform, c, a)
	ecs.attach_later(&world, .Transform, a, c)
	ecs.world_apply(&world)

	testing.expect_value(t, ecs.get_parent(&world, .Transform, a), b)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, c), a)

	ecs.attach_later(&world, .Transform, c, b)
	ecs.detach_later(&world, .Transform, a)
	ecs.kill_now(&world, c)
	ecs.kill_now(&world, a)
	ecs.world_apply(&world)

	testing.expect_value(t, ecs.get_first_child(&world, .Transform, b), ecs.THING_NIL)
}

@(test)
reset_clears_hierarchy :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, b, a)
	ecs.world_rebuild_hierarchy(&world, .Transform)
	ecs.world_reset(&world)

	testing.expect_value(t, len(ecs.get_hierarchy_order(&world, .Transform)), 0)
	testing.expect(t, !ecs.is_dirty(&world, .Transform))

	// Same slots and gens as before the reset, but nothing is linked.
	c, d := ecs.spawn(&world), ecs.spawn(&world)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, c), ecs.THING_NIL)
	testing.expect(t, ecs.attach_now(&world, .Transform, c, d))
}

@(test)
hierarchies_of_different_kinds_are_independent :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_hierarchy(&world, .Inside)

	a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, b, a)
	ecs.attach_now(&world, .Inside, a, b)
	ecs.attach_now(&world, .Inside, c, b)

	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), a)
	testing.expect_value(t, ecs.get_parent(&world, .Inside, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_parent(&world, .Inside, a), b)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, c), ecs.THING_NIL)

	// Each hierarchy has its own dirty flag.
	ecs.world_rebuild_hierarchy(&world, .Transform)
	ecs.detach_now(&world, .Transform, b)
	testing.expect(t, ecs.is_dirty(&world, .Transform))
	testing.expect(t, ecs.is_dirty(&world, .Inside))

	ecs.world_rebuild_hierarchies(&world)
	testing.expect(t, !ecs.is_dirty(&world, .Transform))
	testing.expect(t, !ecs.is_dirty(&world, .Inside))
	testing.expect_value(t, len(ecs.get_hierarchy_order(&world, .Transform)), 0)
	expect_things(t, ecs.get_hierarchy_order(&world, .Inside), {b, a, c})
}

@(test)
kill_now_leaves_every_hierarchy :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_hierarchy(&world, .Inside)

	a, b, c, d := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, b, a)
	ecs.attach_now(&world, .Transform, c, b)
	ecs.attach_now(&world, .Inside, d, b)
	ecs.attach_now(&world, .Inside, a, d)

	ecs.kill_now(&world, b)
	ecs.world_rebuild_hierarchies(&world)

	// Its child c and its Inside parent d live on, c as a root.
	testing.expect(t, ecs.is_alive(&world, c))
	testing.expect(t, ecs.is_alive(&world, d))
	testing.expect_value(t, ecs.get_parent(&world, .Transform, c), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, a), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_parent(&world, .Inside, d), ecs.THING_NIL)
	testing.expect_value(t, len(ecs.get_hierarchy_order(&world, .Transform)), 0)
	expect_things(t, ecs.get_hierarchy_order(&world, .Inside), {d, a})
}

@(test)
kill_tree_now_follows_one_hierarchy :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_hierarchy(&world, .Inside)

	a, b, c, d := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, b, a)
	ecs.attach_now(&world, .Inside, c, a)
	ecs.attach_now(&world, .Inside, d, c)

	ecs.kill_tree_now(&world, .Transform, a)

	// Only the Transform subtree dies, c becomes an Inside root and keeps d.
	testing.expect(t, !ecs.is_alive(&world, a))
	testing.expect(t, !ecs.is_alive(&world, b))
	testing.expect(t, ecs.is_alive(&world, c))
	testing.expect(t, ecs.is_alive(&world, d))
	testing.expect_value(t, ecs.get_parent(&world, .Inside, c), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_parent(&world, .Inside, d), c)
}

@(private = "file")
hierarchy_order_system_a :: proc(stuff: Stuff) {
	append(&system_log, 30)
	ecs.attach_now(stuff, .Transform, hierarchy_things[1], hierarchy_things[0])
}

@(private = "file")
hierarchy_order_system_b :: proc(stuff: Stuff) {
	parent := ecs.get_parent(stuff, .Transform, hierarchy_things[1])
	append(&system_log, parent == hierarchy_things[0] ? 31 : 32)
}

@(test)
run_orders_systems_on_hierarchies :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	hierarchy_things[0] = ecs.spawn(&world)
	hierarchy_things[1] = ecs.spawn(&world)

	// Without a conflict b would run first, the hierarchy kind is the only thing ordering them.
	ecs.world_schedule(
		&world,
		hierarchy_order_system_a,
		"hierarchy_order_system_a",
		{},
		{.Transform},
	)
	ecs.world_schedule(
		&world,
		hierarchy_order_system_b,
		"hierarchy_order_system_b",
		{.Transform},
		{},
	)

	clear(&system_log)
	ecs.world_run_sync(&world)

	if testing.expect_value(t, len(system_log), 2) {
		testing.expect_value(t, system_log[0], 30)
		testing.expect_value(t, system_log[1], 31)
	}
}

// The things the hierarchy systems below work on.
@(private = "file", thread_local)
hierarchy_things: [4]ecs.Thing

@(private = "file")
hierarchy_system :: proc(stuff: Stuff) {
	a, b, c, d :=
		hierarchy_things[0], hierarchy_things[1], hierarchy_things[2], hierarchy_things[3]

	ecs.attach_now(stuff, .Transform, b, a)
	ecs.attach_later(stuff, .Transform, c, a)
	ecs.attach_now(stuff, .Transform, d, b)
	ecs.detach_now(stuff, .Transform, d)
	ecs.detach_later(stuff, .Transform, b)
	ecs.kill_tree_later(stuff, .Transform, c)
	ecs.kill_tree_now(stuff, .Transform, ecs.spawn(stuff))

	if ecs.get_parent(stuff, .Transform, b) == a do append(&system_log, 20)
	if ecs.get_first_child(stuff, .Transform, a) == b do append(&system_log, 21)
	if ecs.get_next_sibling(stuff, .Transform, b) == ecs.THING_NIL do append(&system_log, 22)

	children := ecs.iter_children(stuff, .Transform, a)
	for _ in ecs.iter(&children) do append(&system_log, 23)
	roots := ecs.iter_roots(stuff, .Transform)
	for _ in ecs.iter(&roots) do append(&system_log, 24)
}

// Runs before hierarchy_system, while the order of the rebuild before the run is still fresh.
@(private = "file")
hierarchy_order_system :: proc(stuff: Stuff) {
	b, c := hierarchy_things[1], hierarchy_things[2]

	if ecs.is_ancestor(stuff, .Transform, b, c) do append(&system_log, 25)
	if len(ecs.get_hierarchy_order(stuff, .Transform)) == 2 do append(&system_log, 26)
	if len(ecs.get_hierarchy_depths(stuff, .Transform)) == 2 do append(&system_log, 27)
	if len(ecs.get_hierarchy_ends(stuff, .Transform)) == 2 do append(&system_log, 28)
	if len(ecs.get_subtree(stuff, .Transform, b)) == 2 do append(&system_log, 29)
}

@(test)
systems_reach_the_hierarchy_through_stuff :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	for &thing in hierarchy_things do thing = ecs.spawn(&world)
	a, b, c := hierarchy_things[0], hierarchy_things[1], hierarchy_things[2]
	ecs.attach_now(&world, .Transform, c, b)
	ecs.world_rebuild_hierarchy(&world, .Transform)

	ecs.world_schedule(&world, hierarchy_order_system, "hierarchy_order_system", {.Transform}, {})
	ecs.world_schedule(&world, hierarchy_system, "hierarchy_system", {}, {.Transform})
	clear(&system_log)
	ecs.world_run_sync(&world)

	want := []int{25, 26, 27, 28, 29, 20, 21, 22, 23, 24}
	if testing.expect_value(t, len(system_log), len(want)) {
		for id, i in system_log do testing.expect_value(t, id, want[i])
	}

	// The recorded attach, detach and kill_tree only land on apply.
	testing.expect_value(t, ecs.world_count_cmds(&world), 3)
	ecs.world_apply(&world)
	testing.expect(t, !ecs.is_alive(&world, c))
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, a), ecs.THING_NIL)
}

// >-------------------------------------------------------------------- Asserts

@(test)
set_later_wrong_type_asserts_when_recording :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	thing := ecs.world_spawn(&world)

	testing.expect_assert_message(t, "Part kind Target is a Position, not a Velocity.")
	ecs.add_later(&world, thing, .Target, Velocity{1, 2})
	testing.fail_now(t, "The call did not assert.")
}

@(test)
register_stash_kind_as_part_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	ecs.world_register_stash(&world, .Time, Time)

	testing.expect_assert_message(t, "Kind Time is already registered as a stash.")
	ecs.world_register_part(&world, .Time, Time)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
attach_later_to_self_asserts_when_recording :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	a := ecs.world_spawn(&world)

	testing.expect_assert_message(t, "Hierarchy thing 1 can't be attached to itself.")
	ecs.attach_later(&world, .Transform, a, a)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
register_hierarchy_on_part_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)

	testing.expect_assert_message(t, "Kind Position is already registered as a part.")
	ecs.world_register_hierarchy(&world, .Position)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
register_stash_on_hierarchy_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)

	testing.expect_assert_message(t, "Kind Transform is already registered as a hierarchy.")
	ecs.world_register_stash(&world, .Transform, Time)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
hierarchy_now_unregistered_kind_asserts_for_dead_thing :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	thing := ecs.world_spawn(&world)
	ecs.world_kill_now(&world, thing)

	// Asserts before checking liveness, so a dead thing doesn't hide the misuse.
	testing.expect_assert_message(t, "Hierarchy kind Inside is not registered.")
	ecs.get_parent(&world, .Inside, thing)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
attach_later_unregistered_kind_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	thing := ecs.world_spawn(&world)

	testing.expect_assert_message(t, "Hierarchy kind Inside is not registered.")
	ecs.attach_later(&world, .Inside, thing, ecs.THING_NIL)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
kill_tree_later_unregistered_kind_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	testing.expect_assert_message(t, "Hierarchy kind Inside is not registered.")
	ecs.kill_tree_later(&world, .Inside, ecs.THING_NIL)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
apply_unregistered_hierarchy_kind_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	thing := ecs.world_spawn(&world)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer, allocator = allocator)
	ecs.cmd_buffer_record_detach(&buffer, .Inside, thing)

	testing.expect_assert_message(t, "Hierarchy kind Inside is not registered.")
	ecs.world_apply_buffer(&world, &buffer)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
apply_buffer_part_size_mismatch_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	thing := ecs.world_spawn(&world)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer, allocator = allocator)
	value := u8(7)
	ecs.cmd_buffer_record_add(&buffer, thing, .Position, &value, size_of(u8))

	testing.expect_assert_message(t, "Command part size does not match the registered part type.")
	ecs.world_apply_buffer(&world, &buffer)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
apply_buffer_write_size_mismatch_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	thing := ecs.world_spawn(&world)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer, allocator = allocator)
	value := u8(7)
	ecs.cmd_buffer_record_set(&buffer, thing, .Position, &value, size_of(u8))

	// Asserts even though the thing doesn't have the part, so the skip doesn't hide the misuse.
	testing.expect_assert_message(t, "Command part size does not match the registered part type.")
	ecs.world_apply_buffer(&world, &buffer)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
set_later_wrong_type_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)

	// Asserts before skipping THING_NIL.
	testing.expect_assert_message(t, "Part kind Position is a Position, not a Velocity.")
	ecs.set_later(&world, ecs.THING_NIL, .Position, Velocity{})
	testing.fail_now(t, "The call did not assert.")
}

@(test)
set_later_unregistered_kind_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)

	testing.expect_assert_message(t, "Part kind Health is not registered.")
	ecs.set_later(&world, ecs.THING_NIL, .Health, Health{})
	testing.fail_now(t, "The call did not assert.")
}

@(test)
hierarchy_order_reads_assert_when_hierarchy_changed :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, b, a)

	testing.expect_assert_message(
		t,
		"Hierarchy changed since the last rebuild, rebuild it before reading its order.",
	)
	_ = ecs.is_ancestor(&world, .Transform, a, b)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
rebuild_hierarchies_rebuilds_clean_ones_too :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach_now(&world, .Transform, b, a)
	ecs.world_rebuild_hierarchies(&world)

	// Scribble over the cache: only a real rebuild restores it.
	order := ecs.get_hierarchy_order(&world, .Transform)
	order[0], order[1] = order[1], order[0]
	ecs.world_rebuild_hierarchies(&world)
	expect_things(t, ecs.get_hierarchy_order(&world, .Transform), {a, b})
}

@(test)
is_dirty_of_a_kind_follows_its_role :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_stash(&world, .Time, Time)
	ecs.world_register_dirty(&world, .Position)
	ecs.world_register_dirty(&world, .Time)

	// Part: any thing marked since the clear.
	thing := ecs.spawn(&world)
	testing.expect(t, !ecs.is_dirty(&world, .Position))
	ecs.add_now(&world, thing, .Position, Position{1, 2})
	testing.expect(t, ecs.is_dirty(&world, .Position))
	ecs.world_clear_dirty(&world, .Position)
	testing.expect(t, !ecs.is_dirty(&world, .Position))

	// Stash: its flag.
	testing.expect(t, !ecs.is_dirty(&world, .Time))
	ecs.dirty(&world, .Time)
	testing.expect(t, ecs.is_dirty(&world, .Time))

	// Hierarchy: changed since the rebuild, no register_dirty needed.
	testing.expect(t, !ecs.is_dirty(&world, .Transform))
	ecs.attach_now(&world, .Transform, ecs.spawn(&world), thing)
	testing.expect(t, ecs.is_dirty(&world, .Transform))
	ecs.world_rebuild_hierarchy(&world, .Transform)
	testing.expect(t, !ecs.is_dirty(&world, .Transform))
}
