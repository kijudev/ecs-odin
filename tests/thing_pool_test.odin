package ecs_tests

import "core:mem"
import "core:testing"

import ecs "../ecs"

// >------------------------------------------------------------------ Lifecycle

@(test)
thing_pool_destroy_frees_with_init_allocator :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY, mem.tracking_allocator(&track))
	testing.expect(t, len(track.allocation_map) > 0)

	// Destroy runs under the default context.allocator, not the init one.
	ecs.thing_pool_destroy(&pool)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
thing_pool_reset_invalidates_all_things :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	b := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_kill(&pool, a)

	ecs.thing_pool_reset(&pool)

	testing.expect(t, !ecs.thing_pool_is_alive(&pool, a))
	testing.expect(t, !ecs.thing_pool_is_alive(&pool, b))
	testing.expect_value(t, ecs.thing_pool_count_alive(&pool), 0)
	testing.expect_value(t, ecs.thing_pool_count_free(&pool), 0)
	testing.expect_value(t, len(pool.slots), ecs.THING_POOL_MIN_CAPACITY)

	// Pool is usable again after reset.
	c := ecs.thing_pool_spawn(&pool)
	testing.expect(t, ecs.thing_pool_is_alive(&pool, c))
}

// >---------------------------------------------------------------------- Spawn

@(test)
thing_pool_nil_thing_is_never_valid :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	testing.expect(t, !ecs.thing_pool_is_alive(&pool, ecs.THING_NIL))

	ecs.thing_pool_spawn(&pool)
	testing.expect(t, !ecs.thing_pool_is_alive(&pool, ecs.THING_NIL))
	testing.expect(t, !ecs.thing_pool_kill(&pool, ecs.THING_NIL))
}

@(test)
thing_pool_spawn_returns_nil_when_full :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	// Slot 0 is reserved for THING_NIL.
	usable := len(pool.slots) - 1
	last: ecs.Thing
	for _ in 0 ..< usable {
		last = ecs.thing_pool_spawn(&pool)
		testing.expect(t, ecs.thing_pool_is_alive(&pool, last))
	}

	testing.expect_value(t, ecs.thing_pool_spawn(&pool), ecs.THING_NIL)
	testing.expect_value(t, ecs.thing_pool_count_alive(&pool), usable)

	// Killing frees a slot again.
	ecs.thing_pool_kill(&pool, last)
	testing.expect(t, ecs.thing_pool_spawn(&pool) != ecs.THING_NIL)
}

// >----------------------------------------------------------------------- Kill

@(test)
thing_pool_kill_frees_only_that_thing_once :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	b := ecs.thing_pool_spawn(&pool)
	c := ecs.thing_pool_spawn(&pool)

	testing.expect(t, ecs.thing_pool_kill(&pool, b))
	testing.expect(t, !ecs.thing_pool_kill(&pool, b))
	testing.expect_value(t, ecs.thing_pool_count_free(&pool), 1)

	testing.expect(t, ecs.thing_pool_is_alive(&pool, a))
	testing.expect(t, !ecs.thing_pool_is_alive(&pool, b))
	testing.expect(t, ecs.thing_pool_is_alive(&pool, c))
	testing.expect_value(t, ecs.thing_pool_count_alive(&pool), 2)
}

@(test)
thing_pool_rejects_out_of_range_idx :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	thing := ecs.thing_make(ecs.Thing_Idx(len(pool.slots)), 1)
	testing.expect(t, thing != ecs.THING_NIL)

	testing.expect(t, !ecs.thing_pool_is_alive(&pool, thing))
	testing.expect(t, !ecs.thing_pool_kill(&pool, thing))
}

// >-------------------------------------------------------------------- Recycle

@(test)
thing_pool_spawn_reuses_killed_slot_with_new_gen :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	old := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_kill(&pool, old)
	new := ecs.thing_pool_spawn(&pool)

	testing.expect_value(t, new.idx, old.idx)
	testing.expect(t, new.gen != old.gen)
	testing.expect(t, ecs.thing_pool_is_alive(&pool, new))
	testing.expect(t, !ecs.thing_pool_is_alive(&pool, old))
	testing.expect_value(t, ecs.thing_pool_count_free(&pool), 0)
}

@(test)
thing_pool_stale_thing_cannot_kill_new_thing :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	old := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_kill(&pool, old)
	new := ecs.thing_pool_spawn(&pool)

	testing.expect(t, !ecs.thing_pool_kill(&pool, old))
	testing.expect(t, ecs.thing_pool_is_alive(&pool, new))
}

@(test)
thing_pool_reuse_then_fresh_spawn_does_not_collide :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	b := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_kill(&pool, a)
	ecs.thing_pool_spawn(&pool) // reuses a's slot
	c := ecs.thing_pool_spawn(&pool) // must be a fresh slot, not b's

	testing.expect(t, c.idx != b.idx)
	testing.expect(t, ecs.thing_pool_is_alive(&pool, b))
	testing.expect(t, ecs.thing_pool_is_alive(&pool, c))
	testing.expect_value(t, ecs.thing_pool_count_alive(&pool), 3)
}

@(test)
thing_pool_gen_wraps_around_after_max_gen_reuses :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	first := ecs.thing_pool_spawn(&pool)
	prev := first

	// Recycle the same slot through every generation.
	for _ in 0 ..< ecs.THING_GEN_COUNT {
		ecs.thing_pool_kill(&pool, prev)
		next := ecs.thing_pool_spawn(&pool)

		testing.expect_value(t, next.idx, first.idx)
		testing.expect(t, ecs.thing_pool_is_alive(&pool, next))
		testing.expect(t, !ecs.thing_pool_is_alive(&pool, prev))

		prev = next
	}

	// After THING_GEN_COUNT reuses the gen is back where it started, so a
	// handle that stale is valid again (ABA). Inherent to a 12-bit gen.
	testing.expect_value(t, prev.gen, first.gen)
	testing.expect(t, ecs.thing_pool_is_alive(&pool, first))
}

// >----------------------------------------------------------------------- Hold

@(test)
thing_pool_hold_keeps_slot_off_free_stack :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	testing.expect(t, ecs.thing_pool_hold(&pool, a))
	b := ecs.thing_pool_spawn(&pool)

	testing.expect(t, b.idx != a.idx)
	testing.expect(t, !ecs.thing_pool_is_alive(&pool, a))
	testing.expect(t, ecs.thing_pool_is_held(&pool, a))
	testing.expect_value(t, ecs.thing_pool_count_alive(&pool), 1)
	testing.expect_value(t, ecs.thing_pool_count_held(&pool), 1)
	testing.expect_value(t, ecs.thing_pool_count_free(&pool), 0)
}

@(test)
thing_pool_hold_rejects_dead_and_held_things :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	b := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_kill(&pool, a)
	ecs.thing_pool_hold(&pool, b)

	testing.expect(t, !ecs.thing_pool_hold(&pool, a))
	testing.expect(t, !ecs.thing_pool_hold(&pool, b))
	testing.expect(t, !ecs.thing_pool_kill(&pool, b))
	testing.expect(t, !ecs.thing_pool_is_held(&pool, a))
	testing.expect(t, !ecs.thing_pool_is_held(&pool, ecs.THING_NIL))
	testing.expect_value(t, ecs.thing_pool_count_held(&pool), 1)
	testing.expect_value(t, ecs.thing_pool_count_free(&pool), 1)
}

@(test)
thing_pool_revive_restores_same_thing_after_unrelated_churn :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_hold(&pool, a)

	// Spawns and kills that know nothing about the hold.
	x := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_kill(&pool, x)
	y := ecs.thing_pool_spawn(&pool)
	z := ecs.thing_pool_spawn(&pool)

	testing.expect(t, y.idx != a.idx && z.idx != a.idx)

	ecs.thing_pool_revive(&pool, a)

	testing.expect(t, ecs.thing_pool_is_alive(&pool, a))
	testing.expect(t, !ecs.thing_pool_is_held(&pool, a))
	testing.expect(t, ecs.thing_pool_is_alive(&pool, y))
	testing.expect(t, ecs.thing_pool_is_alive(&pool, z))
	testing.expect_value(t, ecs.thing_pool_count_alive(&pool), 3)
	testing.expect_value(t, ecs.thing_pool_count_held(&pool), 0)
}

@(test)
thing_pool_release_frees_slot_with_new_gen :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_hold(&pool, a)
	ecs.thing_pool_release(&pool, a)

	testing.expect(t, !ecs.thing_pool_is_held(&pool, a))
	testing.expect_value(t, ecs.thing_pool_count_held(&pool), 0)
	testing.expect_value(t, ecs.thing_pool_count_free(&pool), 1)

	b := ecs.thing_pool_spawn(&pool)
	testing.expect_value(t, b.idx, a.idx)
	testing.expect(t, b.gen != a.gen)
	testing.expect(t, !ecs.thing_pool_is_alive(&pool, a))
}

@(test)
thing_pool_reset_drops_held_things :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_hold(&pool, a)
	ecs.thing_pool_reset(&pool)

	testing.expect(t, !ecs.thing_pool_is_held(&pool, a))
	testing.expect_value(t, ecs.thing_pool_count_held(&pool), 0)
	testing.expect_value(t, ecs.thing_pool_count_alive(&pool), 0)
}

@(test)
thing_pool_iter_alive_skips_held :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	b := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_hold(&pool, a)

	visited: [dynamic]ecs.Thing
	defer delete(visited)
	it := ecs.thing_pool_iter_alive(&pool)
	for thing in ecs.thing_pool_iter(&it) do append(&visited, thing)

	testing.expect_value(t, len(visited), 1)
	if len(visited) == 1 do testing.expect_value(t, visited[0], b)
}

// >----------------------------------------------------------------------- Iter

@(test)
thing_pool_iter_alive_on_empty_pool_yields_nothing :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	it := ecs.thing_pool_iter_alive(&pool)
	_, ok := ecs.thing_pool_iter(&it)
	testing.expect(t, !ok)
}

@(test)
thing_pool_iter_alive_skips_dead_and_yields_reused_gen :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	b := ecs.thing_pool_spawn(&pool)
	c := ecs.thing_pool_spawn(&pool)
	ecs.thing_pool_kill(&pool, a)
	ecs.thing_pool_kill(&pool, c)
	d := ecs.thing_pool_spawn(&pool) // Reuses c's slot with a new gen.

	visited: [dynamic]ecs.Thing
	defer delete(visited)
	it := ecs.thing_pool_iter_alive(&pool)
	for thing in ecs.thing_pool_iter(&it) do append(&visited, thing)

	testing.expect_value(t, len(visited), 2)
	if len(visited) == 2 {
		testing.expect_value(t, visited[0], b)
		testing.expect_value(t, visited[1], d)
	}
}

@(test)
thing_pool_iter_alive_survives_kills_while_iterating :: proc(t: ^testing.T) {
	pool: ecs.Thing_Pool
	ecs.thing_pool_init(&pool, ecs.THING_POOL_MIN_CAPACITY)
	defer ecs.thing_pool_destroy(&pool)

	a := ecs.thing_pool_spawn(&pool)
	b := ecs.thing_pool_spawn(&pool)
	c := ecs.thing_pool_spawn(&pool)

	visited: [dynamic]ecs.Thing
	defer delete(visited)
	it := ecs.thing_pool_iter_alive(&pool)
	for thing in ecs.thing_pool_iter(&it) {
		append(&visited, thing)
		// Kill the current thing and one ahead of the iterator.
		if thing == a {
			ecs.thing_pool_kill(&pool, a)
			ecs.thing_pool_kill(&pool, b)
		}
	}

	testing.expect_value(t, len(visited), 2)
	if len(visited) == 2 {
		testing.expect_value(t, visited[0], a)
		testing.expect_value(t, visited[1], c)
	}
}
