package ecs

import "base:intrinsics"
import "core:fmt"
import "core:mem"

// >-------------------------------------------------------- Constants and Types

/*
Tracks which things were written since the last clear. It knows nothing about kinds or parts,
see Dirty_Pool.

`bits` has one bit per thing idx and keeps `things` free of duplicates: a thing is appended only
when its bit goes from 0 to 1. Every set bit has its thing in `things`, so clearing walks the list
instead of every bit. `all` means every thing counts as dirty, without listing them.

Bits are cleared only by `dirty_set_remove`, for killed things, and by `dirty_set_clear`. So
`things` can hold dead things and things that lost the part since, readers have to skip them, see
Dirty_Iter.
*/
Dirty_Set :: struct {
	bits:              []u64,
	things:            [dynamic]Thing,
	capacity:          int,
	all:               bool,
	static_allocator:  mem.Allocator,
	dynamic_allocator: mem.Allocator,
}

/*
Holds one Dirty_Set per tracked part kind and one flag per tracked stash kind. A set is allocated
when its kind is registered: the bits up front with `static_allocator`, the list growing with
`dynamic_allocator`. Stash flags take no memory beyond the pool.

`stashes` is a `[K]bool`, not a `bit_set[K]`: each kind gets its own byte, so systems writing
different stashes never write the same memory.
*/
Dirty_Pool :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	sets:              [K]Dirty_Set,
	registered:        bit_set[K],
	stashes:           [K]bool,
	stash_registered:  bit_set[K],
	capacity:          int,
	static_allocator:  mem.Allocator,
	dynamic_allocator: mem.Allocator,
}

/*
Iterates the dirty things of one part kind that are alive and still have the part, each once, in
the order they were first written. When the whole kind was dirty at the start, it walks every
thing with the part instead.
*/
Dirty_Iter :: struct {
	dirty: ^Dirty_Set,
	parts: ^Part_Set,
	all:   bool,
	idx:   int,
}

// >------------------------------------------------------------------ Dirty_Set

/*
Initializes the set with room for things with an idx below `capacity`. The bits are allocated up
front with `static_allocator`, the list grows with `dynamic_allocator`.

Asserts:
- `capacity` is between DIRTY_SET_MIN_CAPACITY and DIRTY_SET_MAX_CAPACITY.
*/
dirty_set_init :: proc(
	set: ^Dirty_Set,
	capacity: int,
	static_allocator: mem.Allocator = context.allocator,
	dynamic_allocator: mem.Allocator = context.allocator,
) {
	fmt.assertf(
		capacity >= DIRTY_SET_MIN_CAPACITY && capacity <= DIRTY_SET_MAX_CAPACITY,
		"Dirty set capacity has to be between %v and %v, got %v.",
		DIRTY_SET_MIN_CAPACITY,
		DIRTY_SET_MAX_CAPACITY,
		capacity,
	)

	bits, err := make([]u64, (capacity + 63) / 64, static_allocator)
	if err != nil do panic("Failed to allocate memory for dirty set.")

	set^ = Dirty_Set {
		bits              = bits,
		things            = make([dynamic]Thing, dynamic_allocator),
		capacity          = capacity,
		static_allocator  = static_allocator,
		dynamic_allocator = dynamic_allocator,
	}
}

/* Frees the set with the allocators it was initialized with and zeroes it. */
dirty_set_destroy :: proc(set: ^Dirty_Set) {
	delete(set.bits, set.static_allocator)
	delete(set.things)
	set^ = Dirty_Set{}
}

/*
Marks the thing dirty. Does nothing if it already is, or if the whole set is. Once `limit` things
are listed, the whole set is marked instead: a list that long is no cheaper to walk than every
part. The world passes the part count, so this can only over-mark, never miss a thing.

Asserts:
- `thing` isn't nil and its idx is below the set's capacity.
*/
dirty_set_mark :: proc(set: ^Dirty_Set, thing: Thing, limit := max(int)) {
	assert_thing(set, thing)
	if set.all do return

	word, bit := locate_bit(thing.idx)
	if set.bits[word] & bit != 0 do return

	set.bits[word] |= bit
	append(&set.things, thing)
	if len(set.things) >= limit do set.all = true
}

/* Marks every thing dirty, without listing them. */
dirty_set_mark_all :: proc(set: ^Dirty_Set) {
	set.all = true
}

/*
Checks whether the thing's idx is marked, or the whole set is. It doesn't check the gen, so after
a remove-then-insert the new owner of a slot can look dirty; the world filters that.

Asserts:
- `thing` isn't nil and its idx is below the set's capacity.
*/
dirty_set_has :: proc(set: ^Dirty_Set, thing: Thing) -> bool {
	assert_thing(set, thing)
	if set.all do return true

	word, bit := locate_bit(thing.idx)
	return set.bits[word] & bit != 0
}

/*
Checks whether anything is marked: some thing is listed, or the whole set is. The listed things
can be dead or have lost the part since.
*/
dirty_set_has_any :: proc(set: ^Dirty_Set) -> bool {
	return set.all || len(set.things) > 0
}

/* Checks whether every thing counts as dirty. */
dirty_set_is_all :: proc(set: ^Dirty_Set) -> bool {
	return set.all
}

/*
Unmarks the thing's idx, for a thing that is being killed, so whatever reuses the slot is listed
again when marked. Its entry stays in the list, readers skip it.

Asserts:
- `thing` isn't nil and its idx is below the set's capacity.
*/
dirty_set_remove :: proc(set: ^Dirty_Set, thing: Thing) {
	assert_thing(set, thing)

	word, bit := locate_bit(thing.idx)
	set.bits[word] &~= bit
}

/*
Gets the listed things in the order they were first marked. It can hold dead things and things
that lost the part since; with `all` set it is incomplete.

The slice is valid until the next mark or clear.
*/
dirty_set_get_things :: proc(set: ^Dirty_Set) -> []Thing {
	return set.things[:]
}

/* Unmarks everything. It walks the list, not the bits, and keeps the list's memory. */
dirty_set_clear :: proc(set: ^Dirty_Set) {
	for thing in set.things {
		word, bit := locate_bit(thing.idx)
		set.bits[word] &~= bit
	}

	clear(&set.things)
	set.all = false
}

// >----------------------------------------------------------------- Dirty_Pool

/*
Initializes the pool. Nothing is allocated until a kind is registered, which allocates its set
with room for things with an idx below `capacity`.

Asserts:
- `capacity` is between DIRTY_SET_MIN_CAPACITY and DIRTY_SET_MAX_CAPACITY.
*/
dirty_pool_init :: proc(
	pool: ^Dirty_Pool($K),
	capacity: int,
	static_allocator: mem.Allocator = context.allocator,
	dynamic_allocator: mem.Allocator = context.allocator,
) {
	fmt.assertf(
		capacity >= DIRTY_SET_MIN_CAPACITY && capacity <= DIRTY_SET_MAX_CAPACITY,
		"Dirty pool capacity has to be between %v and %v, got %v.",
		DIRTY_SET_MIN_CAPACITY,
		DIRTY_SET_MAX_CAPACITY,
		capacity,
	)

	pool^ = Dirty_Pool(K) {
		capacity          = capacity,
		static_allocator  = static_allocator,
		dynamic_allocator = dynamic_allocator,
	}
}

/* Frees every registered set and zeroes the pool. */
dirty_pool_destroy :: proc(pool: ^Dirty_Pool($K)) {
	for kind in pool.registered do dirty_set_destroy(&pool.sets[kind])
	pool^ = Dirty_Pool(K){}
}

/* Clears every registered set and stash flag. Registrations are kept. */
dirty_pool_reset :: proc(pool: ^Dirty_Pool($K)) {
	for kind in pool.registered do dirty_set_clear(&pool.sets[kind])
	pool.stashes = {}
}

/*
Starts tracking the part kind `kind`, allocating its set.

Asserts:
- `kind` is not registered yet, as a part or a stash.
*/
dirty_pool_register :: proc(pool: ^Dirty_Pool($K), kind: K) {
	assert_unregistered(pool, kind)

	dirty_set_init(&pool.sets[kind], pool.capacity, pool.static_allocator, pool.dynamic_allocator)
	pool.registered += {kind}
}

/*
Starts tracking the stash kind `kind`. Nothing is allocated.

Asserts:
- `kind` is not registered yet, as a part or a stash.
*/
dirty_pool_register_stash :: proc(pool: ^Dirty_Pool($K), kind: K) {
	assert_unregistered(pool, kind)
	pool.stash_registered += {kind}
}

/* Checks whether `kind` is tracked, as a part or a stash. */
dirty_pool_is_registered :: proc(pool: ^Dirty_Pool($K), kind: K) -> bool {
	return kind in pool.registered || kind in pool.stash_registered
}

/*
Asserts that `kind` is tracked, reporting `loc`. Disabled with ODIN_DISABLE_ASSERT.
*/
@(disabled = ODIN_DISABLE_ASSERT)
dirty_pool_assert_registered :: proc(pool: ^Dirty_Pool($K), kind: K, loc := #caller_location) {
	fmt.assertf(kind in pool.registered, "Dirty kind %v is not registered.", kind, loc = loc)
}

/*
Gets the set of `kind`.

Asserts:
- `kind` is tracked.
*/
dirty_pool_get_set :: proc(pool: ^Dirty_Pool($K), kind: K, loc := #caller_location) -> ^Dirty_Set {
	dirty_pool_assert_registered(pool, kind, loc)
	return &pool.sets[kind]
}

/*
Marks the thing in the set of `kind`, if `kind` is tracked, see dirty_set_mark. Called on every
part write.
*/
dirty_pool_on_write :: #force_inline proc(
	pool: ^Dirty_Pool($K),
	thing: Thing,
	kind: K,
	limit := max(int),
) {
	if kind in pool.registered do dirty_set_mark(&pool.sets[kind], thing, limit)
}

/* Marks the whole set of `kind`, if `kind` is tracked. Called when every part is handed out. */
dirty_pool_on_write_all :: #force_inline proc(pool: ^Dirty_Pool($K), kind: K) {
	if kind in pool.registered do dirty_set_mark_all(&pool.sets[kind])
}

/*
Gets the flag of the stash kind `kind`, true while it is dirty.

Asserts:
- `kind` is tracked as a stash.
*/
dirty_pool_get_stash :: proc(pool: ^Dirty_Pool($K), kind: K, loc := #caller_location) -> ^bool {
	fmt.assertf(kind in pool.stash_registered, "Dirty kind %v is not registered.", kind, loc = loc)
	return &pool.stashes[kind]
}

/* Marks the stash of `kind` dirty, if `kind` is tracked. Called whenever the stash is handed out. */
dirty_pool_on_write_stash :: #force_inline proc(pool: ^Dirty_Pool($K), kind: K) {
	if kind in pool.stash_registered do pool.stashes[kind] = true
}

/* Unmarks a thing that is being killed in every set, see dirty_set_remove. */
dirty_pool_remove_all :: proc(pool: ^Dirty_Pool($K), thing: Thing) {
	for kind in pool.registered do dirty_set_remove(&pool.sets[kind], thing)
}

// >----------------------------------------------------------------- Dirty_Iter

/*
Makes an iterator over the dirty things of `dirty`, filtered by `parts`: the part set of the same
kind. Whether it walks the list or every part is decided now.
*/
dirty_iter_make :: proc(dirty: ^Dirty_Set, parts: ^Part_Set) -> Dirty_Iter {
	return Dirty_Iter{dirty = dirty, parts = parts, all = dirty.all}
}

/*
Advances the iterator. Writing parts of the kind while iterating is fine, things marked meanwhile
are visited too. Removing parts of the kind while iterating a whole kind skips things, like any
loop over a part set.

Returns the next dirty thing and true, or false once every one was returned.
*/
dirty_iter :: proc(it: ^Dirty_Iter) -> (Thing, bool) {
	if it.all {
		things := part_set_get_things(it.parts)
		if it.idx >= len(things) do return THING_NIL, false

		thing := things[it.idx]
		it.idx += 1
		return thing, true
	}

	for it.idx < len(it.dirty.things) {
		thing := it.dirty.things[it.idx]
		it.idx += 1

		// A dead thing has no parts, a reused slot fails the gen check.
		if part_set_has(it.parts, thing) do return thing, true
	}

	return THING_NIL, false
}

// >------------------------------------------------------------------ Internals

@(private = "file", disabled = ODIN_DISABLE_ASSERT)
assert_unregistered :: proc(pool: ^Dirty_Pool($K), kind: K, loc := #caller_location) {
	fmt.assertf(
		!dirty_pool_is_registered(pool, kind),
		"Dirty kind %v is already registered.",
		kind,
		loc = loc,
	)
}

@(private = "file")
locate_bit :: #force_inline proc(idx: Thing_Idx) -> (word: int, bit: u64) {
	return int(idx >> 6), u64(1) << (idx & 63)
}

@(private = "file", disabled = ODIN_DISABLE_ASSERT)
assert_thing :: proc(set: ^Dirty_Set, thing: Thing, loc := #caller_location) {
	fmt.assertf(thing != THING_NIL, "Dirty thing can't be THING_NIL.", loc = loc)
	fmt.assertf(
		int(thing.idx) < set.capacity,
		"Dirty thing idx %v is out of range, the capacity is %v.",
		thing.idx,
		set.capacity,
		loc = loc,
	)
}
