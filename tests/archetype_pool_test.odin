package ecs_tests

import "core:mem"
import "core:testing"

import ecs "../ecs"

// >------------------------------------------------------------------ Lifecycle

@(test)
archetype_pool_destroy_frees_with_init_allocator :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	pool: ecs.Archetype_Pool(Kind)
	ecs.archetype_pool_init(&pool, ecs.ARCHETYPE_POOL_MIN_CAPACITY, mem.tracking_allocator(&track))
	testing.expect(t, len(track.allocation_map) > 0)

	// Destroy runs under the default context.allocator, not the init one.
	ecs.archetype_pool_destroy(&pool)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// >-------------------------------------------------------------------- Archetypes

@(test)
archetype_pool_tracks_kinds_per_thing :: proc(t: ^testing.T) {
	pool: ecs.Archetype_Pool(Kind)
	ecs.archetype_pool_init(&pool, ecs.ARCHETYPE_POOL_MIN_CAPACITY)
	defer ecs.archetype_pool_destroy(&pool)

	a := ecs.thing_make(1)
	b := ecs.thing_make(2)
	ecs.archetype_pool_insert(&pool, a, .Position)
	ecs.archetype_pool_insert(&pool, a, .Position)
	ecs.archetype_pool_insert(&pool, a, .Velocity)
	ecs.archetype_pool_insert(&pool, b, .Health)
	testing.expect_value(t, ecs.archetype_pool_get(&pool, a), bit_set[Kind]{.Position, .Velocity})
	testing.expect_value(t, ecs.archetype_pool_get(&pool, b), bit_set[Kind]{.Health})

	// Inserting twice doesn't count, one remove clears it.
	ecs.archetype_pool_remove(&pool, a, .Position)
	testing.expect(t, !ecs.archetype_pool_has(&pool, a, .Position))
	testing.expect(t, ecs.archetype_pool_has(&pool, a, .Velocity))

	ecs.archetype_pool_remove_all(&pool, a)
	testing.expect_value(t, ecs.archetype_pool_get(&pool, a), bit_set[Kind]{})
	testing.expect(t, ecs.archetype_pool_has(&pool, b, .Health))

	ecs.archetype_pool_reset(&pool)
	testing.expect_value(t, ecs.archetype_pool_get(&pool, b), bit_set[Kind]{})
}

// >-------------------------------------------------------------------- Asserts

@(test)
archetype_pool_idx_out_of_range_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	allocator := assert_allocator()

	pool: ecs.Archetype_Pool(Kind)
	ecs.archetype_pool_init(&pool, ecs.ARCHETYPE_POOL_MIN_CAPACITY, allocator)

	testing.expect_assert_message(
		t,
		"Thing idx 64 is out of range of the archetype pool, the capacity is 64.",
	)
	ecs.archetype_pool_has(&pool, ecs.thing_make(ecs.ARCHETYPE_POOL_MIN_CAPACITY), .Position)
	testing.fail_now(t, "The call did not assert.")
}
