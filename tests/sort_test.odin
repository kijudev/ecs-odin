package ecs_tests

import "core:mem"
import "core:testing"

import ecs "../ecs"

@(private = "file")
make_world :: proc(world: ^World, allocator := context.allocator) {
	ecs.world_init(
		world,
		{
			capacity = ecs.THING_POOL_MIN_CAPACITY,
			stash_capacity = 64,
			static_allocator = allocator,
			dynamic_allocator = allocator,
		},
	)
	ecs.register_part(world, .Position, Position)
	ecs.register_part(world, .Velocity, Velocity)
	ecs.register_part(world, .Tag, Tag)
	ecs.register_sortable(world, .Position)
	ecs.register_sortable(world, .Tag)
}

// Spawns things with Position{x, 0} for each x, in that order.
@(private = "file")
spawn_xs :: proc(world: ^World, xs: []f32) -> (things: [dynamic; 16]ecs.Thing) {
	for x in xs {
		thing := ecs.spawn(world)
		ecs.set_now(world, thing, .Position, Position{x, 0})
		append(&things, thing)
	}
	return
}

@(private = "file")
position_x :: proc(part: Position) -> f32 {
	return part.x
}

@(private = "file")
position_greater :: proc(a, b: Position) -> bool {
	return a.x > b.x
}

// >-------------------------------------------------------------------- Sorting

@(test)
sort_by_key_orders_parts_and_things_together :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	things := spawn_xs(&world, {3, 1, 4, 0, 2})
	ecs.sort_parts_by_key(&world, .Position, Position, position_x)

	for part, i in ecs.get_parts(&world, .Position, Position) {
		testing.expect_value(t, part.x, f32(i))
	}
	want := [?]ecs.Thing{things[3], things[1], things[4], things[0], things[2]}
	testing.expect(t, slice_equal(ecs.get_things(&world, .Position), want[:]))

	// Each thing still finds its own part, so the indices were rewritten.
	xs := [?]f32{3, 1, 4, 0, 2}
	for thing, i in things do expect_part(t, &world, thing, .Position, Position{xs[i], 0})
}

@(test)
sort_by_orders_with_less :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	things := spawn_xs(&world, {3, 1, 4, 0, 2})
	ecs.sort_parts_by(&world, .Position, Position, position_greater)

	want := [?]ecs.Thing{things[2], things[0], things[4], things[1], things[3]}
	testing.expect(t, slice_equal(ecs.get_things(&world, .Position), want[:]))
	for part, i in ecs.get_parts(&world, .Position, Position) {
		testing.expect_value(t, part.x, f32(4 - i))
	}
}

@(test)
sort_keeps_the_set_usable :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	things := spawn_xs(&world, {3, 1, 4, 0, 2})
	ecs.sort_parts_by_key(&world, .Position, Position, position_x)

	testing.expect(t, ecs.remove_now(&world, things[3], .Position))
	testing.expect(t, !ecs.has(&world, things[3], .Position))
	extra := ecs.spawn(&world)
	ecs.set_now(&world, extra, .Position, Position{9, 0})
	ecs.set_now(&world, things[1], .Position, Position{7, 0})

	expect_part(t, &world, extra, .Position, Position{9, 0})
	expect_part(t, &world, things[1], .Position, Position{7, 0})
	expect_part(t, &world, things[4], .Position, Position{2, 0})
	testing.expect_value(t, ecs.count_parts(&world, .Position), 5)
}

@(test)
sort_survives_growth_between_sorts :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	spawn_xs(&world, {2, 1})
	ecs.sort_parts_by_key(&world, .Position, Position, position_x)

	// The set grows past the spares made by the first sort.
	spawn_xs(&world, {9, 5, 7, 0, 3, 8, 6, 4})
	ecs.sort_parts_by_key(&world, .Position, Position, position_x)

	want := [?]f32{0, 1, 2, 3, 4, 5, 6, 7, 8, 9}
	for part, i in ecs.get_parts(&world, .Position, Position) {
		testing.expect_value(t, part.x, want[i])
	}
	for thing in ecs.get_things(&world, .Position) {
		testing.expect(t, ecs.has(&world, thing, .Position))
	}
}

@(test)
sort_zero_sized_parts_keeps_things :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a := ecs.spawn(&world)
	b := ecs.spawn(&world)
	ecs.add_now(&world, a, .Tag)
	ecs.add_now(&world, b, .Tag)

	ecs.sort_parts_by_key(&world, .Tag, Tag, proc(part: Tag) -> int {return 0})

	testing.expect_value(t, ecs.count_parts(&world, .Tag), 2)
	testing.expect(t, ecs.has(&world, a, .Tag))
	testing.expect(t, ecs.has(&world, b, .Tag))
}

@(test)
sort_reuses_its_buffers_and_frees_them :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	world: World
	make_world(&world, mem.tracking_allocator(&track))
	spawn_xs(&world, {3, 1, 4, 0, 2})
	ecs.sort_parts_by_key(&world, .Position, Position, position_x)
	ecs.sort_parts_by(&world, .Position, Position, position_greater)

	allocations := track.total_allocation_count
	ecs.sort_parts_by_key(&world, .Position, Position, position_x)
	ecs.sort_parts_by(&world, .Position, Position, position_greater)
	testing.expect_value(t, track.total_allocation_count, allocations)

	ecs.world_destroy(&world)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// >---------------------------------------------------------------------- Query

@(test)
query_make_ordered_walks_the_sorted_set :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	things := spawn_xs(&world, {3, 1, 4, 0, 2})
	// Velocity is smaller, so a plain query would walk it instead.
	ecs.add_now(&world, things[0], .Velocity)
	ecs.add_now(&world, things[2], .Velocity)
	ecs.add_now(&world, things[3], .Velocity)
	ecs.sort_parts_by_key(&world, .Position, Position, position_x)

	query := ecs.query_make_ordered(
		ecs.stuff_make_unrestricted(&world),
		.Position,
		{.Position, .Velocity},
		{},
	)
	want := [?]f32{0, 3, 4}

	for pass in 0 ..< 2 {
		count := 0
		for _ in ecs.query_iter(&query) {
			testing.expect_value(t, ecs.get_part(&query, .Position, Position).x, want[count])
			count += 1
		}
		testing.expect_value(t, count, len(want))

		// Resetting keeps walking Position.
		if pass == 0 do ecs.query_reset(&query)
	}
}

// >-------------------------------------------------------------------- Asserts

@(test)
sort_unsortable_kind_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	// The assert skips any cleanup, so take the pools from an arena instead of the heap.
	@(static) backing: [512 * mem.Kilobyte]byte
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])

	world: World
	make_world(&world, mem.arena_allocator(&arena))

	testing.expect_assert_message(t, "Sort kind Velocity is not registered.")
	ecs.sort_parts_by_key(&world, .Velocity, Velocity, proc(part: Velocity) -> f32 {return part.x})
	testing.fail_now(t, "The call did not assert.")
}

@(test)
sort_with_another_allocator_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	@(static) backing: [512 * mem.Kilobyte]byte
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])
	allocator := mem.arena_allocator(&arena)

	things: ecs.Thing_Pool
	ecs.thing_pool_init(&things, ecs.THING_POOL_MIN_CAPACITY, allocator)
	set: ecs.Part_Set
	ecs.part_set_init(&set, type_info_of(Position), allocator = allocator)
	ecs.part_set_insert(&set, ecs.thing_pool_spawn(&things))

	pool: ecs.Sort_Pool(Kind)
	ecs.sort_pool_init(&pool, mem.panic_allocator())
	ecs.sort_pool_register(&pool, .Position)

	testing.expect_assert_message(
		t,
		"Sort kind Position has to use the allocator of its part set.",
	)
	ecs.sort_pool_sort_by_key(&pool, .Position, &set, Position, position_x)
	testing.fail_now(t, "The call did not assert.")
}

@(private = "file")
sort_undeclared_system :: proc(stuff: Stuff) {
	ecs.sort_parts_by_key(stuff, .Position, Position, position_x)
}

@(test)
sort_without_writes_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	@(static) backing: [512 * mem.Kilobyte]byte
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])

	world: World
	make_world(&world, mem.arena_allocator(&arena))
	ecs.world_schedule(&world, sort_undeclared_system, "sys", {.Position}, {})

	testing.expect_assert_message(t, "System sys writes Position without declaring it in writes.")
	ecs.world_run_sync(&world)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
query_make_ordered_kind_outside_include_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	@(static) backing: [512 * mem.Kilobyte]byte
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])

	world: World
	make_world(&world, mem.arena_allocator(&arena))

	testing.expect_assert_message(t, "Ordered query kind Velocity has to be in include.")
	_ = ecs.query_make_ordered(ecs.stuff_make_unrestricted(&world), .Velocity, {.Position}, {})
	testing.fail_now(t, "The call did not assert.")
}

// >-------------------------------------------------------------------- Helpers

@(private = "file")
slice_equal :: proc(a, b: []ecs.Thing) -> bool {
	if len(a) != len(b) do return false
	for x, i in a do if x != b[i] do return false
	return true
}
