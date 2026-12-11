package ecs_tests

import "base:intrinsics"
import "core:testing"

import ecs "../ecs"

/* Gets a copy of the part of type `T` at `offset`. Parts are packed without alignment. */
@(private = "file")
get_part :: proc(cmds: ^Commands, offset: ecs.Cmd_Offset, $T: typeid) -> T {
	when size_of(T) == 0 {
		return {}
	} else {
		bytes := ecs.commands_get_bytes(cmds, offset, ecs.Cmd_Size(size_of(T)))
		return intrinsics.unaligned_load((^T)(raw_data(bytes)))
	}
}

// >------------------------------------------------------------------ Lifecycle

@(test)
commands_reset_clears_cmds_and_parts :: proc(t: ^testing.T) {
	a, b := ecs.thing_make(1), ecs.thing_make(2)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	ecs.set_part(&cmds, a, .Position, Position{1, 2})
	ecs.kill(&cmds, b)

	ecs.commands_reset(&cmds)

	testing.expect_value(t, len(cmds.cmds), 0)
	testing.expect_value(t, len(cmds.bytes), 0)

	// Offsets start from zero again after reset.
	ecs.set_part(&cmds, b, .Velocity, Velocity{3, 4})
	cmd := cmds.cmds[0].(ecs.Cmd_Set_Part(Kind))
	testing.expect_value(t, cmd.offset, 0)
	testing.expect_value(t, get_part(&cmds, cmd.offset, Velocity), Velocity{3, 4})
}

// >--------------------------------------------------------------------- Record

@(test)
commands_records_every_cmd_in_order :: proc(t: ^testing.T) {
	a, b := ecs.thing_make(1), ecs.thing_make(2)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	ecs.kill(&cmds, a)
	ecs.set_part(&cmds, a, .Velocity)
	ecs.remove_part(&cmds, b, .Position)
	ecs.attach(&cmds, .Transform, a, b)
	ecs.detach(&cmds, .Inside, a)
	ecs.kill_tree(&cmds, .Transform, b)

	want := [?]ecs.Cmd(Kind) {
		ecs.Cmd_Kill{thing = a},
		ecs.Cmd_Set_Part(Kind){thing = a, kind = .Velocity},
		ecs.Cmd_Remove_Part(Kind){thing = b, kind = .Position},
		ecs.Cmd_Link(Kind){kind = .Transform, child = a, parent = b},
		ecs.Cmd_Link(Kind){kind = .Inside, child = a},
		ecs.Cmd_Kill_Tree(Kind){kind = .Transform, thing = b},
	}
	if !testing.expect_value(t, len(cmds.cmds), len(want)) do return
	for cmd, i in cmds.cmds do testing.expect_value(t, cmd, want[i])

	// None of them carry a part.
	testing.expect_value(t, len(cmds.bytes), 0)
}

@(test)
commands_set_packs_copies_in_order :: proc(t: ^testing.T) {
	a, b := ecs.thing_make(1), ecs.thing_make(2)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	part := Position{1, 2}
	ecs.set_part(&cmds, a, .Target, part)
	part = Position{5, 6}
	ecs.set_stash(&cmds, .Gravity, f32(9.81))
	ecs.set_part(&cmds, b, .Velocity, Velocity{3, 4})

	first := cmds.cmds[0].(ecs.Cmd_Set_Part(Kind))
	stash := cmds.cmds[1].(ecs.Cmd_Set_Stash(Kind))
	second := cmds.cmds[2].(ecs.Cmd_Set_Part(Kind))
	testing.expect_value(t, first.thing, a)
	testing.expect_value(t, first.kind, Kind.Target)
	testing.expect_value(t, first.offset, 0)
	testing.expect_value(t, first.size, size_of(Position))
	testing.expect_value(t, stash.offset, size_of(Position))
	testing.expect_value(t, second.offset, size_of(Position) + size_of(f32))
	testing.expect_value(t, second.size, size_of(Velocity))
	testing.expect_value(t, len(cmds.bytes), size_of(Position) + size_of(f32) + size_of(Velocity))

	// The part was copied when recorded.
	testing.expect_value(t, get_part(&cmds, first.offset, Position), Position{1, 2})
	testing.expect_value(t, get_part(&cmds, stash.offset, f32), 9.81)
	testing.expect_value(t, get_part(&cmds, second.offset, Velocity), Velocity{3, 4})
}

@(test)
commands_set_survives_growth :: proc(t: ^testing.T) {
	a := ecs.thing_make(1)
	cmds: Commands
	ecs.commands_init(&cmds, 0, 0)
	defer ecs.commands_destroy(&cmds)

	for i in 0 ..< 100 {
		ecs.set_part(&cmds, a, .Position, Position{f32(i), f32(-i)})
	}

	testing.expect_value(t, len(cmds.cmds), 100)
	for cmd, i in cmds.cmds {
		set := cmd.(ecs.Cmd_Set_Part(Kind))
		got := get_part(&cmds, set.offset, Position)
		testing.expect_value(t, got, Position{f32(i), f32(-i)})
	}
}

@(test)
commands_set_handles_zero_sized_part :: proc(t: ^testing.T) {
	a := ecs.thing_make(1)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	ecs.set_part(&cmds, a, .Tag, Tag{})
	ecs.set_part(&cmds, a, .Tag)

	for cmd in cmds.cmds {
		set := cmd.(ecs.Cmd_Set_Part(Kind))
		testing.expect_value(t, set.size, 0)
		testing.expect_value(t, len(ecs.commands_get_bytes(&cmds, set.offset, set.size)), 0)
	}
	testing.expect_value(t, len(cmds.bytes), 0)
}

@(test)
commands_parts_read_at_misaligned_offset :: proc(t: ^testing.T) {
	a := ecs.thing_make(1)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	// A single byte first pushes the next part to an odd offset.
	ecs.set_part(&cmds, a, .Tag, u8(7))
	ecs.set_part(&cmds, a, .Target, Aligned{value = 42})

	byte_cmd := cmds.cmds[0].(ecs.Cmd_Set_Part(Kind))
	aligned_cmd := cmds.cmds[1].(ecs.Cmd_Set_Part(Kind))

	testing.expect_value(t, aligned_cmd.offset, 1)
	testing.expect_value(t, get_part(&cmds, byte_cmd.offset, u8), 7)
	testing.expect_value(t, get_part(&cmds, aligned_cmd.offset, Aligned).value, 42)
}

@(test)
commands_skips_nil_things :: proc(t: ^testing.T) {
	a := ecs.thing_make(1)
	cmds: Commands
	ecs.commands_init(&cmds)
	defer ecs.commands_destroy(&cmds)

	ecs.kill(&cmds, ecs.THING_NIL)
	ecs.kill_tree(&cmds, .Transform, ecs.THING_NIL)
	ecs.set_part(&cmds, ecs.THING_NIL, .Tag)
	ecs.set_part(&cmds, ecs.THING_NIL, .Position, Position{1, 2})
	ecs.remove_part(&cmds, ecs.THING_NIL, .Position)
	ecs.attach(&cmds, .Transform, ecs.THING_NIL, a)
	ecs.attach(&cmds, .Transform, a, ecs.THING_NIL)
	ecs.detach(&cmds, .Transform, ecs.THING_NIL)

	testing.expect_value(t, ecs.commands_count_cmds(&cmds), 0)
	testing.expect_value(t, len(cmds.bytes), 0)
}

// >-------------------------------------------------------------------- Asserts

@(test)
commands_attach_to_itself_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	cmds: Commands
	ecs.commands_init(&cmds, allocator = assert_allocator())
	thing := ecs.thing_make(1)

	testing.expect_assert_message(t, "Hierarchy thing 1 can't be attached to itself.")
	ecs.attach(&cmds, .Transform, thing, thing)
	testing.fail_now(t, "The call did not assert.")
}
