# oecs

A small, deterministic ECS in Odin.

Entities are **things**, components are **parts**, resources are **stashes**, and systems stay **systems**.

```odin
world: ecs.World(Kind)
ecs.world_init(&world, {thing_capacity = 1024})
ecs.world_register_part(&world, .Position, Position)

thing := ecs.spawn(&world)
ecs.set_part(&world, thing, .Position, Position{1, 2})
```

## Features

- **Sparse-set storage**: adding and removing parts is cheap, no archetype moves.
- **Commands**: record changes during a system, apply them when you choose.
- **Hierarchies**: parent/child trees with fast parent-first walks.
- **Systems**: scheduled by the kinds they read and write; access is checked.
- **History**: commit, undo and redo, hierarchy included.
- **Merge**: build scenes as small worlds and merge them into one.

> [!WARNING]
> **Not async yet.** Systems run one after another on a single thread. Parallel scheduling is not implemented.

Full API: [`ecs/README.md`](ecs/README.md).

## Benchmarks

Against [EnTT](https://github.com/skypjack/entt) and [flecs](https://github.com/flecs/flecs), 100k entities, median time per entity. Lower is better.

| Case                       |        oecs |        EnTT |       flecs |
| -------------------------- | ----------: | ----------: | ----------: |
| Spawn, no parts            | **1.56 ns** |     12.6 ns |     16.6 ns |
| Spawn with 4 parts         | **63.5 ns** |     88.9 ns |      395 ns |
| Kill                       | **18.3 ns** |     53.8 ns |     26.3 ns |
| Add a tag                  | **5.31 ns** |     11.7 ns |      113 ns |
| Remove a part              | **3.89 ns** |     12.3 ns |     99.8 ns |
| Write a part, random order | **7.78 ns** |     14.4 ns |     26.2 ns |
| Is alive, random order     | **6.54 ns** |     10.3 ns |     14.7 ns |
| Hierarchy: build tree      | **10.7 ns** |           – |      388 ns |
| Hierarchy: propagate       | **4.68 ns** |           – |     9.41 ns |
| Hierarchy: reparent        | **96.2 ns** |           – |     2.51 µs |
| Query, 1 part              |     1.13 ns | **0.76 ns** |     0.78 ns |
| Query, 2 parts             |     2.75 ns |     2.24 ns | **1.18 ns** |
| Query, 4 parts             |     4.38 ns |     6.82 ns | **1.86 ns** |

**Where it's strong:** creating, destroying and changing entities, random access by handle, and hierarchies (10–30× faster than flecs on tree edits).

**Where it's not:** queries. flecs archetypes iterate about 2× faster from two parts up. oecs is close to EnTT and pulls ahead of it at four parts.

Intel i9-9880H, Linux, Odin `-o:speed`, clang `-O3`. Every case, the 1M results and the method are in [`bench/README.md`](bench/README.md).

## Getting started

Needs [Odin](https://odin-lang.org) (`dev-2026-11`) and [just](https://github.com/casey/just). With Nix, `nix develop` gives you everything, benchmark libraries included.

```sh
just            # list every command
just test       # run the tests
just run        # run the sandbox in src
just vet        # strict type-check
just bench      # benchmark against EnTT and flecs
```

No `just`? It's plain Odin: `odin test tests`.

## Layout

- [`ecs`](ecs/README.md): the library.
- `tests`: the test suite.
- `src`: sandbox for trying things out.
- [`bench`](bench/README.md): benchmarks against EnTT and flecs.

## Inspiration

- [EnTT](https://github.com/skypjack/entt) and [ECS back and forth](https://skypjack.github.io/2019-02-14-ecs-baf-part-1/): sparse sets, done properly.
- [flecs](https://github.com/flecs/flecs) and the [ECS FAQ](https://github.com/SanderMertens/ecs-faq): archetypes, relationships and everything else.
- [Bevy](https://github.com/bevyengine/bevy): the ECS behind Rust's most popular engine.
