# In-game test runner

Scripted, repeatable Toughness trials for Overflow Meter in the Psykhanium. Development only: nothing in this folder ships with the mod.

`ofm_runner.lua` spawns a passive enemy, sets your Toughness bar to a chosen missing amount, kills the enemy once through the game's own damage code, and compares the game's sums with the mod's for exactly that moment. Every run therefore has the same number of samples in the same bar states.

**Status: works in the game. First runs on 2026-12-30: Veteran (`first`, `single`, `multi`, `hand`) Skitarius and Sister Novitiate (`single`, `multi`), all passed. On the Zealot it found a bug in `OverflowMeter_headroom.lua`. No runs with the Arbitrator, Hive Scum or Ogryn yet.**

## What one plan contains

| Trials | Bar | Expected |
|---|---|---|
| 2 idle windows | full, and 30 % missing | measures regeneration that is always running |
| 3 kills | full | everything overflows |
| 3 kills | missing 0.1, 0.5 and 0.9 of what one kill restores | overflow = restore minus missing |
| 3 kills | missing 3 times the restore | no overflow |

For each trial it compares, per source, how often it restored and how much it asked for. Overflow is compared as one sum per kill, because the game applies the restores of one kill in no fixed order. The meter's own `Overflowed` and `Replenished` are checked too. A trial is `pass`, `fail` or `invalid`; invalid ones (the bar was not as planned, you were hit, a second enemy died, a long frame) are repeated up to twice and never averaged.

## Before a run

- Psykhanium, this PC hosting, nobody else connected, any class: the mod tracks all eight.
- Overflow Meter's debug build and LuaExec (`dt-cli`) loaded.
- Melee weapon in hand, open floor ahead of you, all menus closed, game window focused.
- For exact numbers use a build without regeneration talents.
- Creature Spawner: no trial running, its Invisibility on, its Toughness and despawn keys left alone. Enemies that shoot at you make trials invalid.
- Do not open the inventory.

## Commands

From the repository root in Git Bash. `DT` is the path of `dt-cli.exe`.

```sh
"$DT" exec --stdin < tests/ingame/ofm_runner.lua          # once per game session and after every mod reload
"$DT" exec 'return OFM_TEST.guard() ~= nil, select(2, OFM_TEST.guard())'   # may it run here?
"$DT" exec 'return OFM_TEST.start(OFM_TEST.single_kill(), "first")'        # one supervised kill
"$DT" exec 'return OFM_TEST.start(OFM_TEST.make_plan("renegade_melee", "torso"), "single")'
"$DT" exec 'return OFM_TEST.start(OFM_TEST.make_plan("renegade_executor", "head"), "multi")'
"$DT" exec 'return OFM_TEST.start(OFM_TEST.make_plan("renegade_melee", "torso", "hand"), "hand")'
"$DT" exec 'return OFM_TEST.status()'
"$DT" exec 'return OFM_TEST.get_rows(1, 6)'               # results as JSON, in pages
"$DT" exec 'return OFM_TEST.stop()'                        # ends the run in the next frame
"$DT" exec 'return OFM_TEST.remove()'
```

`make_plan` takes a fourth value, the time in seconds the bar moves freely before each kill. Use `0.6` for the Zealot, `make_plan("renegade_melee", "torso", "kill", 0.6)`: holding the bar hides the small restores of his in-melee talent, and the mod waits for them.

With `"hand"` you make the kills yourself when the chat asks for it. That run is the control: it shows whether scripted and real kills give the same figures.

## Why Replenished is low: the bar probe

`bar_probe.lua` is read-only. Send it once per game session, fight for a few minutes, then ask for its report. It splits what the meter missed into hits in the same frame, changes of the maximum, and the rest. In its first session (2026-12-30) hits in the same frame explained all of it.

```sh
"$DT" exec --stdin < tests/ingame/bar_probe.lua
"$DT" exec 'return OFM_BAR.report()'
```

## Known results to expect

- With the build from before 2026-12-29: `multi` fails 2 of its 3 partly clamped kills (Overflowed too low when one kill triggers several talents), and the Veteran fails all 3 partly clamped kills (Overflowed too high).
- With the fixed build every trial should pass. A failure is a finding.

## Side effects of a run

- The session's totals in the meter, the scoreboards and the end report include the test kills and the runner's bar changes. Do not use such a session as a manual comparison: `Replenished` comes out too low, because holding the bar undoes about 0.6 s of regeneration per trial.
- Sharing your summary with teammates is switched off in memory during the run and comes back when you leave the Psykhanium. The saved setting is not changed.

## What it cannot show

- How the mod behaves as a client in an online mission: late reports, a bar that moves before the report. The game's true amounts do not exist there.
- That a real swing reaches the same point: hit detection, critical rolls and combo counting are skipped. The `hand` run covers part of that.
- Restores that no kill sets off, such as the Arbitrator's blocks and charge, the Hive Scum's stimms, or the Ogryn's swings, charge and shouts. Play those by hand and compare the sums per source in the log.

## Offline test

```sh
luajit tests/ingame/ofm_runner_test.lua          # quick
luajit tests/ingame/ofm_runner_strict_test.lua   # the game's real Toughness code, one planted event per rule
sh tests/offline/run.sh                          # both, plus every suite of the mod
```

They drive the runner with the mod's real modules against stand-ins for the engine. The strict one needs the decompiled game source beside this repository, or its path in `DARKTIDE_SOURCE`. Both also put the mod's old arithmetic back and check that the runner finds the error.
