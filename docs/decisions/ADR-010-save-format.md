# ADR-010: Versioned save format (one autosave slot, compressed JSON)

- **Status:** Accepted
- **Date:** 2026-12-14

## Context
Players now build bases worth keeping, and every quit loses them. On phones it's
worse: Safari can reload a background tab at any time. Phase 2's acceptance
criteria include "a save survives a restart".

## Options considered
1. **`var_to_bytes` of the objects.** Compact and exact, but tied to engine
   internals and script layouts. Old saves break silently whenever a field changes.
2. **Replay the command log from the seed.** The sim is deterministic, so this is tiny,
   but load time grows with play time and any balance change breaks old saves.
3. **Explicit snapshot to JSON (chosen).** A plain dictionary written by
   `SaveGame`, with a format version, and stored zstd-compressed.

## Decision
- `SaveGame` (`scripts/sim/save_game.gd`, plain data per ADR-001) has
  `to_dict(sim)` / `from_dict(dict, registry)` and `write` / `read` for files.
- **Everything is saved by id, not index**: buildings (`def` id), items and enemy types.
  (A machine's recipe choice is its index in that building's own recipe list.)
  - Adding or reordering data entries keeps old saves loadable.
  - Unknown ids are skipped with a warning instead of failing the load.
- **What is saved:**
  - Terrain (base64; excavations change it), the seed, and the counters.
  - Buildings (every field that is not derived), belt items (tile + offset), enemies (all per-enemy arrays).
  - The spawner's wave state, supply drones, pending excavations, and the RNG states.
    The RNG states are 64-bit, so they are stored as strings (JSON numbers are doubles).
- **What is rebuilt:**
  - Occupancy, path layers and flow field.
  - Belt lines, factory/power registrations and power networks.
  - The spatial hash.

  Restoring re-runs the same activation code as normal play, so there is no second code path to drift.
- **Format version** `SaveGame.FORMAT = 1`. A newer save than the game understands is refused with a message.
  Later versions add migrations in `from_dict`.
- **Slot:** one autosave at `user://saves/autosave.json.zst`.
  - Written every 60 s of play and when the window loses focus or closes (phones: switching apps or tabs).
  - Also written from the menu's Save button.
  - Deleted when the Core falls (no "continue" into a lost game).
  - On the web, `user://` is IndexedDB, so it survives tab reloads.
- The camera position and zoom are stored next to the sim (a `view` section). They are view state, not simulation state.

## Consequences
- Registration lists (factory, towers) are rebuilt in building-id order. A base
  whose buildings finished construction out of id order may therefore process
  machines in a different order after a load. The test base plays on identically
  for 20 s after loading, but this isn't guaranteed for every base.
- Cost (late-game test base, 630 structures): saving takes 4.5 ms to snapshot plus
  9.5 ms to write a 32 KB file (325 KB of JSON before compression), and a load
  takes about 45 ms. That's a one-frame hitch once a minute.
- New per-building or per-system state must be added to `SaveGame`.
  `test_save_game` round-trips a busy base (save → load → save gives identical data) and catches omissions.
