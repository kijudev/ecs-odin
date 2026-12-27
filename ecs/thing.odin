package ecs

import "core:mem"

// >-------------------------------------------------------- Constants and Types

Thing_Idx :: u32
Thing_Gen :: u16

/*
A handle to a thing: `idx` picks the slot, `gen` tells reuses of it apart. A zeroed thing is
THING_NIL.
*/
Thing :: bit_field u32 {
	idx: Thing_Idx | THING_IDX_BITS,
	gen: Thing_Gen | THING_GEN_BITS,
}

/*
Hands out and validates things. It stores no data, anything that needs data per thing keeps its
own array indexed by `thing.idx`. Slot 0 is reserved for THING_NIL, so a pool of capacity N holds
at most N - 1 things.
*/
Thing_Pool :: struct {
	slots:      []Thing_Slot,
	free:       []Thing_Idx,
	slots_next: int,
	free_count: int,
	held_count: int,
	allocator:  mem.Allocator,
}

/* Iterates the alive things of a pool in slot order. */
Thing_Iter :: struct {
	pool: ^Thing_Pool,
	idx:  int,
}

/*
The current `gen` of a slot and whether a thing in it is alive. A held slot is dead but kept off
the free stack, so its thing can be revived, see thing_pool_hold.
*/
Thing_Slot :: bit_field u16 {
	gen:      Thing_Gen | THING_GEN_BITS,
	is_alive: bool      | 1,
	is_held:  bool      | 1,
}

// >---------------------------------------------------------------------- Thing

/*
Makes a thing from its parts.

Asserts:
- `idx` is less than THING_IDX_COUNT.
- `gen` is less than THING_GEN_COUNT.
*/
thing_make :: proc(idx: Thing_Idx, gen: Thing_Gen = 0) -> Thing {
	assert(idx < THING_IDX_COUNT, "Thing idx has to be less than THING_IDX_COUNT.")
	assert(gen < THING_GEN_COUNT, "Thing gen has to be less than THING_GEN_COUNT.")

	return Thing{idx = idx, gen = gen}
}

// >----------------------------------------------------------------- Thing_Pool

/*
Initializes the pool with room for `capacity - 1` things, allocated up front with `allocator`.

Asserts:
- `capacity` is between THING_POOL_MIN_CAPACITY and THING_POOL_MAX_CAPACITY.
*/
thing_pool_init :: proc(
	pool: ^Thing_Pool,
	capacity: int = THING_POOL_DEFAULT_CAPACITY,
	allocator: mem.Allocator = context.allocator,
) {
	assert(
		capacity >= THING_POOL_MIN_CAPACITY,
		"Thing pool capacity has to be greater or equal to THING_POOL_MIN_CAPACITY.",
	)

	assert(
		capacity <= THING_POOL_MAX_CAPACITY,
		"Thing pool capacity has to be less or equal to THING_POOL_MAX_CAPACITY.",
	)

	slots, slots_err := make([]Thing_Slot, capacity, allocator)
	if slots_err != nil do panic("Failed to allocate memory for thing pool.")

	free, free_err := make([]Thing_Idx, capacity, allocator)
	if free_err != nil do panic("Failed to allocate memory for thing pool.")

	pool^ = Thing_Pool {
		slots      = slots,
		free       = free,
		slots_next = 1,
		free_count = 0,
		allocator  = allocator,
	}
}

/* Frees the pool with the allocator it was initialized with and zeroes it. */
thing_pool_destroy :: proc(pool: ^Thing_Pool) {
	delete(pool.slots, pool.allocator)
	delete(pool.free, pool.allocator)
	pool^ = Thing_Pool{}
}

/*
Kills every thing and starts every slot over at gen 0. Things from before the reset can match
new ones again, so drop them all.
*/
thing_pool_reset :: proc(pool: ^Thing_Pool) {
	mem.zero_slice(pool.slots)
	mem.zero_slice(pool.free)
	pool.free_count = 0
	pool.held_count = 0
	pool.slots_next = 1
}

/* Counts the things that are alive. */
thing_pool_count_alive :: proc(pool: ^Thing_Pool) -> int {
	return pool.slots_next - 1 - pool.free_count - pool.held_count
}

/*
Spawns a thing, reusing the most recently killed slot first. Reusing a slot bumps its `gen`, so
old things in it stay dead. The gen wraps after THING_GEN_COUNT reuses of the same slot.

Returns THING_NIL when the pool is full.
*/
thing_pool_spawn :: proc(pool: ^Thing_Pool) -> Thing {
	if (pool.free_count > 0) {
		idx := pool.free[pool.free_count - 1]
		pool.free_count -= 1

		slot := &pool.slots[idx]
		slot.is_alive = true
		slot.gen += 1

		return thing_make(idx, slot.gen)
	} else {
		if pool.slots_next >= len(pool.slots) do return THING_NIL

		idx := pool.slots_next
		pool.slots[idx] = Thing_Slot {
			gen      = 0,
			is_alive = true,
		}

		pool.slots_next += 1
		return thing_make(Thing_Idx(idx))
	}
}

/*
Checks whether the thing is alive.

Returns false for THING_NIL, a stale thing and an `idx` out of range.
*/
thing_pool_is_alive :: proc(pool: ^Thing_Pool, thing: Thing) -> bool {
	if (int(thing.idx) >= len(pool.slots)) do return false

	slot := pool.slots[thing.idx]
	return slot.is_alive && slot.gen == thing.gen
}

/* Counts the killed slots waiting to be reused by `thing_pool_spawn`. */
thing_pool_count_free :: proc(pool: ^Thing_Pool) -> int {
	return pool.free_count
}

/* Counts the slots ever used, slot 0 included, so every thing has an idx below it. */
thing_pool_count_slots :: proc(pool: ^Thing_Pool) -> int {
	return pool.slots_next
}

/* Counts the things `thing_pool_spawn` can still hand out: free slots plus never used ones. */
thing_pool_count_room :: proc(pool: ^Thing_Pool) -> int {
	return pool.free_count + len(pool.slots) - pool.slots_next
}

/*
Kills the thing, freeing its slot for reuse.

Returns false if the thing is already dead.
*/
thing_pool_kill :: proc(pool: ^Thing_Pool, thing: Thing) -> bool {
	if (thing_pool_is_alive(pool, thing)) {
		thing_pool_kill_unchecked(pool, thing)
		return true
	}

	return false
}

/*
Kills the thing without checking it. The thing has to be alive: killing a dead one puts its slot
on the free stack twice.
*/
thing_pool_kill_unchecked :: proc(pool: ^Thing_Pool, thing: Thing) {
	slot := &pool.slots[thing.idx]
	slot.is_alive = false
	pool.free[pool.free_count] = thing.idx
	pool.free_count += 1
}

/*
Kills the thing but holds its slot: it stays off the free stack and keeps its `gen`, so the same
thing can come back with `thing_pool_revive`. A held slot takes up capacity until
`thing_pool_release`.

Returns false if the thing is already dead.
*/
thing_pool_hold :: proc(pool: ^Thing_Pool, thing: Thing) -> bool {
	if !thing_pool_is_alive(pool, thing) do return false

	slot := &pool.slots[thing.idx]
	slot.is_alive = false
	slot.is_held = true
	pool.held_count += 1
	return true
}

/*
Checks whether the thing is held, see thing_pool_hold.

Returns false for THING_NIL, a stale thing and an `idx` out of range.
*/
thing_pool_is_held :: proc(pool: ^Thing_Pool, thing: Thing) -> bool {
	if (int(thing.idx) >= len(pool.slots)) do return false

	slot := pool.slots[thing.idx]
	return slot.is_held && slot.gen == thing.gen
}

/* Counts the held slots, see thing_pool_hold. */
thing_pool_count_held :: proc(pool: ^Thing_Pool) -> int {
	return pool.held_count
}

/*
Brings a held thing back to life, with the same `gen`.

Asserts:
- `thing` is held.
*/
thing_pool_revive :: proc(pool: ^Thing_Pool, thing: Thing) {
	assert(thing_pool_is_held(pool, thing), "Only a held thing can be revived.")

	slot := &pool.slots[thing.idx]
	slot.is_alive = true
	slot.is_held = false
	pool.held_count -= 1
}

/*
Lets go of a held thing, freeing its slot for reuse as if it had been killed.

Asserts:
- `thing` is held.
*/
thing_pool_release :: proc(pool: ^Thing_Pool, thing: Thing) {
	assert(thing_pool_is_held(pool, thing), "Only a held thing can be released.")

	pool.slots[thing.idx].is_held = false
	pool.held_count -= 1
	pool.free[pool.free_count] = thing.idx
	pool.free_count += 1
}

/* Makes an iterator over the alive things, in slot order. */
thing_pool_iter_alive :: proc(pool: ^Thing_Pool) -> Thing_Iter {
	return Thing_Iter{pool = pool, idx = 1}
}

/*
Advances the iterator. Killing things while iterating is fine, the current one included. A thing
spawned while iterating is visited only if its slot is past the iterator.

Returns the next alive thing and true, or false once every slot was visited.
*/
thing_iter :: proc(it: ^Thing_Iter) -> (Thing, bool) {
	for it.idx < it.pool.slots_next {
		idx := it.idx
		it.idx += 1

		slot := it.pool.slots[idx]
		if slot.is_alive do return thing_make(Thing_Idx(idx), slot.gen), true
	}

	return {}, false
}
