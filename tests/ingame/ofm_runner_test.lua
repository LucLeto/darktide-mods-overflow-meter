-- Offline test of ofm_runner.lua. Offline evidence only, not an in-game result.
-- Usage: luajit tests/ingame/ofm_runner_test.lua [mod dir] [runner] (defaults fit the repository root)
--
-- Loads the mod's REAL truth, statistics, refusal, chain and pulse modules (Skitarius, Veteran). Stand-ins:
-- the engine, the talent settings, the HUD's sampler, and the game's Toughness arithmetic, which copies
-- the order in attack.lua (melee restore, then the attack report) and the buff system (talent restores
-- on the next fixed tick, in either order).
local MOD = arg[1] or "OverflowMeter/scripts/mods/OverflowMeter"
local RUNNER = arg[2] or "tests/ingame/ofm_runner.lua"
local MAX = 168
local passed, failed = 0, 0

local function check(name, ok, detail)
    if ok then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail and (" :: " .. tostring(detail)) or "")) end
end

local function read(path)
    local f = assert(io.open(path, "rb"), path)
    local s = f:read("*a")
    f:close()
    return (s:gsub("\r\n", "\n"))
end

local function module(name) return assert(loadstring(read(MOD .. "/" .. name .. ".lua"), "=" .. name))() end

local BREEDS = {
    renegade_melee = { name = "renegade_melee", tags = { minion = true } },
    renegade_executor = { name = "renegade_executor", tags = { minion = true, elite = true } },
    chaos_plague_ogryn = { name = "chaos_plague_ogryn", is_boss = true, tags = { minion = true, monster = true } }
}

--- The arithmetic the mod had before OverflowMeter_headroom.lua: the larger of the bar now and the bar at the
-- last sample less what the restores since then took. Wrong when one kill triggers several restores.
local function old_headroom(plain_bar)
    local ext, sample, used = nil, 0, 0
    return {
        start = function(e) ext, sample, used = e, e:toughness_damage(), 0 end,
        stop = function() ext = nil end,
        track = function() end,
        sample = function() sample, used = ext and ext:toughness_damage() or 0, 0 end,
        take = function(wanted, before_applied)
            local headroom = ext:toughness_damage()
            if not plain_bar and not before_applied and sample - used > headroom then headroom = sample - used end
            local excess = math.max(0, wanted - headroom)
            used = used + (excess > 0 and headroom or wanted)
            return excess
        end
    }
end

--- o.class, o.talents (Servo-Core, Flensing), o.swap (talent order), o.regen (points/s), o.lose_label,
-- o.old_headroom ("sample" or "plain": the mod's earlier arithmetic)
local function world(o)
    rawset(_G, "OFM_TEST", nil)
    local W = { now = 100, server = true, host = "singleplay", mode = "shooting_range", despawned = 0, spawned = 0, echoes = {}, shared = {}, queue = {}, fail_kill = false }
    local unit, hooks = {}, {}
    W.unit = unit
    local mod = { _settings = { share_mission_summary = true } }
    W.mod = mod
    function mod:hook_safe(_, method, fn) hooks[method] = fn end
    function mod:hook() end
    function mod:get() return true end
    function mod:info() end
    function mod:echo(_, text) W.echoes[#W.echoes + 1] = text end
    mod._share = { refresh = function() W.shared[#W.shared + 1] = mod._settings.share_mission_summary end }
    get_mod = function() return mod end
    CLASS = setmetatable({}, { __index = function(_, k) return k end })
    cjson = { encode = function(v) return v end }
    table.clear = table.clear or function(t) for k in pairs(t) do t[k] = nil end end
    require = function(path)
        if path:find("attack_settings") then return { attack_results = { died = "died" }, attack_types = { melee = "melee", ranged = "ranged" } } end
        if path:find("buff_settings") then return { proc_events = {}, keywords = {} } end
        if path:find("damage_settings") or path:find("damage_profile_templates") or path:find("weapon_templates$") then return {} end
        error("unexpected require " .. path)
    end
    local player = { player_unit = unit, archetype_name = function() return o.class end, profile = function() return { talents = { b = 1, a = 1 }, loadout = {} } end }
    Managers = {
        time = { has_timer = function() return true end, time = function() return W.now end },
        connection = { host_type = function() return W.host end },
        player = { local_player_safe = function() return player end, human_players = function() return { player } end },
        state = { game_session = { is_server = function() return W.server end }, game_mode = { game_mode_name = function() return W.mode end } }
    }
    HEALTH_ALIVE = { [unit] = true }
    ALIVE = HEALTH_ALIVE

    local ext = { _unit = unit, damage = 0 }
    W.ext = ext
    function ext:max_toughness() return MAX end
    function ext:toughness_damage() return self.damage end
    function ext:current_toughness_percent() return 1 - self.damage / MAX end
    local buffs = { stat_buffs = function() return {} end, has_keyword = function() return false end, current_stacks = function() return 0 end,
        has_buff_using_buff_template = function() return false end }
    ScriptUnit = {
        extension = function() return ext end,
        has_extension = function(u, system)
            if system == "unit_data_system" and u.breed then return { breed = function() return u.breed end } end
        end
    }

    mod._stats = module("OverflowMeter_stats")
    mod._debug_truth = module("OverflowMeter_debug_truth")
    local Truth, Stats = mod._debug_truth, mod._stats
    Stats.set_context(o.class, 0)
    mod._sweeps = module("OverflowMeter_sweeps")
    mod._blocked_replenish, mod._chained_hits = module("OverflowMeter_blocked_replenish"), module("OverflowMeter_chained_hits")
    mod._headroom = o.old_headroom and old_headroom(o.old_headroom == "plain") or module("OverflowMeter_headroom")
    mod._blessings = module("OverflowMeter_blessings")
    local names = { weakspot_talent_buff_name = "w", dissector_talent_buff_name = "d", weapon_toughness_proc_templates = {}, continuous_fire_templates = {},
        melee_kill_base_fraction = 0.05, weakspot_kill_fraction = 0.05, dissector_kill_fraction = 0.15 }
    mod._sources, mod._sources_veteran = names, names
    local cryptic = o.class == "cryptic"
    local pulses = module(cryptic and "OverflowMeter_pulses" or "OverflowMeter_pulses_veteran")
    local talent = { buff_template_tier = function(_, n) return o.talents and (n == "w" or n == "d") and 1 or nil end, has_special_rule = function() return false end }
    pulses.set_context(unit, buffs, ext, talent)
    mod._active_pulses = pulses

    local function restore(wanted, reason)
        local before = ext.damage
        ext.damage = math.max(0, before - wanted)
        hooks._handle_procs(ext, wanted, before - ext.damage, reason)
    end

    local hud = { _sample_timer = 0.25 }
    mod._hud_element = hud
    local gain, last = 0, 0
    local function hud_update(dt)
        if last > ext.damage then gain = gain + last - ext.damage end
        last = ext.damage
        mod._headroom.track(ext.damage, MAX)
        hud._sample_timer = hud._sample_timer - dt
        if hud._sample_timer > 0 then return end
        hud._sample_timer = hud._sample_timer + 0.25
        if mod._headroom.sample then mod._headroom.sample() end -- the old arithmetic's reference
        Truth.record_sample(ext.damage, MAX, o.regen ~= nil)
        local over = cryptic and (pulses.consume() and pulses.consume_burst_fraction() and pulses.consume_overflow()) or pulses.consume()
        if o.lose_label then over = 0 end
        if o.regen and ext.damage <= 0.001 * MAX then
            over = over + o.regen * 0.25
            Truth.record_mod("regen", o.regen * 0.25, o.regen * 0.25)
        end
        Stats.add_event(gain, over, 0, 0)
        gain = 0
    end

    assert(assert(loadstring(read(RUNNER), "=runner"))() == "runner ready")
    local R = OFM_TEST
    W.R = R
    local pending = {}
    local function die(enemy, zone)
        HEALTH_ALIVE[enemy] = nil
        restore(8.4, "melee_kill")
        pulses.on_attack_result({ name = "x" }, enemy, unit, nil, nil, zone == "head", 1, "died", "melee")
        if o.talents then
            local list = {}
            -- The stand-in game restores under the labels the mod uses for these talents.
            if zone == "head" then list[#list + 1] = { 8.4, "cryptic_weakspot_kills_restore_toughness" } end
            if enemy.breed.tags.elite then list[#list + 1] = { 25.2, "cryptic_dissector" } end
            if o.swap then list[1], list[2] = list[2], list[1] end
            for _, e in ipairs(list) do pending[#pending + 1] = e end
        end
        return { result = "died", weakspot = zone == "head" }
    end
    W.die = die
    R.act = {
        spawn = function(_, breed, _, on_spawned) W.queue[#W.queue + 1] = { breed, on_spawned } end,
        set_missing = function(_, missing) ext.damage = math.max(0, math.min(missing, MAX - 1)) end,
        kill = function(_, enemy, zone)
            assert(HEALTH_ALIVE[enemy], "killed a dead enemy")
            if W.fail_kill then error("engine said no", 0) end
            return die(enemy, zone)
        end,
        despawn = function(enemy) assert(W.in_frame, "despawn outside the frame") HEALTH_ALIVE[enemy] = nil W.despawned = W.despawned + 1 end,
        check_breed = function(name)
            local breed = BREEDS[name]
            return not breed and "unknown breed" or breed.is_boss and "boss breeds are not allowed" or nil
        end,
        tell = function(text) mod:echo("%s", text) end
    }

    -- cryptic_talent restores are split by the buff template on the call stack; build such a stack.
    local buff_call = assert(loadstring("local f = ... return function(template_data, template_context, wanted) f(wanted, 'cryptic_talent') end", "@scripts/settings/buff/fake.lua"))(restore)

    function W.frame(dt)
        dt = dt or 1 / 79
        Truth.update(dt)
        for i = 1, #pending do
            buff_call({}, { template = { name = pending[i][2] } }, pending[i][1])
            pending[i] = nil
        end
        if o.regen then restore(o.regen * dt, "regen") end
        W.in_frame = true
        if #W.queue > 0 and not W.hold_queue then
            local entry = table.remove(W.queue, 1)
            local enemy = { breed = BREEDS[entry[1]] }
            HEALTH_ALIVE[enemy], W.spawned = true, W.spawned + 1
            entry[2](enemy)
        end
        if W.player_kills and R.phase == "open" and R.told and R.enemy then die(R.enemy, "torso") end
        hooks.update()
        W.in_frame = false
        hud_update(dt)
        W.now = W.now + dt
    end

    function W.run(limit)
        for _ = 1, (limit or 200) * 79 do
            if not R.active then break end
            W.frame()
        end
    end

    for _ = 1, 100 do W.frame() end
    return W
end

local function tally(R)
    local c, lines = { pass = 0, fail = 0, invalid = 0 }, {}
    for _, row in ipairs(R.rows) do
        if row.verdict then
            c[row.verdict] = c[row.verdict] + 1
            if row.verdict ~= "pass" then
                lines[#lines + 1] = string.format("%s missing=%.1f error=%.1f: %s", row.id, row.missing, row.over_error, table.concat(row.failures, ", ") .. table.concat(row.problems, ", "))
            end
        end
    end
    return c, table.concat(lines, " | ")
end

local function alive_enemies()
    local n = 0
    for enemy in pairs(HEALTH_ALIVE) do if enemy.breed then n = n + 1 end end
    return n
end

-- 1. One source, still bar: the mod is right in every bar state.
local W = world({ class = "cryptic" })
check("start", W.R.start(W.R.make_plan("renegade_melee", "torso"), "single") == "started 11 trials")
W.run()
local c, detail = tally(W.R)
check("single source: 11 of 11 pass", W.R.reason == "done" and c.pass == 11, W.R.reason .. " " .. detail)
check("run header describes the build", W.R.rows[1].kind == "run" and W.R.rows[1].build.talents[1] == "a")
check("no enemy left alive", alive_enemies() == 0)

-- 2. Three sources on one kill, in either talent order: right now, and with the old arithmetic the error is
-- found, as one sum.
for _, swap in ipairs({ false, true }) do
    W = world({ class = "cryptic", talents = true, swap = swap })
    W.R.start(W.R.make_plan("renegade_executor", "head"), "multi")
    W.run()
    c, detail = tally(W.R)
    check("three sources, swap=" .. tostring(swap) .. ": 11 of 11 pass", c.pass == 11, detail)
    W = world({ class = "cryptic", talents = true, swap = swap, old_headroom = "sample" })
    W.R.start(W.R.make_plan("renegade_executor", "head"), "multi")
    W.run()
    c, detail = tally(W.R)
    check("three sources, swap=" .. tostring(swap) .. ", old arithmetic: 9 pass, 2 fail", c.pass == 9 and c.fail == 2, detail)
    check("  reported as the kill's sum", detail:find("partly missing=21.0 error=-8.4: kill overflow", 1, true) ~= nil, detail)
end

-- 3. The Veteran: right now, and over-counted when the bar is read after the restore.
W = world({ class = "veteran" })
W.R.start(W.R.make_plan("renegade_melee", "torso"), "veteran")
W.run()
c, detail = tally(W.R)
check("Veteran: 11 of 11 pass", c.pass == 11, detail)
W = world({ class = "veteran", old_headroom = "plain" })
W.R.start(W.R.make_plan("renegade_melee", "torso"), "veteran")
W.run()
c, detail = tally(W.R)
check("Veteran, plain bar: the over-count is found", c.fail == 3 and c.invalid == 0, detail)

-- 4. Regeneration running: measured, allowed for, and the signed error stays visible.
W = world({ class = "cryptic", regen = 6.9 })
W.R.start(W.R.make_plan("renegade_melee", "torso"), "regen")
W.run()
c, detail = tally(W.R)
check("regeneration measured", math.abs(W.R.regen_per_s - 6.9) < 0.2, W.R.regen_per_s)
check("regeneration: nothing fails", c.fail == 0 and c.invalid == 0, detail)

-- 5. An amount that is labelled but never reaches the meter's total is caught.
W = world({ class = "cryptic", lose_label = true })
W.R.start(W.R.make_plan("renegade_melee", "torso"), "lost")
W.run()
c, detail = tally(W.R)
check("a total that misses its own sources fails", c.fail >= 3 and detail:find("differs from its own sources", 1, true) ~= nil, detail)

-- 6. The player's own kills, also with a partly full bar.
W = world({ class = "cryptic" })
W.player_kills = true
W.R.start(W.R.make_plan("renegade_melee", "torso", "hand"), "hand")
W.run()
c, detail = tally(W.R)
check("by hand: 11 of 11 pass", c.pass == 11, W.R.reason .. " " .. detail)
check("by hand: 9 cues in chat", #W.echoes == 9, #W.echoes)

-- 7. Refusals.
W = world({ class = "cryptic" })
check("unknown breed refused", W.R.start({ { kind = "kill", breed = "nope", zone = "torso" } }):find("unknown breed", 1, true) ~= nil)
check("boss refused", W.R.start({ { kind = "kill", breed = "chaos_plague_ogryn", zone = "torso" } }):find("boss", 1, true) ~= nil)
check("share before a measuring kill refused", W.R.start({ { kind = "kill", breed = "renegade_melee", zone = "torso", share = 1 } }):find("measuring", 1, true) ~= nil)
W.mode = "coop_complete_objective"
check("mission refused", W.R.start(W.R.single_kill()):find("not in the Psykhanium", 1, true) ~= nil)
W.mode, W.host = "shooting_range", "mission_server"
check("online refused", W.R.start(W.R.single_kill()):find("not a local session", 1, true) ~= nil)
W.host, W.server = "singleplay", false
check("client refused", W.R.start(W.R.single_kill()):find("not a local session", 1, true) ~= nil)
W.server = true
check("refusals leave sharing alone", W.mod._settings.share_mission_summary == true)

-- 8. Losing the session, stopping by hand, and errors all end cleanly.
W = world({ class = "cryptic" })
W.R.start(W.R.make_plan("renegade_melee", "torso"), "x")
for _ = 1, 50 do W.frame() end
W.server = false
W.frame()
check("lost session ends the run", not W.R.active and W.R.reason == "stopped: not a local session", W.R.reason)

W = world({ class = "cryptic" })
W.R.start(W.R.single_kill(), "x")
for _ = 1, 20 do W.frame() end
check("an enemy stands ready", alive_enemies() == 1)
check("stop only asks", W.R.stop() == "stopping" and W.R.active and alive_enemies() == 1)
W.frame() W.frame()
check("stopped in the frame, enemy removed", not W.R.active and alive_enemies() == 0 and W.despawned == 1, W.R.reason)

W = world({ class = "cryptic" })
W.hold_queue = true
W.R.start(W.R.single_kill(), "x")
for _ = 1, 20 do W.frame() end
W.R.stop()
W.frame()
W.hold_queue = false
W.frame() W.frame()
check("a late spawn is removed", W.spawned == 1 and alive_enemies() == 0)

W = world({ class = "cryptic" })
W.fail_kill = true
W.R.start(W.R.single_kill(), "x")
W.run()
W.frame()
check("an error ends the run and removes the enemy", not W.R.active and W.R.reason:find("engine said no", 1, true) and alive_enemies() == 0, W.R.reason)

W = world({ class = "cryptic" })
W.R.start(W.R.make_plan("renegade_melee", "torso", "hand"), "x")
W.run(120)
check("nobody kills: the run gives up", W.R.reason:find("nothing happened", 1, true) ~= nil and (W.frame() or alive_enemies() == 0), W.R.reason)

-- 9. Sharing is off during and after the run, and back on only outside the Psykhanium.
W = world({ class = "cryptic" })
W.R.start(W.R.single_kill(), "x")
check("sharing muted", W.mod._settings.share_mission_summary == false)
W.run()
W.frame()
check("still muted in the Psykhanium", W.mod._settings.share_mission_summary == false)
W.mode = "hub"
W.frame()
check("back on outside", W.mod._settings.share_mission_summary == true and #W.shared == 2)

-- 10. remove() restores the truth module.
check("remove", W.R.remove() == "removed" and rawget(W.mod._debug_truth, "_ofm_original") == nil)

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
