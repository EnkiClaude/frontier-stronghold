# ADR-011: Enemy variety (fast, regenerating, boss) and difficulty levels

- **Status:** Accepted
- **Date:** 2026-12-24

## Context
Only two enemy types exist (Swarmer, Armoured Crawler), so every assault plays the
same and the special towers have little to answer. The owner asked for more enemy
variety and a difficulty choice when starting a new game.

## Decision
**New enemy types** (all data in `data/enemies/*.tres`):

| Enemy | Role | Answer |
|---|---|---|
| Runner | Very fast, fragile, unlocks early | Long mazes, Icy Blast slows, Tesla chains |
| Mender | Regenerates 8% of max HP per second after 2 s without damage | Burst damage, Flamethrower (burning counts as damage, so it stops the healing) |
| Behemoth | Boss: huge HP and armour, slow, takes 10 Core HP | Armour-piercing Sniper, ammo supply, a long maze |

- `EnemyDef` gains `regen_rate` (fraction of max HP per second), `regen_delay` and `boss`.
  - Bosses have `spawn_weight = 0`, so they never appear at random.
  - `SpawnConfig.boss_every` (default 3) spawns one boss at the start of every 3rd assault, alternating nests.
- `EnemyStore` gains `since_hit` (seconds since damage), needed for regeneration. It is saved (ADR-010); older saves default it to 0.
- `SpawnDirector.bosses_spawned` lets the HUD warn when a boss appears, without the sim knowing about the UI.

**Difficulty** is a data resource: `DifficultyDef` in `data/difficulty/*.tres`, with id, name, description and multipliers:

| | Easy | Normal | Hard |
|---|---|---|---|
| Enemy HP | ×0.7 | ×1 | ×1.35 |
| Enemies per wave/assault | ×0.75 | ×1 | ×1.3 |
| Kill rewards | ×1.2 | ×1 | ×0.9 |
| Start credits | ×1.3 | ×1 | ×0.85 |

- Chosen on the start screen (shown at launch, and for every new game). The start screen also offers Continue when a save exists.
- The choice is passed to `GameSim.new(..., difficulty_id)`, defaulting to `normal` so tests and tools don't change.
- It is stored in the save. Easy and Hard change only multipliers, never rules.

## Consequences
- Hard on its own is not "more enemy types", just more and tougher ones. Variety comes from the new types on every level.
- Balance numbers will need a human playtest. The scripted playtests (`test_playtest_bot`, `test_supply_playtest`) still pass on Normal.
- A third difficulty-dependent rule (e.g. Core HP) can be added as a field without code changes elsewhere.
