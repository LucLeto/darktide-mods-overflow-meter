-- Overflow Meter test runner: scripted, repeatable Toughness trials in the Psykhanium.
-- Development only; never shipped. Works with the deployed debug build and needs no redeploy.
-- One trial: a passive enemy stands ready, the Toughness bar is set to a chosen missing amount, the
-- enemy dies once, and the game's own sums are compared with the mod's for exactly that window.
--
-- Send this file once per game session, and again after every mod reload, with `dt-cli exec --stdin`; it
-- only defines functions and two hooks. Later calls: OFM_TEST.guard(), .start(plan, run, meta), .status(), .get_rows(), .stop(),
-- .remove(). See README.md for the order.
--
-- Safety: every frame it requires that this PC is the server of a `singleplay` session in the
-- shooting range with no other human and a living, tracked player, and ends the run otherwise. It kills
-- only enemies it spawned itself, never bosses, and never touches builds, items or the backend. All
-- spawning, killing, bar changes and removals happen inside the game's frame; `stop` from outside
-- only asks for it.
local OM = get_mod("OverflowMeter")
local Truth, Stats = OM and OM._debug_truth, OM and OM._stats
assert(Truth and Stats and Truth.record_sample, "Overflow Meter's debug build is not loaded")

local R = rawget(_G, "OFM_TEST") or {}
if R.active and not rawget(Truth, "_ofm_original") then -- a mod reload ended that run
    R.trash = R.trash or {}
    R.trash[#R.trash + 1], R.enemy, R.active, R.reason = R.enemy, nil, false, "stopped: the mods were reloaded"
end
assert(not R.active, "a run is active: call OFM_TEST.stop() first")
rawset(_G, "OFM_TEST", R)
R.trash, R.generation = R.trash or {}, R.generation or 0
R.act = nil -- a newer version of this file brings its own actions

local SAMPLE = 0.25 -- the meter's sample interval
local SETTLE = 0.6 -- quiet time before a window opens and before it closes
local TIMEOUT = 12 -- longest time in one phase
local HAND_TIMEOUT = 60 -- the same while waiting for the player's own kill
local MAX_RETRIES = 2 -- how often an invalid trial is repeated
local PSYKHANIUM = "shooting_range"

-- ------------------------------------------------------------------------------------------------
-- Ledger: copies of both sides' sums, compared as differences. Nothing is reset during a run.
-- ------------------------------------------------------------------------------------------------
local function private(wanted)
    for i = 1, 60 do
        local name, value = debug.getupvalue(Truth.reset, i)
        if not name then break end
        if name == wanted then return value end
    end
    error("the truth module has no private " .. wanted, 0)
end

local LABEL_TO_REASON = {
    blessing = "<nil>",
    continuous_model = "<nil>",
    psyker_melee_hit = "psyker_melee_toughness",
    warp_generation_residual = "toughness_on_warp_generation",
    vent_residual = "toughness_on_vent",
    psyker_sphere = "psyker_sphere_own",
    discharge_use = "ability_shout",
    discharge_hit = "ability_shout"
}

local function sums(source, is_game)
    local out = {}
    for key, e in pairs(source) do
        local k = not is_game and LABEL_TO_REASON[key] or key
        local o = out[k] or { n = 0, wanted = 0, over = 0, active = 0 }
        o.n = o.n + (is_game and e.calls or e.events)
        o.wanted = o.wanted + e.wanted
        o.over = o.over + (is_game and e.wanted - e.recovered or e.overflowed)
        o.active = o.active + (is_game and e.active_time or 0)
        out[k] = o
    end
    return out
end

local function snapshot(unit)
    local samples = private("samples_all")
    return {
        t = Managers.time:time("gameplay"),
        unit = unit,
        max = ScriptUnit.extension(unit, "toughness_system"):max_toughness(),
        damage = ScriptUnit.extension(unit, "toughness_system"):toughness_damage(),
        samples = samples.count,
        full = samples.full,
        outliers = private("outliers"),
        generated = Stats.generated,
        replenished = Stats.replenished,
        overflowed = Stats.overflowed,
        game = sums(private("reasons"), true),
        mod = sums(private("mod_sources"), false)
    }
end

local function minus(after, before)
    local out = {}
    for k, a in pairs(after) do
        local b = before[k] or { n = 0, wanted = 0, over = 0, active = 0 }
        if a.n ~= b.n then
            out[k] = { n = a.n - b.n, wanted = a.wanted - b.wanted, over = a.over - b.over, active = a.active - b.active }
        end
    end
    return out
end

--- Per-frame regeneration: many calls, each far smaller than the smallest single restore (1 %).
local function is_continuous(g, max)
    return g.wanted / g.n < 0.005 * max
end

-- ------------------------------------------------------------------------------------------------
-- Guard
-- ------------------------------------------------------------------------------------------------
function R.guard()
    local st = Managers.state
    local gs, gm = st and st.game_session, st and st.game_mode
    if not (gs and gm) then return nil, "not in gameplay" end
    if not gs:is_server() or Managers.connection:host_type() ~= "singleplay" then return nil, "not a local session" end
    if gm:game_mode_name() ~= PSYKHANIUM then return nil, "not in the Psykhanium" end
    for _, p in pairs(Managers.player:human_players()) do
        if p.remote then return nil, "another human is connected" end
    end
    local player = Managers.player:local_player_safe(1)
    local unit = player and player.player_unit
    if not (unit and HEALTH_ALIVE[unit]) then return nil, "no living player unit" end
    local pulses = OM._active_pulses
    if not (pulses and pulses.enabled and pulses.unit == unit) then return nil, "class not tracked, or the meter is not ready" end
    if OM._reset_requested then return nil, "meter reset pending" end
    return unit, player
end

-- ------------------------------------------------------------------------------------------------
-- Actions, only ever called from inside the frame
-- ------------------------------------------------------------------------------------------------
local function actions()
    if R.act then return R.act end
    local Attack = require("scripts/utilities/attack/attack")
    local HitZone = require("scripts/utilities/attack/hit_zone")
    local NavQueries = require("scripts/utilities/nav_queries")
    local A = {}

    function A.spawn(unit, breed, distance, on_spawned)
        local fp = ScriptUnit.extension(unit, "unit_data_system"):read_component("first_person")
        local forward = Vector3.normalize(Vector3.flat(Quaternion.forward(fp.rotation)))
        local want = Unit.world_position(unit, 1) + forward * distance
        local pos = NavQueries.position_on_mesh(Managers.state.nav_mesh:nav_world(), want, 2, 2)
        if not pos then error("no ground " .. distance .. " m ahead: turn or step back", 0) end
        local entry = Managers.state.minion_spawn:queue_minion_to_spawn(breed, pos, Quaternion.look(-forward, Vector3.up()), 2)
        entry.optional_aggro_state = "passive"
        entry.optional_on_spawned = function(enemy)
            ScriptUnit.extension(enemy, "perception_system"):set_perception_disabled(true)
            on_spawned(enemy)
        end
    end

    --- A damage profile and damage type the wielded weapon's own sweep ships together.
    function A.melee_pair(unit)
        local slot = ScriptUnit.extension(unit, "unit_data_system"):read_component("inventory").wielded_slot
        local weapon = slot == "slot_primary" and ScriptUnit.extension(unit, "weapon_system")._weapons[slot]
        if not weapon then error("take the melee weapon in hand", 0) end
        local list, best = weapon.weapon_template.actions, nil
        for name, a in pairs(list) do
            if a.kind == "sweep" and a.damage_profile and not a.damage_profile.skip_on_hit_proc and (not best or name < best) then
                best = name
            end
        end
        if not best then error("the melee weapon has no usable sweep", 0) end
        local damage_type = list[best].damage_type
        if type(damage_type) == "table" then damage_type = damage_type[1] or damage_type.default end
        return list[best].damage_profile, damage_type, weapon.item, best
    end

    --- One kill through the call every real sweep makes (action_sweep.lua).
    function A.kill(unit, enemy, zone)
        local profile, damage_type, item, action = A.melee_pair(unit)
        local names = HitZone.get_actor_names(enemy, zone)
        if not names then error("the enemy has no hit zone " .. zone, 0) end
        local direction = Vector3.normalize(Vector3.flat(Unit.world_position(enemy, 1) - Unit.world_position(unit, 1)))
        local _, result, _, _, weakspot = Attack.execute(enemy, profile, "target_index", 1, "target_number", 1,
            "power_level", 500, "instakill", true, "hit_zone_name", zone, "hit_actor", Unit.actor(enemy, names[1]),
            "hit_world_position", HitZone.hit_zone_center_of_mass(enemy, zone), "attack_direction", direction,
            "attacking_unit", unit, "attack_type", "melee", "damage_type", damage_type, "item", item)
        return { result = result, weakspot = weakspot and true or false, action = action, profile = profile.name }
    end

    --- Signed change through the game's own method: clamps to 0..max and fires no restore. Never to
    -- the maximum, so the bar does not break.
    function A.set_missing(unit, missing)
        local ext = ScriptUnit.extension(unit, "toughness_system")
        local target = math.max(0, math.min(missing, ext:max_toughness() - 1))
        ext:add_damage(target - ext:toughness_damage(), nil, nil, nil, "melee")
    end

    function A.despawn(enemy)
        Managers.state.minion_spawn:despawn_minion(enemy)
    end

    --- Whether a breed may be used: it exists, and is no boss.
    function A.check_breed(name)
        local breed = require("scripts/settings/breed/breeds")[name]
        local tags = breed and breed.tags
        if not (tags and tags.minion) then return "unknown breed " .. tostring(name) end
        if breed.is_boss or tags.monster or tags.captain or tags.cultist_captain then return "boss breeds are not allowed" end
        return nil
    end

    function A.tell(text)
        OM:echo("%s", text)
    end

    R.act = A
    return A
end

-- ------------------------------------------------------------------------------------------------
-- Verdict of one trial
-- ------------------------------------------------------------------------------------------------
-- Count and wanted amount are compared per source. Overflow is compared for the whole trigger,
-- because the game applies the restores of one kill in an order nobody can predict, so only their
-- sum is defined. The meter's own totals are compared with the game's as well.
local function judge(row, trial)
    local bad, fail = {}, {}
    if row.unit_changed then bad[#bad + 1] = "unit changed" end
    if row.outliers > 0 then bad[#bad + 1] = "restore above 1.5x maximum" end
    if row.was_reset then bad[#bad + 1] = "totals were reset inside the window" end
    if math.abs(row.samples * SAMPLE - row.seconds) > 2 * SAMPLE then bad[#bad + 1] = "samples missing" end
    if trial.kind ~= "idle" and not (row.hit and row.hit.result == "died") then bad[#bad + 1] = "enemy did not die" end
    if trial.kind == "kill" and trial.zone == "head" and row.hit and not row.hit.weakspot then bad[#bad + 1] = "no weakspot hit" end

    local window_regen, single = 0, false
    for _, g in pairs(row.game) do
        if is_continuous(g, row.max) then window_regen = window_regen + g.wanted / math.max(g.active, SAMPLE) else single = true end
    end
    row.window_regen = window_regen
    if trial.kind == "idle" and single then bad[#bad + 1] = "a single restore in an idle window" end
    if trial.kind ~= "idle" and not single then bad[#bad + 1] = "the kill restored nothing" end
    if row.longest_frame > SAMPLE then bad[#bad + 1] = "a long frame" end
    if row.max_changed then bad[#bad + 1] = "maximum Toughness changed" end
    local regen_rate = math.max(row.regen_per_s or 0, window_regen)
    if trial.kind ~= "idle" and single then
        -- Every melee kill restores under this reason, so exactly one must have happened.
        local kill = row.game.melee_kill
        if not kill or kill.n ~= 1 then bad[#bad + 1] = "not exactly one melee kill" end
    end
    if trial.wait then
        if trial.share and trial.share < 1 and not (row.missing > 0.5 and row.missing < row.restore) then bad[#bad + 1] = "the bar was no longer partly full" end
    elseif trial.kind == "kill" and row.missing and math.abs(row.missing - row.target) > 0.5 + 0.1 * regen_rate then
        bad[#bad + 1] = "the bar drifted from the planned state"
    end
    local kill_allowance = 0.05 + regen_rate * SAMPLE
    local tick_allowance = 0
    local over_game, over_mod, all_game, all_mod, recovered = 0, 0, 0, 0, 0

    for key, g in pairs(row.game) do
        local m = row.mod[key] or { n = 0, wanted = 0, over = 0 }
        all_game, all_mod, recovered = all_game + g.over, all_mod + m.over, recovered + g.wanted - g.over
        if is_continuous(g, row.max) then
            -- The mod counts regeneration only at full, one quarter second per sample.
            g.continuous = true
            local allowed = 2 * SAMPLE * math.max(g.wanted / math.max(g.active, SAMPLE), regen_rate)
            tick_allowance = tick_allowance + allowed
            if math.abs(m.over - g.over) > allowed then fail[#fail + 1] = key .. " overflow" end
        else
            over_game, over_mod = over_game + g.over, over_mod + m.over
            if m.n ~= g.n then fail[#fail + 1] = key .. " count" end
            if math.abs(m.wanted - g.wanted) > 0.05 * math.max(1, g.n) then fail[#fail + 1] = key .. " wanted" end
        end
    end

    for key, m in pairs(row.mod) do
        if not row.game[key] then
            all_mod = all_mod + m.over
            fail[#fail + 1] = key .. " only in the mod"
        end
    end

    -- Whatever the bar lost was a hit from outside, which no trial plans for.
    row.bar_lost = row.bar_change + recovered
    if row.bar_lost > 0.05 then bad[#bad + 1] = "Toughness was lost inside the window" end

    -- Signed errors, mod minus game: a one-sided error stays visible even inside the allowance.
    row.over_error = over_mod - over_game
    row.meter_over_error = row.overflowed - all_game
    row.meter_replenished_error = row.replenished - recovered

    if math.abs(row.over_error) > kill_allowance then fail[#fail + 1] = "kill overflow" end
    if math.abs(row.generated - row.replenished - row.overflowed) > 0.05 then fail[#fail + 1] = "meter Generated" end
    if math.abs(row.overflowed - all_mod) > 0.05 then fail[#fail + 1] = "meter Overflowed differs from its own sources" end
    if math.abs(row.meter_replenished_error) > 0.05 + regen_rate * 0.05 + tick_allowance then fail[#fail + 1] = "meter Replenished" end

    row.problems, row.failures = bad, fail
    row.verdict = #bad > 0 and "invalid" or #fail > 0 and "fail" or "pass"
end

-- ------------------------------------------------------------------------------------------------
-- Sequencer. `tick_before` runs in mod.update, before the game's update: the one moment when both
-- ledgers cover the same frames. `tick_in` runs at the end of GameplayStateRun.update, where
-- positions are valid and removals are deferred by the game.
-- ------------------------------------------------------------------------------------------------
local function throw_away_enemy()
    if R.enemy then R.trash[#R.trash + 1] = R.enemy end
    R.enemy = nil
end

--- Removes living enemies of earlier trials. Corpses stay with the game: deleting a dying unit
-- crashed it once.
local function empty_trash()
    for i = #R.trash, 1, -1 do
        local enemy = R.trash[i]
        R.trash[i] = nil
        if HEALTH_ALIVE[enemy] then actions().despawn(enemy) end
    end
end

local function finish(reason)
    R.active, R.reason, R.stop_reason = false, reason, nil
    R.generation = R.generation + 1 -- a spawn still in the queue is thrown away when it arrives
    throw_away_enemy()
end

local function next_trial(now)
    R.index, R.retries = R.index + 1, 0
    if not R.plan[R.index] then return finish("done") end
    R.phase, R.phase_t, R.hit, R.spawning = "setup", now, nil, false
end

local function close_window(unit, now)
    local trial, a, b = R.plan[R.index], snapshot(unit), R.before
    local row = {
        kind = "trial", run = R.run, trial = R.index, id = trial.id, trigger = trial.kind, breed = trial.breed, zone = trial.zone,
        archetype = R.archetype, seconds = a.t - b.t, samples = a.samples - b.samples, full_samples = a.full - b.full,
        outliers = a.outliers - b.outliers, unit_changed = a.unit ~= b.unit, generated = a.generated - b.generated,
        replenished = a.replenished - b.replenished, overflowed = a.overflowed - b.overflowed, max = R.max, missing = R.missing,
        since_sample = R.since_sample, game = minus(a.game, b.game), mod = minus(a.mod, b.mod), hit = R.hit,
        regen_per_s = R.regen_per_s, retry = R.retries, longest_frame = R.longest, max_changed = a.max ~= b.max, was_reset = R.was_reset,
        target = R.target, bar_change = a.damage - b.damage, restore = R.restore, wait = trial.wait
    }

    judge(row, trial)
    R.rows[#R.rows + 1] = row

    if row.verdict == "invalid" and R.retries < MAX_RETRIES then
        R.retries, R.phase, R.phase_t, R.hit, R.spawning = R.retries + 1, "setup", now, nil, false
        return
    end

    if trial.kind == "idle" then
        R.regen_per_s = math.max(R.regen_per_s, row.window_regen)
    elseif trial.measures then
        local restore = 0
        for _, g in pairs(row.game) do
            if not g.continuous then restore = restore + g.wanted end
        end
        if row.verdict == "invalid" or restore <= 0 then return finish("stopped: could not measure what one kill restores") end
        R.restore = restore
    end

    next_trial(now)
end

function R.tick_before()
    if not R.active then return end
    local count = R.samples_all.count
    local sampled = count ~= R.last_count
    R.last_count = count
    local unit = R.guard()
    if not unit then return end -- tick_in ends the run
    local now = Managers.time:time("gameplay")
    R.longest, R.last_t = math.max(R.longest or 0, now - (R.last_t or now)), now
    if Stats.generated < (R.last_generated or 0) then R.was_reset = true end
    R.last_generated = Stats.generated
    if not sampled or now - R.phase_t < SETTLE then return end
    if R.phase == "opening" then
        R.before, R.phase, R.phase_t, R.longest = snapshot(unit), "open", now, 0
        R.was_reset = false
    elseif R.phase == "closing" and now - R.phase_t >= (R.plan[R.index].tail or 0) + SETTLE then
        close_window(unit, now)
    end
end

--- Sets the bar to the trial's planned state; repeated every frame until the window opens, because
-- regeneration would move it otherwise.
local function hold_bar(A, unit, ext, trial)
    A.set_missing(unit, trial.share and trial.share * R.restore or (trial.missing_share or 0) * ext:max_toughness())
    R.target = ext:toughness_damage()
end

function R.tick_in()
    if #R.trash > 0 then empty_trash() end
    if not R.active then return end
    local unit, why = R.guard()
    if not unit then return finish("stopped: " .. tostring(why)) end
    if R.stop_reason then return finish(R.stop_reason) end

    local now, trial, A = Managers.time:time("gameplay"), R.plan[R.index], actions()
    local by_hand = trial.kind == "hand"
    if now - R.phase_t > (by_hand and R.phase == "open" and HAND_TIMEOUT or TIMEOUT + (trial.tail or 0)) then
        return finish("stopped: nothing happened in phase " .. R.phase .. " of trial " .. R.index)
    end

    local ext = ScriptUnit.extension(unit, "toughness_system")

    if R.phase == "setup" then
        if trial.kind ~= "idle" then
            if R.enemy and not HEALTH_ALIVE[R.enemy] then R.enemy, R.spawning = nil, false end
            if not R.enemy then
                if not R.spawning then
                    local generation = R.generation
                    R.spawning = true
                    A.spawn(unit, trial.breed, by_hand and 2 or 3, function(enemy)
                        if R.generation == generation and R.active and not R.enemy then
                            R.enemy, R.enemy_t = enemy, Managers.time:time("gameplay")
                        else
                            R.trash[#R.trash + 1] = enemy
                        end
                    end)
                end
                return
            end
            if now - R.enemy_t < 0.5 then return end
        end
        hold_bar(A, unit, ext, trial)
        R.max, R.phase, R.phase_t = ext:max_toughness(), "opening", now
    elseif R.phase == "opening" then
        if trial.kind ~= "idle" and not HEALTH_ALIVE[R.enemy] then -- killed too early: start this trial again
            R.enemy, R.spawning, R.phase, R.phase_t = nil, false, "setup", now
        elseif trial.kind ~= "idle" then
            hold_bar(A, unit, ext, trial)
        end
    elseif R.phase == "open" then
        if trial.kind == "idle" then
            R.missing, R.since_sample, R.phase, R.phase_t = ext:toughness_damage(), nil, "closing", now
        elseif trial.kind == "kill" then
            local since = SAMPLE - OM._hud_element._sample_timer
            if not HEALTH_ALIVE[R.enemy] then
                R.enemy, R.spawning, R.phase, R.phase_t = nil, false, "setup", now
                return
            end
            if since < (trial.offset or 0.05) or now - R.phase_t < (trial.wait or 0) then return end
            R.missing, R.since_sample = ext:toughness_damage(), since
            R.hit = A.kill(unit, R.enemy, trial.zone)
            R.phase, R.phase_t = "closing", now
            if HEALTH_ALIVE[R.enemy] then throw_away_enemy() end
            R.enemy = nil
        else
            if not R.told then
                R.told, R.missing, R.since_sample = true, ext:toughness_damage(), nil
                A.tell(string.format("Overflow Meter test %d/%d: kill the enemy now, with melee.", R.index, #R.plan))
            end
            if HEALTH_ALIVE[R.enemy] then
                R.missing = ext:toughness_damage()
            else
                R.told, R.enemy, R.hit = nil, nil, { result = "died", by_hand = true }
                R.phase, R.phase_t = "closing", now
            end
        end
    end
end

-- ------------------------------------------------------------------------------------------------
-- Plans
-- ------------------------------------------------------------------------------------------------
-- The trials for one kind of kill: two idle windows (at full, and 30 % missing past the 3 s delay of
-- coherency regeneration) to measure regeneration, then 3 kills at full, 3 partly clamped at 0.1,
-- 0.5 and 0.9 of what one kill restores, and 3 well below full.
-- Holding the bar undoes every small restore of that time. A module that waits for the bar to show them
-- (the Zealot's in-melee talent restores every tick) then sees less room than there is. `wait` lets the bar
-- move freely that long before each kill; 0.6 s is more than the headroom module remembers.
-- string: kind "kill" (scripted) or "hand" (the player kills)
-- ?number: wait seconds between the last held frame and the kill
function R.make_plan(breed, zone, kind, wait)
    kind = kind or "kill"
    local plan = {
        { id = "idle_full", kind = "idle", tail = 3 },
        { id = "idle_low", kind = "idle", missing_share = 0.3, tail = 5 }
    }
    local function add(id, share, measures)
        plan[#plan + 1] = { id = id, kind = kind, breed = breed, zone = zone, share = share, measures = measures, wait = wait }
    end
    plan[#plan + 1] = { id = "full", kind = kind, breed = breed, zone = zone, measures = true }
    plan[#plan + 1] = { id = "full", kind = kind, breed = breed, zone = zone }
    plan[#plan + 1] = { id = "full", kind = kind, breed = breed, zone = zone }
    add("partly", 0.1)
    add("partly", 0.5)
    add("partly", 0.9)
    for _ = 1, 3 do add("below", 3) end
    return plan
end

--- Exactly one supervised kill, for the first try.
function R.single_kill()
    return { { id = "first", kind = "kill", breed = "renegade_melee", zone = "torso", measures = true } }
end

-- ------------------------------------------------------------------------------------------------
-- Control
-- ------------------------------------------------------------------------------------------------
-- What the build was, so that rows of two runs are only compared when the builds match.
local function describe_build(player)
    local out = { talents = {}, weapons = {} }
    pcall(function()
        local profile = player:profile()
        for name in pairs(profile.talents or {}) do out.talents[#out.talents + 1] = name end
        table.sort(out.talents)
        for _, slot in ipairs({ "slot_primary", "slot_secondary" }) do
            local item = profile.loadout and profile.loadout[slot]
            local weapon = { slot = slot, template = item and item.weapon_template, traits = {} }
            for _, trait in ipairs(item and item.traits or {}) do
                weapon.traits[#weapon.traits + 1] = tostring(trait.id) .. ":" .. tostring(trait.rarity)
            end
            out.weapons[#out.weapons + 1] = weapon
        end
    end)
    return out
end

--- Keeps the test totals off teammates' summaries: off in memory for the run, back on once the
-- player has left the Psykhanium. The saved setting is not touched.
local function mute_sharing()
    if OM._settings and OM._settings.share_mission_summary then
        OM._settings.share_mission_summary = false
        R.sharing_muted = true
        if OM._share and OM._share.refresh then OM._share.refresh() end
    end
end

local function unmute_sharing_outside()
    if not R.sharing_muted or R.active then return end
    local gm = Managers.state and Managers.state.game_mode
    if gm and gm:game_mode_name() ~= PSYKHANIUM then
        OM._settings.share_mission_summary, R.sharing_muted = OM:get("share_mission_summary") and true or false, nil
        if OM._share and OM._share.refresh then OM._share.refresh() end
    end
end

function R.start(plan, run, meta)
    if R.active then return "refused: a run is active" end
    if get_mod("OverflowMeter") ~= OM or not rawget(Truth, "_ofm_original") then return "refused: the mods were reloaded or remove() was called; send ofm_runner.lua again" end
    local unit, player = R.guard()
    if not unit then return "refused: " .. tostring(player) end
    local measured = false
    for i, trial in ipairs(plan) do
        if trial.kind ~= "idle" and trial.kind ~= "kill" and trial.kind ~= "hand" then return "refused: trial " .. i .. " has no known kind" end
        if trial.kind ~= "idle" then
            local problem = actions().check_breed(trial.breed)
            if problem then return "refused: trial " .. i .. ": " .. problem end
            if trial.share and not measured then return "refused: trial " .. i .. " needs a measuring kill before it" end
            measured = measured or trial.measures
        end
    end
    R.samples_all = private("samples_all")
    private("reasons")
    private("mod_sources")

    local app = rawget(_G, "APPLICATION_SETTINGS") or {}
    R.archetype = player:archetype_name()
    R.plan, R.run, R.index, R.reason, R.stop_reason, R.told = plan, run or "run", 0, nil, nil, nil
    R.restore, R.regen_per_s, R.last_count, R.enemy = nil, 0, nil, nil
    R.rows = { { kind = "run", run = R.run, archetype = R.archetype, game_version = app.game_version, build = describe_build(player), note = meta } }
    R.generation, R.active = R.generation + 1, true
    mute_sharing()
    next_trial(Managers.time:time("gameplay"))
    return "started " .. #plan .. " trials"
end

--- Asks the running plan to end; the game's next frame does it.
function R.stop(reason)
    if not R.active then return "not running: " .. tostring(R.reason) end
    R.stop_reason = reason or "stopped by hand"
    return "stopping"
end

function R.status()
    local count = { pass = 0, fail = 0, invalid = 0 }
    for _, row in ipairs(R.rows or {}) do
        if row.verdict then count[row.verdict] = count[row.verdict] + 1 end
    end
    return string.format("active=%s trial=%s/%s phase=%s reason=%s pass=%d fail=%d invalid=%d", tostring(R.active), tostring(R.index),
        tostring(R.plan and #R.plan), tostring(R.phase), tostring(R.reason), count.pass, count.fail, count.invalid)
end

--- One page of result rows as JSON; a long run is fetched in pages.
function R.get_rows(first, last)
    local out = {}
    for i = first or 1, math.min(last or 1e9, #(R.rows or {})) do out[#out + 1] = R.rows[i] end
    return cjson.encode(out)
end

--- Takes the ledger wrapper out. The frame hook stays, idle, until the game or the mods reload.
function R.remove()
    if R.active then
        R.stop("removed")
        return "stopping: call remove() again in a moment"
    end
    if rawget(Truth, "_ofm_original") then Truth.update, Truth._ofm_original = Truth._ofm_original, nil end
    return "removed"
end

local function safely(runner, name)
    local ok, err = pcall(runner[name])
    if not ok then
        local was = runner.phase
        pcall(finish, "stopped: error in " .. name .. " (" .. tostring(was) .. "): " .. tostring(err))
        runner.active = false
    end
end

-- Marked on the module itself: a mod reload makes a new one, while the global OFM_TEST survives it.
if not rawget(Truth, "_ofm_original") then
    local original = Truth.update
    Truth._ofm_original = original
    Truth.update = function(dt)
        local runner = rawget(_G, "OFM_TEST")
        if runner and runner.active then runner.run_safely("tick_before") end
        return original(dt)
    end
end

function R.run_safely(name) return safely(R, name) end
R.unmute_sharing_outside = unmute_sharing_outside

if not rawget(OM, "_ofm_test_hook") then
    OM._ofm_test_hook = true
    OM:hook_safe(CLASS.GameplayStateRun, "update", function()
        local runner = rawget(_G, "OFM_TEST")
        if not runner then return end
        if runner.active or #runner.trash > 0 then runner.run_safely("tick_in") end
        if runner.sharing_muted then pcall(runner.unmute_sharing_outside) end
    end)
end

return "runner ready"
