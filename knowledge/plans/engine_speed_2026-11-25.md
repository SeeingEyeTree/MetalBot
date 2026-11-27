# Engine speed: what slows a headless game, and engine-level ideas (2026-11-25)

Status: measured once; nothing changed in the harness or the engine yet. The engine ideas below are possible projects, not
planned work.

## What was measured

Setup:
- **The game.** One bot-vs-bot replay: Full Metal Plate, 2026-11-24 15:08, about 15.5 minutes, up to ~3,400 units. It was
  played back with `replay_check.py`: only a probe widget runs (no bot Lua) and the game speed is uncapped.
- **Why a replay.** A replay is deterministic, so every run does the same sim work and only the wall time changes.
- **The machine.** Main PC: Ryzen AI 7 350, 8 cores / 16 threads. The fast Zen 5 cores are logical CPUs 0, 4, 8, 12; the
  Zen 5c cores are 2, 6, 10, 14. One 16 MB L3 is shared by all of them, with dual-channel DDR5-5600.
- **The engine.** Recoil 2026.09.03: GCC 13 (MinGW), `streflop`, mimalloc, Lua 5.1 (not LuaJIT).
- **Noise.** About ±6% between identical runs. Each setting ran once, except the baseline and the core-type checks (2-3 runs).

| test (wall seconds to game-minute 15) | result |
|---|---|
| baseline, unpinned (2 runs) | 71.4 / 79.7 |
| `MinSimDrawBalance = 0`, `MinDrawFPS = 1` | 68.8 (~8-10% faster) |
| pinned to a fast core (CPU 8 / CPU 12) | 75.0 / 77.2 |
| pinned to a Zen 5c core (CPU 6, 2 runs) | 71.7 / 76.2 -- no difference from the fast cores |
| `WorkerThreadCount = 1` (no worker threads) | 126.9 (worker threads give 1.75x) |
| `WorkerThreadCount = 4` | 72.1 (the same as the default of 16) |
| `ThreadPinPolicy = 2` | 77.5 (no gain) |
| pinned, with 4 processes copying memory (~67 GB/s in total) | 183.4 (2.4x slower) |
| pinned to a core another engine already held | 210.1 (2.8x slower, from minute 1) |

Findings:
- **Cost per game-minute rises with the unit count.** It works out to about 3.4 µs, or about 15k cycles, per unit per sim
  frame. That is far more than the arithmetic needs.
- **The main thread is bound by memory, not by the core.** Two tests show it: a core that clocks ~40% lower changed
  nothing, and memory contention made the game 2.4x slower. This is inferred: there was no admin access for hardware
  counters, and AMD uProf would confirm it.
- **Where the engine's time goes** (engine timers, minutes 10-15, profiler on, so the numbers are inflated):
  - Sim, by part: unit movement 16%, unit scripts (COB) 15%, synced Lua 12.5%, unit update 12%, projectiles 9%, path 8%,
    LOS 5%. No single hotspot.
  - Outside Sim: `Draw` plus `Update` took about a third of main-thread time.
  - The main thread waits on workers (`ThreadPool::WaitFor`) for about 40% of sim time.
- **A headless build runs all of `CGame::Draw`.** There is no `HEADLESS` guard (`rts/Game/Game.cpp`). The sim loop hands
  over to a draw after a time budget (`GetNetMessageProcessingTimeLimit` in `rts/Net/NetCommands.cpp`, from
  `MinSimDrawBalance` 0.15 and `MinDrawFPS` 2).
- **`MinDrawFPS = 0` breaks the engine.** It divides by it, loading took 3 minutes, and the game stayed at frame -1.
- **Demo playback binds the replay's own host port.** Only one replay can run at a time, and `HostPort` in
  springsettings does not change it.

## Cheap harness changes (not done yet)

1. **Throttle the draw:** add `MinSimDrawBalance = 0` and `MinDrawFPS = 1` to the springsettings that `bot_testing.py` /
   `single_client.py` write. That is ~8-10%. Check one real single-client match first, because the draw budget also
   paces how often LuaUI's `Update` runs.
2. **Pinning gains nothing and a collision costs 2.8x.** Notes:
   - `claim_core` gives out CPUs 8, 6, 4, 2, ...; whether a core is Zen 5 or Zen 5c does not matter.
   - Consider not pinning at all, or keep the lock files only for counting matches.
3. **Parallel matches share the one L3 and the DDR5 bus.** Throughput will level off at a few matches whatever the core
   count. Measure the curve (1-5 parallel matches) before going wider. Also try `WorkerThreadCount = 3-4` per match so
   the matches do not oversubscribe the cores.
4. **Large pages (untested).**
   - What to set: grant "Lock pages in memory" (secpol, admin), then set `MIMALLOC_ALLOW_LARGE_OS_PAGES=1` in the
     engine's environment.
   - Why it might help: a multi-GB heap on 4 KB pages misses the TLB a lot.
   - Expected: 5-15% for memory-bound programs.

## Engine-level ideas

### A. Rebuild the engine for single-client mode

- **Why it is allowed.** `streflop` and the generic x86-64 target exist so that different machines compute identical
  floats. In `--server single` one process is the whole game, so no peer can desync.
- **What breaks.** Replays: a replay must be played on the same build. Keep one deterministic build for replay tooling.
- **Steps, cheapest first:**
  1. A plain rebuild with `-O2 -march=native` (`znver5`) and LTO. This shows how far the stock build is from the
     machine's best.
  2. PGO: train on a few long replays (the same replay harness), then rebuild. This is usually 10-20% on branchy C++.
  3. Swap `streflop` math for the native libm and SSE/AVX, and try `-ffp-contract=fast`. This may help pathing and
     projectile math.
- **Limit:** a compiler cannot hide DRAM latency, so expect tens of percent, not multiples.
- **Practical:** cross-compiling Recoil for Windows uses its Docker build (`docker-build-v2`). A Linux headless build
  under WSL is simpler and is also what idea D needs.

### B. Patch out drawing in headless

- **The patch.** In a `HEADLESS` build, return from `CGame::Draw` early, after `UpdateUnsynced` (LuaUI `Update` and the
  event handler must still run). Also skip the `worldDrawer` / `unitDrawer` updates that only feed rendering.
- **Size.** The settings above already got ~8-10%; the patch removes the rest of the draw path. Expect perhaps another
  5-10%.
- **Watch for:**
  - widgets that rely on `DrawScreen` / `DrawWorld` call-ins as a timer;
  - anything that reads unit draw positions.

### C. Data layout (the big one, and the hardest)

See "Why data layout matters" below.
- **Realistic size.** 2-5x is what data-oriented rewrites get on the loops they touch. Whole-game gains need most
  sim systems converted, because none takes more than ~16% of the time (Amdahl).
- **Where to start.** Converting unit movement plus projectiles alone might give 10-20% overall.
- **Constraint.** The synced sim must stay deterministic: keep a fixed iteration order. Lua sees unit IDs, not pointers,
  so the API does not have to change.

### D. Fork or branch a recorded game (for testing new controls)

The user's idea: load a game that was played, take over at frame N, and see how new unit controls do from that position.
Three ways, from easiest to hardest:

1. **Snapshot into the combat arena.**
   - How: play the replay to frame N with `replay_logs.py` and dump every unit (def, team, position, heading, hp, build
     progress, stockpile). Rebuild the fight in a `combat_arena` cell with `/give` (the arena already does this), then
     run the new controller on it.
   - What it loses: weapon reload timers, velocities, orders in flight, wrecks, and the bots' Lua state.
   - Verdict: fine for fight-level questions, which is most of what the controls need. This works with today's engine.
2. **Engine savegames.**
   - How: Recoil has a save / load path (`/save`). Load a save made at frame N and give control to new widgets.
   - Unknown: BAR's gadgets must serialise their Lua state for this, and how complete that is today has not been checked.
3. **Hand-over from a replay (an engine patch) plus `fork()`.**
   - How:
     1. A headless mode that plays a demo up to frame N and then stops reading the demo stream. From there the local
        widgets' orders drive the game, as in single-client mode.
     2. Under Linux, `fork()` the process at frame N: each child is a copy-on-write branch that costs nothing until it
        diverges.
     3. Run N variants of a controller from the exact same state.
   - What it gives: the exact state at frame N (nothing is lost), and no cost for replaying the opening. This is the
     best version, and the biggest piece of work.

## Why data layout matters (notes for idea C)

**The hardware.**
- A load that hits L1 costs ~4 cycles, L2 ~14, L3 ~50, and DRAM ~400-500 cycles (~100 ns).
- Memory moves in 64-byte cache lines.
- The core can overlap many *independent* misses, and its prefetchers stream *sequential* addresses for free.
- A *dependent* miss cannot be overlapped: a load whose address comes from the previous load waits the full latency.

**How the engine is laid out today (the usual C++ object design).** Each unit is a large `CUnit` object, several KB,
reached by pointer. A movement update for one unit reads a few fields scattered through it (position, speed, heading,
flags) and follows pointers:

    unit -> moveDef -> moveType -> pathing state -> owner unit
    unit -> weapons vector -> weapon -> target unit

Each hop can be a dependent DRAM miss. Each 64-byte line it pulls in carries perhaps 8-16 useful bytes, so the 16 MB L3
holds the fields that matter for only a fraction of the units.

**Fixes, roughly in order of payoff:**
1. **Hot/cold split.** Move the fields every frame touches (position, velocity, heading, hp, flags) into a small struct,
   and leave names, script tables, command queues etc. in the cold object.
   - Size: 3,000 units x 64 bytes = 192 KB, which fits in L2.
2. **Structure of arrays (SoA) per system.** Use arrays like `posX[]`, `posZ[]`, `velX[]`, ... indexed by a dense slot.
   - A pass that needs only positions streams exactly those bytes.
   - The prefetcher runs ahead of the loop.
   - The compiler can vectorise the loop (4-8 units per instruction).
3. **Remove dependent pointer chains in hot loops.** Store indices, or copy the few needed values (such as the target's
   position) into the hot arrays once per frame.
4. **Batch by type, not by object.** One loop per move type or weapon type, instead of a virtual call per unit. This
   removes indirect-branch mispredicts and keeps the instruction cache warm.
5. **Spatial ordering.** Re-sort the dense slots every N frames by map cell (Z-order / Morton curve), so units that
   interact (collisions, targeting, LOS) sit next to each other in memory too.
6. **Keep the arrays dense.** When a unit dies, swap the last slot into its place, so arrays never fragment over a long
   game. A general allocator (even mimalloc) scatters objects as units are created and destroyed.

**What "allocating next to each other" covers.** It is part of fix 6, but on its own it does little: a contiguous array of
2 KB `CUnit` objects still pulls 2 KB per unit through the cache. The gain comes from *which bytes* a loop touches (fixes
1-2) and *whether the next address is known in advance* (fixes 3-5).

**Expected size.** These changes are routinely 2-5x **on the loops they convert**: the ECS rewrites in Unity DOTS, and
Factorio's sim. The whole-game gain depends on how much of the sim is converted.
