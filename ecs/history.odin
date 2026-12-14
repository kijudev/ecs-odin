package ecs

import "base:intrinsics"
import "core:fmt"
import "core:mem"

// >-------------------------------------------------------- Constants and Types

/*
Undo and redo for the changes made with a history, e.g. `set_part(&world, thing, .Pos, pos, &history)`.
Every change appends logs, `commit` closes them into one step, and `undo` and `redo` move between
steps. It only knows what was logged into it: unlogged changes to the same things break undo.

`logs` is one flat array and `steps` holds where each committed step ends, in `logs` and `bytes`.
Logs past the last step are not committed yet. `cursor` counts the applied steps; the ones after
it were undone and the next logged change drops them.

Changes to one part, or one stash, fuse within a step: its first log keeps the value from before
the step and takes every later value. `fused` maps a thing and kind to that log, a nil thing for
a stash.
*/
History :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	logs:      [dynamic]Log(K),
	bytes:     [dynamic]byte,
	steps:     [dynamic]History_Step,
	fused:     map[u64]int,
	cursor:    int,
	max_steps: int,
}

/* Where a step ends, in `logs` and `bytes`, and the label it was committed with. */
History_Step :: struct {
	logs:  int,
	bytes: int,
	label: string,
}

/* One logged change. */
Log :: union($K: typeid) where intrinsics.type_is_enum(K) {
	Log_Spawn,
	Log_Kill,
	Log_Part(K),
	Log_Stash(K),
	Log_Link(K),
}

/* `thing` was spawned. Undo holds its slot, redo revives it. */
Log_Spawn :: struct {
	thing: Thing,
}

/* `thing` was killed, after its parts and links were logged. Its slot is held so undo can revive it. */
Log_Kill :: struct {
	thing: Thing,
}

/* `thing`'s part of `kind` went from `from` to `to`. An absent value means no part. */
Log_Part :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	thing: Thing,
	kind:  K,
	from:  Log_Value,
	to:    Log_Value,
}

/* The stash of `kind` went from `from` to `to`. */
Log_Stash :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	kind: K,
	from: Log_Value,
	to:   Log_Value,
}

/* `child` moved from `from` to under `to` in the hierarchy of `kind`. A nil `to` detached it. */
Log_Link :: struct($K: typeid) where intrinsics.type_is_enum(K) {
	kind:  K,
	child: Thing,
	from:  Log_Thing,
	to:    Thing,
}

/* A value copied into the history's `bytes`. */
Log_Value :: struct {
	offset:  int,
	size:    int,
	present: bool,
}

/*
Where a thing was in a hierarchy: its parent, the sibling before it and, when the parent is a
root, the root before the parent. A nil `parent` means a root, or not in the hierarchy.
*/
Log_Thing :: struct {
	parent:      Thing,
	prev:        Thing,
	parent_prev: Thing,
}

// >-------------------------------------------------------------------- History

/*
Initializes an empty history. `max_steps` caps the steps kept, dropping the oldest on commit; 0
keeps them all. Nothing is allocated until the first log.

Asserts:
- `max_steps` is not negative.
*/
history_init :: proc(history: ^History($K), max_steps := 0, allocator := context.allocator) {
	fmt.assertf(max_steps >= 0, "History max_steps cannot be negative, got %v.", max_steps)

	history^ = History(K) {
		logs      = make([dynamic]Log(K), allocator),
		bytes     = make([dynamic]byte, allocator),
		steps     = make([dynamic]History_Step, allocator),
		fused     = make(map[u64]int, allocator),
		max_steps = max_steps,
	}
}

/*
Frees the history and zeroes it. Things it holds stay held, call `history_reset` first if the
world lives on.
*/
history_destroy :: proc(history: ^History($K)) {
	delete(history.logs)
	delete(history.bytes)
	delete(history.steps)
	delete(history.fused)
	history^ = History(K){}
}

/* Drops every log and step and releases the things the history holds, keeping the memory. */
history_reset :: proc(history: ^History($K), world: ^World(K)) {
	applied := step_end(history, history.cursor).logs
	committed := step_end(history, len(history.steps)).logs
	release_held(world, history.logs[:applied], true)
	release_held(world, history.logs[applied:committed], false)
	release_held(world, history.logs[committed:], true)

	clear(&history.logs)
	clear(&history.bytes)
	clear(&history.steps)
	clear(&history.fused)
	history.cursor = 0
}

/* See commit. */
history_commit :: proc(history: ^History($K), world: ^World(K), label: string) {
	clear(&history.fused)

	// Drop the fused logs that ended where they started.
	last := step_end(history, len(history.steps))
	kept := last.logs
	for log in history.logs[last.logs:] {
		if is_noop(history, log) do continue
		history.logs[kept] = log
		kept += 1
	}

	resize(&history.logs, kept)
	if kept == last.logs {
		resize(&history.bytes, last.bytes)
		return
	}

	step := History_Step{len(history.logs), len(history.bytes), label}
	if _, err := append(&history.steps, step); err != nil do panic("Failed to allocate memory for history.")
	history.cursor = len(history.steps)

	if history.max_steps > 0 && len(history.steps) > history.max_steps {
		drop_first_step(world, history)
	}
}

/* See undo. */
history_undo :: proc(history: ^History($K), world: ^World(K)) -> bool {
	assert_committed(history)
	if history.cursor == 0 do return false

	start := step_end(history, history.cursor - 1).logs
	end := step_end(history, history.cursor).logs
	#reverse for log in history.logs[start:end] do undo_log(world, history, log)

	history.cursor -= 1
	return true
}

/* See redo. */
history_redo :: proc(history: ^History($K), world: ^World(K)) -> bool {
	assert_committed(history)
	if history.cursor == len(history.steps) do return false

	start := step_end(history, history.cursor).logs
	end := step_end(history, history.cursor + 1).logs
	for log in history.logs[start:end] do redo_log(world, history, log)

	history.cursor += 1
	return true
}

/* See jump. */
history_jump :: proc(history: ^History($K), world: ^World(K), count: int) {
	fmt.assertf(
		count >= 0 && count <= len(history.steps),
		"History jump count %v is out of range [0, %v].",
		count,
		len(history.steps),
	)

	for history.cursor > count do history_undo(history, world)
	for history.cursor < count do history_redo(history, world)
}

/*
Returns the label of step `index`, oldest first. The first `history_count_undo` steps are applied,
the rest were undone. Indices shift down when `max_steps` drops the oldest step.

Asserts:
- `index` is in `[0, history_count_undo + history_count_redo)`.
*/
history_label :: proc(history: ^History($K), index: int) -> string {
	fmt.assertf(
		index >= 0 && index < len(history.steps),
		"History step index %v is out of range [0, %v).",
		index,
		len(history.steps),
	)

	return history.steps[index].label
}

/* Counts the steps `undo` can go back. */
history_count_undo :: proc(history: ^History($K)) -> int {
	return history.cursor
}

/* Counts the steps `redo` can go forward. */
history_count_redo :: proc(history: ^History($K)) -> int {
	return len(history.steps) - history.cursor
}

// >-------------------------------------------------------------- World History

/* See spawn. */
world_spawn_with_history :: proc(world: ^World($K), history: ^History(K)) -> Thing {
	begin(world, history)
	thing := world_spawn(world)

	if thing != THING_NIL do add_log(history, Log_Spawn{thing})
	return thing
}

/* See kill. */
world_kill_with_history :: proc(world: ^World($K), thing: Thing, history: ^History(K)) -> bool {
	if !thing_pool_is_alive(&world.thing_pool, thing) do return false

	for kind in world.hierarchy_pool.registered {
		set := &world.hierarchy_pool.sets[kind]

		for child := hierarchy_set_get_first_child(set, thing);
		    child != THING_NIL;
		    child = hierarchy_set_get_first_child(set, thing) {
			link_with_history(world, kind, child, THING_NIL, history)
		}

		link_with_history(world, kind, thing, THING_NIL, history)
	}

	for kind in archetype_pool_get(&world.archetype_pool, thing) {
		world_remove_part_with_history(world, thing, kind, history)
	}

	begin(world, history)
	hold(world, thing)
	add_log(history, Log_Kill{thing})

	return true
}

/* See kill_tree. */
world_kill_tree_with_history :: proc(
	world: ^World($K),
	kind: K,
	thing: Thing,
	history: ^History(K),
) -> bool {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, thing) do return false

	cur := thing
	for {
		for {
			child := hierarchy_set_get_first_child(set, cur)
			if child == THING_NIL do break
			cur = child
		}

		if cur == thing do break

		parent := hierarchy_set_get_parent(set, cur)
		world_kill_with_history(world, cur, history)
		cur = parent
	}

	world_kill_with_history(world, thing, history)
	return true
}

/* See set_part. */
world_set_zero_with_history :: proc(
	world: ^World($K),
	thing: Thing,
	kind: K,
	history: ^History(K),
) -> bool {
	return set_raw_with_history(world, thing, kind, nil, history)
}

/* See set_part. */
world_set_value_with_history :: proc(
	world: ^World($K),
	thing: Thing,
	kind: K,
	part: $T,
	history: ^History(K),
) -> bool where !intrinsics.type_is_pointer(T),
	T !=
	typeid {
	part_pool_assert_type(&world.part_pool, kind, T)
	part := part

	return set_raw_with_history(world, thing, kind, &part, history)
}

/* See remove_part. */
world_remove_part_with_history :: proc(
	world: ^World($K),
	thing: Thing,
	kind: K,
	history: ^History(K),
) -> bool {
	if !thing_pool_is_alive(&world.thing_pool, thing) do return false
	if !part_pool_has(&world.part_pool, thing, kind) do return false

	begin(world, history)
	to := log_to(world, history, thing, kind)
	world_remove_part(world, thing, kind)
	to.present = false

	return true
}

/* See attach. */
world_attach_with_history :: proc(
	world: ^World($K),
	kind: K,
	child, parent: Thing,
	history: ^History(K),
) -> bool {
	if parent == THING_NIL do return false
	return link_with_history(world, kind, child, parent, history)
}

/* See detach. */
world_detach_with_history :: proc(
	world: ^World($K),
	kind: K,
	child: Thing,
	history: ^History(K),
) -> bool {
	return link_with_history(world, kind, child, THING_NIL, history)
}

/* See set_stash. */
world_set_stash_with_history :: proc(
	world: ^World($K),
	kind: K,
	stash: $T,
	history: ^History(K),
) where !intrinsics.type_is_pointer(T),
	T !=
	typeid {
	stash_pool_assert_type(&world.stash_pool, kind, T)
	stash := stash

	set_stash_raw_with_history(world, kind, &stash, history)
}

/* See apply. */
world_apply_with_history :: proc(world: ^World($K), commands: ^Commands(K), history: ^History(K)) {
	apply_commands(world, commands, history, true)
}

// >------------------------------------------------------------------ Internals

/* Sets the part from raw bytes and logs it, see set_raw. */
@(private)
set_raw_with_history :: proc(
	world: ^World($K),
	thing: Thing,
	kind: K,
	part: rawptr,
	history: ^History(K),
) -> bool {
	part_pool_assert_registered(&world.part_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, thing) do return false

	begin(world, history)
	to := log_to(world, history, thing, kind)
	set_raw(world, thing, kind, part)
	save_part(world, history, thing, kind, to)
	return true
}

/* Sets the stash from raw bytes and logs it, see set_stash_raw. */
@(private)
set_stash_raw_with_history :: proc(
	world: ^World($K),
	kind: K,
	stash: rawptr,
	history: ^History(K),
) {
	begin(world, history)
	to := log_to(world, history, THING_NIL, kind)
	set_stash_raw(world, kind, stash)
	save_stash(world, history, kind, to)
}

/* Attaches `child` to `parent`, or detaches it for a nil `parent`, and logs where it was. */
@(private)
link_with_history :: proc(
	world: ^World($K),
	kind: K,
	child, parent: Thing,
	history: ^History(K),
) -> bool {
	set := hierarchy_pool_get_set(&world.hierarchy_pool, kind)
	if !thing_pool_is_alive(&world.thing_pool, child) do return false
	if parent != THING_NIL && !thing_pool_is_alive(&world.thing_pool, parent) do return false

	from := Log_Thing {
		parent = hierarchy_set_get_parent(set, child),
		prev   = hierarchy_set_get_prev_sibling(set, child),
	}

	if from.parent == parent do return parent != THING_NIL
	if from.parent != THING_NIL && hierarchy_set_get_parent(set, from.parent) == THING_NIL {
		from.parent_prev = hierarchy_set_get_prev_sibling(set, from.parent)
	}

	begin(world, history)
	if parent == THING_NIL {
		hierarchy_set_detach(set, child)
	} else {
		hierarchy_set_attach(set, child, parent)
	}

	add_log(history, Log_Link(K){kind, child, from, parent})
	return true
}

@(private = "file")
undo_log :: proc(world: ^World($K), history: ^History(K), log: Log(K)) {
	switch l in log {
	case Log_Spawn:
		fmt.assertf(
			world_get_part_kinds(world, l.thing) == {} &&
			world_get_hierarchy_kinds(world, l.thing) == {},
			"Cannot undo spawning thing %v, it has parts or links the history didn't log.",
			l.thing.idx,
		)
		hold(world, l.thing)

	case Log_Kill:
		thing_pool_revive(&world.thing_pool, l.thing)

	case Log_Part(K):
		put_part(world, history, l.thing, l.kind, l.from)

	case Log_Stash(K):
		set_stash_raw(world, l.kind, value_data(history, l.from))

	case Log_Link(K):
		set := hierarchy_pool_get_set(&world.hierarchy_pool, l.kind)
		if l.from.parent != THING_NIL {
			hierarchy_set_attach_after(
				set,
				l.child,
				l.from.parent,
				l.from.prev,
				l.from.parent_prev,
			)
			break
		}

		// A former root becomes a root again, a former outsider drops out.
		hierarchy_set_detach(set, l.child)
		if hierarchy_set_has(set, l.child) {
			hierarchy_set_attach_after(set, l.child, THING_NIL, l.from.prev, THING_NIL)
		}
	}
}

@(private = "file")
redo_log :: proc(world: ^World($K), history: ^History(K), log: Log(K)) {
	switch l in log {
	case Log_Spawn:
		thing_pool_revive(&world.thing_pool, l.thing)

	case Log_Kill:
		hold(world, l.thing)

	case Log_Part(K):
		put_part(world, history, l.thing, l.kind, l.to)

	case Log_Stash(K):
		set_stash_raw(world, l.kind, value_data(history, l.to))

	case Log_Link(K):
		if l.to == THING_NIL {
			world_detach(world, l.kind, l.child)
		} else {
			world_attach(world, l.kind, l.child, l.to)
		}
	}
}

/* Drops the undone steps before a new change, releasing the things only they held. */
@(private = "file")
begin :: proc(world: ^World($K), history: ^History(K)) {
	if history.cursor == len(history.steps) do return

	start := step_end(history, history.cursor)
	release_held(world, history.logs[start.logs:], false)

	resize(&history.logs, start.logs)
	resize(&history.bytes, start.bytes)
	resize(&history.steps, history.cursor)
}

/* Drops the oldest step to stay within `max_steps`. */
@(private = "file")
drop_first_step :: proc(world: ^World($K), history: ^History(K)) {
	first := history.steps[0]
	release_held(world, history.logs[:first.logs], true)

	remove_range(&history.logs, 0, first.logs)
	remove_range(&history.bytes, 0, first.bytes)
	ordered_remove(&history.steps, 0)
	history.cursor -= 1

	for &step in history.steps {
		step.logs -= first.logs
		step.bytes -= first.bytes
	}

	for &log in history.logs {
		#partial switch &l in log {
		case Log_Part(K):
			l.from.offset -= first.bytes
			l.to.offset -= first.bytes
		case Log_Stash(K):
			l.from.offset -= first.bytes
			l.to.offset -= first.bytes
		}
	}
}

/*
Releases the slots these logs hold: an applied kill holds its thing, and so does an undone spawn.
*/
@(private = "file")
release_held :: proc(world: ^World($K), logs: []Log(K), applied: bool) {
	for log in logs {
		#partial switch l in log {
		case Log_Kill:
			if applied do thing_pool_release(&world.thing_pool, l.thing)
		case Log_Spawn:
			if !applied do thing_pool_release(&world.thing_pool, l.thing)
		}
	}
}

/* Kills the thing but holds its slot. Its parts and links have to be gone already. */
@(private = "file")
hold :: proc(world: ^World($K), thing: Thing) {
	dirty_pool_remove_all(&world.dirty_pool, thing)
	held := thing_pool_hold(&world.thing_pool, thing)
	fmt.assertf(held, "History thing %v is already dead.", thing.idx)
}

@(private = "file")
put_part :: proc(
	world: ^World($K),
	history: ^History(K),
	thing: Thing,
	kind: K,
	value: Log_Value,
) {
	if !value.present {
		world_remove_part(world, thing, kind)
		return
	}

	alive := set_raw(world, thing, kind, value_data(history, value))
	fmt.assertf(alive, "History thing %v is dead.", thing.idx)
}

/*
Returns where the step's log of `thing`'s part of `kind`, or the stash of `kind` for a nil thing,
keeps its new value. Logs it first, saving the value from before, if the step has no log of it yet.
*/
@(private = "file")
log_to :: proc(world: ^World($K), history: ^History(K), thing: Thing, kind: K) -> ^Log_Value {
	key := u64(transmute(u32)thing) << 32 | u64(kind)
	index, found := history.fused[key]
	if !found {
		index = len(history.logs)
		history.fused[key] = index

		from: Log_Value
		if thing == THING_NIL {
			save_stash(world, history, kind, &from)
			add_log(history, Log_Stash(K){kind = kind, from = from})
		} else {
			save_part(world, history, thing, kind, &from)
			add_log(history, Log_Part(K){thing = thing, kind = kind, from = from})
		}
	}

	#partial switch &l in history.logs[index] {
	case Log_Part(K):
		return &l.to
	case Log_Stash(K):
		return &l.to
	}
	unreachable()
}

@(private = "file")
save_part :: proc(
	world: ^World($K),
	history: ^History(K),
	thing: Thing,
	kind: K,
	value: ^Log_Value,
) {
	set := &world.part_pool.sets[kind]
	save(history, value, part_set_get(set, thing), set.part_size)
}

@(private = "file")
save_stash :: proc(world: ^World($K), history: ^History(K), kind: K, value: ^Log_Value) {
	stash := stash_pool_get_raw(&world.stash_pool, kind)
	save(history, value, stash, type_info_of(world.stash_pool.types[kind]).size)
}

/* Saves `data` into `value`, over its bytes when it has them. A nil `data` means absent. */
@(private = "file")
save :: proc(history: ^History($K), value: ^Log_Value, data: rawptr, size: int) {
	value.present = data != nil
	if !value.present || size == 0 do return

	if value.size == size {
		mem.copy(&history.bytes[value.offset], data, size)
		return
	}

	value^ = Log_Value{len(history.bytes), size, true}
	if _, err := append(&history.bytes, ..mem.byte_slice(data, size)); err != nil do panic("Failed to allocate memory for history.")
}

/* Whether the log is a part or stash change that ended where it started. */
@(private = "file")
is_noop :: proc(history: ^History($K), log: Log(K)) -> bool {
	from, to: Log_Value
	#partial switch l in log {
	case Log_Part(K):
		from, to = l.from, l.to
	case Log_Stash(K):
		from, to = l.from, l.to
	case:
		return false
	}

	if from.present != to.present do return false
	if !from.present || from.size == 0 do return true
	return mem.compare_ptrs(value_data(history, from), value_data(history, to), from.size) == 0
}

@(private = "file")
value_data :: proc(history: ^History($K), value: Log_Value) -> rawptr {
	if value.size == 0 do return nil
	return &history.bytes[value.offset]
}

@(private = "file")
add_log :: proc(history: ^History($K), log: Log(K)) {
	if _, err := append(&history.logs, log); err != nil do panic("Failed to allocate memory for history.")
}

@(private = "file")
step_end :: proc(history: ^History($K), steps: int) -> History_Step {
	return steps == 0 ? {} : history.steps[steps - 1]
}

@(private = "file", disabled = ODIN_DISABLE_ASSERT)
assert_committed :: proc(history: ^History($K)) {
	assert(
		len(history.logs) == step_end(history, len(history.steps)).logs,
		"History has changes that are not committed, call commit first.",
	)
}
