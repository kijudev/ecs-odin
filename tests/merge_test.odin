package ecs_tests

import "core:testing"

import ecs "../ecs"

@(private = "file")
Aim :: struct {
	at: [2]Maybe(ecs.Thing),
}

@(private = "file")
make_world :: proc(world: ^World, allocator := context.allocator) {
	init_test_world(world, allocator)
	ecs.world_register_part(world, .Position, Position)
	ecs.world_register_part(world, .Health, Health)
	ecs.world_register_part(world, .Tag, Tag)
	ecs.world_register_hierarchy(world, .Transform)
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

// >---------------------------------------------------------------------- Merge

@(test)
merge_copies_things_and_parts :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)

	kept := ecs.spawn(&dst)
	ecs.set_part(&dst, kept, .Health, Health{7})

	a := ecs.spawn(&src)
	dead := ecs.spawn(&src)
	b := ecs.spawn(&src)
	ecs.set_part(&src, a, .Position, Position{1, 2})
	ecs.set_part(&src, a, .Tag, Tag{})
	ecs.set_part(&src, b, .Health, Health{3})
	ecs.set_part(&src, b, .Position, Position{5, 6})
	ecs.kill(&src, dead)

	remap: [8]ecs.Thing
	remap[dead.idx] = kept
	testing.expect(t, ecs.merge(&dst, &src, remap[:]))

	testing.expect_value(t, ecs.count_alive(&dst), 3)
	testing.expect_value(t, remap[dead.idx], ecs.THING_NIL)
	testing.expect(t, ecs.is_alive(&dst, remap[a.idx]))
	testing.expect(t, ecs.is_alive(&dst, remap[b.idx]))
	testing.expect(t, remap[a.idx] != remap[b.idx])
	testing.expect(t, remap[a.idx] != kept && remap[b.idx] != kept)

	testing.expect_value(t, ecs.get_part_kinds(&dst, remap[a.idx]), bit_set[Kind]{.Position, .Tag})
	testing.expect_value(t, ecs.get_part_kinds(&dst, remap[b.idx]), bit_set[Kind]{.Health, .Position})
	expect_part(t, &dst, remap[a.idx], .Position, Position{1, 2})
	expect_part(t, &dst, remap[b.idx], .Position, Position{5, 6})
	expect_part(t, &dst, remap[b.idx], .Health, Health{3})
	expect_part(t, &dst, kept, .Health, Health{7})
}

@(test)
merge_twice_makes_two_instances :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)

	parent := ecs.spawn(&src)
	child := ecs.spawn(&src)
	ecs.set_part(&src, child, .Position, Position{1, 2})
	ecs.attach(&src, .Transform, child, parent)

	first, second: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, first[:]))
	testing.expect(t, ecs.merge(&dst, &src, second[:]))

	testing.expect_value(t, ecs.count_alive(&src), 2)
	testing.expect_value(t, ecs.count_parts(&src, .Position), 1)
	expect_part(t, &src, child, .Position, Position{1, 2})
	testing.expect_value(t, ecs.get_parent(&src, .Transform, child), parent)

	testing.expect_value(t, ecs.count_alive(&dst), 4)
	testing.expect(t, first[child.idx] != second[child.idx])
	expect_part(t, &dst, first[child.idx], .Position, Position{1, 2})
	expect_part(t, &dst, second[child.idx], .Position, Position{1, 2})
	testing.expect_value(t, ecs.get_parent(&dst, .Transform, first[child.idx]), first[parent.idx])
	testing.expect_value(t, ecs.get_parent(&dst, .Transform, second[child.idx]), second[parent.idx])
}

@(test)
merge_keeps_hierarchy_shape :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)

	old_root := ecs.spawn(&dst)
	old_child := ecs.spawn(&dst)
	ecs.attach(&dst, .Transform, old_child, old_root)

	// Spawned out of tree order, so slot order can't stand in for sibling order.
	lone := ecs.spawn(&src)
	c2 := ecs.spawn(&src)
	r2 := ecs.spawn(&src)
	gc := ecs.spawn(&src)
	c1 := ecs.spawn(&src)
	r1 := ecs.spawn(&src)
	c3 := ecs.spawn(&src)
	ecs.attach(&src, .Transform, c1, r1)
	ecs.attach(&src, .Transform, c2, r1)
	ecs.attach(&src, .Transform, c3, r1)
	ecs.attach(&src, .Transform, gc, c2)
	ecs.attach(&src, .Transform, r2, r1)
	ecs.detach(&src, .Transform, r2)
	ecs.attach(&src, .Transform, c3, r2)

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:]))

	got_roots := roots(&dst)
	expect_things(t, got_roots[:], {old_root, remap[r1.idx], remap[r2.idx]})
	of_old := children(&dst, old_root)
	expect_things(t, of_old[:], {old_child})
	of_r1 := children(&dst, remap[r1.idx])
	expect_things(t, of_r1[:], {remap[c1.idx], remap[c2.idx]})
	of_c2 := children(&dst, remap[c2.idx])
	expect_things(t, of_c2[:], {remap[gc.idx]})
	of_r2 := children(&dst, remap[r2.idx])
	expect_things(t, of_r2[:], {remap[c3.idx]})
	testing.expect_value(t, ecs.get_hierarchy_kinds(&dst, remap[lone.idx]), bit_set[Kind]{})
}

@(test)
merge_without_room_changes_nothing :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)

	for _ in 0 ..< ecs.THING_POOL_MIN_CAPACITY - 2 do ecs.spawn(&dst)
	a := ecs.spawn(&src)
	b := ecs.spawn(&src)
	ecs.set_part(&src, a, .Position, Position{1, 2})
	ecs.attach(&src, .Transform, b, a)

	remap: [8]ecs.Thing
	testing.expect(t, !ecs.merge(&dst, &src, remap[:]))
	testing.expect_value(t, ecs.count_alive(&dst), ecs.THING_POOL_MIN_CAPACITY - 2)
	testing.expect_value(t, ecs.count_parts(&dst, .Position), 0)
	testing.expect_value(t, len(roots(&dst)), 0)
}

@(test)
merge_with_history_undoes_as_one_step :: proc(t: ^testing.T) {
	src, dst: World
	history: History
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.history_init(&history)
	defer ecs.history_destroy(&history)

	kept := ecs.spawn(&dst)
	ecs.set_part(&dst, kept, .Health, Health{7})

	parent := ecs.spawn(&src)
	child := ecs.spawn(&src)
	ecs.set_part(&src, child, .Position, Position{1, 2})
	ecs.attach(&src, .Transform, child, parent)

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:], &history))
	ecs.commit(&history, &dst, "merge")
	testing.expect_value(t, ecs.history_count_undo(&history), 1)

	testing.expect(t, ecs.undo(&history, &dst))
	testing.expect_value(t, ecs.count_alive(&dst), 1)
	testing.expect_value(t, ecs.count_parts(&dst, .Position), 0)
	testing.expect_value(t, len(roots(&dst)), 0)
	expect_part(t, &dst, kept, .Health, Health{7})

	testing.expect(t, ecs.redo(&history, &dst))
	testing.expect_value(t, ecs.count_alive(&dst), 3)
	expect_part(t, &dst, remap[child.idx], .Position, Position{1, 2})
	testing.expect_value(t, ecs.get_parent(&dst, .Transform, remap[child.idx]), remap[parent.idx])
}

@(test)
merge_marks_parts_dirty :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.world_register_dirty(&dst, .Position)

	thing := ecs.spawn(&src)
	ecs.set_part(&src, thing, .Position, Position{1, 2})

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:]))
	testing.expect(t, ecs.is_dirty(&dst, remap[thing.idx], .Position))
}

// >-------------------------------------------------------------------- Asserts

@(test)
merge_part_with_thing_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()
	src, dst: World
	make_world(&src, allocator)
	make_world(&dst, allocator)
	ecs.world_register_part(&src, .Target, Aim)
	ecs.world_register_part(&dst, .Target, Aim)

	remap: [8]ecs.Thing
	testing.expect_assert_message(t, "Cannot merge: part kind Target holds a Thing, which merge doesn't remap.")
	ecs.merge(&dst, &src, remap[:])
	testing.fail_now(t, "The call did not assert.")
}

@(test)
merge_part_type_mismatch_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()
	src, dst: World
	make_world(&src, allocator)
	make_world(&dst, allocator)
	ecs.world_register_part(&src, .Velocity, Velocity)
	ecs.world_register_part(&dst, .Velocity, Position)

	remap: [8]ecs.Thing
	testing.expect_assert_message(
		t,
		"Cannot merge: part kind Velocity is a Position in the destination world, not a Velocity.",
	)
	ecs.merge(&dst, &src, remap[:])
	testing.fail_now(t, "The call did not assert.")
}

@(test)
merge_missing_part_kind_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()
	src, dst: World
	make_world(&src, allocator)
	make_world(&dst, allocator)
	ecs.world_register_part(&src, .Velocity, Velocity)

	remap: [8]ecs.Thing
	testing.expect_assert_message(
		t,
		"Cannot merge: part kind Velocity is not registered in the destination world.",
	)
	ecs.merge(&dst, &src, remap[:])
	testing.fail_now(t, "The call did not assert.")
}

@(test)
merge_missing_hierarchy_kind_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()
	src, dst: World
	make_world(&src, allocator)
	make_world(&dst, allocator)
	ecs.world_register_hierarchy(&src, .Inside)

	remap: [8]ecs.Thing
	testing.expect_assert_message(
		t,
		"Cannot merge: hierarchy kind Inside is not registered in the destination world.",
	)
	ecs.merge(&dst, &src, remap[:])
	testing.fail_now(t, "The call did not assert.")
}

@(test)
merge_short_remap_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()
	src, dst: World
	make_world(&src, allocator)
	make_world(&dst, allocator)
	ecs.spawn(&src)
	ecs.spawn(&src)

	remap: [2]ecs.Thing
	testing.expect_assert_message(t, "Merge remap has 2 entries, the source world needs 3.")
	ecs.merge(&dst, &src, remap[:])
	testing.fail_now(t, "The call did not assert.")
}

@(test)
merge_into_itself_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	world: World
	make_world(&world, assert_allocator())

	remap: [8]ecs.Thing
	testing.expect_assert_message(t, "Cannot merge a world into itself.")
	ecs.merge(&world, &world, remap[:])
	testing.fail_now(t, "The call did not assert.")
}
