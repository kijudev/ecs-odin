# Overview

- **Things** are entities: a `u32` handle, nothing else.
- **Parts** are components, one type per kind.
- **Stashes** are single values owned by the world (time, input, config).
- **Hierarchies** link things into trees.
- **Systems** are `proc(stuff: Stuff(K))`, scheduled with the kinds they read and write.

`K` is one enum for every part, stash and hierarchy kind. Registering gives a kind its one role
(`world_register_part`, `_stash`, `_hierarchy`); using it in another role asserts. `bit_set[K]`
caps `K` at 128 kinds.

```odin
world: ecs.World(Kind)
ecs.world_init(&world, {capacity = 1024})
ecs.world_register_part(&world, .Position, Position)

thing := ecs.spawn(&world)
ecs.set(&world, thing, .Position, Position{1, 2})   // now

cmds: ecs.Commands(Kind)
ecs.commands_init(&cmds)
ecs.kill(&cmds, thing)                              // recorded
ecs.apply(&world, &cmds)                            // happens here
ecs.commands_reset(&cmds)
```

# API

`api.odin` has the short names. Each is a proc group over the `world_`, `stuff_`, `commands_`,
`query_` and `hierarchy_query_` procs, so the first argument decides what a call does, and a call
it has no proc for doesn't compile. Procs only one handle has keep their prefix
(`world_register_*`, `world_rebuild_hierarchy`, `world_schedule*`, ...).

Mutations are one verb each: `set`, `remove`, `kill`, `kill_tree`, `attach`, `detach`,
`set_stash`. The target decides when they happen:

- **World or Stuff**: now. Returns `false` for a dead thing.
- **Commands**: recorded, runs on `apply`. Returns nothing.

More:

- `set` adds the part or overwrites it: `set(w, t, .Pos, value)`, or `set(w, t, .Tag)` zeroed.
  It is the only way a kind joins a thing.
- `spawn` has no `Commands` form: the thing is needed to record commands for it.
- Hierarchy procs take the kind first: `attach(w, .Transform, child, parent)`.
- Reads and writes are separate procs (Odin has no `const`): `get_part -> (T, bool)` and
  `get_stash -> T` copy, `write_part`, `write_parts` and `write_stash` return pointers.

# Errors

- **Misuse** (unregistered kind, wrong type, index out of range): `assert`. Gone with
  `-disable-assert`.
- **Missing** (dead thing, missing part): `false` or `nil`. A full thing pool makes `spawn` return
  `THING_NIL`, which the world treats as dead.
- **Out of memory**: `panic`. No proc returns an allocator error.

# Things

`Thing` is a bit field: 20-bit `idx`, 12-bit `gen`. `THING_NIL` is zero.

`Thing_Pool` hands out and validates things and stores nothing else. Two arrays, allocated up
front:

- `slots`: one `u16` per idx with `gen`, `is_alive` and `is_held`, so a check is one read.
- `free`: a stack of killed indices.

Behaviour:

- Slot 0 is `THING_NIL`, so capacity `N` holds `N - 1` things.
- Spawning reuses the most recently killed slot and bumps its `gen`, so stale things stay dead.
- `gen` wraps after 4096 reuses of a slot; a thing exactly that stale becomes valid again.
- **Held** slots are for undo: `hold` kills but keeps the slot and its `gen` off the free stack,
  `revive` brings back the same thing, `release` frees it. Held slots count against capacity.
- `iter_alive` walks every slot up to the high-water mark. It is for tooling; use queries for game
  logic. Kills while iterating are safe.
- `get_part_kinds` is the thing's archetype; `get_hierarchy_kinds` checks each hierarchy.

# Parts

`Part_Set` stores one type-erased part type as a paged sparse set:

- `indices`: thing idx to dense idx + 1 (`0` = none), in pages allocated on first use.
- `things`, `parts_data`: dense arrays, grown by doubling. Removing swaps the last part in.

Behaviour:

- Lookups compare the full `Thing`, so a stale thing never sees a reused slot's part.
- Inserting overwrites an existing part; a nil part zeroes it. The source must not point into the
  set.
- Zero-sized parts (tags) store no data.

`Part_Pool(K)` is one set per kind plus the registered type. It asserts kind and type and knows
nothing about liveness or archetypes; the world handles those.

Parts and stashes are plain data: the world copies, overwrites and drops them without running
anything. Keep what they reference in your own pools or arenas.

## Sorting

Every part kind can be sorted. A sort permutes the set in place (things and parts together) using
spares kept on the set.

- `sort_parts_by_key` sorts `(key, slot)` pairs, `sort_parts_by` sorts with `less`. Unstable but
  deterministic.
- `sort_parts_by_depth` radix-sorts packed `u64` keys so parents come before children.
- A sort is a snapshot: inserts and removes break it, overwrites don't. `is_sorted` tells.
- `query_make_ordered` walks a set in its sorted order.

# Stashes

`Stash_Pool(K)` packs one value per stash kind into a fixed buffer allocated at init, so stash
pointers never move. A stash starts zeroed. Registering panics when the buffer is full.

# Archetypes

A thing's archetype is the `bit_set[K]` of its part kinds. `Archetype_Pool(K)` keeps one per idx.

# Hierarchies

`Hierarchy_Set` links things into trees in two layers:

- **Links** (source of truth): `parent`, `first_child`, `next_sibling`, `prev_sibling` per idx.
  Siblings are a circular list, so attach and detach are O(1). Node 0 is a virtual root over all
  roots.
- **Order** (cache): `hierarchy_set_rebuild` writes the pre-order, `depths`, `ends` (a subtree is
  `order[i:ends[i]]`) and positions. Link changes only set `is_dirty`; reading the order while
  dirty asserts. Link reads always work.

Behaviour:

- Rebuilds are explicit: `world_rebuild_hierarchy` / `world_rebuild_hierarchies`.
- A thing is in a hierarchy only while it has a parent or a child; otherwise it drops out.
- Children keep attach order and roots keep the order they became roots, so the order is
  deterministic.
- Killing a thing removes it from every hierarchy and makes its children roots. `kill_tree` kills
  the subtree bottom-up.

`Hierarchy_Pool(K)` holds one set per registered kind, each sized for every thing idx.

# Dirty Tracking

`world_register_dirty` tracks a part or stash kind. `is_dirty(w, kind)` means: a part kind has any
mark, a stash has its flag set, a hierarchy hasn't been rebuilt.

Who marks:

- **The world**, for its own writes: `set` and `set_stash`, direct or applied.
- **You**, for writes through pointers: `dirty(w, thing, kind)`, `dirty(&query, kind)` or
  `dirty(w, kind)` for everything.

A part kind's `Dirty_Set` is a bit per idx plus a list of things in first-write order, so there are
no duplicates and clearing walks only the list. `iter_dirty` skips listed things that died or lost
the part. Once the list is as long as the part count, the set switches to "all" and iterates the
part set instead. A stash is one flag.

Limits:

- Clearing is world-only (`world_clear_dirty`, `world_clear_dirties`), at a sync point.
- Marks made after the last reader and before the clear are lost.
- One set of marks per kind: readers at different rates can't share it.
- Kills and removes aren't reported.

# Commands

`Commands(K)` is a standalone list of changes, recorded with the same verbs as on a world and
applied with `apply(&world, &cmds)`.

- **Apply** runs commands in record order and leaves them as they are, so they can be replayed or
  applied to several worlds. Reset them with `commands_reset`, or they apply again next time.
- **Skips**: commands for things dead by then, and an attach that would close a cycle by then.
  `THING_NIL` is never recorded.
- **Checks** happen on apply, since `Commands` know no world: unregistered kinds, size mismatches
  and, while asserts are on, a wrong type of the same size. The assert points at `apply`, not at
  the record.
- **Values** are copied into one packed byte buffer and must fit `COMMANDS_MAX_PART_SIZE`
  (checked at compile time).

# Systems

```odin
ecs.world_schedule(&world, move, "move", reads = {.Velocity}, writes = {.Position})
ecs.world_schedule_apply(&world, "apply")
ecs.world_run_sync(&world)
```

- Systems conflict when one writes a kind the other reads or writes. Conflicting systems run in
  schedule order. Everything runs on one thread for now.
- Sync points write every kind, so they run alone:
  - `world_schedule_barrier` only orders.
  - `world_schedule_apply` applies `stuff.cmds` and resets it.
  - `world_schedule_exclusive` runs any system alone, e.g. one that rebuilds hierarchies.
- `stuff.cmds` points to `world.system_cmds`, the `Commands` all systems record into.
  `world_reset` drops it along with every thing and stash value; registrations and systems stay.

## Access

A system's `Stuff` carries its `Access` (name, `reads`, `writes`). Every stuff proc asserts
against it:

- Reads (`get_*`, `has_part`, `is_dirty`, hierarchy reads, query makes) need `reads` or `writes`.
- Mutations, `write_*` and `dirty` need `writes`. So `writes` implies `reads`.
- `kill` and `kill_tree` check the thing's whole footprint: every part kind and hierarchy it is
  in, for every thing in the subtree.
- Recording into `stuff.cmds` needs nothing: it is applied at a sync point.

So changes on the stuff are barriers between systems and recorded changes are free. Messages name
the system: "System move writes Position without declaring it in writes."

These checks catch honest mistakes; they are not a sandbox. `stuff.world`,
`stuff_make_unrestricted` and writing through a `get_parts` slice all bypass them.

# Queries

Both query types iterate things with every kind of `include` and none of `exclude`:
`for thing in iter(&query)`. Made from a stuff they are access-checked, from a world they aren't.
`has_part`, `get_part`, `write_part` and `dirty` work on the current thing.

- `Query` (`query_make`) walks the smallest set of `include`. With a single kind and no `exclude`
  it checks no archetypes. `query_make_ordered` walks a chosen kind's set in its sorted order.
- `Hierarchy_Query` (`hierarchy_query_make`) walks a hierarchy's order, parents before children.
  Things without the parts are skipped but their children aren't. Making one asserts the
  hierarchy is rebuilt. Only it has `get_parent`, `hierarchy_query_get_parent_part`,
  `hierarchy_query_get_depth` and `hierarchy_query_skip_subtree` (O(1)).

Adding or removing included parts while iterating can skip or repeat things; record into `Commands`
instead.

# Memory

`N` is `capacity` (default 65536), `B` is `size_of(bit_set[K])`. Nothing shrinks; only
`world_destroy` frees.

- `static_allocator`: everything sized at setup, allocated in `world_init` and `world_register_*`,
  freed in `world_destroy`. An arena fits.
- `dynamic_allocator`: everything that grows during play.

**Inline in `World`:** ~770 B per kind of `K` (mostly part set page tables).

**Static:**

- Thing pool: `6 × N`, 384 KiB.
- Archetype pool: `B × N`, 64 KiB for up to 8 kinds.
- Stash pool: `stash_capacity`, 64 KiB.
- System pool: `56 × S + S²` for `S` systems, 7.5 KiB for 64.
- Each hierarchy: `30 × N`, 1.9 MiB. The largest fixed cost.
- Each dirty-tracked part kind: `N / 8`, 8 KiB.

**Dynamic:**

- `system_cmds`: `32 × cmd_capacity + cmd_parts_capacity`, 12 KiB, grows to its peak.
- Each part kind: 64 KiB per index page in use (up to 4 MiB), plus `4 + size_of(T)` bytes per
  part, with the capacity rounded up to a power of two.
- Each dirty list: `4 ×` the most things marked between clears.

Example: 4 kinds, one hierarchy and a 16 B part on 1000 things is 2.4 MiB static and 96 KiB
dynamic.
