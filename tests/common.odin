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
	Cmds,
	Undo,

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

// >-------------------------------------------------------------------- Stashes

Time :: struct {
	delta:   f32,
	elapsed: f64,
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
Commands :: ecs.Commands(Kind)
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
			thing_capacity = ecs.THING_POOL_MIN_CAPACITY,
			stash_capacity = 512,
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

/* Makes commands for a test, free them with `commands_destroy`. */
make_cmds :: proc() -> Commands {
	cmds: Commands
	ecs.commands_init(&cmds)
	return cmds
}

/* Applies the commands and resets them. */
apply_cmds :: proc(world: ^World, cmds: ^Commands) {
	ecs.apply(world, cmds)
	ecs.commands_reset(cmds)
}

/* Registers the `.Cmds` stash systems record into, free it with `destroy_cmds_stash`. */
register_cmds_stash :: proc(world: ^World) {
	ecs.world_register_stash(world, .Cmds, Commands)
	ecs.commands_init(ecs.write_stash(world, .Cmds, Commands))
}

destroy_cmds_stash :: proc(world: ^World) {
	ecs.commands_destroy(ecs.write_stash(world, .Cmds, Commands))
}

/* Applies and resets the `.Cmds` stash. Schedule it with `world_schedule_exclusive`. */
flush_cmds :: proc(stuff: Stuff) {
	apply_cmds(stuff.world, ecs.write_stash(stuff, .Cmds, Commands))
}
