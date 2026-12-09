package ecs_tests

import "core:math/rand"
import "core:mem"
import "core:slice"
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
	ecs.register_hierarchy(world, .Transform)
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
	ecs.sort_parts_by_depth(&world, .Position, .Transform)

	allocations := track.total_allocation_count
	ecs.sort_parts_by_key(&world, .Position, Position, position_x)
	ecs.sort_parts_by(&world, .Position, Position, position_greater)
	ecs.sort_parts_by_depth(&world, .Position, .Transform)
	testing.expect_value(t, track.total_allocation_count, allocations)

	ecs.world_destroy(&world)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
is_sorted_tracks_added_and_removed_parts :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	things := spawn_xs(&world, {3, 1, 2})
	testing.expect(t, !ecs.is_sorted(&world, .Position))

	ecs.sort_parts_by_key(&world, .Position, Position, position_x)
	testing.expect(t, ecs.is_sorted(&world, .Position))

	// Overwriting moves nothing.
	ecs.set_now(&world, things[0], .Position, Position{0, 0})
	testing.expect(t, ecs.is_sorted(&world, .Position))

	spawn_xs(&world, {4})
	testing.expect(t, !ecs.is_sorted(&world, .Position))

	ecs.sort_parts_by_depth(&world, .Position, .Transform)
	ecs.remove_now(&world, things[1], .Position)
	testing.expect(t, !ecs.is_sorted(&world, .Position))

	ecs.sort_parts_by(&world, .Position, Position, position_greater)
	ecs.kill_now(&world, things[2])
	testing.expect(t, !ecs.is_sorted(&world, .Position))
}

// >---------------------------------------------------------------------- Depth

@(test)
sort_by_depth_orders_by_depth_then_idx :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	// Spawned in idx order, attached so idx and depth disagree:
	// e -> c -> a, e -> d, b -> f, and g outside the hierarchy.
	a, b, c, d, e, f, g := spawn7(&world)
	ecs.attach_now(&world, .Transform, c, e)
	ecs.attach_now(&world, .Transform, a, c)
	ecs.attach_now(&world, .Transform, d, e)
	ecs.attach_now(&world, .Transform, f, b)
	ecs.world_rebuild_hierarchy(&world, .Transform)

	for thing, i in ([?]ecs.Thing{d, g, a, f, b, e, c}) {
		ecs.set_now(&world, thing, .Position, Position{f32(i), 0})
	}
	ecs.sort_parts_by_depth(&world, .Position, .Transform)

	// Depth 0: b, e, g. Depth 1: c, d, f. Depth 2: a.
	want := [?]ecs.Thing{b, e, g, c, d, f, a}
	testing.expect(t, slice_equal(ecs.get_things(&world, .Position), want[:]))
	for thing, i in ([?]ecs.Thing{d, g, a, f, b, e, c}) {
		expect_part(t, &world, thing, .Position, Position{f32(i), 0})
	}
}

@(test)
sort_by_depth_without_hierarchy_orders_by_idx :: proc(t: ^testing.T) {
	world: World
	make_world(&world)
	defer ecs.world_destroy(&world)

	a, b, c, _, _, _, _ := spawn7(&world)
	ecs.add_now(&world, c, .Position)
	ecs.add_now(&world, a, .Position)
	ecs.add_now(&world, b, .Position)
	ecs.sort_parts_by_depth(&world, .Position, .Transform)

	want := [?]ecs.Thing{a, b, c}
	testing.expect(t, slice_equal(ecs.get_things(&world, .Position), want[:]))
}

// >----------------------------------------------------------------- Radix sort

@(test)
radix_sort_keys_matches_slice_sort :: proc(t: ^testing.T) {
	keys, scratch, want: [1000]u64
	for &key in keys do key = rand.uint64()
	want = keys
	slice.sort(want[:])

	sorted := ecs.radix_sort_keys(keys[:], scratch[:], 0, 64)
	testing.expect(t, slice.equal(sorted, want[:]))
}

@(test)
radix_sort_keys_carries_bits_outside_the_range :: proc(t: ^testing.T) {
	// The low 16 bits hold the input position, the range is a small random digit above them.
	keys, scratch: [500]u64
	for &key, i in keys do key = u64(rand.uint32() % 37) << 16 | u64(i)

	sorted := ecs.radix_sort_keys(keys[:], scratch[:], 16, 24)
	for i in 1 ..< len(sorted) {
		prev, cur := sorted[i - 1], sorted[i]
		testing.expect(t, prev >> 16 <= cur >> 16, "Keys are out of order.")
		if prev >> 16 == cur >> 16 {
			testing.expect(t, prev & 0xFFFF < cur & 0xFFFF, "Equal keys lost their order.")
		}
	}
}

@(test)
radix_sort_keys_ignores_bits_above_a_partial_digit :: proc(t: ^testing.T) {
	// The range is the low 4 bits, the input position sits right above it in the same byte.
	keys, scratch: [500]u64
	for &key, i in keys do key = u64(i) << 4 | u64(rand.uint32() % 16)

	sorted := ecs.radix_sort_keys(keys[:], scratch[:], 0, 4)
	for i in 1 ..< len(sorted) {
		prev, cur := sorted[i - 1], sorted[i]
		testing.expect(t, prev & 0xF <= cur & 0xF, "Keys are out of order.")
		if prev & 0xF == cur & 0xF {
			testing.expect(t, prev >> 4 < cur >> 4, "Equal keys lost their order.")
		}
	}
}

@(test)
radix_sort_keys_skips_constant_digits :: proc(t: ^testing.T) {
	// Only the second byte differs, so one pass sorts it and leaves the keys in the scratch.
	keys := [?]u64{0xAB_CD_03_EF, 0xAB_CD_01_EF, 0xAB_CD_02_EF}
	scratch: [3]u64

	sorted := ecs.radix_sort_keys(keys[:], scratch[:], 0, 32)
	testing.expect(
		t,
		raw_data(sorted) == raw_data(scratch[:]),
		"Constant digits were not skipped.",
	)
	testing.expect(t, slice.equal(sorted, []u64{0xAB_CD_01_EF, 0xAB_CD_02_EF, 0xAB_CD_03_EF}))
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
sort_packed_without_keys_asserts :: proc(t: ^testing.T) {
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
	ecs.part_set_insert(&set, ecs.thing_pool_spawn(&things))

	pool: ecs.Sort_Pool(Kind)
	ecs.sort_pool_init(&pool, allocator)
	ecs.sort_pool_register(&pool, .Position)
	_ = ecs.sort_pool_get_keys(&pool, .Position, 1)

	testing.expect_assert_message(
		t,
		"Sort kind Position has no keys for its 2 parts, get them first.",
	)
	ecs.sort_pool_sort_packed(&pool, .Position, &set, 64)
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
sort_by_depth_with_changed_hierarchy_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	@(static) backing: [512 * mem.Kilobyte]byte
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])

	world: World
	make_world(&world, mem.arena_allocator(&arena))
	a, b, _, _, _, _, _ := spawn7(&world)
	ecs.add_now(&world, a, .Position)
	ecs.attach_now(&world, .Transform, a, b)

	testing.expect_assert_message(
		t,
		"Hierarchy changed since the last rebuild, rebuild it before reading its order.",
	)
	ecs.sort_parts_by_depth(&world, .Position, .Transform)
	testing.fail_now(t, "The call did not assert.")
}

@(private = "file")
sort_by_depth_undeclared_system :: proc(stuff: Stuff) {
	ecs.sort_parts_by_depth(stuff, .Position, .Transform)
}

@(test)
sort_by_depth_without_hierarchy_read_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	@(static) backing: [512 * mem.Kilobyte]byte
	arena: mem.Arena
	mem.arena_init(&arena, backing[:])

	world: World
	make_world(&world, mem.arena_allocator(&arena))
	ecs.world_schedule(&world, sort_by_depth_undeclared_system, "sys", {}, {.Position})

	testing.expect_assert_message(t, "System sys reads Transform without declaring it.")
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
spawn7 :: proc(world: ^World) -> (a, b, c, d, e, f, g: ecs.Thing) {
	return ecs.spawn(
		world,
	), ecs.spawn(world), ecs.spawn(world), ecs.spawn(world), ecs.spawn(world), ecs.spawn(world), ecs.spawn(world)
}

@(private = "file")
slice_equal :: proc(a, b: []ecs.Thing) -> bool {
	if len(a) != len(b) do return false
	for x, i in a do if x != b[i] do return false
	return true
}
