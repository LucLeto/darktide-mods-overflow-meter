# Test plan: generic Toughness tracking (#15) and the Veteran timers (#21)

Chronological test plan for the `integration-15-21` build. Status as of 2027-01-01.

**New: most of this can run by script.** `tests/ingame/` holds a runner that spawns enemies, sets the Toughness bar and compares every single kill in the Psykhanium. Its README lists the commands. Steps 1 to 5 use it first; playing is only needed for what it cannot trigger, and for step 6. First run in the game on 2026-12-30: Veteran (`single`, `multi`, `hand`) Skitarius and Sister Novitiate (`single`, `multi`), all passed.

**Fixed on 2027-01-01, offline only so far:** a corruptor growth destroyed in melee (the eye and its pustules) no longer counts as a melee kill, for every class. The game reports it like a kill, but gives this restore only for enemies. It added up to 5 % of maximum Toughness per growth before bonuses, and only in missions with corruptors. Talents and blessings that only ask for a kill do restore for a growth and still count. Barrels and machines never counted.

**New on 2027-01-01:** the mission totals are shared with everyone in the mission who runs the mod, not only with the party (step 6, *Sharing*). It ran without errors in two online missions, but no totals arrived from the three other players of each, so a second player who surely has the mod is still needed. It also fixes two bugs: disabling the mod left the last totals readable, and enabling it again during a mission left the teammates' columns empty.

**New on 2026-12-31, offline only so far:** the Arbitrator, the Hive Scum and the Ogryn (steps 4b to 4d), and for every class:
- melee blessings count the enemies of a swing themselves, because a server correction resets the game's count on a client
- Inspiring Barrage on the Kickback and the Thugshot, grenade launchers put away before the kill, Slow and Steady counted at the hit (also the Sister Novitiate's)

**Fixed on 2026-12-31.** They only change `Shared`, `Efficiency` and the meter, not the other totals. The first is confirmed in the Psykanium (step 1); the other two are tested offline only, because they need allies:
- Skitarius: a restore counts as shared only when it filled nothing, as the game decides it. Before, the bar was read at the event
- all three sharing talents: allies who are knocked down or dead no longer count
- Skitarius: the Low / Mid / High levels include bonuses to Toughness replenishment

**Fixed on 2026-12-30, offline only so far.** An audit of every Toughness source found 16 gaps. All but two rare ones are fixed; the new build has to confirm these in the Psykanium:
- all classes: a restore the bar never showed is forgotten in time, also while regeneration ticks (`OverflowMeter_headroom.lua`); Replenished counts while maximum Toughness rises
- Psyker: Telekine Dome with Sanctuary, Soulstealer with the Purgatus staff's flames, the Blaze Force Sword's special and a locked Brain Rupture target, Psychic Leeching, Warp Expenditure while a special is stuck
- Zealot: Chorus of Spiritual Fortitude and The Voice of Terra (confirmed in the Psykanium on 2026-12-30, step 4), Got Your Back and Stalwart's 50 % online (counted online on 2027-01-01, step 6)
- Veteran: On Your Toes for every draw, Target Down! without a kill report, Field Improvisation when hosting
- Skitarius: Data Sensor Protocol's shared cooldown (confirmed when hosting on 2026-12-31, step 1), Flensing Protocols for Servo-Skull kills online (confirmed on 2026-12-31, step 6), Voltaic Overcharge after a server correction

**Fixed on 2026-12-29, offline only.** The runner can confirm the first two; the others are part of the steps named.
- several talents on one kill with a partly full bar (all classes): overflow was too low
- Veteran: overflow too high with a partly full bar
- Veteran, step 2: Target Down! stacks and teammates' kills, Confirmed Kill's regenerations running at once, the stance after being disabled and which kills refresh it
- step 5: Inspiring Barrage's false restore whenever firing stopped, several kills with one shot, the Meltagun blessings (new in game version 1.14)
- step 6: Gloryhunter, Reassuringly Accurate and Syphon, which online missions never counted
- steps 1 to 4: refused restores, now checked for every source of every class

## How to run a step

- Each solo run ends with the `[OFM] truth reason=… | mod …` lines and the `Overflow Meter check (solo)` chat line in the console log (`%AppData%\Fatshark\Darktide\console_logs`).
- Use the Psykanium to check what is counted at full Toughness (you stay full there). Use a real solo mission where you take damage to check the Toughness the mod counts as overflowing below full.
- Leave the Psykanium through its normal exit: the end-of-mission comparison is only written when gameplay ends, and a crash loses it.
- Send the log after each step, or after a few.

## 0. Preparation

**Status: done.** The Veteran labels are committed and merged, and the deploy is verified.

1. Commit the Veteran labels on #15 and merge them into `integration-15-21`.
2. Deploy `integration-15-21`.
3. Confirm the deploy took: the first solo chat line must show a non-zero **mod: Generated**.

## 1. Skitarius: find what's missing

**Status: done when hosting. Two Psykanium runs (2026-11-18), and the runner's `single` and `multi` plans passed on 2026-12-30 and again with the fixes of 2026-12-30 and 2026-12-31 (2026-12-31, two runs of 22 trials each).**
- The second run was 7.9 % low. Every discrete source now matches the game's count and amount, including Voltaic Restoration, Data Sensor Protocol and Invigorating Overload, which are now modelled.
- The main gap, Auto-Repair Doctrines' time at full, came from the meter not sampling while a menu, Tab or a wheel hid it. Fixed in `b871861`, together with Replenished now counted every frame.
- Confirmed on game version 1.14.3 (runs of 2026-12-23 and 2026-12-25): Auto-Repair's time at full matches (595.2 s against 595.0 s, 491.9 s against 492.0 s).
- The runner matched in count and amount: the melee kill with Slaughter Protocol, Flensing Protocols, Servo-Core Recharge Engine, Binary Ballistics Protocol and Auto-Repair Doctrines. The largest overflow error of one kill was 0.6.
- Free play in a fresh session (2026-12-30, 16 minutes): all 627 single restores matched in count and amount, including Confident Strike, Data Sensor Protocol, Voltaic Restoration, Voltaic Overcharge and Invigorating Overload. Auto-Repair's time at full was exact (689.2 s).
  - Overflowed was 1.7 % low (11,507 against 11,708). The game counts 244 for four revives, which it books as a full bar each; the mod does not. Without them it is 0.4 % high.
  - Replenished was 2.4 % low (7,665 against 7,853). Cause: a hit and a restore in the same frame, of which the bar only shows the net change. `tests/ingame/bar_probe.lua` confirmed it in the Sister Novitiate's session: 188.9 of 188.9 missing. The README names this limit; clients are not told how much Toughness a hit took.
- With the new build (2026-12-31), no script errors:
  - Runner: the restores of all 36 scripted kills matched in count and amount. The largest overflow error of one kill was 0.6.
  - 44 minutes at full Toughness: Auto-Repair Doctrines gave 18,281 in the mod and in the game.
  - Free play, 28 minutes: all 205 single restores matched in count and amount. That includes Data Sensor Protocol, 6 of 6, with its overflow exact (1.8).
  - Overflowed was 0.07 % high (12,608 against 12,599). Replenished was 2.6 % low (2,106 against 2,162); hits in the same frame as a restore explain all of it (55.7 of 55.7).
- `Shared`, checked on 2026-12-31 against what the game's own Power Overflow decided for every restore, with a read-only probe:
  - Scripted kills: 17 of 18 agreed. Free play: 66 of 69 groups of restores agreed. Regeneration at full gave 11,690 against 11,686.
  - The free play's single restores sum to 849 on both sides, but only because its three differences cancel out (17.2 too little, 17.2 too much).
  - Restore order: when one kill triggers several talents and fills the bar on the way, only what lands after that is shared. The game applied Flensing Protocols before Servo-Core Recharge Engine, the mod assumes the opposite. Seen twice, 7.7 too little each time.
  - Several kills at nearly the same moment: once, 9.6 too little. Probably the mod's estimate of the missing Toughness was a fraction of a point off.
  - A hit right after a restore at full: once, 17.2 too much. The README names this limit.
- Not covered: `Shared` with real allies, knocked-down allies and the Low / Mid / High levels, which all need teammates.

The original step:
- Psykanium: your usual build, with as many Toughness talents as you can fit:
  - Auto-Repair Doctrines, Superior Defence Engrams, Restoration Protocol
  - one or two of the temporary regen talents (Omnissian Recharge Litany, Power Redistribution Uplink, Binary Ballistics Protocol, Entropic Transfer, Kinetic Energy Distributors, Surge-Extension)
  - Servo-Core Recharge Engine
- The line to look for is whichever `cryptic_talent:<talent>` shows `mod -` or a large gap.
- If it fits your build, also run Voltaic Restoration or Invigorating Overload once.

## 2. Veteran: the #21 fix and the Catch a Breath shortfall

**Status: the runner's `single`, `multi` and `hand` plans passed (2026-12-30).** The player's own kills gave the same result as the scripted ones. In one of the 11 `hand` trials the enemy never died from a melee hit; the figures matched there too.
- Matched in count and amount: the melee kill itself, Out for Blood, Confirmed Kill with several of its regenerations running at once, and Catch a Breath.
- Free play with the new build (2026-12-31): Target Down! (9 restores), Voice of Command (3), Out for Blood, Confirmed Kill and Catch a Breath matched in count and amount. Overflowed: 4,940 against 4,941.
- Not covered: Exhilarating Takedown (needs a ranged weakspot kill), Executioner's Stance and On Your Toes.
- Overflow was exact at full and well below full. With a partly full bar it was up to 1.3 low per kill.
- Known and one-sided: when regeneration fills the bar, the meter counts up to one quarter-second sample too much. In these short trials that made Overflowed 2.5 % high.
- **Next:** the builds below for what the runner cannot trigger.

- Psykanium, build A: Executioner's Stance, Catch a Breath, Confirmed Kill, Out for Blood, Exhilarating Takedown.
- Psykanium, build B: Voice of Command, On Your Toes, Target Down!.
- Then one real solo mission with build A, taking melee hits now and then. Catch a Breath should pause for 5 s after each hit.
- In the Psykanium, for the fixes of 2026-12-29:
  - Kill two Elites within 10 s. Confirmed Kill's regeneration must match while both run (`talent_toughness_1`).
  - In Executioner's Stance kill a Crusher without the talent that highlights Ogryns. The stance must not restart (`veteran_ranged_stance`).
  - Tag an enemy with several Focus Target stacks, then kill it (`veteran_tag`).
- In a mission, only if it happens: being netted during the stance ends it.

## 3. Psyker: all the new paths

**Status: build A done in the Psykanium (2026-12-30) and in one online mission (2027-01-01, step 6). Build B and the sources under *Still open* are left.**

- Done in the Psykanium on 2026-12-30 with the new build: the runner's `single` and `multi` plans, 22 of 22 trials. Free play: the own Telekine Dome (2,185 ticks), Soulstealer (317 kills, many with the Purgatus staff's flames), Quietude and Mettle matched in count and amount, Warp Expenditure and Essence Harvest within the sampling. Overflowed was 0.1 % high without two revives.
- Still open: Psychic Leeching (needs Empowered Psionics; `<nil>`), the Blaze Force Sword's special (`talent_toughness_2`, `psyker_melee_toughness`), Disrupt Destiny, Scrier's Gaze.

- Psykanium, build A:
  - Warp Siphon with Essence Harvest, Quietude, Telekine Dome with Sanctuary, Mettle
  - chain lightning as blitz, which was the case that broke Quietude before
- Psykanium, build B: Disrupt Destiny, Soulstealer, Warp Expenditure, with a Force Greatsword carrying Momentum.
- Then one real solo mission with build A.

## 4. Zealot: elite regen and refused restores

**Status: builds A to C done in the Psykanium (2026-12-30, A and B with the build before the fixes below), and one online mission (2027-01-01).**

- The runner found a bug: with a partly full bar, Overflowed was 1.1 to 2.2 too high per kill while Enemies Within, Enemies Without was ticking. Fixed in `OverflowMeter_headroom.lua`; tried in the running game, the error was 0 to 0.3.
- Free play with the fix: melee kills, Vicious Offering, Second Wind, Fury of the Faithful, Stalwart and Enemies Within, Enemies Without matched in count and amount.
- Overflowed was 4.7 % low. All of it is restores without a reason that the mod does not count (527); The Voice of Terra is the only known one in that build. Build B: Retributor's Stance and Invigorating Revelation exact, the same gap (308).
- Build C with the new build (2026-12-30): Chorus of Spiritual Fortitude exact (1,176 restores), Stalwart exact, and the restores without a reason (The Voice of Terra, blessings, Prime Target) within 0.3 %. Overflowed over the whole session: 15,672 against 15,674.
- Online mission as a client (2027-01-01): all Toughness talents of the build and the melee kills were counted. Its two blessings have only one sum in the log, so Syphon is not proven (step 6). Stalwart's 50 %, Chorus of Spiritual Fortitude and Got Your Back were counted online for the first time.
- **Next, optional:** Got Your Back in a solo mission with bots. Only that compares its amount with the game's own figure.


- Real solo mission with Prime Target. Stand in fire or gas a few times on purpose; procs there must no longer count.
- Weapons: a Thunder Hammer with Momentum, or a Relic Blade with Syphon.

## 4a. Sister Novitiate: everything is new

**Status: the Psykanium part is done (2026-12-30).** The runner's `first`, `single` and `multi` plans passed, 23 of 23 trials with no deviation. In free play every single restore matched in amount, regeneration at full was within 0.5 %, and Overflowed was 0.2 % high without the five revives.
- Covered: melee kill, Punishing Shot, Restored by Violence, Catechism of Repulsion, Expert Duellist, Invigorating Lashes, Emboldened by Persecution, Unburdened, Sanctified Retribution, Hardened Warrior, Effort Brings Reward, Sanctified Restoration. The build's blessings (Confident Strike, Born in Blood, Gloryhunter) matched as one sum; the game does not log them apart.
- The meter showed *Shared Boon* and *Ready*.
- Online mission as a client (2026-12-30, 47 minutes, no errors): all six sources of the build were counted: Strength in Congregation, Expert Duellist, Hardened Warrior, Sanctified Restoration, blessings and melee kills. Sharing with allies ran: about 14,576 shared, 84 % efficiency.
- Revitalising Aura online, measured by TheOtherDude with their own mod (#25): no restore in 82 of 82 direct kills whose body was gone together with the kill report, a restore in both kills whose body went 17 and 31 ms later. The rule was right, but on a client we looked one frame too late and could miss the second kind. Fixed on 2027-01-01, tested offline only.
- Real solo mission (2027-01-01, 58 minutes, about 23 of them fighting, no script errors) with the build that has the sharing. Restored by Violence matched 594 of 594 and melee kills 152 of 152. Generated 10,356 against the game's 10,415, Replenished 4,732 against 4,783, Overflowed 5,624 against 5,632, of which one revive gave 13. The build did not have Revitalising Aura.
- **Next:** our own count of Revitalising Aura in a mission, and the Mace of the Righteous with Slow and Steady. The Mace itself was the weapon of the solo mission.

- Psykanium, with bots in Coherency: the meter shows *Shared Boon*, switches between Ready and Sharing, and never shows Inactive. Without Shared Boon there is no meter, but the statistics run.
- Psykanium: compare every `dauntless_talent:<talent>` line with the game's figure. Take Expert Duellist, Restored by Violence, the Neural Whip with Invigorating Lashes and a Mace of the Righteous with Slow and Steady at least once. The whip appears as `dauntless_whip`, melee kills as `melee_kill`, and Slow and Steady under `<nil>` as `source=blessing`.
- Real solo mission with Revitalising Aura. The Meat Grinder keeps dead bodies a moment longer than missions do, so only a mission shows whether these kills are counted correctly.
- One mission as a client with Revitalising Aura, Sanctified Restoration or Catechism of Repulsion: the `[OFM] client source=…` lines show whether each source was counted at all, the `headroom` lines how the overflow was worked out.

## 4b. Arbitrator: everything is new

**Status: open.** No live meter, mission statistics only.

- Runner first: `single` and `multi`, with a melee weapon in hand.
- Psykanium, build A: Castigator's Stance, Terminus Warrant with Terminal Decree, Forceful with Will of the Lex, Target Neutralised, Force of Will, Up Close, Walk It Off.
  - Fight for more than a minute each with a maul and with the chainsword. The `[OFM] Force of Will:` line compares the online estimate with the exact result. The saw ticks of a stuck chainsword restore nothing.
- Psykanium, build B: Nuncio-Aquila, Execution Order, Man and Cyber-Mastiff, Canine Morale, Shield Plates with a shield (block, and Perfect Blocks more than a second apart).
- Break the Line with Commendation from Condemnation into a group with Elites, once into a Monstrosity.
- Online: the events for Execution Order and Target Neutralised, the Perfect Block sound and the stacks at Terminal Decree must arrive. Nobody has seen them on a client yet.

## 4c. Hive Scum: everything is new

**Status: open.** No live meter, mission statistics only.

- Runner first: `single` and `multi`.
- Psykanium, build A: Voice of Tertium, Precision Violence, Toxic Renewal, Vulture's Mark, Rampage! or Desperado.
  - Two quick ranged Elite kills at 1 mark and at 2 marks. Only a kill that makes or finds 3 marks restores.
- Psykanium, build B: Adrenaline Unbound, Chem Fortified, the Cartel Special with Barrage and Regain, Stimm Supply, Burst of Energy.
  - One Adrenaline Frenzy that is not renewed should give 11 restores, one Cartel Special with Regain 14.
- Online: Stimm Supply placed with the Cartel Special ready and once while it recharges, leaving and entering it again.

## 4d. Ogryn: everything is new

**Status: open.** No live meter, mission statistics only.

- Runner first: `single` and `multi`.
- Psykanium, build A: Smash 'Em!, The Best Defence, Loyal Protector with No Pain!, Feel No Pain with Pained Outburst, Bull Rush or Indomitable with Stomping Boots.
  - Light and heavy attacks on one enemy and on several. Loyal Protector with and without enemies near. Charge into a horde and into a Monstrosity.
- Psykanium, build B: Point-Blank Barrage with Bullet Bravado and Steady Grip, once with a gun that reloads after every shot. A thrown grenade counts as no shot.
- Weapons: the Delver's Pickaxe with Slow and Steady and Confident Strike, the Kickback with Inspiring Barrage, the Rumbler with Gloryhunter.
- Online: the two repeated shouts of Loyal Protector.

## 5. Blessing sweep

**Status: Confident Strike verified on the Arc Maul (Skitarius). Inspiring Barrage on the Shredder Autopistol was counted online in about the number we estimated (step 6), but not yet compared with the game's own figure. The rest is open.**

Combine this with steps 1–4 by equipping these weapons:
- Confident Strike on a maul (now follows the game's chain count, for every class)
- Gloryhunter: bolt pistol, stub revolver or boltgun
- Inspiring Barrage: flamer or autopistol
- Reassuringly Accurate: laspistol
- Born in Blood: shotgun or Meltagun
- Syphon: Relic Blade (Zealot only), a powered attack through three or more enemies
- With Gloryhunter or Born in Blood, kill several enemies with one shot

A short Psykanium session per weapon is enough. Blessings show up in the comparison as `<nil> part: mod source=blessing`.

## 5a. Danger zones in Expeditions (#27)

**Status: fixed on 2026-12-30 and confirmed in the Psykanium with a forced danger zone (2026-12-31).** On a Veteran the meter was visible in all 40 readings of ten seconds, 39 of them in the game's `player_in_danger_zone` group, and the HUD went back to normal afterwards.

- An Expedition, when it happens: the meter stays visible near the landing Valkyrie, and disappears when you die there.

## 6. Multiplayer, ideally with a modded teammate

**Status: done for the Sister Novitiate (2026-12-30), the Skitarius (2026-12-31), the Zealot and the Psyker (both 2027-01-01); the three new classes and the rest are open.**

- Skitarius, Havoc 40, 36 minutes as a client: no script errors, and all six sources of the build were counted.
  - A recount from another mod's record of the same hit reports gave 362 melee kills, 293 weakspot kills and 206 Elites and Specialists. The meter counted 358, 290 and 205. It leaves a kill out when the game refuses the restore, but the log does not show those moments. At most 68 Toughness (0.2 %) are missing.
  - The amounts fit Havoc's lower maximum Toughness and a Sister Novitiate's +20 % replenishment.
  - `Shared` was about 9 to 14 % too low (estimate), because the Sister Novitiate's Strength in Congregation is shared again and the mod does not count that yet (#26).
- Zealot, Auric, Silo Cluster 18-66/a, 19 minutes as a client: no script errors. Generated 43,179, Replenished 4,496, Overflowed 38,683. A recount from another mod's record of the same mission:
  - Vicious Offering 15 of 15. Stalwart's burst 8 times, and the log shows 8 separate stretches of Fury.
  - Melee kills 217 against 214 enemies. The mission has a corruptor event, so the other three were most likely growths; fixed on 2027-01-01.
  - Blessings 464 times, as one sum. That fits an estimate: about 2,400 shots should give roughly 405 to 450 restores of Inspiring Barrage, and 26 powered sweeps hit three or more enemies. So Syphon is not proven on its own.
  - Chorus of Spiritual Fortitude 59 seconds for 13 to 16 uses, Second Wind 86 times for 109 dodges (it has a cooldown of half a second), Got Your Back 56 times. The Voice of Terra and Prime Target (one sum in the log) and Enemies Within, Enemies Without were counted, without a second source.
- Psyker, Auric, Smelter Complex HL-17-36, 19 minutes as a client, with the build before the growth fix: no script errors. Generated 41,918, Replenished 5,297, Overflowed 36,621. Quietude's Peril reports and the Essence Harvest buff do reach a client. Against another mod's record of the same mission:
  - Soulstealer 587 kills against 579 enemies, melee kills 70 against 68. The mission has corruptors, so the others were most likely growths. Soulstealer restores for them in the game, the melee kill does not (fixed on 2027-01-01).
  - Quietude: 50.3 full bars of reported Peril built up against 50.2. Without a report came another 2.3 bars built up, whose cause is open (at most 0.5 % of Generated), and 6.2 bars lost, which fits Battle Meditation: only the server knows when it triggers.
  - Mettle and Souldrinker have one sum in the log, 38.1 bars of Toughness. With Mettle's uptime from the record, exactly Souldrinker's 3 % per second remain.
  - Warp Expenditure: 47.6 seconds of regeneration after weakspot kills against 47.7, and 87 restores on hit against 83 first hits on enemies. Growths and barrels count in the game too. Hits of the stuck chainaxe restore nothing, as in the game.
  - Telekine Dome with Sanctuary (281 seconds) and Essence Harvest (505 seconds) were counted, without a second source.
- Restart the game before an online mission when test scripts were loaded. They did nothing in this mission, but it is the safe way.
- One mission as a client with one of the three new classes comes first: the `[OFM] predicted:` lines compare how long restores from the own swings wait with how long the server's answer took. They should be within about 40 ms of each other.
- One mission as a client with Gloryhunter or Reassuringly Accurate, or with Syphon and no other Toughness blessing. The log must show `[OFM] client source=blessing` for it. Solo play and the Psykanium cannot show this, because hosting always worked.
- As a Veteran, a teammate kills the enemy you tagged: `[OFM] client source=veteran_tag` must appear. Once also after your own death: no error in the log.
- Sharing, with a second player who runs the mod. At the end of the mission the log has one `[OFM] share: player=…` line for each other player, without their name or account id:
  - first look (two missions on 2027-01-01): three players outside the party each time. Their presence arrived, which is how the totals travel, but no totals from any of them. Most likely none has the mod; the log cannot tell that from the game keeping our entry back
  - **before the release:** a player who is *not* in your party. Their column must fill. In the log their line says `party=false`, `payload=… bytes`, `mission=same` and `shown=` with their total (`mission=unknown` if they still run 1.5.0). `mission=other` for a player with this version would mean that the mission numbers do not match and need a fix; until then the rule for 1.5.0 applies. `presence=true payload=none` for somebody who does run the mod would mean that the game's service keeps the value back; then the README, the tooltip and the Nexus text must say "party" again
  - if they still run 1.5.0, they need Power Overflow or Born Leader and a total above 0; other builds publish nothing there
  - your totals appear on their scoreboard, with Shared as `-` or `0`. Outside your party they need this version for that
  - they wait in the Psykhanium before the mission: their column starts at 0, not at the Psykhanium total. This only says something if they still run 1.5.0 with one of those two talents, because this version publishes nothing alone in the Psykhanium
  - join a running mission once: the columns of the others fill within a few seconds, also of somebody who is dead
  - a player-hosted session with the Realms mod is the easiest way to meet outside a party, and it is not an official match. Play two missions in a row in the same session: the columns start at 0 in the second one. Once also together in the Psykhanium
  - they leave early: their column keeps the last totals
  - turning off `Share mission summary` stops new numbers. The ones already shown stay until the mission is over
  - disabling and enabling the mod during the mission: their column is back within a few seconds (if they run 1.5.0 and are dead at that moment, only after their total changes)
  - a teammate on the old mod version gets no errors

## 7. Wrap-up (development side)

**Status: open.**

1. Fix whatever steps 1–6 turn up. Known candidates:
   - Data Sensor Protocol's overflow may be too high online, because the triggering hit's Toughness damage is not seen. When hosting it was exact (step 1)
   - Skitarius: `Shared` assumes a fixed order of one kill's restores (step 1). Checked on 2026-12-31: it stays, and the README names it. The error goes both ways, and following the game's order would lower the total error only from about 3.5 % to 3.0 % of the single restores
   - Older classes online: restores from the own swings and shots (Confident Strike, Slow and Steady, Inspiring Barrage) are counted before the server's answer, about 3 to 16 % too much overflow for these blessings in simulations. The new classes wait (`OverflowMeter_predicted.lua`)
   - Sister Novitiate: Invigorating Lashes is counted hit by hit, the game restores once when the whip action ends
2. Remove the temporary debug code.
3. Run the final regression.
4. Open the PRs for #15 and #21.

Steps 1–3 matter most. Step 4 confirms changes to sources already mostly validated, and step 5 can tag along with any of them.
