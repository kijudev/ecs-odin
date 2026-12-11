package ecs

import "base:intrinsics"
import "core:fmt"
import "core:mem"

// >-------------------------------------------------------- Constants and Types

Cmd_Offset :: u32
Cmd_Size :: u32

/*
The type of a recorded value, checked against the registered one on apply. It only exists while
asserts are on, so it costs nothing without them.
*/
when ODIN_DISABLE_ASSERT {
	Cmd_Type :: struct {}
} else {
	Cmd_Type :: struct {
		id: typeid,
	}
}

/* Kills `thing`. */
Cmd_Kill :: struct {
	thing: Thing,
}

/*
Sets `thing`'s part of `kind`, adding it or overwriting the one it has, to the `size` bytes at
`offset` in `parts`. A `size` of 0 zeroes it.
*/
Cmd_Set :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	thing:  Thing,
	kind:   K,
	offset: Cmd_Offset,
	size:   Cmd_Size,
	type:   Cmd_Type,
}

/* Removes `thing`'s part of `kind`. */
Cmd_Remove :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	thing: Thing,
	kind:  K,
}

/*
Attaches `child` as the last child of `parent` in the hierarchy of `kind`, or detaches it from
its parent when `parent` is THING_NIL.
*/
Cmd_Link :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	kind:   K,
	child:  Thing,
	parent: Thing,
}

/* Kills `thing` and all its descendants in the hierarchy of `kind`. */
Cmd_Kill_Tree :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	kind:  K,
	thing: Thing,
}

/* Sets the stash of `kind` to the `size` bytes at `offset` in `parts`. */
Cmd_Set_Stash :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	kind:   K,
	offset: Cmd_Offset,
	size:   Cmd_Size,
	type:   Cmd_Type,
}

/* A recorded change to a world. */
Cmd :: union($K: typeid) where intrinsics.type_is_enum(K) {
	Cmd_Kill,
	Cmd_Set(K),
	Cmd_Remove(K),
	Cmd_Link(K),
	Cmd_Kill_Tree(K),
	Cmd_Set_Stash(K),
}

/*
Records changes to apply to a world later, in order. It knows nothing about the world: kinds and
types are only checked when it is applied, see world_apply. Values are copied into `parts` and
the commands refer to them by offset, so values of any type share one buffer.
*/
Commands :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	cmds:  [dynamic]Cmd(K),
	parts: [dynamic]byte,
}

// >----------------------------------------------------------------- Commands

/*
Initializes with room for `capacity` commands and `parts_capacity` bytes of parts,
allocated up front with `allocator`. Both grow as needed.

Asserts:
- `capacity` is not negative.
- `parts_capacity` is between 0 and COMMANDS_MAX_PARTS_CAPACITY.
*/
commands_init :: proc(
	commands: ^Commands($K),
	capacity: int = COMMANDS_DEFAULT_CAPACITY,
	parts_capacity: int = COMMANDS_DEFAULT_PARTS_CAPACITY,
	allocator: mem.Allocator = context.allocator,
) {
	assert(capacity >= 0, "Commands capacity cannot be negative.")
	assert(parts_capacity >= 0, "Commands parts capacity cannot be negative.")
	assert(
		parts_capacity <= COMMANDS_MAX_PARTS_CAPACITY,
		"Commands parts capacity has to be less or equal to COMMANDS_MAX_PARTS_CAPACITY.",
	)

	cmds, cmds_err := make([dynamic]Cmd(K), 0, capacity, allocator)
	if cmds_err != nil do panic("Failed to allocate memory for commands.")

	parts, parts_err := make([dynamic]byte, 0, parts_capacity, allocator)
	if parts_err != nil do panic("Failed to allocate memory for commands.")

	commands^ = Commands(K) {
		cmds  = cmds,
		parts = parts,
	}
}

/* Frees the commands and zeroes them. */
commands_destroy :: proc(commands: ^Commands($K)) {
	delete(commands.cmds)
	delete(commands.parts)
	commands^ = Commands(K){}
}

/* Drops every recorded command and part, keeping the allocated memory. */
commands_reset :: proc(commands: ^Commands($K)) {
	clear(&commands.cmds)
	clear(&commands.parts)
}

/* Counts the recorded commands. */
commands_count_cmds :: proc(commands: ^Commands($K)) -> int {
	return len(commands.cmds)
}

/* See kill. */
commands_kill :: proc(commands: ^Commands($K), thing: Thing) {
	if thing == THING_NIL do return
	record(commands, Cmd_Kill{thing = thing})
}

/* See kill_tree. */
commands_kill_tree :: proc(commands: ^Commands($K), kind: K, thing: Thing) {
	if thing == THING_NIL do return
	record(commands, Cmd_Kill_Tree(K){kind = kind, thing = thing})
}

/* See set. */
commands_set_zero :: proc(commands: ^Commands($K), thing: Thing, kind: K) {
	if thing == THING_NIL do return
	record(
		commands,
		Cmd_Set(K){thing = thing, kind = kind, offset = Cmd_Offset(len(commands.parts))},
	)
}

/* See set. */
commands_set_value :: proc(
	commands: ^Commands($K),
	thing: Thing,
	kind: K,
	part: $T,
) where !intrinsics.type_is_pointer(T),
	T !=
	typeid,
	size_of(T) <=
	COMMANDS_MAX_PART_SIZE {
	if thing == THING_NIL do return

	part := part
	offset := record_part(commands, &part, size_of(T))
	cmd := Cmd_Set(K) {
		thing  = thing,
		kind   = kind,
		offset = offset,
		size   = Cmd_Size(size_of(T)),
	}
	when !ODIN_DISABLE_ASSERT do cmd.type.id = T
	record(commands, cmd)
}

/* See remove. */
commands_remove :: proc(commands: ^Commands($K), thing: Thing, kind: K) {
	if thing == THING_NIL do return
	record(commands, Cmd_Remove(K){thing = thing, kind = kind})
}

/* See attach. */
commands_attach :: proc(commands: ^Commands($K), kind: K, child, parent: Thing) {
	if child == THING_NIL || parent == THING_NIL do return

	fmt.assertf(
		child.idx != parent.idx,
		"Hierarchy thing %v can't be attached to itself.",
		child.idx,
	)
	record(commands, Cmd_Link(K){kind = kind, child = child, parent = parent})
}

/* See detach. */
commands_detach :: proc(commands: ^Commands($K), kind: K, child: Thing) {
	if child == THING_NIL do return
	record(commands, Cmd_Link(K){kind = kind, child = child})
}

/* See set_stash. */
commands_set_stash :: proc(
	commands: ^Commands($K),
	kind: K,
	stash: $T,
) where !intrinsics.type_is_pointer(T),
	T !=
	typeid,
	size_of(T) <=
	COMMANDS_MAX_PART_SIZE {
	stash := stash
	offset := record_part(commands, &stash, size_of(T))
	cmd := Cmd_Set_Stash(K) {
		kind   = kind,
		offset = offset,
		size   = Cmd_Size(size_of(T)),
	}
	when !ODIN_DISABLE_ASSERT do cmd.type.id = T
	record(commands, cmd)
}

/*
Gets the `size` bytes of values at `offset`, as recorded by `commands_set_value` or
`commands_set_stash`.

The slice is valid until the next record or reset.

Asserts:
- the range is inside the recorded parts.
*/
commands_get_bytes :: proc(commands: ^Commands($K), offset: Cmd_Offset, size: Cmd_Size) -> []byte {
	assert(
		int(offset) + int(size) <= len(commands.parts),
		"Command part range is out of the parts buffer bounds.",
	)

	return commands.parts[offset:][:size]
}

// >------------------------------------------------------------------ Internals

@(private = "file")
record :: proc(commands: ^Commands($K), cmd: Cmd(K)) {
	if _, err := append(&commands.cmds, cmd); err != nil {
		panic("Failed to allocate memory for commands.")
	}
}

/*
Copies the value to the end of `parts` and returns its offset.

Panics:
- the parts would grow past COMMANDS_MAX_PARTS_CAPACITY.
*/
@(private = "file")
record_part :: proc(commands: ^Commands($K), part: rawptr, size: int) -> Cmd_Offset {
	if len(commands.parts) + size > COMMANDS_MAX_PARTS_CAPACITY {
		panic("Commands parts size would exceed COMMANDS_MAX_PARTS_CAPACITY.")
	}

	offset := len(commands.parts)
	if size > 0 {
		if _, err := append(&commands.parts, ..mem.byte_slice(part, size)); err != nil do panic("Failed to allocate memory for commands.")
	}

	return Cmd_Offset(offset)
}
