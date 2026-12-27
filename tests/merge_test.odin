package ecs_tests

import "core:testing"

import ecs "../ecs"

@(private = "file")
Aim :: struct {
	at:    ecs.Thing,
	power: f32,
}

// Packed, so the Things sit unaligned.
@(private = "file")
Squad :: struct #packed {
	flag:    u8,
	members: [3]ecs.Thing,
	lead:    struct {
		thing: ecs.Thing,
	},
}

@(private = "file")
Maybe_Aim :: struct {
	at: [2]Maybe(ecs.Thing),
}

@(private = "file")
Raw_Aim :: struct #raw_union {
	at:   ecs.Thing,
	bits: u32,
}

@(private = "file")
Raw_Vec :: struct #raw_union {
	using xy: struct {
		x, y: f32,
	},
	e:        [2]f32,
}

@(private = "file")
Chase :: struct {
	target: ecs.Thing,
	speed:  f32,
}

// `seed` sits where Chase keeps its target, so a Wander can look like a Chase.
@(private = "file")
Wander :: struct {
	seed:   u32,
	radius: f32,
}

@(private = "file")
Mind :: union {
	Wander,
	Chase,
}

// Packed, so the unions and their tags sit unaligned.
@(private = "file")
Brain :: struct #packed {
	flag:     u8,
	mind:     Mind,
	fallback: Mind,
	idle:     Mind,
	direct:   ecs.Thing,
}

@(private = "file")
Order :: union #no_nil {
	Chase,
	Wander,
}

@(private = "file")
Orders :: struct {
	list: [dynamic; 3]Order,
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
	testing.expect_value(
		t,
		ecs.get_part_kinds(&dst, remap[b.idx]),
		bit_set[Kind]{.Health, .Position},
	)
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
	testing.expect_value(
		t,
		ecs.get_parent(&dst, .Transform, second[child.idx]),
		second[parent.idx],
	)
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
merge_remaps_things_in_parts :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.world_register_part(&src, .Target, Aim)
	ecs.world_register_part(&dst, .Target, Aim)
	ecs.world_register_part(&src, .Velocity, Squad)
	ecs.world_register_part(&dst, .Velocity, Squad)

	// Shifts the dst things, so an unmapped src thing would point at the wrong one.
	ecs.spawn(&dst)
	ecs.spawn(&dst)

	a := ecs.spawn(&src)
	b := ecs.spawn(&src)
	ecs.set_part(&src, a, .Target, Aim{b, 1.5})
	ecs.set_part(&src, b, .Target, Aim{a, 2})
	ecs.set_part(&src, b, .Velocity, Squad{7, {a, ecs.THING_NIL, b}, {a}})

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:]))

	ra, rb := remap[a.idx], remap[b.idx]
	testing.expect(t, ra != a && rb != b)
	expect_part(t, &dst, ra, .Target, Aim{rb, 1.5})
	expect_part(t, &dst, rb, .Target, Aim{ra, 2})
	expect_part(t, &dst, rb, .Velocity, Squad{7, {ra, ecs.THING_NIL, rb}, {ra}})

	// src is only read.
	expect_part(t, &src, a, .Target, Aim{b, 1.5})
}

@(test)
merge_drops_dead_things_in_parts :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.world_register_part(&src, .Target, Aim)
	ecs.world_register_part(&dst, .Target, Aim)
	ecs.world_register_part(&src, .Velocity, Squad)
	ecs.world_register_part(&dst, .Velocity, Squad)

	holder := ecs.spawn(&src)
	dead := ecs.spawn(&src)
	stale := ecs.spawn(&src)
	ecs.kill(&src, dead)
	ecs.kill(&src, stale)
	reused := ecs.spawn(&src)
	testing.expect_value(t, reused.idx, stale.idx)

	ecs.set_part(&src, holder, .Target, Aim{stale, 1})
	ecs.set_part(&src, holder, .Velocity, Squad{1, {dead, stale, reused}, {dead}})

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:]))

	to := remap[holder.idx]
	expect_part(t, &dst, to, .Target, Aim{ecs.THING_NIL, 1})
	nil_thing := ecs.THING_NIL
	expect_part(
		t,
		&dst,
		to,
		.Velocity,
		Squad{1, {nil_thing, nil_thing, remap[reused.idx]}, {nil_thing}},
	)
}

@(test)
merge_twice_remaps_things_per_instance :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.world_register_part(&src, .Target, Aim)
	ecs.world_register_part(&dst, .Target, Aim)

	a := ecs.spawn(&src)
	b := ecs.spawn(&src)
	ecs.set_part(&src, a, .Target, Aim{b, 1})

	first, second: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, first[:]))
	testing.expect(t, ecs.merge(&dst, &src, second[:]))

	expect_part(t, &dst, first[a.idx], .Target, Aim{first[b.idx], 1})
	expect_part(t, &dst, second[a.idx], .Target, Aim{second[b.idx], 1})
}

@(test)
merge_with_history_redoes_remapped_things :: proc(t: ^testing.T) {
	src, dst: World
	history: History
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.world_register_part(&src, .Target, Aim)
	ecs.world_register_part(&dst, .Target, Aim)
	ecs.history_init(&history)
	defer ecs.history_destroy(&history)

	ecs.spawn(&dst)
	a := ecs.spawn(&src)
	b := ecs.spawn(&src)
	ecs.set_part(&src, a, .Target, Aim{b, 1})

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:], &history))
	ecs.commit(&history, &dst, "merge")

	testing.expect(t, ecs.undo(&history, &dst))
	testing.expect_value(t, ecs.count_parts(&dst, .Target), 0)

	testing.expect(t, ecs.redo(&history, &dst))
	expect_part(t, &dst, remap[a.idx], .Target, Aim{remap[b.idx], 1})
}

@(test)
merge_remaps_things_in_maybe :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.world_register_part(&src, .Target, Maybe_Aim)
	ecs.world_register_part(&dst, .Target, Maybe_Aim)

	ecs.spawn(&dst)
	a := ecs.spawn(&src)
	ecs.set_part(&src, a, .Target, Maybe_Aim{{a, nil}})

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:]))

	aim, ok := ecs.get_part(&dst, remap[a.idx], .Target, Maybe_Aim)
	testing.expect(t, ok)
	testing.expect_value(t, aim.at[0].?, remap[a.idx])
	testing.expect(t, aim.at[1] == nil)
}

@(test)
merge_remaps_only_the_active_variant :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.world_register_part(&src, .Target, Brain)
	ecs.world_register_part(&dst, .Target, Brain)

	ecs.spawn(&dst)
	ecs.spawn(&dst)
	a := ecs.spawn(&src)
	b := ecs.spawn(&src)

	// The seed is the bits of the alive b, remapping it would change it.
	seed := transmute(u32)b
	brain := Brain{7, Chase{a, 2}, Wander{seed, 3}, nil, b}
	ecs.set_part(&src, a, .Target, brain)

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:]))

	got, ok := ecs.get_part(&dst, remap[a.idx], .Target, Brain)
	testing.expect(t, ok)
	testing.expect_value(t, got.flag, 7)
	testing.expect_value(t, got.mind, Mind(Chase{remap[a.idx], 2}))
	testing.expect_value(t, got.fallback, Mind(Wander{seed, 3}))
	testing.expect(t, got.idle == nil)
	testing.expect_value(t, got.direct, remap[b.idx])
}

@(test)
merge_remaps_unions_in_fixed_capacity_arrays_up_to_len :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.world_register_part(&src, .Target, Orders)
	ecs.world_register_part(&dst, .Target, Orders)

	ecs.spawn(&dst)
	a := ecs.spawn(&src)
	b := ecs.spawn(&src)

	// Pops leave Chase{b} behind past len, where it is no order and must stay as it is.
	orders: Orders
	append(&orders.list, Order(Chase{a, 1}), Order(Wander{5, 2}), Order(Chase{b, 3}))
	pop(&orders.list)
	ecs.set_part(&src, a, .Target, orders)

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:]))

	got, ok := ecs.get_part(&dst, remap[a.idx], .Target, Orders)
	testing.expect(t, ok)
	testing.expect_value(t, len(got.list), 2)
	testing.expect_value(t, got.list[0], Order(Chase{remap[a.idx], 1}))
	testing.expect_value(t, got.list[1], Order(Wander{5, 2}))

	// The backing array comes first, see Type_Info_Fixed_Capacity_Dynamic_Array.len_offset.
	backing := (^[3]Order)(&got.list)
	testing.expect_value(t, backing[2], Order(Chase{b, 3}))
}

@(test)
merge_copies_raw_unions_without_things :: proc(t: ^testing.T) {
	src, dst: World
	make_world(&src)
	defer ecs.world_destroy(&src)
	make_world(&dst)
	defer ecs.world_destroy(&dst)
	ecs.world_register_part(&src, .Target, Raw_Vec)
	ecs.world_register_part(&dst, .Target, Raw_Vec)

	a := ecs.spawn(&src)
	vec: Raw_Vec
	vec.x, vec.y = 1, 2
	ecs.set_part(&src, a, .Target, vec)

	remap: [8]ecs.Thing
	testing.expect(t, ecs.merge(&dst, &src, remap[:]))

	got, ok := ecs.get_part(&dst, remap[a.idx], .Target, Raw_Vec)
	testing.expect(t, ok)
	testing.expect_value(t, got.e, [2]f32{1, 2})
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
register_part_with_thing_in_raw_union_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()
	world: World
	make_world(&world, allocator)

	testing.expect_assert_message(
		t,
		"Part type Raw_Aim holds a Thing in a raw union, use a tagged union instead.",
	)
	ecs.world_register_part(&world, .Target, Raw_Aim)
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
