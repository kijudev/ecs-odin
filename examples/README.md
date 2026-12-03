# Examples

Run one with `just example <name>`. They need raylib, which `nix develop` provides; otherwise install
it so the linker finds `libraylib`.

## orbit

A small arena shooter drawn with raylib primitives, no assets. WASD moves, the mouse aims, the left
button shoots, R restarts after a game over.

What it shows:

- **Parts, stashes, systems.** Every system declares its reads and writes; seek, move and spin
  share nothing, the rest are ordered by their conflicts.
- **Commands.** Spawns, bullets and kills are `_later`, landing at two `world_schedule_apply` points.
- **Hierarchy.** Shields orbit the player and minions orbit carriers through the `Orbit`
  hierarchy. A hierarchy query places children after their parents, and killing a carrier with
  `kill_tree_later` takes its minions too.
- **Dirty tracking.** Hits are found by iterating dirty `Health`; the HUD formats the score only
  when the `Score` stash was written.
- **Exclusive system.** `sync` rebuilds hierarchies and clears dirty marks at a fixed point.
- **Reset.** `world_reset` on game over keeps all registrations and systems.
