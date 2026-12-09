package ecs_tests

import "core:mem"
import "core:testing"

import ecs "../ecs"

// >---------------------------------------------------------------------- Kinds

Kind :: enum {
	// Parts
	Position,
	Velocity,
	Health,
	Tag,
	Target,

	// Stashes
	Time,
	Gravity,
	Flag,
	Big,
	Marker,

	// Hierarchies
	Transform,
	Inside,
}

PARTS :: bit_set[Kind]{.Position, .Velocity, .Health, .Tag, .Target}

// >---------------------------------------------------------------------- Parts

Position :: struct {
	x, y: f32,
}

Velocity :: struct {
	x, y: f32,
}

Health :: struct {
	value: int,
}

Tag :: struct {}

Aligned :: struct #align (64) {
	value: int,
}

@(thread_local)
destroyed_count: int

count_destroyed :: proc(part: rawptr) {
	destroyed_count += 1
}

// >-------------------------------------------------------------------- Stashes

Time :: struct {
	delta:   f32,
	elapsed: f64,
}

@(thread_local)
destroyed_stashes: [Kind]int

count_destroyed_time :: proc(stash: rawptr) {
	destroyed_stashes[.Time] += 1
}

count_destroyed_gravity :: proc(stash: rawptr) {
	destroyed_stashes[.Gravity] += 1
}

// >-------------------------------------------------------------------- Systems

@(thread_local)
system_log: [dynamic; 64]int

system_a :: proc(stuff: Stuff) {append(&system_log, 0)}
system_b :: proc(stuff: Stuff) {append(&system_log, 1)}
system_c :: proc(stuff: Stuff) {append(&system_log, 2)}
system_d :: proc(stuff: Stuff) {append(&system_log, 3)}

// Position of a system id in the log, or -1 if it never ran.
system_log_index :: proc(id: int) -> int {
	for logged, i in system_log do if logged == id do return i
	return -1
}

system_log_count :: proc(id: int) -> int {
	count := 0
	for logged in system_log do if logged == id do count += 1
	return count
}

// >------------------------------------------------------------------- Typedefs

Part_Pool :: ecs.Part_Pool(Kind)
Cmd_Buffer :: ecs.Cmd_Buffer(Kind)
World :: ecs.World(Kind)
System_Pool :: ecs.System_Pool(Kind)
System :: ecs.System_Info(Kind)
Stuff :: ecs.Stuff(Kind)

// >-------------------------------------------------------------------- Helpers

expect_part :: proc(
	t: ^testing.T,
	world: ^World,
	thing: ecs.Thing,
	kind: Kind,
	want: $T,
	loc := #caller_location,
) {
	part, ok := ecs.world_get_part(world, thing, kind, T)
	testing.expect(t, ok, "The thing doesn't have the part.", loc = loc)
	testing.expect_value(t, part, want, loc = loc)
}

expect_things :: proc(
	t: ^testing.T,
	got: []ecs.Thing,
	want: []ecs.Thing,
	loc := #caller_location,
) {
	if !testing.expect_value(t, len(got), len(want), loc) do return
	for thing, i in got do testing.expect_value(t, thing, want[i], loc)
}

/* Inits a small world with no kinds registered. */
init_test_world :: proc(world: ^World, allocator := context.allocator) {
	ecs.world_init(
		world,
		{
			capacity = ecs.THING_POOL_MIN_CAPACITY,
			stash_capacity = 64,
			static_allocator = allocator,
			dynamic_allocator = allocator,
		},
	)
}

@(thread_local)
assert_backing: [512 * mem.Kilobyte]byte

@(thread_local)
assert_arena: mem.Arena

/* An allocator for tests that end in an assert, which skips any cleanup. */
assert_allocator :: proc() -> mem.Allocator {
	mem.arena_init(&assert_arena, assert_backing[:])
	return mem.arena_allocator(&assert_arena)
}
