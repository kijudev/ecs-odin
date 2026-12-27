package ecs

// >--------------------------------------------------------------------- Things

/*
Spawns a thing with no parts.

With a `History` as the last argument, the change is also logged, see `commit`.

Returns THING_NIL when the thing pool is full. The world treats it as dead.
*/
spawn :: proc {
	world_spawn,
	stuff_spawn,
	world_spawn_with_history,
	stuff_spawn_with_history,
}

/*
Kills the thing and removes all its parts. It leaves every hierarchy, and its children there
become roots.

`Commands` record it instead, to run when they are applied: a thing that is dead by
then is skipped, and THING_NIL is not recorded at all. Kinds and types are checked on apply.

With a `History` as the last argument, the change is also logged, see `commit`.

Returns false if the thing is already dead (world and stuff variants).

Asserts:
- every part kind of the thing, and every hierarchy it is in, is declared in the system's writes
  (stuff variant).
*/
kill :: proc {
	world_kill,
	stuff_kill,
	commands_kill,
	world_kill_with_history,
	stuff_kill_with_history,
}

/*
Kills the thing and all its descendants in the hierarchy of `kind`, removing all their parts.
Each one is killed after its descendants, as with `kill`, so it also leaves every other hierarchy
and its children there become roots.

`Commands` record it instead, to run when they are applied: a thing that is dead by
then is skipped, and THING_NIL is not recorded at all. Kinds and types are checked on apply. The descendants are the ones the thing has by then.

With a `History` as the last argument, the change is also logged, see `commit`.

Returns false if the thing is already dead (world and stuff variants).

Asserts:
- `kind` is a registered hierarchy.
- `kind`, and every part kind and hierarchy of every thing in the subtree, is declared in the
  system's writes (stuff variant).
*/
kill_tree :: proc {
	world_kill_tree,
	stuff_kill_tree,
	commands_kill_tree,
	world_kill_tree_with_history,
	stuff_kill_tree_with_history,
}

/*
Checks whether the thing is alive.

Returns false for a stale thing whose slot was reused.
*/
is_alive :: proc {
	world_is_alive,
	stuff_is_alive,
}

/* Counts the things that are alive. */
count_alive :: proc {
	world_count_alive,
	stuff_count_alive,
}

/* Counts the killed thing slots waiting to be reused by `spawn`. */
count_free :: proc {
	world_count_free,
	stuff_count_free,
}

/*
Counts the thing slots ever used, so every thing has an idx below it. Sizes an array indexed by
`thing.idx`, like the `remap` of `merge`.
*/
count_slots :: proc {
	world_count_slots,
	stuff_count_slots,
}

/*
Makes an iterator over every alive thing, in slot order. Advance it with
`for thing in iter(&it)`. Killing things while iterating is fine, the current one included. A
thing spawned while iterating is visited only if its slot is past the iterator.

It walks every slot ever used, so it costs as much as the most things alive at once, not the
things alive now. Meant for tools like inspectors and saving, use queries for game logic.
*/
iter_alive :: proc {
	world_iter_alive,
	stuff_iter_alive,
}

/*
Gets the part kinds the thing has. On a restricted stuff it only has the kinds the system declared
in its reads or writes, the ones `has_part` could ask about.

Returns an empty set for a dead thing.
*/
get_part_kinds :: proc {
	world_get_part_kinds,
	stuff_get_part_kinds,
}

/*
Gets the hierarchy kinds the thing is in, the ones where it has a parent or a child. On a
restricted stuff it only has the kinds the system declared in its reads or writes.

Returns an empty set for a dead thing.
*/
get_hierarchy_kinds :: proc {
	world_get_hierarchy_kinds,
	stuff_get_hierarchy_kinds,
}

// >-------------------------------------------------------------------- Queries

/*
Makes a query ready for the first `iter`. It walks the smallest part set of `include`.

Asserts:
- `include` is not empty.
- no kind is in both `include` and `exclude`.
- every kind of `include` is a registered part.
- the system declared every kind of `include` and `exclude` in its reads or writes (stuff
  variant).
*/
query_make :: proc {
	world_query_make,
	stuff_query_make,
}

/*
Makes a query ready for the first `iter` that walks the part set of `kind` in its order, for
example after `sort_parts_by_key`, instead of the smallest part set of `include`.

Asserts:
- `kind` is in `include`.
- the asserts of `query_make`.
*/
query_make_ordered :: proc {
	world_query_make_ordered,
	stuff_query_make_ordered,
}

/*
Makes a query ready for the first `iter` that walks the order of the hierarchy of `kind`, so a
parent always comes before its children. The hierarchy has to be rebuilt since its last change.
Things in the hierarchy without the parts are skipped, their children are still visited.

Asserts:
- `kind` is a registered hierarchy.
- the hierarchy didn't change since its last rebuild.
- the asserts of `query_make`, with `kind` declared too (stuff variant).
*/
hierarchy_query_make :: proc {
	world_hierarchy_query_make,
	stuff_hierarchy_query_make,
}

/*
Advances a query or iterator, for `for thing in iter(&it)`.

Returns the next thing and true, or false once there are no more. What may change while
iterating depends on the iterator, see its advance proc.
*/
iter :: proc {
	query_iter,
	hierarchy_query_iter,
	hierarchy_children_iter,
	hierarchy_subtree_iter,
	dirty_iter,
	thing_iter,
}

/*
Gets the query's current thing.

Returns THING_NIL before the first `iter` and once it returns false.
*/
get_thing :: proc {
	query_get_thing,
	hierarchy_query_get_thing,
}

// >---------------------------------------------------------------------- Parts

/*
Checks whether the thing has the part. The query variants check the current thing.

Returns false for a dead thing.

Asserts:
- `kind` is a registered part.
- the system declared `kind` in its reads or writes (stuff and query variants).
*/
has_part :: proc {
	world_has_part,
	stuff_has_part,
	query_has_part,
	hierarchy_query_has_part,
}

/*
Gets a copy of the thing's part, for reading. The query variants get it from the current thing.

Returns the part and true, or false if the thing doesn't have it. The query variants return just
the part, the current thing always has it.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its reads or writes (stuff and query variants).
- the query has a current thing that has the part (query variants only).
*/
get_part :: proc {
	world_get_part,
	stuff_get_part,
	query_get_part,
	hierarchy_query_get_part,
}

/*
Gets the thing's part, for writing. The query variants get it from the current thing.

Returns nil if the thing doesn't have the part; the query variants never do (unchecked).
The pointer is valid until any part of this kind is added, removed or sorted. Marks nothing,
call `dirty` for what changed if `kind` is tracked.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff and query variants).
- the query has a current thing that has the part (query variants only).
*/
write_part :: proc {
	world_write_part,
	stuff_write_part,
	query_write_part,
	hierarchy_query_write_part,
}

/*
Gets every part of this kind, packed, in the same order as `get_things`, for reading. Odin can't
make the slice read-only, so writing through it is up to you, use `write_parts` for that.

The slice is valid until any part of this kind is added, removed or sorted.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_parts :: proc {
	world_get_parts,
	stuff_get_parts,
}

/*
Gets every part of this kind, packed, in the same order as `get_things`, for writing.

The slice is valid until any part of this kind is added, removed or sorted. Marks nothing,
call `dirty` for what changed if `kind` is tracked, `dirty(world, kind)` for all of it.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff variant).
*/
write_parts :: proc {
	world_write_parts,
	stuff_write_parts,
}

/*
Gets every thing that has this part, in the same order as `get_parts`.

The slice is valid until any part of this kind is added, removed or sorted.

Asserts:
- `kind` is a registered part.
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_things :: proc {
	world_get_things,
	stuff_get_things,
}

/*
Counts the things that have this part.

Asserts:
- `kind` is a registered part.
- the system declared `kind` in its reads or writes (stuff variant).
*/
count_parts :: proc {
	world_count_parts,
	stuff_count_parts,
}

/*
Sets the thing's part to a copy of `part`, or zeroed without one, adding it or overwriting the one
it has. Marks the thing dirty if `kind` is tracked.

`Commands` record it instead, to run when they are applied: a thing that is dead by
then is skipped, and THING_NIL is not recorded at all. Kinds and types are checked on apply. The part is copied when recorded.

With a `History` as the last argument, the change is also logged, see `commit`.

Returns false if the thing is dead (world and stuff variants).

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff variants).
*/
set_part :: proc {
	world_set_zero,
	world_set_value,
	stuff_set_zero,
	stuff_set_value,
	commands_set_zero,
	commands_set_value,
	world_set_zero_with_history,
	world_set_value_with_history,
	stuff_set_zero_with_history,
	stuff_set_value_with_history,
}

/*
Removes the thing's part.

`Commands` record it instead, to run when they are applied: a thing that is dead by
then is skipped, and THING_NIL is not recorded at all. Kinds and types are checked on apply. A thing without the part by then is skipped too.

With a `History` as the last argument, the change is also logged, see `commit`.

Returns false if the thing is dead or doesn't have the part (world and stuff variants).

Asserts:
- `kind` is a registered part.
- the system declared `kind` in its writes (stuff variant).
*/
remove_part :: proc {
	world_remove_part,
	stuff_remove_part,
	commands_remove_part,
	world_remove_part_with_history,
	stuff_remove_part_with_history,
}

/*
Sorts the parts of `kind` by the key `key` gives for each, smallest first, so `get_parts`,
`get_things` and a `query_make_ordered` on `kind` walk them in that order. Keys are computed once
per part. The sort is not stable, but the same parts in the same order always sort the same way.
It is a snapshot: adding a part appends it and removing one moves the last part into the hole.
Values are only moved, so nothing is marked dirty.

Invalidates every part pointer and slice of this kind, like adding or removing. Don't sort a kind
while iterating it.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff variant).
*/
sort_parts_by_key :: proc {
	world_sort_parts_by_key,
	stuff_sort_parts_by_key,
}

/*
Sorts the parts of `kind` so `less` holds between every part and the ones after it, see
`sort_parts_by_key`. `less` reads the parts in place, prefer `sort_parts_by_key` when the key is
cheap to store.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff variant).
*/
sort_parts_by :: proc {
	world_sort_parts_by,
	stuff_sort_parts_by,
}

/*
Sorts the parts of `kind` by the depth of their thing in the hierarchy `hierarchy`, then by thing
idx, see `sort_parts_by_key`. Things outside the hierarchy count as depth 0, like roots. A walk
over the sorted parts visits every parent before its children, one depth after another. Costs a
few linear passes of a radix sort.

Asserts:
- `kind` is a registered part.
- `hierarchy` is a registered hierarchy, rebuilt since its last change.
- the system declared `kind` in its writes and `hierarchy` in its reads or writes (stuff variant).
*/
sort_parts_by_depth :: proc {
	world_sort_parts_by_depth,
	stuff_sort_parts_by_depth,
}

/*
Checks whether no part of `kind` moved since its last sort: nothing was added or removed, killed
things included. Writing values doesn't count, check `is_dirty` for that when sorting by a value.

Asserts:
- `kind` is a registered part.
- the system declared `kind` in its reads or writes (stuff variant).
*/
is_sorted :: proc {
	world_is_sorted,
	stuff_is_sorted,
}

// >------------------------------------------------------------------ Hierarchy

/*
Attaches `child` as the last child of `parent` in the hierarchy of `kind`, moving it with its
whole subtree if it already has a parent. Does nothing if `child` is already a child of `parent`.
A thing is in a hierarchy only while it has a parent or a child there, so an old root parent left
without children drops out. Killing a thing removes it from every hierarchy and makes its
children roots, see `kill_tree` to kill them too.

`Commands` record it instead, to run when they are applied: a thing that is dead by
then is skipped, and THING_NIL is not recorded at all. Kinds and types are checked on apply. It is also skipped if `parent` has become a descendant of `child` by then.

With a `History` as the last argument, the change is also logged, see `commit`.

Returns false if either thing is dead (world and stuff variants).

Asserts:
- `kind` is a registered hierarchy.
- `child` and `parent` are different things.
- `parent` isn't a descendant of `child` (world and stuff variants).
- the system declared `kind` in its writes (stuff variant).
*/
attach :: proc {
	world_attach,
	stuff_attach,
	commands_attach,
	world_attach_with_history,
	stuff_attach_with_history,
}

/*
Detaches `child` from its parent and makes it a root, with its subtree still attached. A child
without children drops out of the hierarchy instead, and so does a root parent left without
children.

`Commands` record it instead, to run when they are applied: a thing that is dead by
then is skipped, and THING_NIL is not recorded at all. Kinds and types are checked on apply.

With a `History` as the last argument, the change is also logged, see `commit`.

Returns false if `child` is dead or has no parent (world and stuff variants).

Asserts:
- `kind` is a registered hierarchy.
- the system declared `kind` in its writes (stuff variant).
*/
detach :: proc {
	world_detach,
	stuff_detach,
	commands_detach,
	world_detach_with_history,
	stuff_detach_with_history,
}

/*
Gets the thing's parent. The hierarchy query variant gets the parent of the current thing in the
query's hierarchy, read from the links rather than the order.

Returns THING_NIL if the thing is dead, a root or not in the hierarchy.

Asserts:
- `kind` is a registered hierarchy.
- the query has a current thing (hierarchy query variant only).
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_parent :: proc {
	world_get_parent,
	stuff_get_parent,
	hierarchy_query_get_parent,
}

/*
Gets the thing's first child.

Returns THING_NIL if the thing is dead or has no children.

Asserts:
- `kind` is a registered hierarchy.
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_first_child :: proc {
	world_get_first_child,
	stuff_get_first_child,
}

/*
Gets the thing's next sibling. Roots are siblings of each other.

Returns THING_NIL if the thing is dead, the last sibling or not in the hierarchy.

Asserts:
- `kind` is a registered hierarchy.
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_next_sibling :: proc {
	world_get_next_sibling,
	stuff_get_next_sibling,
}

/*
Makes an iterator over the thing's children, in the order they were attached. Advance it with
`for child in iter(&it)`. Attaching, detaching or killing while iterating
is not supported.

A dead thing has no children.

Asserts:
- `kind` is a registered hierarchy.
- the system declared `kind` in its reads or writes (stuff variant).
*/
iter_children :: proc {
	world_iter_children,
	stuff_iter_children,
}

/*
Makes an iterator over the roots, see `iter_children`.

Asserts:
- `kind` is a registered hierarchy.
- the system declared `kind` in its reads or writes (stuff variant).
*/
iter_roots :: proc {
	world_iter_roots,
	stuff_iter_roots,
}

/*
Checks whether `ancestor` is a strict ancestor of `thing`, read from the order.

Returns false if either thing is dead or isn't in the hierarchy.

Asserts:
- `kind` is a registered hierarchy.
- the hierarchy didn't change since its last rebuild.
- the system declared `kind` in its reads or writes (stuff variant).
*/
is_ancestor :: proc {
	world_is_ancestor,
	stuff_is_ancestor,
}

/*
Gets every thing in the hierarchy, as flattened by `world_rebuild_hierarchy`: each tree in
pre-order, roots in the order they became roots. Parents come before their children and every
subtree is a contiguous range, see `get_hierarchy_ends`.

The slice is valid until the next rebuild.

Asserts:
- `kind` is a registered hierarchy.
- the hierarchy didn't change since its last rebuild.
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_hierarchy_order :: proc {
	world_get_hierarchy_order,
	stuff_get_hierarchy_order,
}

/*
Gets the depth of every thing in `get_hierarchy_order`, roots are at depth 0.

The slice is valid until the next rebuild.

Asserts:
- `kind` is a registered hierarchy.
- the hierarchy didn't change since its last rebuild.
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_hierarchy_depths :: proc {
	world_get_hierarchy_depths,
	stuff_get_hierarchy_depths,
}

/*
Gets, for every thing in `get_hierarchy_order`, the position one past its subtree. The subtree of
the thing at `i` is `order[i:ends[i]]`.

The slice is valid until the next rebuild.

Asserts:
- `kind` is a registered hierarchy.
- the hierarchy didn't change since its last rebuild.
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_hierarchy_ends :: proc {
	world_get_hierarchy_ends,
	stuff_get_hierarchy_ends,
}

/*
Gets the thing's subtree from `get_hierarchy_order`, starting with the thing itself.

Returns nil if the thing is dead or isn't in the hierarchy. The slice is valid until the next
rebuild.

Asserts:
- `kind` is a registered hierarchy.
- the hierarchy didn't change since its last rebuild.
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_subtree :: proc {
	world_get_subtree,
	stuff_get_subtree,
}

// >---------------------------------------------------------------------- Dirty

/*
Marks the thing's part dirty, for writes through `write_part`. The query variants mark the
current thing. Without a thing, it marks the whole kind:
- a part: every thing with it, for writes through `write_parts`.
- a stash: its flag, for writes through `write_stash`.

Returns false if the thing is dead or doesn't have the part (thing and query variants only).

Asserts:
- `kind` is tracked, see `world_register_dirty`.
- the system declared `kind` in its writes (stuff and query variants).
- the query has a current thing (query variants only).
*/
dirty :: proc {
	world_dirty,
	stuff_dirty,
	query_dirty,
	hierarchy_query_dirty,
	world_dirty_kind,
	stuff_dirty_kind,
}

/*
Checks whether the thing's part was written since the last clear. Without a thing, it checks the
whole kind, whatever its role:
- a part: some thing was marked since the last `world_clear_dirty`. Can be true when the marked things
  died or lost the part since, never false after a write.
- a stash: it was written since the last `world_clear_dirty`.
- a hierarchy: it changed since its last rebuild, which is what clears it.

Returns false if the thing is dead or doesn't have the part (thing variants only).

Asserts:
- `kind` is tracked, see `world_register_dirty`, unless it is a hierarchy.
- the system declared `kind` in its reads or writes (stuff variants).
*/
is_dirty :: proc {
	world_is_dirty,
	stuff_is_dirty,
	world_is_dirty_kind,
	stuff_is_dirty_kind,
}

/*
Makes an iterator over the things whose part was written since the last clear, for
`for thing in iter(&it)`. Each comes once, alive and with the part, in the order it was
first written. If the whole kind is dirty, it walks every thing with the part instead.

Asserts:
- `kind` is tracked, see `world_register_dirty`.
- the system declared `kind` in its reads or writes (stuff variant).
*/
iter_dirty :: proc {
	world_iter_dirty,
	stuff_iter_dirty,
}

// >-------------------------------------------------------------------- Stashes

/*
Gets a copy of the stash, for reading.

Asserts:
- `kind` is a registered stash.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its reads or writes (stuff variant).
*/
get_stash :: proc {
	world_get_stash,
	stuff_get_stash,
}

/*
Gets the stash, for writing.

The pointer is never nil and stays valid until the world is destroyed. Marks nothing, call
`dirty` if `kind` is tracked.

Asserts:
- `kind` is a registered stash.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff variant).
*/
write_stash :: proc {
	world_write_stash,
	stuff_write_stash,
}

/*
Sets the stash to a copy of `stash`. Marks it dirty if `kind` is tracked.

`Commands` record it instead, to run when they are applied. The stash is copied when
recorded, and kind and type are checked on apply.

With a `History` as the last argument, the change is also logged, see `commit`.

Asserts:
- `kind` is a registered stash.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff variant).
*/
set_stash :: proc {
	world_set_stash,
	stuff_set_stash,
	commands_set_stash,
	world_set_stash_with_history,
	stuff_set_stash_with_history,
}

/*
Applies the commands to the world in record order. They are left untouched, so they
can be applied to several worlds or again later; reset them with `commands_reset` once done.

With a `History` as the last argument, every change they make is also logged, see `commit`.

Asserts:
- every part and stash kind in the commands is registered, and the recorded values match its type.
- every hierarchy kind in the commands is a registered hierarchy.
*/
apply :: proc {
	world_apply,
	world_apply_with_history,
}

// >---------------------------------------------------------------------- Merge

/*
Copies every alive thing of `src` into `dst`, with its parts and hierarchy links. Each src thing
gets a new dst thing, written to `remap[src_thing.idx]`; slots of dead src things get THING_NIL.
`src` is only read, so it can be merged again, into the same world or another. Trees keep their
sibling order, merged roots come after the roots `dst` already has. Stashes, dirty state and sort
order are not merged. Merged parts count as written, so tracked kinds mark them dirty.

`remap` is indexed by idx only: a stale src thing maps to whatever thing took its slot.

Things held in parts, in nested structs and arrays too, are src handles and get remapped: an alive
one to its dst thing, THING_NIL and a stale or dead one to THING_NIL. Things behind pointers,
slices and maps are not part of the value and stay as they are.

With a `History` as the last argument, every change is also logged, see `commit`. Commit once
after to undo the merge as one step.

Returns false, changing nothing, if `dst` has no room for every alive thing of `src`.

Asserts:
- `dst` and `src` are different worlds.
- `remap` has at least `count_slots(src)` entries.
- every part kind of `src` is registered in `dst` with the same type.
- every hierarchy kind of `src` is registered in `dst`.
- no part type of `src` holds a Thing in a union or raw union, merge can't find it there.
*/
merge :: proc {
	world_merge,
	world_merge_with_history,
}

// >-------------------------------------------------------------------- History

/*
Closes the changes logged since the last commit into one step, the unit `undo` and `redo` work
in, under `label`. Does nothing if nothing was logged. Drops the oldest step past the history's
`max_steps`.

Changes to one part or stash within a step fuse into one log, from its value before the step to
its last one; the ones whose bytes end as they started are dropped. Padding can tell equal values
apart, which only keeps a log.

`label` is kept, not copied: pass a string literal or one that outlives the history.
*/
commit :: proc {
	history_commit,
}

/*
Reverts the last applied step, through the normal world procs, so dirty marks fire.

Returns false if there is nothing to undo.

Asserts:
- every change is committed.
- the things the step touches are as it left them; unlogged changes to them break undo.
*/
undo :: proc {
	history_undo,
}

/*
Reapplies the last undone step. A new logged change drops the undone steps.

Returns false if there is nothing to redo.

Asserts:
- every change is committed.
*/
redo :: proc {
	history_redo,
}

/*
Undoes or redoes until `count` steps are applied, e.g. to the step clicked in a history pane.
0 goes back to before the first step.

Asserts:
- every change is committed.
- `count` is in `[0, history_count_undo + history_count_redo]`.
*/
jump :: proc {
	history_jump,
}
