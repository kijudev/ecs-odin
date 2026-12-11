package ecs

// >--------------------------------------------------------------------- Things

/*
Spawns a thing with no parts.

Returns THING_NIL when the thing pool is full. The world treats it as dead.
*/
spawn :: proc {
	world_spawn,
	stuff_spawn,
}

/*
Kills the thing and removes all its parts. It leaves every hierarchy, and its children there
become roots.

Returns false if the thing is already dead.

Asserts:
- every part kind of the thing, and every hierarchy it is in, is declared in the system's writes
  (stuff variant).
*/
kill_now :: proc {
	world_kill_now,
	stuff_kill_now,
}

/*
Records a kill to run on the next apply. A thing that is dead by then is skipped, and THING_NIL
is not recorded at all.
*/
kill_later :: proc {
	world_kill_later,
	stuff_kill_later,
}

/*
Kills the thing and all its descendants in the hierarchy of `kind`, removing all their parts.
Each one is killed after its descendants, as with `kill_now`, so it also leaves every other
hierarchy and its children there become roots.

Returns false if the thing is already dead.

Asserts:
- `kind` is a registered hierarchy.
- `kind`, and every part kind and hierarchy of every thing in the subtree, is declared in the
  system's writes (stuff variant).
*/
kill_tree_now :: proc {
	world_kill_tree_now,
	stuff_kill_tree_now,
}

/*
Records a `kill_tree_now` to run on the next apply. The descendants are the ones the thing has by
then. A thing that is dead by then is skipped, and THING_NIL is not recorded at all.

Asserts:
- `kind` is a registered hierarchy.
*/
kill_tree_later :: proc {
	world_kill_tree_later,
	stuff_kill_tree_later,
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
in its reads or writes, the ones `has` could ask about.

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
	thing_pool_iter,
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
has :: proc {
	world_has,
	stuff_has,
	query_has,
	hierarchy_query_has,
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
The pointer is valid until any part of this kind is added, removed or sorted. Marks the
thing dirty if `kind` is tracked, see `world_register_dirty`. The mark happens here, writing through a
pointer kept from earlier marks nothing.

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

The slice is valid until any part of this kind is added, removed or sorted. Marks the
whole kind dirty if it is tracked, see `world_register_dirty`.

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
Like `write_part`, but never marks the thing dirty. For systems that decide themselves what
counts as changed: write unmarked, then `mark_dirty` what did.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff and query variants).
- the query has a current thing that has the part (query variants only).
*/
write_part_unmarked :: proc {
	world_write_part_unmarked,
	stuff_write_part_unmarked,
	query_write_part_unmarked,
	hierarchy_query_write_part_unmarked,
}

/*
Like `write_parts`, but never marks the kind dirty, see `write_part_unmarked`.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff variant).
*/
write_parts_unmarked :: proc {
	world_write_parts_unmarked,
	stuff_write_parts_unmarked,
}

/*
Like `write_part_unmarked`, but doesn't check the system's access either: the full escape hatch.
The scheduler only orders what is declared, so an undeclared write can race with other systems
once they run in parallel. Prefer declaring the kind, or `schedule_exclusive`.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the query has a current thing that has the part (query variants only).
*/
write_part_unchecked :: proc {
	world_write_part_unmarked,
	stuff_write_part_unchecked,
	query_write_part_unchecked,
	hierarchy_query_write_part_unchecked,
}

/*
Like `write_parts_unmarked`, but doesn't check the system's access either, see
`write_part_unchecked`.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
*/
write_parts_unchecked :: proc {
	world_write_parts_unmarked,
	stuff_write_parts_unchecked,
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
Sets the thing's part to a copy of `part`, adding it or overwriting the one it has. Overwriting
runs `destroy` on the old part. Marks the thing dirty if `kind` is tracked.

Returns the part in the world, or nil if the thing is dead. The pointer is valid until any part of
this kind is added, removed or sorted.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff variant).
*/
set_now :: proc {
	world_set_now,
	stuff_set_now,
}

/*
Adds a zeroed part to the thing, or zeroes the one it has. Meant for tags, where there is no
value to set. Marks the thing dirty if `kind` is tracked.

Returns false if the thing is dead.

Asserts:
- `kind` is a registered part.
- the system declared `kind` in its writes (stuff variant).
*/
add_now :: proc {
	world_add_now,
	stuff_add_now,
}

/*
Removes the thing's part and runs `destroy` on it.

Returns false if the thing is dead or doesn't have the part.

Asserts:
- `kind` is a registered part.
- the system declared `kind` in its writes (stuff variant).
*/
remove_now :: proc {
	world_remove_now,
	stuff_remove_now,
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

/*
Records a `set_now` to run on the next apply. The part is copied when recorded. A thing that is dead
by then is skipped, and THING_NIL is not recorded at all.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
*/
set_later :: proc {
	world_set_later,
	stuff_set_later,
}

/*
Records a write of a copy of `part` to run on the next apply, like assigning through `write_part`.
Unlike `set_later`, it never adds the part: a thing that doesn't have it by then, or is dead, is
skipped. THING_NIL is not recorded at all. Overwriting runs `destroy` on the old part and marks the
thing dirty if `kind` is tracked.

Asserts:
- `kind` is a registered part.
- `T` is the type `kind` was registered with.
*/
write_later :: proc {
	world_write_later,
	stuff_write_later,
}

/*
Records an `add_now` to run on the next apply. A thing that is dead by then is skipped, and
THING_NIL is not recorded at all.

Asserts:
- `kind` is a registered part.
*/
add_later :: proc {
	world_add_later,
	stuff_add_later,
}

/*
Records a `remove_now` to run on the next apply. A thing that is dead by then, or no longer has
the part, is skipped, and THING_NIL is not recorded at all.

Asserts:
- `kind` is a registered part.
*/
remove_later :: proc {
	world_remove_later,
	stuff_remove_later,
}

// >------------------------------------------------------------------ Hierarchy

/*
Attaches `child` as the last child of `parent` in the hierarchy of `kind`, moving it with its
whole subtree if it already has a parent. Does nothing if `child` is already a child of `parent`.
A thing is in a hierarchy only while it has a parent or a child there, so an old root parent left
without children drops out. Killing a thing removes it from every hierarchy and makes its
children roots, see `kill_tree_now` to kill them too.

Returns false if either thing is dead.

Asserts:
- `kind` is a registered hierarchy.
- `child` and `parent` are different things.
- `parent` isn't a descendant of `child`.
- the system declared `kind` in its writes (stuff variant).
*/
attach_now :: proc {
	world_attach_now,
	stuff_attach_now,
}

/*
Records an `attach_now` to run on the next apply. It is skipped if either thing is dead by then,
or if `parent` has become a descendant of `child`. THING_NIL is not recorded at all.

Asserts:
- `kind` is a registered hierarchy.
- `child` and `parent` are different things.
*/
attach_later :: proc {
	world_attach_later,
	stuff_attach_later,
}

/*
Detaches `child` from its parent and makes it a root, with its subtree still attached. A child
without children drops out of the hierarchy instead, and so does a root parent left without
children.

Returns false if `child` is dead or has no parent.

Asserts:
- `kind` is a registered hierarchy.
- the system declared `kind` in its writes (stuff variant).
*/
detach_now :: proc {
	world_detach_now,
	stuff_detach_now,
}

/*
Records a `detach_now` to run on the next apply. It is skipped if `child` is dead or has no parent
by then, and THING_NIL is not recorded at all.

Asserts:
- `kind` is a registered hierarchy.
*/
detach_later :: proc {
	world_detach_later,
	stuff_detach_later,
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
Marks the thing's part, or the stash when no thing is given, dirty without writing it, for changes
the write procs can't see.

Returns false if the thing is dead or doesn't have the part (part variants only).

Asserts:
- `kind` is tracked, see `world_register_dirty`.
- the system declared `kind` in its writes (stuff variants).
*/
mark_dirty :: proc {
	world_mark_dirty,
	stuff_mark_dirty,
	world_mark_stash_dirty,
	stuff_mark_stash_dirty,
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
	world_is_kind_dirty,
	stuff_is_kind_dirty,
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

The pointer is never nil and stays valid until the world is destroyed. Marks the stash dirty if
`kind` is tracked, see `world_register_dirty`.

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
Like `write_stash`, but never marks the stash dirty, see `write_part_unmarked`.

Asserts:
- `kind` is a registered stash.
- `T` is the type `kind` was registered with.
- the system declared `kind` in its writes (stuff variant).
*/
write_stash_unmarked :: proc {
	world_write_stash_unmarked,
	stuff_write_stash_unmarked,
}

/*
Like `write_stash_unmarked`, but doesn't check the system's access either, see
`write_part_unchecked`.

Asserts:
- `kind` is a registered stash.
- `T` is the type `kind` was registered with.
*/
write_stash_unchecked :: proc {
	world_write_stash_unmarked,
	stuff_write_stash_unchecked,
}
