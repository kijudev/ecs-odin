package ecs

import "base:intrinsics"
import "core:fmt"
import "core:mem"

// >-------------------------------------------------------- Constants and Types

/*
Keeps one value per stash kind, packed into a single buffer allocated up front. The buffer never
moves, so pointers to stashes stay valid until `destroy`.
*/
Stash_Pool :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	stashes_data: []byte,
	stashes_size: int,
	offsets:      [K]int,
	registered:   bit_set[K],
	types:        [K]typeid,
	allocator:    mem.Allocator,
}

// >----------------------------------------------------------------- Stash_Pool

/*
Initializes the pool with `capacity` bytes for stashes, allocated up front with `allocator`.

Asserts:
- `capacity` is not negative.
*/
stash_pool_init :: proc(
	pool: ^Stash_Pool($K),
	capacity: int = STASH_POOL_DEFAULT_CAPACITY,
	allocator: mem.Allocator = context.allocator,
) {
	fmt.assertf(capacity >= 0, "Stash pool capacity cannot be negative, got %v.", capacity)

	data, err := make([]byte, capacity, allocator)
	if err != nil do panic("Failed to allocate memory for stash pool.")

	pool^ = Stash_Pool(K) {
		stashes_data = data,
		stashes_size = 0,
		offsets      = [K]int{},
		allocator    = allocator,
	}
}

/* Frees the pool with the allocator it was initialized with and zeroes it. */
stash_pool_destroy :: proc(pool: ^Stash_Pool($K)) {
	delete(pool.stashes_data, pool.allocator)
	pool^ = {}
}

/* Zeroes every stash. The kinds stay registered. */
stash_pool_reset :: proc(pool: ^Stash_Pool($K)) {
	mem.zero_slice(pool.stashes_data[:pool.stashes_size])
}

/*
Registers `kind` as a stash of type `T`, placed after the last stash and aligned for `T`. The
stash starts zeroed.

Asserts:
- `kind` is not registered yet.

Panics:
- the stash doesn't fit in the remaining capacity.
*/
stash_pool_register :: proc(pool: ^Stash_Pool($K), kind: K, $T: typeid) {
	fmt.assertf(kind not_in pool.registered, "Stash kind %v is already registered.", kind)

	// The buffer never moves, so aligning the address keeps the stash aligned for good.
	base := uintptr(raw_data(pool.stashes_data))
	start := mem.align_forward_uintptr(base + uintptr(pool.stashes_size), align_of(T))
	offset := int(start - base)

	required_size := offset + size_of(T)
	if required_size > len(pool.stashes_data) {
		fmt.panicf(
			"Stash pool is out of memory: %v needs %v bytes, the capacity is %v. Consider increasing the capacity.",
			kind,
			required_size,
			len(pool.stashes_data),
		)
	}

	pool.stashes_size = required_size
	pool.offsets[kind] = offset
	pool.types[kind] = T
	pool.registered += {kind}
}

/* Checks whether `kind` is registered. */
stash_pool_is_registered :: proc(pool: ^Stash_Pool($K), kind: K) -> bool {
	return kind in pool.registered
}

/* Asserts that `kind` is registered, reporting `loc`. Disabled with ODIN_DISABLE_ASSERT. */
@(disabled = ODIN_DISABLE_ASSERT)
stash_pool_assert_registered :: proc(pool: ^Stash_Pool($K), kind: K, loc := #caller_location) {
	fmt.assertf(kind in pool.registered, "Stash kind %v is not registered.", kind, loc = loc)
}

/*
Asserts that `kind` is registered with type `T`, reporting `loc`. Disabled with
ODIN_DISABLE_ASSERT.
*/
@(disabled = ODIN_DISABLE_ASSERT)
stash_pool_assert_type :: proc(
	pool: ^Stash_Pool($K),
	kind: K,
	$T: typeid,
	loc := #caller_location,
) {
	stash_pool_assert_registered(pool, kind, loc)
	fmt.assertf(
		pool.types[kind] == T,
		"Stash kind %v is a %v, not a %v.",
		kind,
		pool.types[kind],
		typeid_of(T),
		loc = loc,
	)
}

/*
Gets the stash.

The pointer is valid until the pool is destroyed.

Asserts:
- `kind` is registered.
- `T` is the type `kind` was registered with.
*/
stash_pool_get :: proc(pool: ^Stash_Pool($K), kind: K, $T: typeid) -> ^T {
	stash_pool_assert_type(pool, kind, T)
	return cast(^T)get_raw(pool, kind)
}

/*
Overwrites the stash with the bytes `stash` points to. The pool can't check the type, so `stash`
has to point to a value of the registered type.

Asserts:
- `kind` is registered.
*/
stash_pool_set_raw :: proc(pool: ^Stash_Pool($K), kind: K, stash: rawptr) {
	stash_pool_assert_registered(pool, kind)
	mem.copy(get_raw(pool, kind), stash, type_info_of(pool.types[kind]).size)
}

/*
Gets the stash without a type. The pointer is valid until the pool is destroyed.

Asserts:
- `kind` is registered.
*/
stash_pool_get_raw :: proc(pool: ^Stash_Pool($K), kind: K) -> rawptr {
	stash_pool_assert_registered(pool, kind)
	return get_raw(pool, kind)
}

// >------------------------------------------------------------------ Internals

@(private = "file")
get_raw :: proc(pool: ^Stash_Pool($K), kind: K) -> rawptr {
	offset := pool.offsets[kind]
	return rawptr(uintptr(raw_data(pool.stashes_data)) + uintptr(offset))
}
