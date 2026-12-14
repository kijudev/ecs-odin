package ecs_tests

import "core:testing"

import ecs "../ecs"

History :: ecs.History(Kind)

@(private = "file")
make_world :: proc(world: ^World, history: ^History, max_steps := 0) {
	init_test_world(world)
	ecs.world_register_part(world, .Position, Position)
	ecs.world_register_part(world, .Tag, Tag)
	ecs.world_register_stash(world, .Time, Time)
	ecs.world_register_hierarchy(world, .Transform)
	ecs.history_init(history, max_steps)
}

@(private = "file")
destroy_world :: proc(world: ^World, history: ^History) {
	ecs.history_destroy(history)
	ecs.world_destroy(world)
}

@(private = "file")
children :: proc(world: ^World, parent: ecs.Thing) -> [dynamic; 8]ecs.Thing {
	out: [dynamic; 8]ecs.Thing
	it := ecs.iter_children(world, .Transform, parent)
	for thing in ecs.iter(&it) do append(&out, thing)
	return out
}

@(private = "file")
roots :: proc(world: ^World) -> [dynamic; 8]ecs.Thing {
	out: [dynamic; 8]ecs.Thing
	it := ecs.iter_roots(world, .Transform)
	for thing in ecs.iter(&it) do append(&out, thing)
	return out
}

@(private = "file")
count_held :: proc(world: ^World) -> int {
	return ecs.thing_pool_count_held(&world.thing_pool)
}

// >---------------------------------------------------------------------- Steps

@(test)
history_undo_redo_parts :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	thing := ecs.spawn(&world)
	testing.expect(t, ecs.set_part(&world, thing, .Position, Position{1, 2}, &history))
	ecs.commit(&history, &world, "step")
	ecs.set_part(&world, thing, .Position, Position{3, 4}, &history)
	ecs.commit(&history, &world, "step")
	testing.expect(t, ecs.remove_part(&world, thing, .Position, &history))
	ecs.commit(&history, &world, "step")
	ecs.set_part(&world, thing, .Tag, &history)
	ecs.commit(&history, &world, "step")
	testing.expect_value(t, ecs.history_count_undo(&history), 4)

	testing.expect(t, ecs.undo(&history, &world))
	testing.expect(t, !ecs.has_part(&world, thing, .Tag))
	testing.expect(t, ecs.undo(&history, &world))
	expect_part(t, &world, thing, .Position, Position{3, 4})
	testing.expect(t, ecs.undo(&history, &world))
	expect_part(t, &world, thing, .Position, Position{1, 2})
	testing.expect(t, ecs.undo(&history, &world))
	testing.expect(t, !ecs.has_part(&world, thing, .Position))
	testing.expect(t, !ecs.undo(&history, &world))
	testing.expect_value(t, ecs.history_count_redo(&history), 4)

	for _ in 0 ..< 4 do testing.expect(t, ecs.redo(&history, &world))
	testing.expect(t, !ecs.redo(&history, &world))
	testing.expect(t, !ecs.has_part(&world, thing, .Position))
	testing.expect(t, ecs.has_part(&world, thing, .Tag))
}

@(test)
history_commit_groups_changes :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.set_part(&world, a, .Position, Position{1, 1}, &history)
	ecs.set_part(&world, b, .Position, Position{2, 2}, &history)
	ecs.commit(&history, &world, "place")
	ecs.commit(&history, &world, "empty") // nothing logged, no step
	testing.expect_value(t, ecs.history_count_undo(&history), 1)
	testing.expect_value(t, history.steps[0].label, "place")

	ecs.undo(&history, &world)
	testing.expect(t, !ecs.has_part(&world, a, .Position))
	testing.expect(t, !ecs.has_part(&world, b, .Position))

	// A failed change logs nothing.
	ecs.kill(&world, b)
	testing.expect(t, !ecs.set_part(&world, b, .Position, Position{}, &history))
	testing.expect(t, !ecs.remove_part(&world, a, .Position, &history))
	ecs.commit(&history, &world, "step")
	testing.expect_value(t, ecs.history_count_redo(&history), 1)
}

@(test)
history_labels_and_jump :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history, max_steps = 3)
	defer destroy_world(&world, &history)

	thing := ecs.spawn(&world)
	ecs.set_part(&world, thing, .Position, Position{1, 1}, &history)
	ecs.commit(&history, &world, "first")
	ecs.set_part(&world, thing, .Position, Position{2, 2}, &history)
	ecs.commit(&history, &world, "second")
	ecs.set_part(&world, thing, .Position, Position{3, 3}, &history)
	ecs.commit(&history, &world, "third")

	testing.expect_value(t, ecs.history_label(&history, 0), "first")
	testing.expect_value(t, ecs.history_label(&history, 1), "second")
	testing.expect_value(t, ecs.history_label(&history, 2), "third")

	ecs.jump(&history, &world, 1)
	testing.expect_value(t, ecs.history_count_undo(&history), 1)
	expect_part(t, &world, thing, .Position, Position{1, 1})

	ecs.jump(&history, &world, 0)
	testing.expect(t, !ecs.has_part(&world, thing, .Position))

	ecs.jump(&history, &world, 3)
	testing.expect_value(t, ecs.history_count_redo(&history), 0)
	expect_part(t, &world, thing, .Position, Position{3, 3})

	ecs.jump(&history, &world, 2)
	expect_part(t, &world, thing, .Position, Position{2, 2})
	ecs.jump(&history, &world, 2) // already there
	expect_part(t, &world, thing, .Position, Position{2, 2})

	// Labels stay put across undo and shift when max_steps drops the oldest.
	testing.expect_value(t, ecs.history_label(&history, 2), "third")
	ecs.jump(&history, &world, 3)
	ecs.set_part(&world, thing, .Position, Position{4, 4}, &history)
	ecs.commit(&history, &world, "fourth")
	testing.expect_value(t, ecs.history_label(&history, 0), "second")
	testing.expect_value(t, ecs.history_label(&history, 2), "fourth")
}

@(test)
history_spawn_and_kill :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	thing := ecs.spawn(&world, &history)
	ecs.set_part(&world, thing, .Position, Position{1, 2}, &history)
	ecs.commit(&history, &world, "step")
	testing.expect(t, ecs.kill(&world, thing, &history))
	ecs.commit(&history, &world, "step")
	testing.expect(t, !ecs.is_alive(&world, thing))
	testing.expect_value(t, count_held(&world), 1)

	// Undo brings back the same thing, redo kills it again.
	ecs.undo(&history, &world)
	testing.expect(t, ecs.is_alive(&world, thing))
	expect_part(t, &world, thing, .Position, Position{1, 2})
	testing.expect_value(t, count_held(&world), 0)

	ecs.undo(&history, &world)
	testing.expect(t, !ecs.is_alive(&world, thing))
	testing.expect_value(t, count_held(&world), 1)

	// Churn in between can't take the held slot.
	other := ecs.spawn(&world)
	testing.expect(t, other.idx != thing.idx)

	ecs.redo(&history, &world)
	ecs.redo(&history, &world)
	testing.expect(t, !ecs.is_alive(&world, thing))
	testing.expect_value(t, ecs.count_parts(&world, .Position), 0)
}

@(test)
history_new_change_drops_redo :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	other := ecs.spawn(&world)
	ecs.spawn(&world, &history)
	ecs.commit(&history, &world, "step")
	ecs.undo(&history, &world)
	testing.expect_value(t, count_held(&world), 1)

	ecs.set_part(&world, other, .Tag, &history)
	testing.expect_value(t, ecs.history_count_redo(&history), 0)
	testing.expect_value(t, count_held(&world), 0)
}

@(test)
history_max_steps_drops_oldest :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history, max_steps = 2)
	defer destroy_world(&world, &history)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.kill(&world, a, &history)
	ecs.commit(&history, &world, "step")
	ecs.set_part(&world, b, .Position, Position{1, 1}, &history)
	ecs.commit(&history, &world, "step")
	ecs.set_part(&world, b, .Position, Position{2, 2}, &history)
	ecs.commit(&history, &world, "step")

	// The kill step is gone and its thing released.
	testing.expect_value(t, ecs.history_count_undo(&history), 2)
	testing.expect_value(t, count_held(&world), 0)

	// The values kept their place after the shift.
	ecs.undo(&history, &world)
	expect_part(t, &world, b, .Position, Position{1, 1})
	ecs.undo(&history, &world)
	testing.expect(t, !ecs.has_part(&world, b, .Position))
	testing.expect(t, !ecs.undo(&history, &world))
}

@(test)
history_reset_releases_held :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.kill(&world, a, &history)
	ecs.commit(&history, &world, "step")
	ecs.kill(&world, b, &history)
	testing.expect_value(t, count_held(&world), 2)

	ecs.history_reset(&history, &world)
	testing.expect_value(t, count_held(&world), 0)
	testing.expect_value(t, ecs.history_count_undo(&history), 0)
	testing.expect_value(t, len(history.logs), 0)
}

// >-------------------------------------------------------------------- Stashes

@(test)
history_stash_undo_redo :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)
	ecs.world_register_dirty(&world, .Time)

	ecs.set_stash(&world, .Time, Time{delta = 1}, &history)
	ecs.commit(&history, &world, "step")
	ecs.world_clear_dirty(&world, .Time)

	ecs.undo(&history, &world)
	testing.expect_value(t, ecs.get_stash(&world, .Time, Time), Time{})
	testing.expect(t, ecs.is_dirty(&world, .Time))

	ecs.redo(&history, &world)
	testing.expect_value(t, ecs.get_stash(&world, .Time, Time), Time{delta = 1})
}

// >--------------------------------------------------------------------- Fusing

@(test)
history_fuses_part_changes :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	thing := ecs.spawn(&world)
	for i in 0 ..< 100 do ecs.set_part(&world, thing, .Position, Position{f32(i), 0}, &history)
	ecs.commit(&history, &world, "drag")
	testing.expect_value(t, len(history.logs), 1)
	testing.expect_value(t, len(history.bytes), size_of(Position))

	for i in 0 ..< 100 do ecs.set_part(&world, thing, .Position, Position{0, f32(i)}, &history)
	ecs.commit(&history, &world, "drag")
	testing.expect_value(t, len(history.logs), 2)
	testing.expect_value(t, len(history.bytes), 3 * size_of(Position))

	ecs.undo(&history, &world)
	expect_part(t, &world, thing, .Position, Position{99, 0})
	ecs.undo(&history, &world)
	testing.expect(t, !ecs.has_part(&world, thing, .Position))
	ecs.redo(&history, &world)
	ecs.redo(&history, &world)
	expect_part(t, &world, thing, .Position, Position{0, 99})
}

@(test)
history_fuses_remove_and_set :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	thing := ecs.spawn(&world)
	ecs.set_part(&world, thing, .Position, Position{1, 1}, &history)
	ecs.commit(&history, &world, "set")

	ecs.set_part(&world, thing, .Position, Position{2, 2}, &history)
	ecs.remove_part(&world, thing, .Position, &history)
	ecs.set_part(&world, thing, .Position, Position{3, 3}, &history)
	ecs.commit(&history, &world, "edit")
	testing.expect_value(t, len(history.logs), 2)
	testing.expect_value(t, len(history.bytes), 3 * size_of(Position))

	ecs.undo(&history, &world)
	expect_part(t, &world, thing, .Position, Position{1, 1})
	ecs.redo(&history, &world)
	expect_part(t, &world, thing, .Position, Position{3, 3})
}

@(test)
history_fuses_stash_changes :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	for i in 1 ..= 3 do ecs.set_stash(&world, .Time, Time{delta = f32(i)}, &history)
	ecs.commit(&history, &world, "tick")
	testing.expect_value(t, len(history.logs), 1)

	ecs.undo(&history, &world)
	testing.expect_value(t, ecs.get_stash(&world, .Time, Time), Time{})
	ecs.redo(&history, &world)
	testing.expect_value(t, ecs.get_stash(&world, .Time, Time), Time{delta = 3})
}

@(test)
history_fuse_drops_noops :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	thing := ecs.spawn(&world)
	ecs.set_part(&world, thing, .Position, Position{1, 1}, &history)
	ecs.commit(&history, &world, "set")
	bytes := len(history.bytes)

	ecs.set_part(&world, thing, .Position, Position{2, 2}, &history)
	ecs.set_part(&world, thing, .Position, Position{1, 1}, &history)
	ecs.set_part(&world, thing, .Tag, &history)
	ecs.remove_part(&world, thing, .Tag, &history)
	ecs.commit(&history, &world, "back")
	testing.expect_value(t, ecs.history_count_undo(&history), 1)
	testing.expect_value(t, len(history.logs), 1)
	testing.expect_value(t, len(history.bytes), bytes)

	// A no-op dropped next to a real change leaves the change.
	ecs.set_part(&world, thing, .Tag, &history)
	ecs.set_part(&world, thing, .Position, Position{2, 2}, &history)
	ecs.remove_part(&world, thing, .Tag, &history)
	ecs.commit(&history, &world, "move")
	testing.expect_value(t, len(history.logs), 2)

	ecs.undo(&history, &world)
	expect_part(t, &world, thing, .Position, Position{1, 1})
	testing.expect(t, !ecs.has_part(&world, thing, .Tag))
}

@(test)
history_fuse_then_kill :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	thing := ecs.spawn(&world)
	ecs.set_part(&world, thing, .Position, Position{1, 1}, &history)
	ecs.commit(&history, &world, "set")

	ecs.set_part(&world, thing, .Position, Position{2, 2}, &history)
	ecs.kill(&world, thing, &history)
	ecs.commit(&history, &world, "kill")

	ecs.undo(&history, &world)
	testing.expect(t, ecs.is_alive(&world, thing))
	expect_part(t, &world, thing, .Position, Position{1, 1})
	ecs.redo(&history, &world)
	testing.expect(t, !ecs.is_alive(&world, thing))
}

// >---------------------------------------------------------------- Hierarchies

@(test)
history_detach_keeps_sibling_order :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	p, a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	for child in ([]ecs.Thing{a, b, c}) do ecs.attach(&world, .Transform, child, p)

	testing.expect(t, ecs.detach(&world, .Transform, b, &history))
	ecs.commit(&history, &world, "step")
	kids := children(&world, p)
	expect_things(t, kids[:], {a, c})

	ecs.undo(&history, &world)
	kids = children(&world, p)
	expect_things(t, kids[:], {a, b, c})

	ecs.redo(&history, &world)
	kids = children(&world, p)
	expect_things(t, kids[:], {a, c})
}

@(test)
history_attach_restores_pruned_root :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	r1, r2, r3 := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	x, y1, y3 := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach(&world, .Transform, y1, r1)
	ecs.attach(&world, .Transform, x, r2)
	ecs.attach(&world, .Transform, y3, r3)

	// Moving r2's only child drops r2 out of the hierarchy.
	ecs.attach(&world, .Transform, x, r1, &history)
	ecs.commit(&history, &world, "step")
	top := roots(&world)
	expect_things(t, top[:], {r1, r3})

	ecs.undo(&history, &world)
	top = roots(&world)
	expect_things(t, top[:], {r1, r2, r3})
	kids := children(&world, r1)
	expect_things(t, kids[:], {y1})
	kids = children(&world, r2)
	expect_things(t, kids[:], {x})
}

@(test)
history_kill_restores_links :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	a, b, c, d, e :=
		ecs.spawn(&world),
		ecs.spawn(&world),
		ecs.spawn(&world),
		ecs.spawn(&world),
		ecs.spawn(&world)
	ecs.attach(&world, .Transform, b, a)
	ecs.attach(&world, .Transform, c, a)
	ecs.attach(&world, .Transform, d, b)
	ecs.attach(&world, .Transform, e, b)
	ecs.set_part(&world, b, .Position, Position{1, 2})

	ecs.kill(&world, b, &history)
	ecs.commit(&history, &world, "step")
	top := roots(&world)
	expect_things(t, top[:], {a}) // d and e are leaves, so they dropped out

	ecs.undo(&history, &world)
	top = roots(&world)
	expect_things(t, top[:], {a})
	kids := children(&world, a)
	expect_things(t, kids[:], {b, c})
	kids = children(&world, b)
	expect_things(t, kids[:], {d, e})
	expect_part(t, &world, b, .Position, Position{1, 2})

	ecs.redo(&history, &world)
	testing.expect(t, !ecs.is_alive(&world, b))
	kids = children(&world, a)
	expect_things(t, kids[:], {c})
}

@(test)
history_kill_tree_restores_subtree :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)

	r, a, b, c := ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world), ecs.spawn(&world)
	ecs.attach(&world, .Transform, a, r)
	ecs.attach(&world, .Transform, b, a)
	ecs.attach(&world, .Transform, c, a)

	testing.expect(t, ecs.kill_tree(&world, .Transform, a, &history))
	ecs.commit(&history, &world, "step")
	testing.expect_value(t, ecs.count_alive(&world), 1)

	ecs.undo(&history, &world)
	testing.expect_value(t, ecs.count_alive(&world), 4)
	kids := children(&world, r)
	expect_things(t, kids[:], {a})
	kids = children(&world, a)
	expect_things(t, kids[:], {b, c})
}

// >------------------------------------------------------------------- Commands

@(test)
history_logs_applied_commands :: proc(t: ^testing.T) {
	world: World
	history: History
	make_world(&world, &history)
	defer destroy_world(&world, &history)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	a, b := ecs.spawn(&world), ecs.spawn(&world)
	ecs.set_part(&cmds, a, .Position, Position{1, 2})
	ecs.attach(&cmds, .Transform, a, b)
	ecs.set_stash(&cmds, .Time, Time{delta = 1})
	ecs.kill(&cmds, b)

	ecs.apply(&world, &cmds, &history)
	ecs.commit(&history, &world, "step")
	testing.expect(t, !ecs.is_alive(&world, b))

	ecs.undo(&history, &world)
	testing.expect(t, ecs.is_alive(&world, b))
	testing.expect(t, !ecs.has_part(&world, a, .Position))
	testing.expect_value(t, ecs.get_parent(&world, .Transform, a), ecs.THING_NIL)
	testing.expect_value(t, ecs.get_stash(&world, .Time, Time), Time{})
}

// >-------------------------------------------------------------------- Systems

// The thing the history systems below work on.
@(private = "file", thread_local)
history_target: ecs.Thing

@(private = "file")
move_system :: proc(stuff: Stuff) {
	history := ecs.write_stash(stuff, .Undo, History)
	ecs.set_part(stuff, history_target, .Position, Position{5, 5}, history)
	ecs.set_part(ecs.write_stash(stuff, .Cmds, Commands), history_target, .Tag)
}

@(private = "file")
flush_with_history :: proc(stuff: Stuff) {
	cmds := ecs.write_stash(stuff, .Cmds, Commands)
	history := ecs.write_stash(stuff, .Undo, History)
	ecs.apply(stuff.world, cmds, history)
	ecs.commands_reset(cmds)
	ecs.commit(history, stuff.world, "step")
}

@(test)
history_logs_from_systems :: proc(t: ^testing.T) {
	world: World
	unused: History
	make_world(&world, &unused)
	defer destroy_world(&world, &unused)
	register_cmds_stash(&world)
	defer destroy_cmds_stash(&world)
	ecs.world_register_stash(&world, .Undo, History)
	history := ecs.write_stash(&world, .Undo, History)
	ecs.history_init(history)
	defer ecs.history_destroy(history)

	history_target = ecs.spawn(&world)
	ecs.world_schedule(&world, move_system, "move", {}, {.Position, .Cmds, .Undo})
	ecs.world_schedule_exclusive(&world, flush_with_history, "flush")
	ecs.world_run_sync(&world)

	// The direct set and the applied one land in the same step.
	testing.expect_value(t, ecs.history_count_undo(history), 1)
	ecs.undo(history, &world)
	testing.expect(t, !ecs.has_part(&world, history_target, .Position))
	testing.expect(t, !ecs.has_part(&world, history_target, .Tag))
}

// >-------------------------------------------------------------------- Asserts

@(private = "file")
undeclared_history_system :: proc(stuff: Stuff) {
	history := ecs.write_stash(stuff, .Undo, History)
	ecs.set_part(stuff, history_target, .Position, Position{}, history)
}

@(test)
history_stuff_set_undeclared_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()
	world: World
	init_test_world(&world, allocator)
	ecs.world_register_part(&world, .Position, Position)
	ecs.world_register_stash(&world, .Undo, History)
	ecs.history_init(ecs.write_stash(&world, .Undo, History), allocator = allocator)
	history_target = ecs.spawn(&world)
	ecs.world_schedule(&world, undeclared_history_system, "sys", {}, {.Undo})

	testing.expect_assert_message(t, "System sys writes Position without declaring it in writes.")
	ecs.world_run_sync(&world)
	testing.fail_now(t, "The call did not assert.")
}


@(test)
history_undo_uncommitted_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()
	world: World
	history: History
	init_test_world(&world, allocator)
	ecs.world_register_part(&world, .Tag, Tag)
	ecs.history_init(&history, allocator = allocator)
	ecs.set_part(&world, ecs.spawn(&world), .Tag, &history)

	testing.expect_assert_message(
		t,
		"History has changes that are not committed, call commit first.",
	)
	ecs.undo(&history, &world)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
history_undo_spawn_with_unlogged_parts_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()
	world: World
	history: History
	init_test_world(&world, allocator)
	ecs.world_register_part(&world, .Tag, Tag)
	ecs.history_init(&history, allocator = allocator)
	thing := ecs.spawn(&world, &history)
	ecs.commit(&history, &world, "step")
	ecs.set_part(&world, thing, .Tag)

	testing.expect_assert_message(
		t,
		"Cannot undo spawning thing 1, it has parts or links the history didn't log.",
	)
	ecs.undo(&history, &world)
	testing.fail_now(t, "The call did not assert.")
}
