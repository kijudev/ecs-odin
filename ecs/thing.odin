package ecs

import "core:mem"

// >-------------------------------------------------------- Constants and Types

/* Tags `Thing` handles, so they can't be mixed up with other handles. */
Thing_Tag :: struct {}

/* A handle to a thing, see Handle. A zeroed thing is THING_NIL. */
Thing :: Handle(Thing_Tag)

/* Hands out and validates things, see Handle_Pool. */
Thing_Pool :: Handle_Pool(Thing_Tag)

/* Iterates the alive things of a pool, see Handle_Iter. */
Thing_Iter :: Handle_Iter(Thing_Tag)

Thing_Idx :: Handle_Idx
Thing_Gen :: Handle_Gen

// >---------------------------------------------------------------------- Thing

/* Makes a thing from its parts. See handle_make. */
thing_make :: proc(idx: Thing_Idx, gen: Thing_Gen = 0) -> Thing {
	return handle_make(Thing_Tag, idx, gen)
}

// >----------------------------------------------------------------- Thing_Pool

/* Initializes the pool with room for `capacity - 1` things. See handle_pool_init. */
thing_pool_init :: proc(
	pool: ^Thing_Pool,
	capacity: int = THING_POOL_DEFAULT_CAPACITY,
	allocator: mem.Allocator = context.allocator,
) {
	handle_pool_init(pool, capacity, allocator)
}

/* See handle_pool_destroy. */
thing_pool_destroy :: handle_pool_destroy

/* See handle_pool_reset. */
thing_pool_reset :: handle_pool_reset

/* See handle_pool_count_alive. */
thing_pool_count_alive :: handle_pool_count_alive

/* See handle_pool_count_free. */
thing_pool_count_free :: handle_pool_count_free

/* See handle_pool_spawn. */
thing_pool_spawn :: handle_pool_spawn

/* See handle_pool_is_alive. */
thing_pool_is_alive :: handle_pool_is_alive

/* See handle_pool_kill. */
thing_pool_kill :: handle_pool_kill

/* See handle_pool_kill_unchecked. */
thing_pool_kill_unchecked :: handle_pool_kill_unchecked

/* See handle_pool_hold. */
thing_pool_hold :: handle_pool_hold

/* See handle_pool_is_held. */
thing_pool_is_held :: handle_pool_is_held

/* See handle_pool_count_held. */
thing_pool_count_held :: handle_pool_count_held

/* See handle_pool_revive. */
thing_pool_revive :: handle_pool_revive

/* See handle_pool_release. */
thing_pool_release :: handle_pool_release

/* See handle_pool_iter_alive. */
thing_pool_iter_alive :: handle_pool_iter_alive

/* See handle_pool_iter. */
thing_pool_iter :: handle_pool_iter
