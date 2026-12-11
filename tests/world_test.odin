package ecs_tests

import "core:mem"
import "core:testing"

import ecs "../ecs"

@(private = "file")
make_world :: proc(world: ^World, allocator := context.allocator) {
	init_test_world(world, allocator)
	ecs.world_register_part(world, .Position, Position)
	ecs.world_register_part(world, .Velocity, Velocity)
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

	// Grow the part sets, their pages and the commands past their first allocation, and
	// change the hierarchy.
	root := ecs.world_spawn(&world)
	for _ in 0 ..< 32 {
		thing := ecs.world_spawn(&world)
		ecs.set(&world, thing, .Position, Position{1, 2})
		ecs.set(&world.system_cmds, thing, .Velocity, Velocity{3, 4})
		ecs.attach(&world.system_cmds, .Transform, thing, root)
	}
	clear(&system_log)
	ecs.world_run_sync(&world)
	apply_system_cmds(&world)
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
	testing.expect_value(t, cap(world.system_cmds.cmds), ecs.COMMANDS_DEFAULT_CAPACITY)
	testing.expect_value(t, cap(world.system_cmds.parts), ecs.COMMANDS_DEFAULT_PARTS_CAPACITY)
	testing.expect(t, world.thing_pool.allocator == context.allocator)
	testing.expect(t, world.part_pool.allocator == context.allocator)

	// A field that is set is kept.
	testing.expect_value(t, world.system_pool.capacity, 8)
}

@(test)
reset_kills_everything_keeps_registrations :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.set(&world, thing, .Position, Position{1, 2})
	ecs.world_reset(&world)

	testing.expect(t, !ecs.world_is_alive(&world, thing))
	testing.expect_value(t, ecs.world_count_alive(&world), 0)
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 0)
	testing.expect(t, ecs.world_is_part_registered(&world, .Position))

	// A reused idx must not inherit the old archetype, which a filtered query would see.
	again := ecs.world_spawn(&world)
	testing.expect_value(t, again.idx, thing.idx)
	ecs.world_set_zero(&world, again, .Tag)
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
	ecs.kill(&world, things[1])
	ecs.kill(&world, things[6])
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

	ecs.set(&world, thing, .Position, Position{})
	ecs.set(&world, thing, .Tag, Tag{})
	testing.expect_value(t, ecs.get_part_kinds(&world, thing), bit_set[Kind]{.Position, .Tag})

	ecs.remove(&world, thing, .Position)
	testing.expect_value(t, ecs.get_part_kinds(&world, thing), bit_set[Kind]{.Tag})

	// Hierarchy membership is not a part kind.
	parent := ecs.spawn(&world)
	ecs.attach(&world, .Transform, thing, parent)
	testing.expect_value(t, ecs.get_part_kinds(&world, thing), bit_set[Kind]{.Tag})
}

@(test)
world_get_part_kinds_is_empty_for_dead_and_stale_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	stale := ecs.spawn(&world)
	ecs.kill(&world, stale)
	testing.expect_value(t, ecs.get_part_kinds(&world, stale), bit_set[Kind]{})

	// The reused slot has parts, the stale thing must not see them.
	reused := ecs.spawn(&world)
	testing.expect_value(t, reused.idx, stale.idx)
	ecs.set(&world, reused, .Position, Position{})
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

	ecs.attach(&world, .Transform, child, parent)
	ecs.attach(&world, .Inside, child, other)
	testing.expect_value(
		t,
		ecs.get_hierarchy_kinds(&world, child),
		bit_set[Kind]{.Transform, .Inside},
	)
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, parent), bit_set[Kind]{.Transform})
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, other), bit_set[Kind]{.Inside})

	// Part kinds are not hierarchy kinds.
	ecs.set(&world, child, .Position, Position{})
	testing.expect_value(
		t,
		ecs.get_hierarchy_kinds(&world, child),
		bit_set[Kind]{.Transform, .Inside},
	)

	// Detaching drops both the child and the root left without children.
	ecs.detach(&world, .Transform, child)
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
	ecs.attach(&world, .Transform, stale, root)
	ecs.kill(&world, stale)
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, stale), bit_set[Kind]{})

	// The reused slot is in the hierarchy, the stale thing must not be.
	reused := ecs.spawn(&world)
	testing.expect_value(t, reused.idx, stale.idx)
	ecs.attach(&world, .Transform, reused, root)
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, reused), bit_set[Kind]{.Transform})
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, stale), bit_set[Kind]{})
	testing.expect_value(t, ecs.get_hierarchy_kinds(&world, ecs.THING_NIL), bit_set[Kind]{})
}

// >---------------------------------------------------------------------- Parts

@(test)
set_now_and_get_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.set(&world, thing, .Position, Position{1, 2})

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
	ecs.set(&world, thing, .Position, Position{1, 2})
	ecs.set(&world, thing, .Tag, Tag{})
	ecs.set(&world, other, .Position, Position{3, 4})

	testing.expect(t, ecs.world_remove(&world, thing, .Position))
	testing.expect(t, !ecs.world_remove(&world, thing, .Position))
	testing.expect(t, !ecs.world_has_part(&world, thing, .Position))
	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))

	// Killing after a remove must not remove the part again, which would hit the other thing's.
	ecs.world_kill(&world, thing)
	testing.expect_value(t, ecs.world_count_parts(&world, .Tag), 0)
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 1)
	expect_part(t, &world, other, .Position, Position{3, 4})
}

@(test)
kill_now_removes_all_parts :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a := ecs.world_spawn(&world)
	b := ecs.world_spawn(&world)
	ecs.set(&world, a, .Position, Position{1, 1})
	ecs.set(&world, a, .Velocity, Velocity{1, 1})
	ecs.set(&world, b, .Position, Position{2, 2})

	testing.expect(t, ecs.world_kill(&world, a))

	testing.expect(t, !ecs.world_is_alive(&world, a))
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
	testing.expect(t, ecs.world_kill(&world, old))
	testing.expect(t, !ecs.world_kill(&world, old))

	// A stale thing must not kill the thing reusing its idx.
	new := ecs.world_spawn(&world)
	ecs.set(&world, new, .Position, Position{1, 2})
	testing.expect(t, !ecs.world_kill(&world, old))
	testing.expect(t, ecs.world_is_alive(&world, new))
	testing.expect(t, ecs.world_has_part(&world, new, .Position))

	testing.expect(t, !ecs.world_kill(&world, ecs.THING_NIL))
}

@(test)
set_zero_now_inserts_and_resets :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	testing.expect(t, ecs.world_set_zero(&world, thing, .Tag))
	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))

	// On an existing part it zeroes the old value.
	ecs.set(&world, thing, .Velocity, Velocity{1, 2})
	testing.expect(t, ecs.world_set_zero(&world, thing, .Velocity))
	expect_part(t, &world, thing, .Velocity, Velocity{})
	testing.expect_value(t, ecs.world_count_parts(&world, .Velocity), 1)

	// Killing removes added parts like any other.
	ecs.world_kill(&world, thing)
	testing.expect_value(t, ecs.world_count_parts(&world, .Tag), 0)
}

@(test)
set_now_adds_or_overwrites :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.set(&world, thing, .Velocity, Velocity{1, 2})
	testing.expect(t, ecs.set(&world, thing, .Velocity, Velocity{3, 4}))
	expect_part(t, &world, thing, .Velocity, Velocity{3, 4})

	// A missing part is added.
	testing.expect(t, ecs.set(&world, thing, .Position, Position{1, 2}))
	expect_part(t, &world, thing, .Position, Position{1, 2})
	testing.expect_value(
		t,
		ecs.world_get_part_kinds(&world, thing),
		bit_set[Kind]{.Position, .Velocity},
	)
}

@(test)
set_now_skips_dead_stale_and_nil_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	old := ecs.world_spawn(&world)
	ecs.set(&world, old, .Position, Position{1, 2})
	ecs.world_kill(&world, old)
	new := ecs.world_spawn(&world)
	testing.expect_value(t, new.idx, old.idx)
	ecs.set(&world, new, .Position, Position{5, 6})

	testing.expect(t, !ecs.set(&world, old, .Position, Position{7, 8}))
	testing.expect(t, !ecs.set(&world, ecs.THING_NIL, .Position, Position{7, 8}))
	testing.expect(t, !ecs.world_set_zero(&world, old, .Tag))
	expect_part(t, &world, new, .Position, Position{5, 6})
	testing.expect_value(t, ecs.world_count_parts(&world, .Position), 1)
	testing.expect_value(t, ecs.world_count_parts(&world, .Tag), 0)
}

// >------------------------------------------------------------------- Commands

@(test)
later_waits_for_apply :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	doomed := ecs.world_spawn(&world)
	ecs.set(&world, doomed, .Position, Position{3, 4})
	ecs.set(&world.system_cmds, thing, .Position, Position{1, 2})
	ecs.commands_set_zero(&world.system_cmds, thing, .Tag)
	ecs.commands_kill(&world.system_cmds, doomed)

	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 3)
	testing.expect(t, !ecs.world_has_part(&world, thing, .Position))
	testing.expect(t, !ecs.world_has_part(&world, thing, .Tag))
	testing.expect(t, ecs.world_is_alive(&world, doomed))

	apply_system_cmds(&world)

	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 0)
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
	ecs.set(&world.system_cmds, thing, .Tag, Tag{})
	apply_system_cmds(&world)

	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))
}

@(test)
remove_later_removes_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.set(&world, thing, .Position, Position{1, 2})
	ecs.set(&world, thing, .Tag, Tag{})

	ecs.commands_remove(&world.system_cmds, thing, .Position)
	testing.expect(t, ecs.world_has_part(&world, thing, .Position))

	apply_system_cmds(&world)
	testing.expect(t, !ecs.world_has_part(&world, thing, .Position))
	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))

	// Removing a missing part is skipped.
	ecs.commands_remove(&world.system_cmds, thing, .Position)
	apply_system_cmds(&world)
	testing.expect(t, ecs.world_has_part(&world, thing, .Tag))
}

@(test)
set_later_overwrites_existing_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.set(&world, thing, .Velocity, Velocity{1, 2})
	ecs.set(&world.system_cmds, thing, .Velocity, Velocity{3, 4})
	expect_part(t, &world, thing, .Velocity, Velocity{1, 2})

	apply_system_cmds(&world)

	expect_part(t, &world, thing, .Velocity, Velocity{3, 4})
	testing.expect_value(t, ecs.world_count_parts(&world, .Velocity), 1)
}

@(test)
set_later_adds_missing_part :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.set(&world, thing, .Tag, Tag{})
	ecs.set(&world.system_cmds, thing, .Position, Position{1, 2})
	apply_system_cmds(&world)

	expect_part(t, &world, thing, .Position, Position{1, 2})
	testing.expect_value(
		t,
		ecs.world_get_part_kinds(&world, thing),
		bit_set[Kind]{.Position, .Tag},
	)
}

@(test)
set_later_after_remove_adds_part_back :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	thing := ecs.world_spawn(&world)
	ecs.set(&world, thing, .Position, Position{1, 2})
	ecs.commands_remove(&world.system_cmds, thing, .Position)
	ecs.set(&world.system_cmds, thing, .Position, Position{3, 4})
	apply_system_cmds(&world)

	expect_part(t, &world, thing, .Position, Position{3, 4})
}

@(test)
set_later_skips_dead_stale_and_nil_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	doomed := ecs.world_spawn(&world)
	ecs.set(&world, doomed, .Position, Position{1, 2})
	ecs.commands_kill(&world.system_cmds, doomed)
	ecs.set(&world.system_cmds, doomed, .Position, Position{3, 4})

	// A stale handle must not write to the thing that reused its idx.
	old := ecs.world_spawn(&world)
	ecs.world_kill(&world, old)
	new := ecs.world_spawn(&world)
	testing.expect_value(t, new.idx, old.idx)
	ecs.set(&world, new, .Position, Position{5, 6})
	ecs.set(&world.system_cmds, old, .Position, Position{7, 8})

	// THING_NIL is never recorded.
	ecs.set(&world.system_cmds, ecs.THING_NIL, .Position, Position{1, 2})
	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 3)

	apply_system_cmds(&world)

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
	ecs.set(&world.system_cmds, a, .Position, Position{1, 2})
	ecs.commands_kill(&world.system_cmds, a)

	// Kill then set: the set is skipped, the thing is dead by then.
	ecs.commands_kill(&world.system_cmds, b)
	ecs.set(&world.system_cmds, b, .Position, Position{3, 4})

	// Set twice: the last one wins.
	c := ecs.world_spawn(&world)
	ecs.set(&world.system_cmds, c, .Position, Position{5, 6})
	ecs.set(&world.system_cmds, c, .Position, Position{7, 8})

	apply_system_cmds(&world)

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
	ecs.world_kill(&world, old)
	new := ecs.world_spawn(&world)

	ecs.set(&world.system_cmds, old, .Position, Position{1, 2})
	ecs.commands_set_zero(&world.system_cmds, old, .Tag)
	ecs.commands_kill(&world.system_cmds, old)

	// THING_NIL is never recorded.
	ecs.set(&world.system_cmds, ecs.THING_NIL, .Position, Position{1, 2})
	ecs.commands_kill(&world.system_cmds, ecs.THING_NIL)
	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 3)

	apply_system_cmds(&world)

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
	ecs.set(&world.system_cmds, thing, .Position, Position{1, 2})
	ecs.world_reset(&world)

	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 0)

	again := ecs.world_spawn(&world)
	apply_system_cmds(&world)
	testing.expect(t, !ecs.world_has_part(&world, again, .Position))
}

@(test)
apply_buffer_applies_and_keeps_buffer :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	a := ecs.world_spawn(&world)
	b := ecs.world_spawn(&world)
	ecs.set(&world, b, .Tag, Tag{})

	ecs.set(&cmds, a, .Position, Position{1, 2})
	ecs.set(&cmds, a, .Velocity)
	ecs.remove(&cmds, b, .Tag)

	ecs.apply(&world, &cmds)

	expect_part(t, &world, a, .Position, Position{1, 2})
	expect_part(t, &world, a, .Velocity, Velocity{})
	testing.expect(t, !ecs.world_has_part(&world, b, .Tag))
	testing.expect_value(t, len(cmds.cmds), 3)
	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 0)
}

@(test)
apply_buffer_replays_into_many_worlds :: proc(t: ^testing.T) {
	first, second: World
	make_world(&first)
	defer ecs.world_destroy(&first)
	make_world(&second)
	defer ecs.world_destroy(&second)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	// Worlds spawned the same way hand out the same things.
	thing := ecs.world_spawn(&first)
	testing.expect_value(t, ecs.world_spawn(&second), thing)

	ecs.set(&cmds, thing, .Position, Position{1, 2})

	ecs.apply(&first, &cmds)
	ecs.apply(&second, &cmds)

	expect_part(t, &first, thing, .Position, Position{1, 2})
	expect_part(t, &second, thing, .Position, Position{1, 2})
}

@(test)
apply_buffer_leaves_own_cmds_pending :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	thing := ecs.world_spawn(&world)
	ecs.commands_set_zero(&world.system_cmds, thing, .Tag)
	ecs.set(&cmds, thing, .Position)

	ecs.apply(&world, &cmds)

	testing.expect(t, ecs.world_has_part(&world, thing, .Position))
	testing.expect(t, !ecs.world_has_part(&world, thing, .Tag))
	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 1)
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

	ecs.world_register_stash(&world, .Time, Time)
	ecs.world_register_stash(&world, .Gravity, f32)
	ecs.world_write_stash(&world, .Time, Time)^ = {1, 2}
	ecs.world_write_stash(&world, .Gravity, f32)^ = 9.81

	ecs.world_reset(&world)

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
	ecs.set(stuff.cmds, system_target, .Tag)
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
	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 1)
	testing.expect(t, !ecs.world_has_part(&world, system_target, .Tag))

	apply_system_cmds(&world)
	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 0)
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
	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 1)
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
collect_iter :: proc(it: ^ecs.Hierarchy_Children_Iter, cmds: []ecs.Thing) -> []ecs.Thing {
	n := 0
	for thing in ecs.iter(it) {
		cmds[n] = thing
		n += 1
	}
	return cmds[:n]
}

@(test)
attach_now_links_live_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	testing.expect(t, ecs.attach(&world, .Transform, b, a))
	testing.expect(t, ecs.attach(&world, .Transform, c, a))

	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), a)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, a), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, a), b)
	testing.expect_value(t, ecs.get_next_sibling(&world, .Transform, b), c)
	testing.expect_value(t, ecs.get_next_sibling(&world, .Transform, c), ecs.THING_NIL)

	cmds: [4]ecs.Thing
	children := ecs.iter_children(&world, .Transform, a)
	expect_things(t, collect_iter(&children, cmds[:]), {b, c})
	roots := ecs.iter_roots(&world, .Transform)
	expect_things(t, collect_iter(&roots, cmds[:]), {a})
}

@(test)
attach_now_dead_thing_returns_false :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.kill(&world, b)

	testing.expect(t, !ecs.attach(&world, .Transform, b, a))
	testing.expect(t, !ecs.attach(&world, .Transform, a, b))
	testing.expect(t, !ecs.attach(&world, .Transform, ecs.THING_NIL, a))
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, a), ecs.THING_NIL)
	testing.expect(t, !ecs.is_dirty(&world, .Transform))
}

@(test)
detach_now_prunes_lonely_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach(&world, .Transform, b, a)
	ecs.attach(&world, .Transform, c, b)

	// b keeps c, so it becomes a root. a has no children left, so it drops out.
	testing.expect(t, ecs.detach(&world, .Transform, b))
	testing.expect(t, !ecs.detach(&world, .Transform, b))
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, b), c)

	cmds: [4]ecs.Thing
	roots := ecs.iter_roots(&world, .Transform)
	expect_things(t, collect_iter(&roots, cmds[:]), {b})

	ecs.kill(&world, a)
	testing.expect(t, !ecs.detach(&world, .Transform, a))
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
	ecs.attach(&world, .Transform, b, a)
	ecs.attach(&world, .Transform, c, b)
	ecs.attach(&world, .Transform, d, c)
	ecs.attach(&world, .Transform, e, c)
	ecs.attach(&world, .Transform, f, b)
	ecs.attach(&world, .Transform, g, a)
	for thing in things do ecs.set(&world, thing, .Velocity, Velocity{})

	testing.expect(t, ecs.kill_tree(&world, .Transform, b))
	ecs.world_rebuild_hierarchy(&world, .Transform)

	for thing in ([]ecs.Thing{b, c, d, e, f}) do testing.expect(t, !ecs.is_alive(&world, thing))
	testing.expect_value(t, ecs.count_alive(&world), 2)
	testing.expect_value(t, ecs.count_parts(&world, .Velocity), 2)
	expect_things(t, ecs.get_hierarchy_order(&world, .Transform), {a, g})

	testing.expect(t, !ecs.kill_tree(&world, .Transform, b))
}

@(test)
kill_tree_now_without_hierarchy_kills_the_thing :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	testing.expect(t, ecs.kill_tree(&world, .Transform, a))

	testing.expect(t, !ecs.is_alive(&world, a))
	testing.expect(t, ecs.is_alive(&world, b))
}

@(test)
rebuild_hierarchy_is_explicit :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c, d := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach(&world, .Transform, b, a)
	ecs.attach(&world, .Transform, c, b)
	ecs.attach(&world, .Transform, d, a)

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
	ecs.attach(&world, .Transform, b, a)
	ecs.world_rebuild_hierarchy(&world, .Transform)
	ecs.kill(&world, b)

	// The links are current right away.
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	cmds: [4]ecs.Thing
	children := ecs.iter_children(&world, .Transform, b)
	testing.expect_value(t, len(collect_iter(&children, cmds[:])), 0)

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
	ecs.kill(&world, b)

	// e reuses the slot of b with a newer gen and is linked, so b must never reach the pool.
	e, x := ecs.spawn(&world), ecs.spawn(&world)
	testing.expect_value(t, e.idx, b.idx)
	ecs.attach(&world, .Transform, x, e)
	ecs.attach(&world, .Transform, e, a)
	ecs.world_rebuild_hierarchy(&world, .Transform)

	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_next_sibling(&world, .Transform, b), ecs.THING_NIL)
	testing.expect(t, ecs.get_subtree(&world, .Transform, b) == nil)
	testing.expect(t, !ecs.is_ancestor(&world, .Transform, b, x))
	testing.expect(t, !ecs.is_ancestor(&world, .Transform, a, b))
	testing.expect(t, !ecs.detach(&world, .Transform, b))
	testing.expect(t, !ecs.attach(&world, .Transform, b, a))
	testing.expect(t, !ecs.kill_tree(&world, .Transform, b))

	cmds: [4]ecs.Thing
	children := ecs.iter_children(&world, .Transform, b)
	testing.expect_value(t, len(collect_iter(&children, cmds[:])), 0)

	ecs.attach(&world.system_cmds, .Transform, b, a)
	ecs.detach(&world.system_cmds, .Transform, b)
	ecs.kill_tree(&world.system_cmds, .Transform, b)
	apply_system_cmds(&world)

	testing.expect(t, ecs.is_alive(&world, e))
	testing.expect_value(t, ecs.get_parent(&world, .Transform, e), a)
}

@(test)
hierarchy_later_cmds_wait_for_apply :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c, d := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach(&world.system_cmds, .Transform, b, a)
	ecs.attach(&world.system_cmds, .Transform, c, b)
	ecs.attach(&world.system_cmds, .Transform, d, a)
	ecs.detach(&world.system_cmds, .Transform, d)
	ecs.attach(&world.system_cmds, .Transform, ecs.THING_NIL, a)
	ecs.attach(&world.system_cmds, .Transform, a, ecs.THING_NIL)
	ecs.detach(&world.system_cmds, .Transform, ecs.THING_NIL)
	ecs.kill_tree(&world.system_cmds, .Transform, ecs.THING_NIL)

	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 4)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)

	apply_system_cmds(&world)

	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), a)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, c), b)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, d), ecs.THING_NIL)

	// The tree is collected on apply, so a child attached after recording is killed too.
	ecs.kill_tree(&world.system_cmds, .Transform, b)
	ecs.attach(&world, .Transform, d, c)
	apply_system_cmds(&world)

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
	ecs.attach(&world.system_cmds, .Transform, a, b)
	ecs.attach(&world.system_cmds, .Transform, b, a)
	ecs.attach(&world.system_cmds, .Transform, c, a)
	ecs.attach(&world.system_cmds, .Transform, a, c)
	apply_system_cmds(&world)

	testing.expect_value(t, ecs.get_parent(&world, .Transform, a), b)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, c), a)

	ecs.attach(&world.system_cmds, .Transform, c, b)
	ecs.detach(&world.system_cmds, .Transform, a)
	ecs.kill(&world, c)
	ecs.kill(&world, a)
	apply_system_cmds(&world)

	testing.expect_value(t, ecs.get_first_child(&world, .Transform, b), ecs.THING_NIL)
}

@(test)
reset_clears_hierarchy :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach(&world, .Transform, b, a)
	ecs.world_rebuild_hierarchy(&world, .Transform)
	ecs.world_reset(&world)

	testing.expect_value(t, len(ecs.get_hierarchy_order(&world, .Transform)), 0)
	testing.expect(t, !ecs.is_dirty(&world, .Transform))

	// Same slots and gens as before the reset, but nothing is linked.
	c, d := ecs.spawn(&world), ecs.spawn(&world)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, c), ecs.THING_NIL)
	testing.expect(t, ecs.attach(&world, .Transform, c, d))
}

@(test)
hierarchies_of_different_kinds_are_independent :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)
	ecs.world_register_hierarchy(&world, .Inside)

	a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach(&world, .Transform, b, a)
	ecs.attach(&world, .Inside, a, b)
	ecs.attach(&world, .Inside, c, b)

	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), a)
	testing.expect_value(t, ecs.get_parent(&world, .Inside, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_parent(&world, .Inside, a), b)
	testing.expect_value(t, ecs.get_parent(&world, .Transform, c), ecs.THING_NIL)

	// Each hierarchy has its own dirty flag.
	ecs.world_rebuild_hierarchy(&world, .Transform)
	ecs.detach(&world, .Transform, b)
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
	ecs.attach(&world, .Transform, b, a)
	ecs.attach(&world, .Transform, c, b)
	ecs.attach(&world, .Inside, d, b)
	ecs.attach(&world, .Inside, a, d)

	ecs.kill(&world, b)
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
	ecs.attach(&world, .Transform, b, a)
	ecs.attach(&world, .Inside, c, a)
	ecs.attach(&world, .Inside, d, c)

	ecs.kill_tree(&world, .Transform, a)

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
	ecs.attach(stuff, .Transform, hierarchy_things[1], hierarchy_things[0])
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

	ecs.attach(stuff, .Transform, b, a)
	ecs.attach(stuff.cmds, .Transform, c, a)
	ecs.attach(stuff, .Transform, d, b)
	ecs.detach(stuff, .Transform, d)
	ecs.detach(stuff.cmds, .Transform, b)
	ecs.kill_tree(stuff.cmds, .Transform, c)
	ecs.kill_tree(stuff, .Transform, ecs.spawn(stuff))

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
	ecs.attach(&world, .Transform, c, b)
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
	testing.expect_value(t, ecs.commands_count(&world.system_cmds), 3)
	apply_system_cmds(&world)
	testing.expect(t, !ecs.is_alive(&world, c))
	testing.expect_value(t, ecs.get_parent(&world, .Transform, b), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_first_child(&world, .Transform, a), ecs.THING_NIL)
}

// >-------------------------------------------------------------------- Asserts

@(test)
apply_wrong_type_of_same_size_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	thing := ecs.world_spawn(&world)
	cmds: Commands
	ecs.commands_init(&cmds, allocator = allocator)
	ecs.set(&cmds, thing, .Target, Velocity{1, 2})

	testing.expect_assert_message(t, "Command value is a Velocity, not the registered Position.")
	ecs.apply(&world, &cmds)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
apply_wrong_stash_type_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	cmds: Commands
	ecs.commands_init(&cmds, allocator = allocator)
	ecs.world_register_stash(&world, .Gravity, f32)
	ecs.set_stash(&cmds, .Gravity, i32(10))

	testing.expect_assert_message(t, "Command value is a i32, not the registered f32.")
	ecs.apply(&world, &cmds)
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
	ecs.world_kill(&world, thing)

	// Asserts before checking liveness, so a dead thing doesn't hide the misuse.
	testing.expect_assert_message(t, "Hierarchy kind Inside is not registered.")
	ecs.get_parent(&world, .Inside, thing)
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
	cmds: Commands
	ecs.commands_init(&cmds, allocator = allocator)
	ecs.detach(&cmds, .Inside, thing)

	testing.expect_assert_message(t, "Hierarchy kind Inside is not registered.")
	ecs.apply(&world, &cmds)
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
	cmds: Commands
	ecs.commands_init(&cmds, allocator = allocator)
	ecs.set(&cmds, thing, .Position, u8(7))

	testing.expect_assert_message(
		t,
		"Command value of 1 bytes does not match the registered Position.",
	)
	ecs.apply(&world, &cmds)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
apply_unregistered_part_kind_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	world: World
	make_world(&world, allocator)
	thing := ecs.world_spawn(&world)
	cmds: Commands
	ecs.commands_init(&cmds, allocator = allocator)
	ecs.set(&cmds, thing, .Health, Health{})

	testing.expect_assert_message(t, "Part kind Health is not registered.")
	ecs.apply(&world, &cmds)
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
	ecs.attach(&world, .Transform, b, a)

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
	ecs.attach(&world, .Transform, b, a)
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
	ecs.set(&world, thing, .Position, Position{1, 2})
	testing.expect(t, ecs.is_dirty(&world, .Position))
	ecs.world_clear_dirty(&world, .Position)
	testing.expect(t, !ecs.is_dirty(&world, .Position))

	// Stash: its flag.
	testing.expect(t, !ecs.is_dirty(&world, .Time))
	ecs.dirty(&world, .Time)
	testing.expect(t, ecs.is_dirty(&world, .Time))

	// Hierarchy: changed since the rebuild, no register_dirty needed.
	testing.expect(t, !ecs.is_dirty(&world, .Transform))
	ecs.attach(&world, .Transform, ecs.spawn(&world), thing)
	testing.expect(t, ecs.is_dirty(&world, .Transform))
	ecs.world_rebuild_hierarchy(&world, .Transform)
	testing.expect(t, !ecs.is_dirty(&world, .Transform))
}
