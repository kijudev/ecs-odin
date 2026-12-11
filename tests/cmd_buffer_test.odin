package ecs_tests

import "core:testing"

import ecs "../ecs"

@(private = "file")
record_value :: proc(buffer: ^Cmd_Buffer, thing: ecs.Thing, kind: Kind, part: $T) {
	part := part
	ecs.cmd_buffer_record_set(buffer, thing, kind, &part, size_of(T))
}

// >------------------------------------------------------------------ Lifecycle

@(test)
cmd_buffer_reset_clears_cmds_and_parts :: proc(t: ^testing.T) {
	a, b := ecs.thing_make(1), ecs.thing_make(2)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer)
	defer ecs.cmd_buffer_destroy(&buffer)

	record_value(&buffer, a, .Position, Position{1, 2})
	ecs.cmd_buffer_record_kill(&buffer, b)

	ecs.cmd_buffer_reset(&buffer)

	testing.expect_value(t, len(buffer.cmds), 0)
	testing.expect_value(t, len(buffer.parts), 0)

	// Offsets start from zero again after reset.
	record_value(&buffer, b, .Velocity, Velocity{3, 4})
	cmd := buffer.cmds[0].(ecs.Cmd_Set(Kind))
	testing.expect_value(t, cmd.offset, 0)
	testing.expect_value(t, ecs.cmd_buffer_get_part(&buffer, cmd.offset, Velocity), Velocity{3, 4})
}

// >--------------------------------------------------------------------- Record

@(test)
cmd_buffer_records_every_cmd_in_order :: proc(t: ^testing.T) {
	a, b := ecs.thing_make(1), ecs.thing_make(2)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer)
	defer ecs.cmd_buffer_destroy(&buffer)

	ecs.cmd_buffer_record_kill(&buffer, a)
	ecs.cmd_buffer_record_add(&buffer, a, .Velocity)
	ecs.cmd_buffer_record_remove(&buffer, b, .Position)
	ecs.cmd_buffer_record_attach(&buffer, .Transform, a, b)
	ecs.cmd_buffer_record_detach(&buffer, .Inside, a)
	ecs.cmd_buffer_record_kill_tree(&buffer, .Transform, b)

	want := [?]ecs.Cmd(Kind) {
		ecs.Cmd_Kill{thing = a},
		ecs.Cmd_Add(Kind){thing = a, kind = .Velocity},
		ecs.Cmd_Remove(Kind){thing = b, kind = .Position},
		ecs.Cmd_Attach(Kind){kind = .Transform, child = a, parent = b},
		ecs.Cmd_Detach(Kind){kind = .Inside, child = a},
		ecs.Cmd_Kill_Tree(Kind){kind = .Transform, thing = b},
	}
	if !testing.expect_value(t, len(buffer.cmds), len(want)) do return
	for cmd, i in buffer.cmds do testing.expect_value(t, cmd, want[i])

	// None of them carry a part.
	testing.expect_value(t, len(buffer.parts), 0)
}

@(test)
cmd_buffer_record_set_packs_copies_in_order :: proc(t: ^testing.T) {
	a, b := ecs.thing_make(1), ecs.thing_make(2)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer)
	defer ecs.cmd_buffer_destroy(&buffer)

	part := Position{1, 2}
	ecs.cmd_buffer_record_set(&buffer, a, .Target, &part, size_of(Position))
	part = Position{5, 6}
	record_value(&buffer, b, .Velocity, Velocity{3, 4})

	first := buffer.cmds[0].(ecs.Cmd_Set(Kind))
	second := buffer.cmds[1].(ecs.Cmd_Set(Kind))
	testing.expect_value(t, first, ecs.Cmd_Set(Kind){a, .Target, 0, size_of(Position)})
	testing.expect_value(
		t,
		second,
		ecs.Cmd_Set(Kind){b, .Velocity, size_of(Position), size_of(Velocity)},
	)
	testing.expect_value(t, len(buffer.parts), size_of(Position) + size_of(Velocity))

	// The part was copied when recorded.
	testing.expect_value(
		t,
		ecs.cmd_buffer_get_part(&buffer, first.offset, Position),
		Position{1, 2},
	)
	testing.expect_value(
		t,
		ecs.cmd_buffer_get_part(&buffer, second.offset, Velocity),
		Velocity{3, 4},
	)
}

@(test)
cmd_buffer_record_write_shares_parts_with_set :: proc(t: ^testing.T) {
	a := ecs.thing_make(1)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer)
	defer ecs.cmd_buffer_destroy(&buffer)

	record_value(&buffer, a, .Position, Position{1, 2})
	part := Velocity{3, 4}
	ecs.cmd_buffer_record_write(&buffer, a, .Velocity, &part, size_of(Velocity))
	part = Velocity{5, 6}

	write := buffer.cmds[1].(ecs.Cmd_Write(Kind))
	testing.expect_value(
		t,
		write,
		ecs.Cmd_Write(Kind){a, .Velocity, size_of(Position), size_of(Velocity)},
	)
	testing.expect_value(t, len(buffer.parts), size_of(Position) + size_of(Velocity))

	// The part was copied when recorded.
	testing.expect_value(
		t,
		ecs.cmd_buffer_get_part(&buffer, write.offset, Velocity),
		Velocity{3, 4},
	)
}

@(test)
cmd_buffer_record_set_survives_growth :: proc(t: ^testing.T) {
	a := ecs.thing_make(1)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer, 0, 0)
	defer ecs.cmd_buffer_destroy(&buffer)

	for i in 0 ..< 100 {
		record_value(&buffer, a, .Position, Position{f32(i), f32(-i)})
	}

	testing.expect_value(t, len(buffer.cmds), 100)
	for cmd, i in buffer.cmds {
		set := cmd.(ecs.Cmd_Set(Kind))
		got := ecs.cmd_buffer_get_part(&buffer, set.offset, Position)
		testing.expect_value(t, got, Position{f32(i), f32(-i)})
	}
}

@(test)
cmd_buffer_record_set_handles_zero_sized_part :: proc(t: ^testing.T) {
	a := ecs.thing_make(1)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer)
	defer ecs.cmd_buffer_destroy(&buffer)

	record_value(&buffer, a, .Tag, Tag{})
	ecs.cmd_buffer_record_set(&buffer, a, .Tag, nil, 0)

	for cmd in buffer.cmds {
		set := cmd.(ecs.Cmd_Set(Kind))
		testing.expect_value(t, set.size, 0)
		testing.expect_value(t, len(ecs.cmd_buffer_get_bytes(&buffer, set.offset, set.size)), 0)
	}
	testing.expect_value(t, len(buffer.parts), 0)
}

@(test)
cmd_buffer_get_part_reads_misaligned_offset :: proc(t: ^testing.T) {
	a := ecs.thing_make(1)
	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer)
	defer ecs.cmd_buffer_destroy(&buffer)

	// A single byte first pushes the next part to an odd offset.
	record_value(&buffer, a, .Tag, u8(7))
	record_value(&buffer, a, .Target, Aligned{value = 42})

	byte_cmd := buffer.cmds[0].(ecs.Cmd_Set(Kind))
	aligned_cmd := buffer.cmds[1].(ecs.Cmd_Set(Kind))

	testing.expect_value(t, aligned_cmd.offset, 1)
	testing.expect_value(t, ecs.cmd_buffer_get_part(&buffer, byte_cmd.offset, u8), 7)
	testing.expect_value(
		t,
		ecs.cmd_buffer_get_part(&buffer, aligned_cmd.offset, Aligned).value,
		42,
	)
}

// >-------------------------------------------------------------------- Asserts

@(test)
cmd_buffer_record_nil_thing_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer, allocator = assert_allocator())

	testing.expect_assert_message(t, "Cannot record a command for THING_NIL.")
	ecs.cmd_buffer_record_attach(&buffer, .Transform, ecs.thing_make(1), ecs.THING_NIL)
	testing.fail_now(t, "The call did not assert.")
}

@(test)
cmd_buffer_record_nil_part_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer, allocator = assert_allocator())

	testing.expect_assert_message(t, "Cannot record a nil part.")
	ecs.cmd_buffer_record_set(&buffer, ecs.thing_make(1), .Position, nil, size_of(Position))
	testing.fail_now(t, "The call did not assert.")
}

@(test)
cmd_buffer_record_too_big_part_asserts :: proc(t: ^testing.T) {
	// Nothing to check when asserts are compiled out.
	when ODIN_DISABLE_ASSERT do return

	buffer: Cmd_Buffer
	ecs.cmd_buffer_init(&buffer, allocator = assert_allocator())
	// The assert fires before the part is read, so any pointer will do.
	part: Position

	testing.expect_assert_message(
		t,
		"Part size has to be less or equal to CMD_BUFFER_MAX_PART_SIZE.",
	)
	ecs.cmd_buffer_record_set(
		&buffer,
		ecs.thing_make(1),
		.Position,
		&part,
		ecs.CMD_BUFFER_MAX_PART_SIZE + 1,
	)
	testing.fail_now(t, "The call did not assert.")
}
