# Benchmarks

oecs against EnTT and flecs. Every case is written once per library, does the same work on the
same data, and returns a checksum so the libraries can be checked against each other.

```sh
just bench                                # every library at 100k entities, then the comparison
just bench run 100000,1000000             # more sizes
just bench oecs 100000 --case 'query.*'   # one library, some cases
just bench profile 'query.*'              # flame graph in samply
```

## Reading the results

Times are the median time per op. An op is one entity unless a case says otherwise, so smaller
is better. `*` marks the fastest library, `~` a noisy result, and `!` checksums that
disagree, which means a case is wrong, not slow. `oecs/best` below 1 means oecs wins.

Memory is per entity, except the empty world. `live` is what the world holds after setup;
`peak` is the extra memory the timed part needed.

A `-` means the library has no such feature: EnTT has no command buffer, systems or hierarchy,
and flecs has no direct storage access.

## Data

Parts A–D hold four floats each; Tag is empty. Most cases start from one of three worlds:

- **full**: every entity has A–D.
- **sparse**: every entity has A, only some have B.
- **fragmented**: entities are spread over 16 different combinations of parts.

Random-order cases walk the entities in a shuffled order that is the same in every library.

## Categories

### lifecycle: creating and destroying entities

- `spawn.0`, `spawn.4`: create N entities with no parts, or with A–D added one call at a time.
- `kill`: destroy every entity. `kill.later` queues the kills, then applies them at once.

### structure: adding and removing parts on live entities

- `add.tag`, `remove.tag`: an empty part.
- `add.D`, `remove.D`: a part with data.
- `add.tag.later`: queued, then applied at once.

### query: iterating over every entity with some parts

Each matching entity does `A.x += 1 + x` of the other parts in the query.

- `uniform.1`, `uniform.2`, `uniform.4`: 1, 2 or 4 parts on the full world.
- `exclude`: A and B, skipping the half of the entities with Tag.
- `sparse`: A and B when only 10% of the entities have B.
- `fragmented`: A and B on the fragmented world.
- `system`: the same query run through the library's own systems.
- `baseline`: a raw loop over A's storage, the floor for everything above.

### access: one entity at a time, by handle

In random order, like gameplay code following references, so cache misses count.

- `get.1`, `get.4`: read 1 or 4 parts.
- `write.1`: write one part.
- `has`: whether an entity has B (half do).
- `alive`: whether a handle is still alive (half were killed).

### churn: a game that keeps changing

The cases above change a fresh world all at once. Games change a little every frame and query
in between, which stresses slot reuse, storage holes and query upkeep. Each case runs 100
frames; one op is one frame, except in `churn.after`.

- `frames`: kill 1% of the entities, spawn replacements with A–D, run the A,B query. Bullets,
  particles, enemies.
- `tag`: tag 10% of the entities and untag last frame's 10%, then run A,B without Tag. Short
  status effects like stun, the most common churn in practice.
- `after`: `uniform.4` on a world that went through 100 `frames`, so every entity was replaced
  once. Compare with `uniform.4` to see whether turnover leaves the storage scattered and
  slows queries for good.

### hierarchy: parents and children

oecs and flecs only; flecs uses its non-fragmenting `Parent` rather than `ChildOf`. One tree, 4
children per node. Every entity has a local and a global position.

- `attach`: build the tree, plus whatever the library needs before it can walk it parents
  first (oecs: a rebuild).
- `propagate`: global = parent's global + local, parents first. The transform update.
- `parent`, `children`: get the parent, or walk the children, of every entity.
- `reparent`: move 10% of the entities under the root, plus the same rebuild.
- `kill.whole`: destroy the whole tree from the root. `kill.small`: destroy 1% of the subtrees.
- `churn`: 100 frames of: kill 0.01% of the subtrees, replace each with a fresh leaf under its
  old parent, rebuild and propagate. One op is one frame. This is what a game with a scene
  graph pays per frame, including oecs's full rebuild each time.

## Method

- Each sample builds a fresh world and runs setup untimed, then times the case.
- The first sample is a warm-up and gives the checksum. Then 3 to 30 samples, until 0.2 s has
  been timed.
- Queries, access, `churn.after` and `propagate`/`parent`/`children` can rerun on their own
  result: when one run is under 50 µs, they repeat inside a sample.
- Every allocation goes through glibc `malloc` and is counted, for all three libraries.
- Builds: `clang++ -O3 -DNDEBUG`, `odin -o:speed -disable-assert -no-bounds-check`. Nothing is
  reserved up front, except the oecs world, which must be sized: `thing_capacity` is N + 1.
