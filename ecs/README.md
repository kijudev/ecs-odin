# Errors

There are only three cases:

- **You used it wrong** (an unregistered kind, a mismatched type, an index out of range):
  `assert`. These go away with `-disable-assert`.
- **Something just isn't there** (a dead thing, a missing part): you get `false` or `nil` back.
  When the thing pool is full, `spawn` returns `THING_NIL`. The world treats it as dead, so a
  failed spawn is harmless there. The lower-level pools assert on it instead.
- **Out of memory**: `panic`. No proc returns an allocator error. If that matters, size the pools
  up front or pass an allocator that can't fail.

# Handles

`Handle($T)` is an opaque, typed handle. It wraps a `u32` bit field with two parts: 20-bit `idx`
and a 12-bit `gen` counter. `T` is only a tag, so `Handle(Texture)` and `Handle(Mesh)` can't be
mixed up, at no runtime cost. A zeroed handle is nil.

`Handle_Pool($T)` only hands out and validates handles; it stores no data. Anything that needs
data per handle keeps its own array indexed by `handle.idx` and checks the handle against the
pool before touching it.

The pool consists of two fixed-size arrays allocated up front:

- `slots` - one `Handle_Slot` per index, a `u16` bit field packing the 12-bit `gen` and an `is_alive` flag.
  Keeping both in one slot means checking a handle is a single memory read.
- `free` - a stack of killed indices that can be reused.

Slot `0` is reserved for the nil handle, so a pool of capacity `N` holds at most `N - 1` handles.
`slots_next` is the next never-used index. Spawning pops from the free stack first and only
takes a fresh slot when the stack is empty. Reusing a slot bumps its `gen`, which invalidates
stale handles to it. Fresh slots start at `gen = 0`.

The free stack also leaves room for recycling heuristics later, e.g. reserving a run of slots so
a bunch of handles are allocated close to one another.

`gen` is 12 bits, so it wraps after `HANDLE_GEN_COUNT` (4096) reuses of the same slot. A handle that
is exactly that many generations stale becomes valid again. This is the trade-off for
packing a handle into a `u32`.

A slot can also be **held**: `hold` kills the handle but keeps the slot off the free stack with
its `gen` unchanged, so `revive` brings back the exact same handle. `release` pushes it onto
the free stack like a normal kill. This is for undo: things referenced by a history stay
revivable no matter what spawns and kills happen in between. Held slots count against capacity.

# Things

`Thing` is an opaque handle type: `Handle(Thing_Tag)`, a `u32` with a 20-bit `idx` and a 12-bit `gen` counter.
`THING_NIL` is a nil handle (zeroed out).

`Thing_Pool` is `Handle_Pool(Thing_Tag)` and the `thing_pool_*` procs are aliases of the
`handle_pool_*` ones, except `thing_pool_init`, which fixes the tag and adds a default
capacity. See [Handles](#handles) for the pool design.

- `iter_alive` walks the slots in order and skips dead ones, so it costs the high-water mark,
  not the alive count. Kills while iterating are safe; spawns are seen only past the iterator.
  It's for tooling (inspectors, saving), use queries for game logic.
- `get_part_kinds` returns the thing's archetype, `{}` for a dead or stale thing.
- `get_hierarchy_kinds` checks each registered hierarchy for the thing, nothing is stored per
  thing. A thing is in a hierarchy while it has a parent or a child.
- A restricted stuff masks both to its declared kinds, matching what `has_part` could ask.

# Parts

## Part Set

`Part_Set` stores one part type as a paged sparse set. It is type-erased: it only knows the part's
size and alignment (from `^runtime.Type_Info`) and an optional `destroy` callback.

- `indices` - an `Paged_Array` with `PART_SET_PAGE_COUNT` pages mapping a thing idx to
  dense idx + 1. `0` means no part, so a missing or freshly zeroed page is empty.
- `things` / `parts_data` - dense arrays of owners and part bytes, grown by doubling. Removal swaps the
  last part into the hole and updates its sparse entry, so parts stay packed for iteration.

Lookups take a full `Thing` and compare it with the dense owner, so a stale thing never sees the part
of a reused idx. Inserting for a thing that already has the part overwrites it (`destroy` runs
on the old value). Inserting with a nil part zero-initialises it. Zero-sized parts (tags) store no data;
`part_set_get` returns a shared non-nil pointer for them.

The `_unchecked` variants skip validation: `get_part`/`remove` assume the part exists, `insert` assumes it
does not.

## Part Pool

`Part_Pool($K)` is one `Part_Set` per kind of `K`, plus the type each kind was registered with. It
only cares about parts: it doesn't know if a thing is alive or which kinds it has, that is up to
whoever uses it.

Every call asserts that the kind is registered, and the typed ones that the type matches. The
`_unchecked` variants keep these asserts and only skip the runtime checks, the same way as in
`Part_Set`. The asserts are also available on their own as `part_pool_assert_registered` and
`part_pool_assert_type`, and vanish entirely with `-disable-assert`.

Parts are set with the untyped `part_pool_set_raw` (`nil` zeroes the part); the typed `add_now`
lives on the world, which checks the type first. There are no proc groups. To remove every part of
a thing, the world walks its archetype and calls `part_pool_remove_unchecked` on each kind.

## Sorting

Every part kind can be sorted, no opt-in. `part_set_permute` reorders a set by a slot order: it
gathers things and parts into the set's own spares, swaps them in and rewrites the indices. One
copy per part; the spares are allocated by the first permute and cost a second copy of the parts.

- The sorts live in `sort.odin` and keep their scratch on the set too (`sort_order`, `sort_keys`),
  grown on sort and kept until destroy.
- `sort_parts_by_key` computes keys once and sorts `(key, slot)` pairs; `sort_parts_by` sorts
  slots with `less` reading the parts in place. Unstable but deterministic.
- `part_set_get_sort_keys` + `part_set_sort_packed` sort by `u64` keys with the slot in the low
  `PART_SET_SLOT_BITS` bits, through `radix_sort_keys`: 8-bit LSD passes (the last one masked to
  the range), skipping digits that never change. `sort_parts_by_depth` packs
  `depth << 40 | idx << 20 | slot`; things outside the hierarchy count as depth 0, and parents end
  up before their children.
- A sort is a snapshot: removes and inserts break the order. Use `query_make_ordered` to walk it.
- `Part_Set.is_sorted`, read with `is_sorted`, is set by a permute and cleared by any insert of a
  new part or remove. Overwrites don't touch it; combine with `is_dirty(kind)` for value sorts.

# Stashes

A stash is a single value that belongs to the world rather than to any thing: time, input, config.
`Stash_Pool($K)` holds one value per registered kind of `K`. The values are packed into one buffer
of a fixed capacity, allocated once in `init`, so a stash never moves and its pointer stays valid.
Registering puts the next stash behind the previous one, aligned for its type, and panics when it
doesn't fit anymore.

A stash starts zeroed and is changed through the pointer from `get`. `reset` runs the
`destroy` callbacks and zeroes every stash but keeps the registrations; `destroy` runs them
and frees the buffer.

# Archetypes

A thing's archetype is the `bit_set[K]` of the part kinds it has. There is no wrapper: checks are
plain set operations (`kind in a`, `a & b == b`, `a & b == {}`), and `for kind in a` iterates it.

`Archetype_Pool($K)` keeps one `bit_set[K]` per thing idx. Like the part pool it doesn't know if a
thing is alive.

# Hierarchies

## Hierarchy Set

`Hierarchy_Set` links things into trees. It knows nothing about kinds. It has two layers:

- **Links**, the source of truth. One `Hierarchy_Node` per thing idx holds `parent`,
  `first_child`, `next_sibling` and `prev_sibling`, each a full `Thing`. Siblings form a circular
  list, so the first child's `prev_sibling` is the last child and attaching or detaching is O(1).
  Node 0 is a virtual root whose children are the roots of every tree. A node knows its own handle
  as `next_sibling.prev_sibling`, which lets the set assert on stale handles without storing it.
- **The order**, a cache. `hierarchy_set_rebuild` walks the links and writes `order` (every tree in
  pre-order), `depths`, `ends` (one past each subtree, so a subtree is `order[i:ends[i]]`) and
  `pos` (thing idx to position). The walk needs no stack and no extra memory. Changing the links
  only sets `is_dirty`; nothing rebuilds on its own, and every read of the order asserts that the
  set isn't dirty. The link reads always work.

`world_rebuild_hierarchy` and `world_rebuild_hierarchies` always rebuild; check
`is_dirty(world, kind)` first to skip clean ones.

A thing is in the hierarchy only while it has a parent or a child. Detaching a leaf, or leaving a
root without children, drops it out, so the order holds exactly the things in a relationship.
Children keep the order they were attached in and roots the order they became roots, so the
order is deterministic.

The set doesn't know whether a thing is alive. The world checks liveness first and removes a
thing from every set when it is killed, which makes its children roots. `kill_tree_now` walks
the subtree in the links of one set and kills it bottom-up, without any extra memory.

## Hierarchy Pool

`Hierarchy_Pool($K)` keeps one `Hierarchy_Set` per registered kind in a `[K]Hierarchy_Set`, like
the part pool does with part sets. Registering a kind allocates its set with room for every
thing idx, so a world pays for exactly the hierarchies it registers. `hierarchy_pool_get_set`
asserts the kind is registered and hands out the set, and `hierarchy_pool_remove_all` removes a
killed thing from every set.

# Dirty Tracking

`is_dirty(world, kind)` answers by role: a part kind is dirty when anything is marked, a stash by
its flag, a hierarchy by its own flag until the next rebuild.

`Dirty_Set` tracks which things were written since the last clear. It knows nothing about kinds or
parts. It has two layers:

- **Bits**, one per thing idx, allocated up front. A thing is appended to the list only when its
  bit goes from 0 to 1, so the list has no duplicates.
- **The list** of `Thing`s, in the order they were first written. It grows with
  `dynamic_allocator` to the most things marked between clears and keeps that memory. Every set bit
  has its thing in the list, so clearing walks the list, not every bit.

`all` marks the whole set without listing anyone. `dirty(w, kind)` sets it, and so does a mark
that makes the list as long as the kind's part count: walking
that list is no cheaper than walking every part. Stale entries count towards that length, so this
can over-mark, never miss.

Bits are only cleared by a kill and by a clear, never by removing a part. So the list can hold dead
things and things that lost the part since. `Dirty_Iter` skips both with one `part_set_has` check:
a dead thing has no parts and a reused slot fails the gen check. Removing a part and adding it back
doesn't list the thing twice, its bit is still set. When `all` is set the iterator walks the part
set's own `things` instead. Things marked while iterating are visited too, the iterator reads the
list by index.

`Dirty_Pool($K)` keeps one set per kind registered with `world_register_dirty`, a part or a stash.
Who marks depends on who writes:

- **The world**, when it writes the value itself: `add_now`, `set_now` and the applied
  `add_later`/`set_later`.
- **You**, when you write through a pointer from `write_part`, `write_parts` or `write_stash`:
  call `dirty(w, thing, kind)`, `dirty(&query, kind)` for the current thing, or `dirty(w, kind)`
  for the whole kind. Only what you mark counts, so a system can skip writes that changed nothing.

Reading (`is_dirty`, `iter_dirty`) needs the kind in `reads` and `dirty` needs it in `writes`,
like the part itself, so systems need no extra declarations. `dirty` asserts on an untracked kind;
the world's own writes skip it with one bit test. Clearing is world-only, with `world_clear_dirty`
or `world_clear_dirties` at a sync point.

Stashes can be tracked too, with the same `world_register_dirty`. A stash is one value, so it is
one flag: `dirty(w, .Time)` sets it, `is_dirty(w, .Time)` reads it, and the clears cover it. The
flags are a `[K]bool` in the pool rather than a `bit_set[K]`, so systems marking different stashes
never write the same memory once they run in parallel.

Limits to keep in mind:

- Marks made between the last reader and the clear are lost, so clear right after the last reader.
- There is one set of marks per kind: two readers at different rates can't both rely on it.
- Kills and removes aren't reported, a reader only learns what is still there and changed.

# Commands

`Cmd_Buffer($K)` records deferred mutations as a `Cmd($K)` union (`Cmd_Kill`, `Cmd_Add`,
`Cmd_Set`, `Cmd_Remove`, `Cmd_Attach`, `Cmd_Detach`, `Cmd_Kill_Tree`) in record order. It only
stores commands; applying them is up to the caller.

Part values are copied into a single `parts` byte buffer, packed without padding. `Cmd_Add`
and `Cmd_Set` keep the `offset` and `size` of their bytes; an add with size 0 zeroes the part. `cmd_buffer_get_bytes` returns them as a slice, valid until
the next record, and `cmd_buffer_get_part` copies them out as a `T`. No `^T` is handed out because a
packed offset may be misaligned for `T`. Offsets and sizes are `u32`, so the buffer is capped at
`CMD_BUFFER_MAX_PARTS_CAPACITY` bytes.

# World

`World($K)` owns a `Thing_Pool`, a `Part_Pool(K)`, an `Archetype_Pool(K)`, a
`Hierarchy_Pool(K)`, a `Dirty_Pool(K)`, a `Cmd_Buffer(K)`, a `Stash_Pool(K)` and a
`System_Pool(K)`. `world_init` takes a `World_Params`, where a zero field means its default, so
`world_init(&world, {capacity = 1024})` is enough.

Sizes come in three kinds:

- **Compile-time constants** are format limits: handle bit widths, the `u32` offsets of the command
  buffer, the page table of a part set. They aren't meant to be tuned.
- **Capacities set at init** are what a game tunes: things, stash bytes, systems. They are
  allocated during setup with `static_allocator` (in `world_init`, and in `world_register_hierarchy` for
  each hierarchy's set), never move and are freed in `world_destroy`, so an arena fits.
- **Growing storage** is what scales with play: part sets, their sort scratch and the command
  buffer. It uses `dynamic_allocator`, which allocates, resizes and frees during play. Pointers
  into it are only valid until the next change, as each proc documents.

`K` is one enum for parts, stashes and hierarchies alike. A kind becomes a part when it is
registered with `world_register_part`, a stash with `world_register_stash` and a hierarchy with
`world_register_hierarchy`, and it only ever has one role: registering a kind in another role asserts.
Part, stash and hierarchy procs assert on a kind registered in another role the same way they do
on an unregistered one. Since `bit_set[K]` holds at most 128 kinds, all three share that limit.

Hierarchy procs take the kind first, since it names which tree they work on:
`attach_now(world, .Transform, child, parent)`, `kill_tree_now(world, .Transform, thing)`.

Stashes are read with `get_stash` and written with `write_stash`. They have no `_now`/`_later`
variants, nothing about them is deferred.

Part mutations use one verb per effect:

- `add` adds the part or overwrites the one the thing has: `add_now(w, t, .Pos, value)`, or
  `add_now(w, t, .Tag)` for a zeroed one. It is the only way a part kind joins a thing.
- `set` only overwrites: it reports `false` (or is skipped on apply) for a thing without the part,
  so the thing's part kinds never change.
- `remove` takes the part away.

They come in two flavours:

- `_now` (`add_now`, `set_now`, `remove_now`, `kill_now`, `kill_tree_now`, `attach_now`,
  `detach_now`) apply immediately and report failure for dead things by returning `nil`/`false`.
- `_later` (`add_later`, `set_later`, `remove_later`, `kill_later`,
  `kill_tree_later`, `attach_later`, `detach_later`) record into the world's own `Cmd_Buffer`. Kind and type are
  asserted when recording; liveness is checked when applying, so commands for things that are
  dead by then are skipped. So is an `attach_later` that would close a cycle by then, since two
  systems can each record a valid attach that only conflicts once both apply. `THING_NIL` is
  never recorded.

`world_apply` applies the world's buffer in record order and resets it. `world_apply_buffer` applies a
buffer recorded elsewhere and leaves it untouched; the caller resets it, and may replay it into
several worlds. `world_reset` drops unapplied commands, kills every thing and zeroes every
stash, keeping all registrations.

Part values are moved into the world on apply. The buffer itself never runs `destroy` callbacks:
resetting a buffer that was never applied leaks whatever its parts own, and applying one
buffer twice hands the same memory to two parts.

`spawn` has no `_later` variant: the thing is needed right away to record commands for it.

Systems are `proc(stuff: Stuff(K))`, scheduled with `world_schedule` with the kinds they read and
write. Stash kinds go into `reads` and `writes` like part kinds, so two systems touching the same
stash are ordered the same way as two touching the same part. Conflicting systems run in schedule
order. `world_run_sync` runs every system once, rebuilding the graph first if systems were
scheduled since the last run. Everything runs on one thread for now. `world_reset` keeps the
scheduled systems.

Sync points are systems that write every kind, so they run alone between
what was scheduled before and after them:

- `world_schedule_barrier` only orders.
- `world_schedule_apply` also applies the commands recorded so far, so later systems see them.
- `world_schedule_exclusive` takes any system. Use it for systems that reach into `stuff.world`,
  e.g. to rebuild hierarchies; the scheduler only orders what is declared.

Commands not applied by an apply system wait for the next one, or for `world_apply`.

A hierarchy kind goes into `reads` and `writes` like a part or stash kind. Only `attach_now`,
`detach_now` and the kills write a hierarchy, and only the link reads (`get_parent`,
`iter_children`, ...) read it in a way that can conflict. `_later` calls only touch the command
buffer, and the order only changes at a rebuild, which runs outside systems. `kill_now` writes every
hierarchy and part kind of the thing, see [System Access](#system-access) for how that is checked.

# System Access

Every system is scheduled with a name and the kinds it `reads` and `writes`. The declaration does
two things: it orders conflicting systems, and it is checked while the system runs.

The declaration is an `Access`: a name plus the `reads` and `writes` sets. `System_Info` embeds
it, and the `Stuff` a system gets carries a copy, so `Stuff` knows nothing about systems.
`stuff_make_restricted(world, access)` makes such a stuff by hand. Every proc that touches the
world right away asserts against it: reads (`has_part`, `get_part`, `get_parts`, `get_stash`, the
hierarchy reads, `query_make`, `hierarchy_query_make`) need the kind in `reads` or `writes`, and the `_now` procs, the
`write_*` getters and `dirty` need it in `writes`. So `writes` implies `reads`. The messages name the system:
"System move writes Position without declaring it in writes."

The `_later` procs need no declaration. They only record into the command buffer, which is
applied at a sync point, so they can't race with another system. That makes
`_now` calls barriers and `_later` calls free.

`kill_now` and `kill_tree_now` touch whatever the thing has, so they check that footprint at
runtime: every part kind of the thing and every hierarchy it is in has to be in `writes`, for
every thing in the subtree in the tree case.

Reads and writes are separate procs, since Odin has no `const`. `get_part`, `get_stash` and
`hierarchy_query_get_parent_part` return copies, and `get_part` returns `(T, bool)`. `write_part`,
`write_parts`, `write_stash` and the query `write_part` variants return pointers. `get_parts` returns the same
slice as `write_parts`, so writing through it is only caught by review.

An unrestricted `Stuff`, like the zero value or what `stuff_make_unrestricted` gives, has full access, and the
`world_*` procs are never checked. That makes `stuff.world` the escape hatch for an undeclared
write, which the scheduler can't see, so prefer declaring the kind or `schedule_exclusive`. The
checks compile out with `-disable-assert`.

This is sane validation, not a sandbox: a system can still build an unrestricted `Stuff` or reach
`stuff.world` directly, and writing through a `get_parts` slice goes unnoticed. The checks catch
honest mistakes in the declarations, which the scheduler relies on.

# Stuff and Queries

`Stuff($K)` is what a system gets. It forwards to its world, but only for things, parts,
hierarchies, dirty marks and stashes: it cannot register kinds, apply commands, rebuild
hierarchies, clear dirty marks or init/destroy/reset the world.

There are two query types over a shared `Query_Base` (the stuff, `include`, `exclude`, the current
thing). Both iterate the things that have every kind of `include` and none of `exclude`, with
`for thing in iter(&query)`. Both can be made from a world or a stuff; from a world nothing is
access-checked. `include` cannot be empty and cannot share a kind with `exclude`. `query.thing` is the current thing (nil once iteration ends), and
`has_part`, `get_part`, `write_part` and `get_thing` take either type.

`Query($K)`, from `query_make`, walks the smallest part set of `include`, picked in
`query_make` and again in `query_reset`, which also starts the iteration over. The part of that
set is read straight at its dense index, and when `include` is that one kind and `exclude` is
empty, no archetype is checked at all. `query_make_ordered(stuff, kind, include, exclude)` walks
the set of `kind` instead, keeping its order (after a sort) through `query_reset`.

`Hierarchy_Query($K)`, from `hierarchy_query_make(stuff, kind, include, exclude)`, walks the
order of a hierarchy instead, so a parent always comes before its children, which is what
propagating values down a tree needs. A thing in the hierarchy without the parts is skipped while
its children are still visited, and a thing outside the hierarchy is never visited. Making or
resetting it asserts that the hierarchy was rebuilt since its last change, so any attach, detach or
kill in it has to be followed by a rebuild: in systems, use the `_later` procs. Only
this type has `get_parent` and `hierarchy_query_get_parent_part` (read from the links),
`hierarchy_query_get_depth` (from the order) and `hierarchy_query_skip_subtree`, which jumps past
the current thing's descendants in O(1) using `ends`. Calling them on a plain query doesn't compile.

The hot procs are `#force_inline` with bounds checks off only where the index is already known to
be valid. Inlining matters: without it, every iteration pays for real calls.

# Memory

Back of the napkin, in bytes. `N` is `capacity` (default 65536), `B` is `size_of(bit_set[K])`: 1,
2, 4, 8 or 16 for up to 8, 16, 32, 64 or 128 kinds. Nothing ever shrinks: resets keep what was
allocated, and only `world_destroy` frees.

**Inline in `World`, no allocation.** Per-kind arrays live in the struct: about 770 B per kind of
`K`, most of it the 64-pointer page table of each `Part_Set`. `World` is ~12 KiB for 16 kinds and
~24 KiB for 32.

**Preallocated by `world_init`**, with `static_allocator`:

- Thing pool: `6 × N` (a 2 B slot and a 4 B free-list entry per thing). 384 KiB.
- Archetype pool: `B × N`. 64 KiB for up to 8 kinds, 256 KiB for up to 32.
- Stash pool: `stash_capacity`. 64 KiB.
- System pool: `56 × S + S²` for `S` = `system_capacity`, the square is the dependency matrix.
  7.5 KiB for 64 systems, 78 KiB for 256.

That is ~520 KiB for a default world with up to 8 kinds.

**Preallocated by `world_register_hierarchy`**, with `static_allocator`:

- Each hierarchy: `30 × N` (16 B links, 4 B order, 2 B depth, 4 B end, 4 B position per thing).
  1.9 MiB. This is the largest fixed cost; lower `capacity` if it is too much.

**Preallocated by `world_register_dirty`**, with `static_allocator`:

- Each tracked part kind: `N / 8` (one bit per thing). 8 KiB.
- Each tracked stash kind: nothing, its flag lives in `World`.

**Grown during play**, with `dynamic_allocator`:

- Command buffer: `32 × cmd_capacity + cmd_parts_capacity` at init, 12 KiB by default. Roughly
  doubles when a frame records more, and keeps its peak.
- Part sets: nothing at `world_register_part`. Per part kind:
  - Index pages: 64 KiB (16384 `u32`s), allocated the first time a thing in that index range gets
    the part. Up to 64 pages, 4 MiB, when things with every index have it.
  - Packed storage: `(4 + size_of(T)) × capacity`, where the capacity is the count rounded up to a
    power of two. While growing, the old and new arrays exist at once.
- Dirty lists: nothing at `world_register_dirty`. `4 ×` the most things marked between clears, per
  tracked kind.

Example: a default world with 4 kinds, one hierarchy and a 16 B part on 1000 things takes 2.4 MiB
static and 96 KiB dynamic (12 KiB commands, 64 KiB index page, 20 KiB packed).

# API

`api.odin` has the short names (`spawn`, `get_part`, `set_later`, `iter`, ...). Each one is a proc
group of the `world_`, `stuff_`, `query_` and `hierarchy_query_` procs, so the handle you pass
decides what you may do: a call a handle has no proc for does not compile.

Operations only one handle can do keep their prefix and have no short name: `world_register_*`,
`world_clear_dirty`, `world_apply`, `world_rebuild_hierarchy`, `world_schedule*`,
`hierarchy_query_get_depth`, ...
