# darktide-mods-overflow-meter
Overflow Meter adds a multiplayer-focused HUD for the invisible Toughness-sharing talents: the **Skitarii** *Power Overflow*, the **Veteran** *Born Leader* and the **Sister Novitiate** *Shared Boon*. All three are processed by the server and share none of their values with multiplayer clients, so the mod estimates when and how effectively you share Toughness with nearby teammates, showing Coherency, team demand, and approximate Toughness offered in real time. The meter detects your class automatically and adapts its labels and estimation model to whichever talent you have equipped.

Its [mission summary](#mission-summary) - how much Toughness you generated, how much of it replenished you and how much overflowed against your cap - does not need a sharing talent. It is tracked for every class: Skitarii, Veterans and Sisters Novitiate with or without their sharing talent, **Zealots**, **Psykers**, **Arbitrators**, **Hive Scum** and **Ogryns**.

## Display

The meter has two styles, selectable in the settings:

* **Gauge** - a segmented arc that lights up cold-teal to hot-red with the estimated sharing rate, with the `~X.X Toughness/s` value in the centre and a peak marker. The arc's full-scale is generated dynamically from the replenishment sources your build currently has available, so it rescales as sources are added, removed, activated, or deactivated.
* **Text** - the compact `Sharing: ~X.X Toughness/s` readout used during testing.
* **Both** (default) - the gauge with the text lines beneath it.
* **None** - no meter on the HUD. Toughness sharing is still estimated and tracked in the background, so the [mission summary](#mission-summary), the end-of-mission chat line, and the scoreboard rows keep working.

The displayed rate can be shown in one of two units (the `Rate display` setting):

* **Total offered** (default) - the sum of Toughness offered to all allies in Coherency. Power Overflow gives **each** ally the full 25 % share rather than splitting it, so this value scales with the number of allies in Coherency: total ÷ allies = what each ally receives.
* **Per ally** - what each single ally in Coherency receives. This value stays the same regardless of how many allies are nearby, so it does not jump when teammates walk in and out of Coherency.

## What it shows

The widget is active while playing a Skitarii with Power Overflow, a Veteran with Born Leader **or** a Sister Novitiate with Shared Boon selected, and switches between these states:

| State | Meaning |
| --- | --- |
| Inactive | *(Power Overflow only)* You are below full Toughness, so Power Overflow cannot activate. |
| Ready | No supported replenishment activity is currently measurable. |
| Sharing | Sharing Toughness with allies in Coherency. |
| Useful sharing | At least one ally in Coherency is currently missing Toughness. |
| No demand | Sharing, but all nearby allies are at full Toughness. |

A knocked-down or dead ally cannot receive Toughness, so the meter leaves them out everywhere, also from the number of allies in Coherency.

Born Leader and Shared Boon have no arming condition, so they never show the **Inactive** state; that state and its `Show inactive state` setting apply to Power Overflow only.

Without one of the three talents the meter stays hidden, because there is nothing to share. Your mission statistics keep being tracked in the background (see [Mission summary](#mission-summary)).

With `Show output tier labels` enabled (off by default), the sharing text also carries a **Low / Mid / High** badge comparing the current estimated rate to your equipped build's sustained ceiling.

All displayed rates are marked with `~` because they are estimates.

## Mission summary

Next to the live meter the mod keeps per-mission totals, answering how much of your Toughness generation was actually useful and how much was thrown away against your Toughness cap. The panel is shown while a key is **held** - the keybind is unbound by default, so assign one under `Show summary (hold)` - or permanently via `Always show the summary`.

Binding it to `TAB` pairs it with the game's own Tactical Overlay, so both appear together. The panel therefore defaults to the **bottom right**, clear of the Tactical Overlay's left panel (which spans x 25-625 at full height) and of its right-hand content - move it with `Summary position X / Y` if your HUD is laid out differently.

| Metric | Meaning |
| --- | --- |
| Generated | Total Toughness your tracked sources asked to restore, before clamping (`Replenished + Overflowed`). |
| Replenished | Toughness that actually filled your bar. |
| Overflowed | Toughness that could not restore you because you were already at, or reached, your current maximum. |
| Shared | Toughness offered to allies through Power Overflow, Born Leader or Shared Boon. Follows the `Rate display` setting, so it is either the total across all allies in Coherency or the amount each single ally receives. A knocked-down or dead ally receives nothing and is not counted. |
| Efficiency | Share efficiency: of all the Toughness the talent *could* have offered, the percentage that was offered to at least one ally. Replenishing with nobody in Coherency drives it down. Ally count deliberately does not matter, because all three talents give every ally the full share rather than splitting it - one ally in Coherency is 100 %, none is 0 %. It does not say how much of it your allies were missing. |

**Only `Replenished` is observed**, read from your own replicated Toughness bar. Everything else is inferred and is therefore prefixed with `~`, the same estimate marker the live meter uses.

**Builds without a sharing talent.** Generated, Replenished and Overflowed are tracked for every class: Skitarii, Veterans and Sisters Novitiate with or without their sharing talent, Zealots ([sources](#zealot-replenishment-sources)), Psykers ([sources](#psyker-replenishment-sources)), Arbitrators ([sources](#arbitrator-replenishment-sources)), Hive Scum ([sources](#hive-scum-replenishment-sources)) and Ogryns ([sources](#ogryn-replenishment-sources)). Shared and Efficiency only apply with Power Overflow, Born Leader or Shared Boon, so for every other build they are shown as *not applicable* rather than as 0:

* The summary panel and the Session Stats rows show `-`, and the chat line leaves both values out.
* Scoreboard shows `-` and Another Scoreboard its own `—`.
* VT2 Scoreboard, Scores and Power_DI only accept numbers, so they show 0.

The totals reset when you enter a new mission and keep accumulating whether or not the panel is shown, so you can check them at any point - including after going down, when the meter itself has already stopped.

The current maximum Toughness is used throughout, so temporary increases such as Veteran's *Duty and Honour* or a Zealot's *Chorus* raise the cap that overflow is measured against, exactly as they do in game.

### At the end of a mission

The game destroys the whole HUD during mission teardown, before the end-of-round screen opens, so the panel cannot follow you there. Three things can:

* **A chat line** (`Show the summary in your own chat at mission end`, on by default). When the end-of-round screen opens, the totals are written as a single `mod:echo` line. Chat is one of the few UI layers that stays alive on that screen, so the message is readable there and remains in your chat history.

  **Only you see it.** `mod:echo` inserts the line straight into your own chat UI element on the `PRIVATE` channel, stamped `[OverflowMeter]` rather than your character name. It never reaches `ChatManager`'s send path, so no network message exists and no teammate - modded or not - receives anything. The mod does not talk for you.
* **Rows in the game's own Session Stats panel** (`End-of-round Session Stats`, on by default). Darktide 1.13 added a collapsible Session Stats panel to the end-of-round screen, opened with the prompt below the mission title. The mod appends up to three rows to it, in your own column: Toughness Generated, Shared and Share Efficiency by default, and each of the three slots can show any of the five totals or be turned off. Values marked `~` are estimates. The team column stays empty, because only players running the mod have these values. Three is the limit, because a fourth row would run into the screen's Continue button. No other mod is needed.
* **Rows in a scoreboard or stat-tracking mod**, described next.

The three are independent - run any combination.

### Scoreboard and stat-tracker support (optional)

All five metrics are computed once, into a single provider-neutral mission summary, and that one summary feeds every supported mod. Five are supported:

| Mod                                                                                        | Verified against | Shows the metrics in | Keeps mission history |
|--------------------------------------------------------------------------------------------| --- | --- | --- |
| [Scoreboard](https://www.nexusmods.com/warhammer40kdarktide/mods/22)                       | 22-2-17 | Tactical Overlay and the end-of-mission screen | no |
| [vt2_scoreboard](https://www.nexusmods.com/warhammer40kdarktide/mods/887)                  | v7 | its overlay and the end-of-mission view | no |
| [scores (formerly scoreboard-ii)](https://www.nexusmods.com/warhammer40kdarktide/mods/872) | 1.0 and 18.3 | Tactical Overlay, end-of-mission screen, and its history view | yes |
| [Power_DI](https://www.nexusmods.com/warhammer40kdarktide/mods/281)                        | 1.1.21 | its own reporting UI | yes |
| [Another Scoreboard](https://www.nexusmods.com/warhammer40kdarktide/mods/1203)             | External Stats API v1 | Tab scoreboard, end-of-mission screen, and its history view | yes |

Every adapter is optional and detected at runtime. Installing none of these mods changes nothing, and installing several is fine - each one is written independently, so they cannot corrupt one another's values.

Rules that hold across all of them:

* **The five `Mission summary` checkboxes control the scoreboard rows** - Generated, Replenished, Overflowed, Shared, Efficiency - in every scoreboard mod at once. Power_DI is the exception: it records the full summary regardless, so its history is not shaped by a display preference you changed later.
* **The `~` estimate marker is carried in the row labels**, so it survives wherever the label is shown. Only `Replenished` is observed; everything else is inferred (see [Limitations](#limitations)).
* **A final synchronisation happens before any end-of-mission view is built** or any history entry is written, so what you see on the score screen is the finished mission, not the last mid-mission sample.

#### Scoreboard

All five metrics are registered as rows through its plugin API, in Scoreboard's *Defence* group. They appear both in Scoreboard's Tactical Overlay panel and, more usefully, **on the end-of-mission screen**, which the mod's own panel cannot reach (see below).

Two behaviours worth knowing:

* **All rows rank "higher is better."** Teammates without this mod always score zero, so ranking *Overflowed* as "lower is better" would grey out the players the row actually applies to.
* **Shared and Efficiency show `-` for a player without a sharing talent.** The cell keeps a score of 0 underneath, so Scoreboard's ranking and score rows keep working; a Scoreboard release without this per-cell text shows the 0 instead.
* **Efficiency is written differently from the other rows.** Every numeric row type in Scoreboard accumulates, which would make a percentage ratchet upwards instead of showing its current value. Its cell is therefore replaced on each update rather than pushed through `update_stat` - the same approach Ovenproof's plugin uses for its Weakspot and Critical Rate rows. It displays as a plain number, with the unit in the row label.
* **Placement adapts to [Ovenproof's Scoreboard Plugin](https://www.nexusmods.com/warhammer40kdarktide/mods/514).** That plugin rebuilds the board into a single group of its own, which would otherwise leave these rows stranded in an empty *Defence* group above everything else. When it is detected, the rows are moved into its list directly after *Total [Times Killed | Players Rescued]* and adopt its group. Without it they stay in Scoreboard's *Defence* group and feed its auto-generated **Defense Score** as normal.

  Scoreboard has no ordering field, so this is done by moving the registered row entries, anchored on a named Ovenproof spacer row. If that row is ever renamed or removed the repositioning is skipped and the rows simply stay where they were.
* **Scoreboard's panel is capped at 1000 px** (`Scoreboard panel height`, whose maximum *is* its default). Past that the frame stops growing while rows keep drawing, so they spill over the bottom border and the overflowing rows get progressively indented. Adding these five rows costs roughly 126 px, including the *Defense Score* row that the Defence group only generates once it has at least one visible row. If your scoreboard already overflows, the cheapest space to reclaim is elsewhere: Ovenproof's plugin has a `bottom_padding` option gating four blank spacer rows (~72 px, no information lost), and its per-tier options each gate a large block of rows. Otherwise, untick the rows here you can do without - *Generated* is simply Replenished + Overflowed.

#### VT2 Scoreboard

The five rows are registered directly with VT2 Scoreboard's row list and show up in its overlay and its end-of-mission view.

* **Values are assigned, not accumulated.** VT2 Scoreboard offers only accumulating row types, which would make *Efficiency* ratchet upwards instead of showing its current value, and would stop *Shared* from ever going back down after you switch `Rate display` from Total to Per ally. Both are therefore written into the cell directly.
* **Row labels are resolved once, when the rows are registered.** VT2 Scoreboard looks labels up against its own localization, so the already-translated text is handed over instead of a key. Changing the game language takes effect after the next reload.
* VT2 Scoreboard stores nothing on disk, so there is no mission history for these rows - only the live and end-of-mission displays.

#### Scores (formerly Scoreboard II)

This mod was renamed from *Scoreboard II* to *Scores*, and its version numbering restarted at 1.0. Both mod ids are recognised, so either release works.

The five rows are registered with it, placed in its *Support* section after *Ammo collected*, and included in its mission history.

* **This adapter is pinned to known versions** (currently Scores 1.0 and Scoreboard II 18.3). It draws a hard-coded list of rows and deliberately hides any row that is not on it, so showing these rows means adjusting its layout result - which is an implementation detail, not a supported extension point. On any other version the rows are still registered but stay hidden, and a single line is written to the log. That way an update can never break your end-of-mission screen; the rows simply disappear until the adapter has been re-verified.
* **Values are assigned exactly**, using its own assigning setter, for the same reason as above.
* Row visibility is handled by registering and unregistering the rows rather than through its per-row setting mechanism, because a foreign mod's setting is not resolvable once an entry has been reloaded from history.
* Rows reloaded from history are re-registered against the host mod, which would otherwise leave these rows unable to resolve their own labels; the adapter re-claims them so the history view shows proper text.
* **The Efficiency row uses a shorter label here.** This board's label column is narrow enough that the full *Toughness share efficiency (~%)* wraps onto a second line and collides with the row above it, so a short variant is used. The other scoreboards keep the full label.

#### Power_DI

One summary row per player per mission is written into a Power_DI datasource, and a matching dataset and report template are registered.

* **Power_DI collection ignores the five row checkboxes.** Those control what a scoreboard *displays*; recorded history should not depend on a display preference, so the full summary is always stored.
* **Both `Shared` variants are stored** - per ally and across all allies - so old missions stay readable whichever way `Rate display` is set now.
* **You need to create the report once.** Power_DI only seeds its report list from registered templates when that list is completely empty, so an existing Power_DI user will never see a new report appear on its own. It takes about fifteen seconds:

  1. Bind a key to **Open Power DI** in Power_DI's mod options - it ships unbound, which is the step most people miss.
  2. Play a mission with both mods enabled. Power_DI builds its per-session tables when the session starts, so only missions begun after installing this version carry the data.
  3. Open the view and pick the mission from the **Sessions** list.
  4. Go to **Reports**, press **New**.
  5. Give it a **Name**, then set **Template** to `Overflow Meter`. Dataset and report type fill themselves in.
  6. **Save and exit**. The report stays in your list from then on, for every session.

  There is a *Clear user report templates* option that would force the automatic seeding instead, but it needs a game restart to take effect and discards every report you have customised, so the manual route above is the better one.
* Power_DI does not persist solo/offline sessions at all - that is its own behaviour, not something this mod controls.

#### Another Scoreboard

The metrics are published through Another Scoreboard's public External Stats API (v1), into a collapsible *Overflow Meter* section of its own, after Another Scoreboard's built-in sections. The group starts expanded; on the end-of-mission screen and in the history view it can still be collapsed through its `−` heading. Rendering, ranking, formatting, the end-of-mission screen, and the saved mission history are all Another Scoreboard's own - this mod only publishes values.

* **Only the official API is used.** The adapter is active only when Another Scoreboard reports `external_stats_api_version == 1`, so releases without the API are simply ignored, and none of its internals are hooked.
* **Values are published as totals** (`set`), so a repeated update or a second final collection can never double-count. All rows rank "higher is better", for the same reason as on Scoreboard, and Efficiency is shown with a `%` suffix.
* **Players without data stay empty.** Only players this mod has a summary for get a value; everyone else shows Another Scoreboard's `—` and is left out of its ranking.
* **Rows follow the five checkboxes.** The API cannot remove a single row, so changing a checkbox registers the group again with the new row set and immediately republishes the current totals. Disabling Overflow Meter removes the group, and re-enabling it brings it back.
* **Final values are collected on request.** Another Scoreboard asks for them right before it writes the mission into its history, so the saved entry holds the finished mission.

#### Mods deliberately not integrated

**Uptime 2** needs no adapter, and does not have one on purpose. Its buff tracking is generic and event-based, so Power Overflow and Born Leader already appear there as buffs with their own uptime timelines - which is the one view this mod does not provide. The two are complementary: Uptime answers *how long the talent was active*, this mod answers *how much Toughness that produced*.

Pushing these totals into Uptime anyway would mean appending them to its scoreboard, which is a fixed seven-stat **damage** breakdown (Horde / Elite / Special / Boss / Total / Damage Taken / Times Assisted) rather than a general row registry. That would require mutating the stat count that drives its own team totals, ranking, and tactical overlay - and unlike Scores, Uptime reports no consistent version to pin against, so there would be no way to fail safe on a future release. The values would also be live-only, since its history stores buff timelines rather than the damage table.

**CombatStats** is likewise unsupported. Its tracker, UI, and history schemas are fixed and it exposes no provider API, so a live-only integration would need private UI hooks and a persistent one would need a separate sidecar file. Proper support belongs upstream, in collaboration with that mod's author.

### Shared mission summary (optional)

On its own the Scoreboard integration can only ever fill **your** column - every other column reads zero, even for a teammate who is running this mod with a sharing talent equipped. Power Overflow and Born Leader are processed entirely by the server, so no client can observe another player's replenishment. But every client can compute its own totals, and those totals can be replicated between clients.

Each client therefore publishes its own mission totals, and every other client in the mission running the mod fills in that player's column from the published values, on whichever supported scoreboard that client happens to use. No extra mod is needed - the totals travel as an Immaterium presence key-value, the same backend-relayed channel the game itself uses for `havoc_status` and the serialized character profile. Controlled by `Share mission summary` (on by default).

What this does and does not do:

* **Both players need Overflow Meter.** A teammate's column is only filled if they run the mod too. Players without it publish nothing, and their column behaves exactly as it does today.
* **This does not make any number more accurate.** The server reports the shared amount to nobody - including the sharing player's own client - so a teammate's published figures are their client's estimate, produced by the same inference code with the same error bars described under [Limitations](#limitations). The `~` markers apply to every column, not just yours.
* **Everyone in your mission who runs the mod is reached**, in your party or not. Versions up to 1.5.0 read only their own party: a player on such a version sees your totals only when you queued together.
* **Nothing is published until another player is there**, so nothing in solo play or alone in the Psykhanium. If everybody else leaves, your last totals stay published until the next level.
* **Totals from an earlier mission are left out.** While a player is still loading, their presence can hold the totals of their last mission, so the totals carry a short number that is the same for everyone in one mission. Players on version 1.5.0 or older do not send it: what is there before their character appears is not counted, and if they are already there when you arrive, totals left over from an earlier mission can still be shown.
* **You do not both need the same scoreboard mod.** What travels between clients is the mission summary itself, not any particular mod's rows. One of you can be on Scoreboard and the other on Scores, VT2 Scoreboard, Power_DI, Another Scoreboard, or none of them at all.
* **Only mission statistics and that number are published**, in a payload of about 85 bytes. Presence is readable by any account holding a player's account id, so nothing else is ever put on it. The mod never publishes a value over 250 bytes: with a value of 324 bytes the backend dropped the whole presence stream again and again, and the limit is most likely 256.
* **Builds without a sharing talent publish too.** Their payload (version 2) carries Generated, Replenished and Overflowed plus a flag saying Shared and Efficiency do not apply, so a teammate's scoreboard shows those two as missing. Teammates still on an older version of the mod read them as 0, without errors.

Turning `Share mission summary` off clears the published value; you will still read and display the totals of teammates who share theirs. Disabling the mod clears it too, and stops reading theirs. Numbers your teammates already see stay on their scoreboard until the mission is over.

## Skitarii (Power Overflow) replenishment sources

Complete reference of Skitarius Toughness replenishment. Any replenishment that lands while at full Toughness feeds Power Overflow, with two exceptions: coherency regeneration (disabled at 100 % Toughness, so it can never overflow) and effects that restore Toughness directly to allies. Data and icons from kuli's guides (see [Credits & Sources](#credits--sources)).

### Base Skitarius replenishment source

| Name | Icon | Mechanics |
| --- | --- | --- |
| Melee Kill | - | Killing an enemy with a melee attack replenishes 5 % of max Toughness (base for every class; increased by Slaughter Protocol). |
| Coherency Regeneration | - | Passive regeneration while in Coherency and missing Toughness. Disabled at 100 % Toughness, so it never feeds Power Overflow. |

### Talent nodes

| Name | Icon | Mechanics |
| --- | --- | --- |
| Power Overflow | <img src="https://images.steamusercontent.com/ugc/9494943548435459003/138FDB3717BBF82A99E4705EBC59F091BC2B6342/" width="44"> | The talent this mod meters: while at full Toughness, 25 % of the excess Toughness you actively replenish is distributed to each ally in Coherency. |
| Auto-Repair Doctrines | <img src="https://images.steamusercontent.com/ugc/15480205412231895975/B6A065E0CE1E1E43C50DED3B5C6E80C6CEC94674/" width="44"> | Continuously replenishes 3 % of max Toughness per second, +0.5 %/s per currently held ability charge. |
| Binary Ballistics Protocol | <img src="https://images.steamusercontent.com/ugc/11945717323485494393/04500A5BEA0050A71A48970E56134D6C9526FF44/" width="44"> | Elite kills restore 15 % Toughness over 3 s (5 %/s, refreshable). |
| Data Sensor Protocol | <img src="https://images.steamusercontent.com/ugc/16541431713315840342/88FE84F854FA207126117E9B756AD6C3011F9FF6/" width="44"> | When you or a Coherency ally takes health damage, restores 25 % Toughness to the one who was hit. You all share one 15 s cooldown. |
| Entropic Transfer | <img src="https://images.steamusercontent.com/ugc/13183919381563786449/459E247E2AC9684A3C18035B26DC28B74AF3E9C4/" width="44"> | Electrocuting an enemy restores 12 % Toughness over 4 s (3 %/s, refreshable). |
| Kinetic Energy Distributors | <img src="https://images.steamusercontent.com/ugc/18343475585024670845/F4CC79FEC0A38A5AD4F032706A3ECDFEADE63C2C/" width="44"> | Taking damage restores 25 % Toughness over 5 s (5 %/s; 10 s cooldown). |
| Omnissian Recharge Litany | <img src="https://images.steamusercontent.com/ugc/12599871299242739814/FC0FA3877435875A2C43627EB2E3DC6E6B88D8EA/" width="44"> | Hitting 3+ enemies with one attack restores 10 % Toughness over 3 s (3.33 %/s; 0.25 s internal cooldown). |
| Power Redistribution Uplink | <img src="https://images.steamusercontent.com/ugc/15720054801093890247/C714BD2A5B09A2BCC2A849816E8FF9755E2E505D/" width="44"> | Critical hits restore 7.5 % Toughness over 3 s (2.5 %/s) and grant 15 % Toughness damage reduction. |
| Servo-Core Recharge Engine | <img src="https://images.steamusercontent.com/ugc/12780575782612186435/824749A4E9D670782A835957656CC7FEC28EEE63/" width="44"> | Weakspot kills instantly restore 5 % Toughness (on melee kills, in addition to the base 5 %). |
| Slaughter Protocol | <img src="https://images.steamusercontent.com/ugc/15153225070005254053/7D5FA7E9B67AF5278C1ADDE253B5CD597880C9E2/" width="44"> | Increases the base melee-kill replenishment by 25 % (to 6.25 %), or by 50 % (to 7.5 %) while at 0 ability charges. |
| Superior Defence Engrams | <img src="https://images.steamusercontent.com/ugc/14395235793433949240/5D421B8F79C9FE53465C483CB00AF0CFBA13A76D/" width="44"> | Ranged kills grant stacks (max 5, 8 s, refreshable); each stack replenishes 1 % of max Toughness per second. |
| Voltaic Restoration | <img src="https://images.steamusercontent.com/ugc/18178859633858041478/6B60E86580B08016E017A6F2F372727F13DF2938/" width="44"> | On ability use, restores 20 % Toughness to you and to allies in Coherency. |
| Resurgence (Aura) | <img src="https://images.steamusercontent.com/ugc/11650668476252403499/6DF82FCE2D8990278B16FFF4BD2A1F679E2573C9/" width="44"> | You and Coherency allies keep 25 % (50 % with the Resurgence node of the talent tree) of the base coherency Toughness regeneration even in combat; coherency regeneration never feeds Power Overflow. |

### Combat Ability Nodes

| Name | Icon | Mechanics |
| --- | --- | --- |
| Restoration Protocol | <img src="https://images.steamusercontent.com/ugc/11694792458731858273/FB16AD950E6F30E71342FD5021186345FAABA595/" width="44"> | Advanced Combat Doctrines restores 10 % of max Toughness per second for the stance's duration (and clears all suppression on activation). |
| Voltaic Overcharge | <img src="https://images.steamusercontent.com/ugc/15365734486430885741/DF96D8DD9B0C1DDF467208030A7B8B856AF95E71/" width="44"> | Voltaic Emitter restores 25 % Toughness per charge spent on use (up to 75 %), plus 1 % for each enemy hit by the electric discharge. |
| Medicae Servo-Skull (Blitz) | <img src="https://images.steamusercontent.com/ugc/11312963796425562478/2F9E96764EA2004CF8F6C054FD6B4EDD3379F202/" width="44"> | The injected ally is revived and restored 20 % Toughness per second for 5 s (+75 % Toughness damage reduction), restores the ally, not the Skitarius. |

### Keystone Nodes

| Name | Icon | Mechanics |
| --- | --- | --- |
| Flensing Protocols | <img src="https://images.steamusercontent.com/ugc/12044430078789981717/90AD99217DE66079751879B04D180A37D44231A9/" width="44"> | Elite and Specialist kills, including those of your Servo-Skull, restore 15 % Toughness (and 2 Flensing stacks). |
| Surge-Extension | <img src="https://images.steamusercontent.com/ugc/12730560071133596249/33BB7E39085E7A9C57B8837BD44ED5E8803B4531/" width="44"> | Gaining a Redline Capacitors stack (spending or gaining a charge) restores 25 % Toughness over 5 s (5 %/s, refreshable). |
| Invigorating Overload | <img src="https://images.steamusercontent.com/ugc/14264435998497762394/D777587D8BCB1221F9CB55747E04F03B5FBD4FEC/" width="44"> | When the Power Overload overload triggers, you and Coherency allies restore 20 % Toughness (and 20 % stamina). |

### Weapon blessings

| Name | Icon | Mechanics |
| --- | --- | --- |
| Confident Strike | <img src="https://images.steamusercontent.com/ugc/2555311714939721201/DD67931B832A7080C1384E6DCB2B94C5001D08DF/" width="44"> | Chained melee hits replenish Toughness per hit, Arc Maul: 4 / 5 / 6 / 7 % per tier. |
| Inspiring Barrage | <img src="https://images.steamusercontent.com/ugc/2524914144964040721/7C232C64AF6B5882CB9F0450F6947F075EB7137C/" width="44"> | During continuous fire, every 10 % of the magazine spent restores Toughness per stack (max 5), Arc Rifle / Autopistol / Braced Autogun: 1 / 2 / 3 / 4 % per stack (up to 20 %). |
| Reassuringly Accurate | <img src="https://images.steamusercontent.com/ugc/2520411179232525014/3BAF122DC6B64673C7A062D257BB3E06F989FBD6/" width="44"> | Critical hit kills restore Toughness, Laspistol: 10 / 12 / 14 / 16 %. |
| Gloryhunter | <img src="https://images.steamusercontent.com/ugc/2524914144960338357/8ADA540685A2930E2E6A035BEFB1A6ADCAFFA3DA/" width="44"> | Elite kills restore Toughness, Galvanic Rifle: 10–16 %, Phosphor Blast Pistol: 17.5–25 %, Plasma Gun: 17.5–25 %, Stub Revolver: 18–30 % per tier. |

The meter estimates all of the above. Voltaic Restoration's own 20 % is counted on every combat ability use, Data Sensor Protocol's 25 % when the talent triggers for a hit on you (when it triggers for an ally, the ally gets the Toughness and nothing is counted), and Invigorating Overload's 20 % when the overload triggers, read from your overload stacks; like the game, none of them restores while you are knocked down or stand in fire or gas that prevents it. Confident Strike is counted the way the game decides it: from your own melee sweeps, and only from the second chained hit on (a sweep that hits nothing, or starts a new combo, restarts the chain). What these talents restore to allies, other ally-targeted restores and coherency regeneration are excluded by design because they cannot feed Power Overflow. A Voltaic Overcharge restore that lands at full Toughness is surfaced as a brief `Discharge: ~X Toughness per ally` flash and a peak-marker spike rather than folding into the sustained rate.

## Veteran (Born Leader) replenishment sources

Complete reference of Veteran Toughness replenishment. Born Leader shares **20 % of the wanted amount of every replenish you make** with allies in Coherency and also grants **+50 % Coherency radius**. Unlike Power Overflow it has no full-Toughness requirement, so it has no *Inactive* state; coherency regeneration is shared too, but only while below full Toughness (the regeneration tick stops at 100 %). The only replenishment it cannot share is one that restores Toughness directly to allies rather than to you. All amounts are % of maximum Toughness and scale with Toughness-replenish stat buffs unless noted. Data and icons from kuli's guides (see [Credits & Sources](#credits--sources)).

### Base Veteran replenishment sources

| Name | Icon | Mechanics |
| --- | --- | --- |
| Melee Kill | - | Killing an enemy with a melee attack replenishes 5 % of max Toughness (base for every class). |
| Coherency Regeneration | - | Passive regeneration while in Coherency and missing Toughness. Shared by Born Leader, but only while below full Toughness, because the regeneration tick stops at 100 %. |

### Talent nodes

| Name | Icon | Mechanics |
| --- | --- | --- |
| Born Leader | <img src="https://images.steamusercontent.com/ugc/2315475838576764629/C21814108BD54F11F8487253B6E072E7710E2C48/" width="44"> | The talent this mod meters: allies in Coherency replenish 20 % of any Toughness you replenish, and your Coherency radius is increased by 50 %. |
| Out for Blood | <img src="https://images.steamusercontent.com/ugc/2315475838576763041/02D4F133EFC50B3FF20B64E2D41A6376B1BB1FA2/" width="44"> | Any kill - melee, ranged, explosion or damage-over-time - replenishes an additional 5 % Toughness. |
| Confirmed Kill | <img src="https://images.steamusercontent.com/ugc/2315475838576763023/FE374F06E0E47B441629375ABFEF577CA26D3BEF/" width="44"> | Elite or Specialist kills instantly replenish 10 % Toughness and a further 20 % over 10 s (2 %/s). Every kill starts its own 10 s, so several run at once. |
| Exhilarating Takedown | <img src="https://images.steamusercontent.com/ugc/2315475838576763002/D6C23A6CBC66992640459CD62D2D640D5547E08C/" width="44"> | Ranged weakspot kills replenish 15 % Toughness and grant +10 % Toughness damage reduction for 8 s (stacks 3×, decaying one at a time). |
| Catch a Breath | <img src="https://images.steamusercontent.com/ugc/2315475838576762995/A09FE2032198FC111F9BBDDC7DF2CBFFDBC65160/" width="44"> | When you have not been the target of a melee attack for 5 s, replenishes 5 % Toughness per second. |
| Field Improvisation | <img src="https://images.steamusercontent.com/ugc/2315475838576764725/1143C5700FB030B75C71B82913A02C27BB70533F/" width="44"> | While near your deployed Medi-Pack, replenishes 1 % Toughness per second (the Medi-Pack also heals faster and cleanses Corruption). |

### Combat Ability Nodes

| Name | Icon | Mechanics |
| --- | --- | --- |
| Executioner's Stance | <img src="https://images.steamusercontent.com/ugc/2315475838576767639/6BD53F8265A160514869473870732E2B2B4EC256/" width="44"> | While in Ranged Stance, replenishes 10 % Toughness per second for the stance's duration (6 s, or 9 s with The Bigger they Are ...; refreshed by every highlighted kill). Only the upgraded **Executioner's Stance** regenerates - the base *Volley Fire* node grants the damage bonuses without any Toughness. |
| Voice of Command | <img src="https://images.steamusercontent.com/ugc/2315475838576767602/3FA6B49FFBE084BCEE5EE80BC7BE978F6141846A/" width="44"> | On use, replenishes your maximum Toughness and staggers nearby enemies. Shares 20 % of your maximum Toughness to each ally in Coherency, even at full Toughness. With **Duty and Honour** it additionally grants +75 bonus Toughness to you and Coherency allies for 10 s - that bonus raises maximum Toughness instead of replenishing it, so Born Leader does not share it. |
| Infiltrate | <img src="https://images.steamusercontent.com/ugc/2315475838576767575/AE60D2F78CEA91B4FCFDBF97F09E4D403B841EE1/" width="44"> | On use, replenishes your maximum Toughness and enters Stealth. Shares 20 % of your maximum Toughness to each ally in Coherency, even at full Toughness. |

### Keystone Nodes

The three base keystones (Marksman's Focus, Focus Target!, Weapons Specialist) do not replenish Toughness, but three of their upgrade nodes interact with Born Leader:

| Name | Icon | Mechanics |
| --- | --- | --- |
| Tunnel Vision | <img src="https://images.steamusercontent.com/ugc/2315475838576768914/9E4B306F467B645AE75A69861A59B3FCA66F388D/" width="44"> | +4 % Toughness Replenishment per stack of Focus (Marksman's Focus). This is a replenishment *multiplier*, not a source of its own - it raises the wanted amount of your other stat-buff-affected replenishes, and therefore the amount Born Leader shares from them. |
| Target Down! | <img src="https://images.steamusercontent.com/ugc/2315475838576768949/7AB6875F5D5AF001B742E91D4F309FF7CD9AFBBC/" width="44"> | When a Tagged enemy dies, replenishes 5 % Toughness per applied Focus Target stack to you **and** allies in Coherency (Focus Target!). The portion restored to *you* feeds Born Leader; the direct top-up to allies does not. |
| On Your Toes | <img src="https://images.steamusercontent.com/ugc/2315475838576768884/60768CE3378157828319723371D6868B2E827E6C/" width="44"> | Activating Melee or Ranged Specialist replenishes 20 % Toughness to you, on an independent 3 s cooldown per side (Weapons Specialist). Kills build stacks for the weapon you are *not* holding - melee kills charge the Ranged Specialist and vice versa - and swapping to that weapon spends them. This is a self-replenish and feeds Born Leader. |

The keystones' other Toughness-adjacent upgrades are **not** feeders: Redirect Fire! grants Damage, Always Prepared restores ammunition, and Invigorated restores Stamina, none of which replenish your Toughness.

### Weapon blessings

| Name | Icon | Mechanics |
| --- | --- | --- |
| Inspiring Barrage | <img src="https://images.steamusercontent.com/ugc/2524914144964040721/7C232C64AF6B5882CB9F0450F6947F075EB7137C/" width="44"> | During continuous fire, every 10 % of the magazine spent replenishes Toughness per stack (max 5), Autopistol / Braced Autogun / Bolter: 1 / 2 / 3 / 4 % per stack (up to 20 %). |
| Reassuringly Accurate | <img src="https://images.steamusercontent.com/ugc/2520411179232525014/3BAF122DC6B64673C7A062D257BB3E06F989FBD6/" width="44"> | Critical hit kills replenish Toughness, Laspistol: 10 / 12 / 14 / 16 %. |
| Gloryhunter | <img src="https://images.steamusercontent.com/ugc/2524914144960338357/8ADA540685A2930E2E6A035BEFB1A6ADCAFFA3DA/" width="44"> | Elite kills replenish Toughness, Bolter: 10–16 %, Bolt Pistol: 18–30 %, Huntsman's Shotgun: 10–16 %, Plasma Gun: 17.5–25 %, Stub Revolver: 18–30 % per tier. Meltagun: 10 / 12 / 14 / 16 %. |
| Born in Blood | <img src="https://images.steamusercontent.com/ugc/2524914144952512518/D88A8CC0216C784F5B1E781E5333F863F64F83A3/" width="44"> | Ranged kills of enemies within 12.5 m replenish Toughness, Huntsman's Shotgun and Meltagun: 4.5 / 5 / 5.5 / 6 %. |

The meter measures continuous sharing below full Toughness from your own replicated Toughness-bar delta (20 % × recovered Toughness), which is source-agnostic: it covers coherency regeneration and every self-replenish without a per-source model - coherency regen, Catch a Breath, Executioner's Stance, Field Improvisation, continuous-fire blessings, and the self-portion of keystone upgrades such as Target Down! and On Your Toes are all captured automatically, already scaled by any Tunnel Vision multiplier. Discrete pulses (kills, blessings) add only their clamp overflow so they are never double-counted against the bar, and Voice of Command / Infiltrate are surfaced as a brief `Shout: ~X Toughness per ally` flash and a peak-marker spike rather than folding into the sustained rate. Ally-targeted restores such as **Covering Fire** (which replenishes nearby allies directly, not you) are excluded by design because they cannot feed Born Leader.

At full Toughness the bar is static, so the meter switches to modelling the sources instead:

* **Discrete self-replenishes** are inferred from their trigger events - kills, weapon blessings (see [How weapon blessings are counted](#how-weapon-blessings-are-counted)) and shouts, plus **Target Down!** (when the enemy you tagged last dies, whoever or whatever kills it, so also a boss that burns itself to death; scaled by the Focus Target stacks that tag used up; still counted when a teammate re-tags your Focus Target) and **On Your Toes** (counted whenever a weapon is drawn that your kills with the other weapon have charged: by hand, by Volley Fire / Executioner's Stance, while you are stunned, or because you dropped something you carried; once every 3 s per side, as in game). Taking the same weapon back in hand, for example after a ladder or a grenade, restores nothing and is not counted.
* **Continuous talent regeneration** that keeps ticking while already at full is modelled from its own active window: **Executioner's Stance** (10 %/s while the stance is up, refreshed by highlighted kills: Elites and Specialists, with The Bigger they Are ... also Ogryns, Monstrosities and captains, and with Counter-Fire ordinary ranged enemies), **Catch a Breath** (5 %/s once you have not been hit in melee for 5 s) and **Confirmed Kill**'s over-time regeneration (2 %/s for 10 s after each Elite or Specialist kill, several at once). All three are scaled by your current replenishment modifiers, so Tunnel Vision and debuffs such as toxic gas are reflected, and they stop while the game refuses replenishment. Being disabled (netted, pounced) ends Executioner's Stance, as in game; the other two run on.

Because these two paths are mutually exclusive - the bar delta below full, the model at full - nothing is counted twice. Of your own sources, only **Field Improvisation** (1 %/s near a deployed Medi-Pack) is still undercounted at full, and only in online missions: the server restores it and tells your client nothing about it. When your own PC runs the game (solo play), it is counted exactly. What teammates restore to you at full is not counted either (see [Limitations](#limitations)). Note also that **Duty and Honour**'s +75 bonus Toughness is *not* counted: it raises maximum Toughness rather than replenishing it, so Born Leader does not share it.

## Sister Novitiate (Shared Boon) replenishment sources

Shared Boon shares **25 % of the wanted amount of every replenish you make** with each ally in Coherency and also gives you **+15 % Toughness Replenishment**. Like Born Leader it works at any Toughness, so it has no *Inactive* state, and the meter works the same way: below full it reads your Toughness bar, which covers every source; at full it counts the sources below. Your mission statistics are tracked without the talent too.

All amounts are % of maximum Toughness and scale with Toughness-replenish stat buffs unless noted. Values are taken from the game's own settings.

| Source | Mechanics | How the overflow is tracked |
| --- | --- | --- |
| Melee Kill | 5 % per melee kill. | Local attack reports. |
| Punishing Shot | 5 % per weakspot kill, melee or ranged. | Local attack reports. |
| Restored by Violence | 4 % for the first enemy an attack hits, then 3 %, 2 % and 1 % for the next ones. An attack is one swing or one pull of the trigger; holding the trigger of an automatic weapon or a flamer is one attack. | The start of each of your attacks, plus local attack reports. |
| Revitalising Aura | 5 % when you kill an enemy that burns or is sanctified. In missions the game gives nothing for a direct hit that makes the body collapse at once, because the body is gone before the game checks it. | Local attack reports, the enemy's own debuffs and what became of its body. |
| Catechism of Repulsion | 5 % per melee or ranged kill at 8 or more stacks of the keystone. | Local attack reports and your stacks. |
| Expert Duellist | 5 % per blocked attack. | The blocks the server reports to you. |
| Invigorating Lashes | 5 % per enemy the Neural Whip hits, at most 25 % per use. | Local attack reports of the whip. |
| Emboldened by Persecution | 15 % over 3 s after a ranged kill. | The proc's active time, which the server reports to you. |
| Unburdened | 10 % over 3 s after a successful dodge. | As above. |
| Sanctified Retribution | 15 % over 5 s after taking damage. | As above. |
| Hardened Warrior | 15 % over 5 s after spending 10 or more Faith at once. | As above. |
| Effort Brings Reward | 10 % over 3 s after spending 1 Stamina. | Its buff, which the server syncs to you, while it runs. |
| Strength in Congregation | 1 % per second for each ally in Coherency. | Your allies in Coherency. |
| Sanctified Restoration | 1.5 % per second for each burning or sanctified enemy within 12.5 m, at most 7.5 %. | The enemies around you and their debuffs, looked up once a second. |

Weapon blessings ignore Toughness-replenish stat buffs, except Momentum. [How weapon blessings are counted](#how-weapon-blessings-are-counted) applies to them as well:

| Blessing | Mechanics |
| --- | --- |
| Inspiring Barrage | 1-4 % per step of continuous fire, times the step (at most 5): Braced Autogun, Shredder Autopistol, Purgation Flamer, Hand Flamer. |
| Gloryhunter | Per Elite kill: 18-30 % on the Stakethrower and Quickdraw Stub Revolver, 10-16 % on the Meltagun and Huntsman's Shotgun. |
| Born in Blood | 4.5-6 % per ranged kill within 12.5 m: Stakethrower, Meltagun, Huntsman's Shotgun. |
| Momentum | 12-15 % when an attack hits 3 or more enemies: Heavy Eviscerator, Penitent Eviscerator, Mace of the Righteous. |
| Confident Strike | 5-8 % per chained hit, from the second one on: Novitiate Blade and Shield. |
| Slow and Steady | 5-8 % for each step a heavy attack was charged (at most 3), on the first enemy it hits: Mace of the Righteous. |

Refused replenishes work as described for the [Zealot](#zealot-replenishment-sources); Invigorating Lashes still restores in fire and gas.

Not counted:

* **Icon of Purity**: at full Toughness it raises your maximum instead of replenishing. Below full your Toughness bar shows what it replenished, but the part of its last tick that no longer fits is missed.

## How weapon blessings are counted

When a blessing activates, the server tells your client that it did, but not what it restored, and about some blessings it says nothing at all. So only the blessings that restore once per reported activation are counted from it. The others are followed with the game's own rule, for every class, online and when you host:

* **Confident Strike** restores only from the second chained hit on: counted from your own melee sweeps. The mod keeps its own count of the enemies a swing hits, because the game's count on your client starts again when the server corrects you in the middle of a swing.
* **Inspiring Barrage** restores each time a burst reaches the next step, times that step (at most 5). It also activates when you stop firing, which restores nothing: counted from your own shots, not from the activations.
* **Gloryhunter, Reassuringly Accurate and Born in Blood** restore once per kill with the weapon that carries them, while it is in hand: counted from the attack reports, which every client receives. A report does not name the weapon, so the mod recognises it by the kind of damage only that weapon deals.
* **Syphon** (Relic Blade) restores once per powered attack, on the third enemy it hits: counted from your own swings and hits.
* **Slow and Steady** restores once per charged heavy attack, on the first enemy it hits, for each step it was charged (at most 3): counted from your own attacks and hits.

## Zealot replenishment sources

The Zealot has no Toughness-sharing talent, so there is no live meter; only the mission statistics (Generated, Replenished, Overflowed) are tracked. Everything that replenishes you while you are **below** full is read from your own Toughness bar, whatever its source. What the bar cannot show - Toughness clamped at your cap or replenished while already full - is reconstructed from client-side signals. All amounts are % of maximum Toughness and scale with Toughness-replenish stat buffs (Martyrdom) unless noted. Values are taken from the game's own settings.

| Source | Mechanics | How the overflow is tracked |
| --- | --- | --- |
| Melee Kill | 5 % per melee kill, +75 % from the Zealot's base melee-kill talent. | Local attack reports. |
| Fury of the Faithful | The dash replenishes 50 % when it starts; ignores stat buffs. | Your own lunging state. |
| Vicious Offering | 10 % per kill with a heavy attack. | Local attack reports. |
| Second Wind | 15 % per successful dodge (0.5 s cooldown). | The proc activation the server reports to you. |
| Prime Target | 15 % over 5 s (3 %/s) after an Elite kill, refreshed by the next one. | Its buff, which the server syncs to you, while it runs. |
| Invigorating Revelation | 50 % when Shroudfield starts. | The talent's own client-side replenish request. |
| Enemies Within, Enemies Without | 2.5 % per second plus 1 % per additional enemy within 5 m, up to 7.5 %/s. | The talent's own client-side replenish request. |
| Retributor's Stance (Inexorable Judgement) | 0.5 %/s per spent Momentum stack while its bonus is active. | The talent's own client-side replenish request. |
| Stalwart (Blazing Piety) | 50 % when Fury triggers, then 2 %/s while Fury is active. The 50 % comes again only after Fury has run out. | The 2 %/s: the talent's own client-side replenish request. The 50 %: the buff Fury gives you; when you host, the game's own restore. |
| Chorus of Spiritual Fortitude | 25 %/s while you sing, plus 20 % at once and every 0.8 s. A full Chorus has five of these pulses, and each also raises your maximum Toughness. | Your own Chorus, frame by frame. Another Zealot's Chorus is support you receive and is not counted at full. |
| The Voice of Terra | 10 %/s while you shoot and for 0.5 s after the last shot. Throwing knives count as shots. | Your own shooting state, as an even rate. |
| Got Your Back | 5 % for you when you kill an enemy in melee that was attacking somebody else. | Local attack reports, and the enemy's target. |
| Weapon blessings | Fixed-percentage blessings, including the Flamer's continuous-fire restore; ignore stat buffs. The multi-hit blessings of the Heavy Eviscerator and the Thunder Hammer restore 12–15 % per proc depending on tier, and do scale with stat buffs. Confident Strike restores only from the second chained hit on. | See [How weapon blessings are counted](#how-weapon-blessings-are-counted). |

**How the client-side replenish requests work.** Several Zealot buffs run their update functions on your own client too, and ask the game to replenish your Toughness there. On a client that request does nothing, because the server owns your Toughness, but the mod can see it. That makes it an exact feed for these sources at full Toughness. Only a fixed list of reasons for your own character is counted, so nothing is double-counted against the other paths.

**Refused replenishes.** The game restores nothing while you are knocked down (unless you are being force-assisted), and nothing but ability restores while you stand in the fire or gas of some enemies. A Tox Bomber's gas only weakens replenishment by 30 %. The mod applies the same rules to every source above, so procs and kills in those moments are not counted either.

Not counted while at full Toughness, because they are not part of your build:

* What other Zealots give you: their Chorus of Spiritual Fortitude, and the 7.5 % from their Got Your Back.
* Mortis Trials rewards that restore Toughness.

## Psyker replenishment sources

The Psyker has no Toughness-sharing talent either, so only the mission statistics are tracked, the same way as for the [Zealot](#zealot-replenishment-sources): everything below full is read from your Toughness bar, and what the bar cannot show is reconstructed. All amounts are % of maximum Toughness and scale with Toughness-replenish stat buffs (Empyric Resolve's −30 %, Warp Ghost's +25 %) unless noted. Values are taken from the game's own settings.

| Source | Mechanics | How the overflow is tracked |
| --- | --- | --- |
| Melee Kill | 5 % per melee kill. | Local attack reports. |
| Soulstealer | 7.5 % per kill with a warp attack: force staff attacks (also the Purgatus staff's flames), Smite, Assail, Brain Rupture, Soulblaze, electrocution and the force swords' warp attacks (also the last hit of the Blaze Force Sword's special). It also restores when the enemy your Brain Rupture is locked on dies while the charge is at 50 % or more, whoever killed it. | Local attack reports. A kill counts as a warp kill when the game's weapon, projectile and explosion templates pair its damage profile with a warp damage type. The locked target's death has no attack report and is counted from the event the game sends for it. |
| Warp Expenditure, per hit | 2.5 % on the first enemy each melee attack hits, unless that hit is a weakspot kill. While the Blaze Force Sword's special is stuck in an enemy, each of its hits restores. | Local attack reports; melee hits within 0.2 s of a swing's first hit belong to that swing. The hits of a stuck weapon are known by their damage profile and count one by one. |
| Warp Expenditure, weakspot kills | 15 % over 3 s after a melee weakspot kill. | The talent's own client-side replenish request. |
| Quietude | 0.4 % per 1 % of Peril generated, and as much per 1 % quelled (venting, passive quelling, Scrier's Gaze's quell). | The game's own reports of each Peril change, which reach your client too; a change they did not cover is taken from your Peril each frame. |
| Mettle | 10 % over 4 s after a critical hit. | The talent's own client-side replenish request. |
| Souldrinker | 15 % over 5 s after a Soulblaze kill. | The talent's own client-side replenish request. |
| Scrier's Gaze | 2.5 %/s while active. | The ability's own client-side replenish request. |
| Telekine Dome (Sanctuary) | 10 %/s inside your own dome. | The dome's own client-side replenish request, for the dome you cast yourself. When your dome overlaps a teammate's, only your dome's part counts. |
| Disrupt Destiny | 25 % over 2.5 s per marked kill. | Its bonus buff, which the server syncs to you, while it runs. |
| Essence Harvest (Warp Siphon) | 30 % over 5 s (6 %/s) after gaining a Warp Charge, restarted by the next one. | Its buff, which the server syncs to you, while it runs. |
| Psychic Leeching (Empowered Psionics) | 20 % when you use your blitz with an Empowered Psionics charge: once per Smite cast, Brain Rupture hit or Assail throw. | Your blitz uses and the charges. When you host, the charges are read from the game. As a client the mod counts them itself from the Empowered Psionics buff the server syncs to you, because that buff can show a charge the server has already used. |
| Weapon blessings | Fixed-percentage blessings ignore stat buffs. The Force Greatsword's multi-hit blessing restores 12–15 % per proc depending on tier, and does scale with stat buffs. Confident Strike restores only from the second chained hit on. | See [How weapon blessings are counted](#how-weapon-blessings-are-counted). |

Soulstealer, Warp Expenditure's per-hit restore, Quietude and Psychic Leeching are restores that only the server runs, so they are counted from what triggers them on every machine, also when you host; so are Disrupt Destiny and Essence Harvest, from their buffs. The client-side replenish requests and refused replenishes work as described for the Zealot. A teammate's Telekine Dome is support you receive and stays out of your totals.

## Arbitrator replenishment sources

No talent of the Arbitrator shares Toughness, so only the mission statistics are tracked, the same way as for the [Zealot](#zealot-replenishment-sources): everything below full is read from your Toughness bar, and what the bar cannot show is reconstructed. All amounts are % of maximum Toughness and scale with Toughness-replenish stat buffs, which come from teammates (such as an Ogryn's Stay Close!), unless noted. Values are taken from the game's own settings, icons from kuli's guide (see [Credits & Sources](#credits--sources)).

| Source | Icon | Mechanics | How the overflow is tracked |
| --- | --- | --- | --- |
| Melee Kill | - | 5 % per melee kill of your own. Kills by the Cyber-Mastiff do not count here. | Local attack reports. |
| Castigator's Stance | <img src="https://images.steamusercontent.com/ugc/14475397628006175909/02FACE51FBCCB0C908B085391245EA40569F4FAF/" width="44"> | Replenishes your maximum Toughness on use; ignores stat buffs. | The stance's buff, which the server syncs to you. |
| Commendation from Condemnation (Break the Line) | <img src="https://images.steamusercontent.com/ugc/12871115722872492745/3025D0AB82FEFB0730C2C1BE14F81E3CA1E7CA51/" width="44"> | 20 % for each Elite, Specialist or Monstrosity hit by the charge or by the shout that ends it, at most 100 % per charge. | Local attack reports of the charge. |
| Nuncio-Aquila | <img src="https://images.steamusercontent.com/ugc/14198061725423445075/52E9B6C0AA235993206EE7C8CFAF889F305FF9A1/" width="44"> | 5 %/s within 7.5 m of the drone, 7.5 %/s with the augmented version. | The drone's own client-side replenish request, for your own drone. |
| Execution Order | <img src="https://images.steamusercontent.com/ugc/12542803922326555419/4461CB50111B62A6C72EB26ABC9708EFF7EB45FD/" width="44"> | 15 % when you or your Cyber-Mastiff kill a marked enemy. | The buff each such kill gives you or renews, which the server syncs to you. |
| Terminal Decree (Terminus Warrant) | <img src="https://images.steamusercontent.com/ugc/18102879054307057693/C6EB9B3B26B3228390966CBE6323352EEC3964D1/" width="44"> | 1 % for each stack of Melee or Ranged Justice you spend by drawing that weapon, at most 20 %. Allies in Coherency get the same. | The buff the draw gives you, and your stacks at that moment. |
| Will of the Lex (Forceful) | <img src="https://images.steamusercontent.com/ugc/16923207309941077032/53431D4D6BCDC90ABB94DF50E679F432722D69F6/" width="44"> | 0.5 %/s for each stack of Forceful, at most 5 %/s. | Your stacks, which the server syncs to you. |
| Target Neutralised | <img src="https://images.steamusercontent.com/ugc/9262719998403577237/81C8801E2356593C90E1466792E6E61B72CFB072/" width="44"> | 10 % when you or your Cyber-Mastiff kill an Elite or Specialist, and another 10 % over 4 s (2.5 %/s). Every kill starts its own 4 s, so several run at once. | The buff each such kill gives you, when it arrives and while it runs. |
| Up Close | <img src="https://images.steamusercontent.com/ugc/14372364880168008269/97DEE9E652722520A9E51655047690B22B1BB567/" width="44"> | 5 % for each kill within 12.5 m, yours or your Cyber-Mastiff's. Enemies that bleed or burn to death do not count. | Local attack reports. |
| Force of Will | <img src="https://images.steamusercontent.com/ugc/18427250029138196586/FB031175F4DBFFAD1F41EBDB028FE14A7CEB064E/" width="44"> | 7.5 % when a melee attack staggers the first enemy it hits. Break the Line restores for every enemy it runs into and staggers. With Concussive, a melee weakspot hit counts as a stagger. | When you host, the game's own result of each hit. As a client, an estimate with the game's own stagger calculation. |
| Shield Plates | <img src="https://images.steamusercontent.com/ugc/12019822945885328481/A7EA95BE7BCD3AE591281711AC94EA3DA16BAF92/" width="44"> | 15 % over 3 s (5 %/s) after a block, refreshed by the next one. A Perfect Block also restores 10 % at once (1 s cooldown). | Its buff, which the server syncs to you, while it runs. A Perfect Block is recognised by its sound. |
| Walk It Off | <img src="https://images.steamusercontent.com/ugc/10443734143994457842/AC24FEBFE1C8D151DF4BB90656B382CCEB03D6F6/" width="44"> | 10 % over 3 s after spending 1 Stamina. | The talent's own client-side replenish request. |
| Man and Cyber-Mastiff | <img src="https://images.steamusercontent.com/ugc/9626570701979611030/4FAE89BA1A11A186A0AA17FBF5E7040C4756525B/" width="44"> | 5 %/s while your Cyber-Mastiff is within 8 m. | The talent's own distance check, which also runs on your client. |
| Canine Morale | <img src="https://images.steamusercontent.com/ugc/13321677033499413576/00BA6A3B4233A83B395D30AB9167B6B29F71A66D/" width="44"> | 10 % over 5 s when you or your Cyber-Mastiff kill the enemy it has pinned. Allies in Coherency get the same. | The talent's own client-side replenish request, if your build has the talent. |

Weapon blessings ignore Toughness-replenish stat buffs. [How weapon blessings are counted](#how-weapon-blessings-are-counted) applies to them as well:

| Blessing | Mechanics |
| --- | --- |
| Inspiring Barrage | 1-4 % per step of continuous fire, times the step (at most 5): Braced Autogun, Shredder Autopistol, Spearhead Boltgun. |
| Gloryhunter | Per Elite kill: 18-30 % on the Bolt Pistol, Quickdraw Stub Revolver and Subductor Shotpistol and Riot Shield, 10-16 % on the Spearhead Boltgun. |
| Born in Blood | 4.5-6 % per ranged kill within 12.5 m: Exterminator Shotgun. |
| Confident Strike | 5-8 % per chained hit, from the second one on: Arbites Shock Maul, Shock Maul and Suppression Shield. |

The client-side replenish requests and refused replenishes work as described for the Zealot. Castigator's Stance, Commendation from Condemnation and the Nuncio-Aquila still restore in fire and gas.

Not counted while at full Toughness, because they are not part of your build:

* What another Arbitrator gives you: their Nuncio-Aquila, Terminal Decree and Canine Morale.
* Mortis Trials rewards that restore Toughness.

## Hive Scum replenishment sources

The Hive Scum has no Toughness-sharing talent either, so only the mission statistics are tracked, the same way as for the [Zealot](#zealot-replenishment-sources). Only the server runs these restores, so they are counted from what triggers them on every machine, also when you host. All amounts are % of maximum Toughness and scale with Toughness-replenish stat buffs (the bonus of Barrage and Tank while the Cartel Special acts) unless noted. Values are taken from the game's own settings, icons from kuli's guide (see [Credits & Sources](#credits--sources)).

| Source | Icon | Mechanics | How the overflow is tracked |
| --- | --- | --- | --- |
| Melee Kill | - | 5 % per melee kill. | Local attack reports. |
| Voice of Tertium | <img src="https://images.steamusercontent.com/ugc/13414369245972091634/3157DAED56BC5533623E7086573A5D12C8533591/" width="44"> | 8 % per ranged kill within 12.5 m, 15 % for an Elite or Specialist. Kills by explosions or Chem Toxin do not count. | Local attack reports. |
| Precision Violence | <img src="https://images.steamusercontent.com/ugc/11508702257964388893/2163C8AC77935522048566D0A43B647A1257C7E9/" width="44"> | 4 % when a melee attack hits, 8 % for a weakspot or critical hit, 12 % for both. When a later hit of the same attack is better than those before it, its full percentage comes on top. | The server's reports of your melee hits; when you host, the hits themselves. |
| Toxic Renewal | <img src="https://images.steamusercontent.com/ugc/14901249860699970466/591F7F17554E04312F0F36EBC135591EA42114B7/" width="44"> | Once a second, 1 % for each poisoned enemy within 15 m, at most 10 %. | The talent's own timer and count of enemies, which also run on your client. |
| Burst of Energy | <img src="https://images.steamusercontent.com/ugc/9469912080284396251/D3C82FCBD54A60FD8C7BEC6D0935C4067942CF51/" width="44"> | 50 % when your Toughness breaks, at most once every 16 s. It fills an empty bar, so it almost never overflows. | The proc activation the server reports to you. |
| Rampage! | <img src="https://images.steamusercontent.com/ugc/16700277507125172661/6C37042D7B7DDBFDA1A5D899496CE0B4A8F999BF/" width="44"> | Replenishes your maximum Toughness on use; ignores stat buffs. | Your own ability use. |
| Desperado, Enhanced Desperado | <img src="https://images.steamusercontent.com/ugc/13108363481783651531/F7AA8F74EA3492E18DF378DBF2937C341F77908D/" width="44"> | Replenishes your maximum Toughness on use; ignores stat buffs. | Your own ability use. |
| Vulture's Mark | <img src="https://images.steamusercontent.com/ugc/10260848890478329332/8662196AD3587DDAAF6158AD20B7B8641838AC3C/" width="44"> | 15 % for each ranged kill of an Elite or Specialist at 3 marks; the kill that brings the third mark counts as well. Allies in Coherency get the same. | Local attack reports and your marks. |
| Adrenaline Unbound (Adrenaline Frenzy) | <img src="https://images.steamusercontent.com/ugc/11003815256817232353/5FF48D66BF04A58E1FAB242E66B542408C08C973/" width="44"> | 5 % when Adrenaline Frenzy starts and again every second while it lasts (10 s, or 20 s with Stoked Rage). | Frenzy's buff, which the server syncs to you, while it runs. |
| Chem Fortified (Chemical Dependency) | <img src="https://images.steamusercontent.com/ugc/15783955791075736968/6B5A51109A62977FF16188FB4C3D5F307A18C869/" width="44"> | 50 % for each stimm you use, on yourself or on an ally, and for the first time you enter a Stimm Supply that carries a stimm, yours or a teammate's. | Your own stimm uses. For a Stimm Supply, as a client: the activation of the keystone's buff. |
| Barrage (Cartel Special) | <img src="https://images.steamusercontent.com/ugc/9597705776597343696/04DA6FC108F6F651FABC39B94F5A4499D7EBAD3B/" width="44"> | 6.25 % per tier (25 % with all four) when you inject your Cartel Special, or when you enter your Stimm Supply with it for the first time. | The buff each tier gives you, which the server syncs to you. |
| Regain (Cartel Special) | <img src="https://images.steamusercontent.com/ugc/9597705776597343696/04DA6FC108F6F651FABC39B94F5A4499D7EBAD3B/" width="44"> | 5 % per second while your Cartel Special acts on you. | The timer of its buff, which also runs on your client. |

Weapon blessings ignore Toughness-replenish stat buffs. [How weapon blessings are counted](#how-weapon-blessings-are-counted) applies to them as well:

| Blessing | Mechanics |
| --- | --- |
| Inspiring Barrage | 1-4 % per step of continuous fire, times the step (at most 5): Braced Autogun, Shredder Autopistol, Dual Autopistols. |
| Gloryhunter | Per Elite kill: 18-30 % on the Bolt Pistol and Quickdraw Stub Revolver, 17.5-25 % on the Needle Pistol, 10-16 % on the Huntsman's Shotgun. |
| Born in Blood | 4.5-6 % per ranged kill within 12.5 m: Dual Stub Pistols, Huntsman's Shotgun. |

Refused replenishes work as described for the Zealot. Rampage! and Desperado still restore in fire and gas.

Not counted:

* **Tis but a Scratch**: its 30 % over 3 s after a ranged hit works like coherency regeneration and stops at full Toughness, so nothing overflows. Your Toughness bar shows what it restores.
* What another Hive Scum gives you while you are at full Toughness: their Vulture's Mark, Barrage and Regain.
* Mortis Trials rewards that restore Toughness while you are at full Toughness.

## Ogryn replenishment sources

The Ogryn has no Toughness-sharing talent either, so only the mission statistics are tracked, the same way as for the [Zealot](#zealot-replenishment-sources): everything below full is read from your Toughness bar, and what the bar cannot show is reconstructed. All amounts are % of maximum Toughness and scale with Toughness-replenish stat buffs (Feel No Pain, Toughest!, Too Stubborn to Die, Stay Close!) unless noted. Values are taken from the game's own settings, icons from kuli's guide (see [Credits & Sources](#credits--sources)).

| Source | Icon | Mechanics | How the overflow is tracked |
| --- | --- | --- | --- |
| Melee Kill | - | 5 % per melee kill, kills by your charge included. Unstoppable adds +15 % to it for each stack of Heavy Hitter, up to +120 %. | Local attack reports. |
| Smash 'Em! | <img src="https://images.steamusercontent.com/ugc/10576292935446170252/D958F1C213C3FA7889CCD8D560AA840874EE5058/" width="44"> | 15 % when a heavy melee attack hits exactly one enemy, 5 % for a light one. | Your own melee sweeps. |
| The Best Defence | <img src="https://images.steamusercontent.com/ugc/10069673496686516881/9570365505A80AE62E19904447BC62704F571744/" width="44"> | 15 % when a heavy melee attack hits two or more enemies, 5 % for a light one. Once per attack, not per enemy. | Your own melee sweeps. |
| Steady Grip | <img src="https://images.steamusercontent.com/ugc/16094810218274448496/9B9035B0E1861A6AB8131B56D86630E1ABBB28D7/" width="44"> | 12.5 %/s while you brace or shoot, and for 0.5 s after the last shot. | Your own bracing and shooting state, as an even rate. |
| Stomping Boots (Bull Rush, Indomitable) | <img src="https://images.steamusercontent.com/ugc/15255301855440688137/0ABEFC792D568C9A73D5A019B9423D90D7DF53F9/" width="44"> | 10 % for each enemy the charge runs into. Enemies hit at the very moment it ends restore nothing, such as the Monstrosity that stops it. | Your own hits during the charge. |
| No Pain! (Loyal Protector) | <img src="https://images.steamusercontent.com/ugc/47957354626403652/2A96B58960482FBF067FBE81408A7E28E196660C/" width="44"> | 10 % for each of the three shouts, even if it hits nobody. Every enemy a shout hits also adds 0.5 %/s, at most 10 %/s, until 3.25 s after the last shout that hit an enemy. | The shouts, which the server and your own client report. The regeneration: the talent's own client-side replenish request. |
| Bullet Bravado (Point-Blank Barrage) | <img src="https://images.steamusercontent.com/ugc/15579657214813313245/872E71E81A5C98B84937B26C50C92F0BA7796B91/" width="44"> | 2.5 % per shot and 15 % per reload while Point-Blank Barrage is active, including the reload that starts it. | Your own shots and reloads. |
| Pained Outburst (Feel No Pain) | <img src="https://images.steamusercontent.com/ugc/2315475112747162397/978841200DA5AF981B04BEC70AEBB60EC0755CE8/" width="44"> | 50 % when you lose a stack of Feel No Pain and 4 or fewer are shown (the talent text says 5, but the game counts a hidden one), at most once every 30 s. Going down restores nothing. | The buff it starts, which the server syncs to you. |

Weapon blessings ignore Toughness-replenish stat buffs, except Momentum. [How weapon blessings are counted](#how-weapon-blessings-are-counted) applies to them as well:

| Blessing | Mechanics |
| --- | --- |
| Inspiring Barrage | 1-4 % per step of continuous fire, times the step (at most 5): Heavy Stubber, Twin-Linked Heavy Stubber, Ripper Gun, Kickback, Thugshot. On the Kickback and the Thugshot every shot in a row is a step. |
| Gloryhunter | Per Elite kill: 20-35 % on the Grenadier Gauntlet and Rumbler, 10-16 % on the Heavy Stubber. |
| Reassuringly Accurate | 24-36 % per critical hit kill: Grenadier Gauntlet. |
| Born in Blood | 4.5-6 % per ranged kill within 12.5 m: Ripper Gun. |
| Momentum | 12-15 % when an attack hits 3 or more enemies: Bully Club, Cleaver. |
| Confident Strike | 5-8 % per chained hit, from the second one on: Latrine Shovel, Bully Club, Cleaver, Delver's Pickaxe, Power Maul, Battle Maul & Slab Shield. |
| Slow and Steady | 5-8 % for each step a heavy attack was charged (at most 3), on the first enemy it hits: Cruncher, Delver's Pickaxe. |

The client-side replenish request and refused replenishes work as described for the Zealot. Stomping Boots, No Pain! and Bullet Bravado still restore in fire and gas.

Not counted:

* **Lynchpin** and the Bully Club's blessing **No Guts, No Glory**: they speed up coherency regeneration, which stops at full Toughness, so nothing overflows. Your Toughness bar shows what they restore.
* Mortis Trials rewards that restore Toughness while you are at full Toughness.

## Settings

`Power Overflow Meter` group: meter style (Gauge / Text / Both / None), meter title visibility, estimated rate display, rate display mode (Total offered / Per ally), allies-in-Coherency display, allies-missing-Toughness display, inactive-state visibility (Power Overflow only), output tier labels (off by default), rolling average duration, widget position, meter size (25–300 %), and opacity. To hide the live meter while keeping all statistics, set `Meter style` to `None`: tracking, the mission summary, the end-of-mission chat line, and the scoreboard rows keep working. Disabling the mod through the standard mod toggle stops tracking as well.

`Mission summary` group: the hold-to-show keybind (unbound by default), permanent visibility, the end-of-mission chat line (on by default), one checkbox per scoreboard row (Generated / Replenished / Overflowed / Shared / Efficiency, all on by default, applied to every supported scoreboard mod), publishing your totals to everyone in the mission running the mod (on by default), and the summary panel's position. The panel reuses the meter's size and opacity settings.

`End-of-round Session Stats` (on by default): adds Overflow Meter rows to the game's own Session Stats panel on the end-of-round screen. Its `Row 1` to `Row 3` dropdowns pick what each row shows (Toughness Generated, Replenished, Overflowed, Shared, Share Efficiency, or Off) and are hidden while the checkbox is off. Rows set to Off are left out without a gap, and a total already shown in an earlier row is not repeated.

## Custom HUD support (optional)

When the [Custom HUD](https://www.nexusmods.com/warhammer40kdarktide/mods/10) mod is installed, the meter integrates with it automatically - no configuration needed:

The meter and the mission summary panel appear as **two independent boxes** in Custom HUD's edit mode, so they can be placed and sized separately.

* **Move** either one in Custom HUD's edit mode; once a box has been moved there, the mod's own position setting for it stops being applied so the two never fight.
* **Resize** either one through Custom HUD (drag handle or width field); a size set there takes precedence over the mod's meter-size setting until that box is reset in Custom HUD.
* **Hide and opacity are per element, not per box.** Custom HUD applies them to the whole HUD element, so hiding either box hides the meter *and* the summary together. To show only one of them, use the mod's own settings - clear the summary keybind and leave `Always show the summary` off, or set `Meter style` to `None` to keep only the summary.

Without Custom HUD everything behaves exactly as before - the integration is read-only and never requires the mod.

## Limitations

Power Overflow, Born Leader and Shared Boon are processed by the server, and multiplayer clients do not receive exact source attribution or recovered Toughness values. The displayed values are therefore estimates and may differ from the true amounts:

* Replenishment events that are entirely server-side and have no client-observable trigger are not counted.
* Some temporary regeneration buffs drain a server-side pool the client cannot see, so their tail end can be overestimated.
* Recipient-side replenishment modifiers and server-side caps are unknown to the client.
* Short events hidden between network snapshots may be missed.
* Effects that restore Toughness directly to allies (what Voltaic Restoration and Invigorating Overload give your allies, Data Sensor Protocol when an ally is hit, the Medicae Servo-Skull) are not Power Overflow input and are deliberately excluded.
* None of the three sharing talents checks who restored your Toughness, so what a teammate restores to you while you are at full Toughness is shared as well: a Sister Novitiate's Strength in Congregation or a Veteran's Target Down!, for example. Only what a teammate's own sharing talent gives you is not passed on. The mod does not count these restores yet ([issue 26](https://github.com/LucLeto/darktide-mods-overflow-meter/issues/26)), so `Shared` is too low with such teammates: for Power Overflow by roughly a tenth with Strength in Congregation (estimated from one mission).
* Kill- and hit-based pulses are inferred from local attack reports and can differ slightly from the server's proc order (for example an explosion hit that kills its target).
* In online missions, what your swings and charges hit is taken from your own game. If the server sees a hit differently, one restore can be counted too much or too little. This applies to Confident Strike, Slow and Steady, Syphon, Smash 'Em!, The Best Defence and Stomping Boots.
* An Elite that bleeds or burns to death counts for Gloryhunter when the weapon in your hand can cause that bleeding or burning itself, even if something else of yours caused it.
* *(Born Leader)* The continuous regeneration counted while at full Toughness is modelled from talent selection and timers rather than read from the server's buffs, so its active windows are approximations. Catch a Breath's cooldown restarts with every melee attack on you, blocked ones included, but your client hears of it a moment after the server.
* *(Born Leader)* Field Improvisation's 1 %/s near a deployed Medi-Pack is not counted while at full Toughness in online missions, because the server tells your client nothing about it; in solo play it is counted. Duty and Honour's +75 bonus Toughness is excluded by design because it raises maximum Toughness rather than replenishing it.
* *(Born Leader)* An ally whom your Voice of Command revives gets the share of that shout. In online missions the mod does not count it, because your client still sees the ally as knocked down.
* *(Born Leader)* In online missions On Your Toes can miss a restore when an enemy bleeds or burns to death, or dies in an explosion, just before you put your weapon away: the server's report arrives after the swap and does not say which weapon you held.
* Replenishment the server refuses (while dead or knocked down, or standing in the fire or gas of some enemies) is not counted, for any class. Your client learns about such a state a moment after the server, so a restore right at its start or end can be judged wrongly.
* *(Skitarii)* In online missions your client sees when Data Sensor Protocol triggers, but not for whom. The meter counts it for you when your health drops at about the same time. If an ally triggers it and you lose health at nearly the same moment, 25 % too much is counted. If your damage is healed again at once, the restore is missed. When you host (solo play, the Psykhanium) it is exact.
* *(Skitarii)* When one kill sets off several talents and fills your last missing Toughness, the game's order decides which of the restores are shared; the mod uses a fixed order, so `Shared` can be off by one restore either way, which averages out.
* *(Sister Novitiate)* Attack reports reach your client a moment after the hit, so with fast weapons Restored by Violence can assign a hit to the next attack. When one swing kills several enemies just as the keystone reaches 8 stacks, Catechism of Repulsion can count one or two kills too many. The restores of Strength in Congregation and Sanctified Restoration, one a second in the game, are counted as an even rate. The at-full gaps listed under [Sister Novitiate replenishment sources](#sister-novitiate-shared-boon-replenishment-sources) are not counted.
* *(Zealot)* Each pulse of Chorus of Spiritual Fortitude raises your maximum Toughness, and your client sees that a moment late, so `Overflowed` can be about 1 to 3 % too low during a Chorus, and more with a high ping. Got Your Back uses the enemy's last known target: an enemy that changes its target in the moment it dies can be judged wrongly, and a kill that is reported after the enemy is already gone is left out. The Voice of Terra is counted as an even rate.
* *(Psyker)* Attack reports carry neither the damage type nor which enemy an attack hit first, so Soulstealer's warp kills are recognised from the damage profile, and Warp Expenditure's per-hit restore from the damage profile and the time between melee hits. A Peril correction from the server counts as a Peril change, so it can add a little to Quietude. Three small errors are possible only when you do not host: when the enemy your Brain Rupture is locked on dies just before the charge reaches 50 %, Soulstealer's restore can be counted although the server did not give it; and when a kill gives an Empowered Psionics charge at the very moment a Smite cast ends, one Psychic Leeching restore can be missed; and a Brain Rupture on an enemy that a teammate has just killed can count one Psychic Leeching restore too early.
* *(Arbitrator)* In online missions your client is not told whether a hit staggered, so what Force of Will adds to `Overflowed` is an estimate. It can be too low against enemies that may need several hits, such as Crushers and Reapers, and too high against Maulers and Ragers in the middle of an attack. With Concussive, melee weakspot hits are always recognised. When you host it is exact. When two enemies marked by Execution Order die in the same moment online, one of the two restores can be missed. If you and another Arbitrator both have Canine Morale, theirs can be counted as yours. When two Nuncio-Aquilas of the same version overlap, the game credits both to the Arbitrator whose drone came first, and so does the mod.
* *(Hive Scum)* In online missions your client is not told whether you enter a Stimm Supply for the first time. One you enter within 20 s of another (5 s with Fast Acting Stimms) is taken for the same one, so its Barrage is not counted. When Burst of Energy triggers, `Replenished` can be slightly too low, because the break and the restore can reach your client together.
* *(Ogryn)* Steady Grip is counted as an even rate. In online missions, a kill with a grenade of the Rumbler or Grenadier Gauntlet right around a weapon swap can be judged wrongly: Gloryhunter and Reassuringly Accurate restore only while the gun is in your hand, and the server's report arrives after the swap.

### Mission summary

The summary inherits all of the above, plus:

* **`Replenished` follows the Toughness bar frame by frame.** A gain that incoming damage cancels within the same frame is netted out: in solo play that made `Replenished` 2 to 3 % too low. A frame in which maximum Toughness falls (such as when Duty and Honour's bonus Toughness ends) is skipped.
* **Tracking goes on while the meter is hidden.** The game stops updating HUD elements while a menu, the tactical overlay or a wheel is open, but Toughness keeps regenerating and the talents keep sharing, so the mod keeps tracking from its own per-frame update and the meter shows the new values when it reappears.
* **`Overflowed` needs the missing Toughness from just before each restore, which the bar rarely shows.** One kill can trigger several restores, and your bar may show some of them already, or none yet. The mod follows the bar every frame and keeps count of what the restores it knows have filled and the bar does not show yet, so together they are measured against what was really missing. A large restore from someone else within a tenth of a second before one of yours can be mistaken for yours, and damage taken in the same frame as a restore makes the ones right after it look slightly too large; while you keep getting hit in an online mission, that can make `Overflowed` a few percent too high. The same count decides what Power Overflow shares, because the game shares only a restore that filled nothing. A hit right after such a restore cancels the sharing in the game, which the mod does not see; that makes `Shared` about 1 % too high.
* *(Power Overflow)* Toughness wasted while **below** full counts as `Overflowed` but never as `Shared`: the talent only procs when the replenishment restored nothing at all, so a partial clamp is wasted without being shared. Expect what each ally gets to be well under 25 % of `Generated`. With the default `Rate display` (total offered) `Shared` adds up all allies, so it can be up to three times as much.
* `Shared` is what the talent *offers*. The server does not tell clients how much each ally actually received, and per-ally delivery is out of scope. In online missions it also includes what is offered to an ally who stands in fire and gets nothing, because your client is not told about that.
* **Only your own totals are computed.** A teammate's values come only from their own Overflow Meter, through the shared summary; nothing is inferred for players without the mod.
* **`Generated` is meant to be your own build's generation, but teammates' support leaks into it below full.** `Replenished` is read from your Toughness bar, which cannot tell where Toughness came from. So while you are missing Toughness, it also includes what teammates give you: coherency regeneration, an Arbitrator's Nuncio-Aquila, a Psyker's dome, a Hive Scum's Vulture's Mark or Stimm Supply. At full Toughness such ally support is deliberately not counted as `Overflowed`. *(Born Leader, Shared Boon)* What a teammate's own sharing talent gives you below full also counts as `Shared`, although the game does not pass it on again.
* **The panel itself is in-mission only.** The game destroys the whole HUD (and `Managers.state`) during mission teardown, before the end-of-round screen opens, so no HUD element can render there. The chat line, the rows in the game's Session Stats panel and the scoreboard rows are the supported ways to see the totals on that screen.
* The chat line depends on DMF's own `echo` output mode. If you have set DMF to route echoes to the log only, the message will not appear in chat.
* **A teammate's shared column is their estimate, not a measurement.** It carries every limitation above, produced independently on their machine. It is there for attribution and comparison, not precision.

## Credits & Sources

Thanks to [TheOtherDude](https://github.com/TheOtherDude) for suggesting the Sister Novitiate support and describing her talents, and for measuring in online missions when Revitalising Aura restores, in [#25](https://github.com/LucLeto/darktide-mods-overflow-meter/issues/25).

Talent, ability, keystone, and blessing data and icons are taken from the excellent guides by [kuli](https://steamcommunity.com/id/kulii):

* [\[1.13.x\] Skitarius Talents & Mechanics](https://steamcommunity.com/sharedfiles/filedetails/?id=3674757853)
* [\[1.13.x\] Veteran Talents & Mechanics](https://steamcommunity.com/sharedfiles/filedetails/?id=3094038976)
* [\[1.14.x\] Arbitrator Talents & Mechanics](https://steamcommunity.com/sharedfiles/filedetails/?id=3472722314)
* [\[1.14.x\] Hive Scum Talents & Mechanics](https://steamcommunity.com/sharedfiles/filedetails/?id=3586590987)
* [\[1.14.x\] Ogryn Talents & Mechanics](https://steamcommunity.com/sharedfiles/filedetails/?id=3094034467)
* [\[1.13.x\] Melee Weapon Blessings & Mechanics](https://steamcommunity.com/sharedfiles/filedetails/?id=3286161222)
* [\[1.13.x\] Ranged Weapon Blessings & Mechanics](https://steamcommunity.com/sharedfiles/filedetails/?id=3293278399)
