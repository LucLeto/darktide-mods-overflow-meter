-- Checks when a restore is seen compared with the bar, through the whole mod: the Skitarius restores no
-- event announces, regeneration beside other regeneration, slow frames, Quietude, and which restores and
-- stance refreshes the game does not give. Usage: luajit timing.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local F = dofile(here .. "/fakes.lua")
local root = arg[1]
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end
local function near(a, b, tolerance) return math.abs(a - b) <= (tolerance or 1e-6) end

--- A mission with the local player as `class`; `prepare` may change the player before the mod sees it.
local function world(class, options, prepare)
    local W = dofile(here .. "/env.lua")(root)
    local P = F.make_player(W, class, options)
    local A = { W = W, P = P, mod = W.mod, Stats = W.mod._stats }
    if prepare then prepare(P, A) end
    W.mod.on_game_state_changed("enter", "StateGameplay")
    A.hud = W.new_hud()
    function A.frames(n, dt) for _ = 1, n do W.t = W.t + dt A.hud:update(dt, W.t) end end
    function A.kill(breed, attack_type)
        local enemy = { ext = { unit_data_system = F.unit_data_ext({}, breed or { tags = {} }) } }
        CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, enemy, P.unit, nil, nil, false, 10, "died", attack_type or "melee", 1, false)
    end
    return A
end

-- ------------------------------------------------- restores no event announces, anywhere between two samples
local OVERLOAD = { cryptic_overload_keystone_explosion_restores_toughness_and_stamina = true }
local SENSOR = "cryptic_ally_coherency_defenses_toughness"

local function health(P)
    local h = { damage = 0, max = 200 }
    function h:damage_taken() return self.damage end
    function h:current_health() return self.max - self.damage end
    P.unit.ext.health_system = h
    P.health = h
end
--- The server tells the client that Data Sensor Protocol's buff activated.
local function sensor_active(A) CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(A.P.buff, 1, A.W.t, false) end

for _, delay in ipairs({ 0.02, 0.05, 0.09, 0.14, 0.2, 0.24 }) do
    local A = world("cryptic", { max = 168, damage = 20, rules = OVERLOAD }, function(P) P.buff.stacks.cryptic_overload_keystone_stack = 20 end)
    A.frames(100, 0.01)
    while A.hud._sample_timer < 0.24 do A.frames(1, 0.01) end
    A.frames(math.floor((0.25 - delay) / 0.01 + 0.5), 0.01)
    A.P.buff.stacks.cryptic_overload_keystone_stack = 1
    A.P.toughness.damage = 0
    local before = A.Stats.overflowed
    A.frames(40, 0.01)
    check("Invigorating Overload " .. delay .. " s before a sample", near(A.Stats.overflowed - before, 13.6), A.Stats.overflowed - before)

    A = world("cryptic", { max = 168, damage = 20 }, function(P) health(P) P.buff:add(F.buff_instance(SENSOR), 1) end)
    A.frames(100, 0.01)
    while A.hud._sample_timer < 0.24 do A.frames(1, 0.01) end
    A.frames(math.floor((0.25 - delay) / 0.01 + 0.5), 0.01)
    A.P.health.damage = 30
    A.P.toughness.damage = 0
    sensor_active(A)
    before = A.Stats.overflowed
    A.frames(40, 0.01)
    check("Data Sensor Protocol " .. delay .. " s before a sample", near(A.Stats.overflowed - before, 22), A.Stats.overflowed - before)
end

-- A hit that knocks down restores nothing, also when a teammate's hit activates the buff at the same time;
-- the health shows it before the character state does.
do
    local A = world("cryptic", { max = 168, damage = 20 }, function(P) health(P) P.buff:add(F.buff_instance(SENSOR), 1) end)
    A.frames(100, 0.01)
    local before = A.Stats.overflowed
    A.P.health.damage = 200
    sensor_active(A)
    A.frames(1, 0.01)
    A.P.components.character_state.state_name = "knocked_down"
    A.frames(40, 0.01)
    check("Data Sensor Protocol: nothing for a hit that knocks down", near(A.Stats.overflowed - before, 0), A.Stats.overflowed - before)
end

-- ------------------------------------------------- the headroom beside regeneration, against known truth
--- Regenerates `captured` (seen before the game applies it) and `silent` (never reported) every tick of
-- 1/52 s, takes a hit of `hit` and 0.9 s later a kill of 5 % near full, and compares the mod's overflow
-- with the truth.
local function regeneration(fps, captured, silent, silent_first, hit)
    local now = 100
    Managers = { time = { has_timer = function() return true end, time = function() return now end } }
    local H = assert(loadfile(root .. "/OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_headroom.lua"))()
    local MAX, TICK = 100, 1 / 52
    local bar = { damage = 0 }
    function bar:toughness_damage() return self.damage end
    function bar:max_toughness() return MAX end
    local truth, counted, kills = 0, 0, 0
    local function fill(amount) local filled = math.min(amount, bar.damage) bar.damage = bar.damage - filled return amount - filled end
    H.start(bar)
    local ticks, seconds, next_hit = 0, 0, 1
    while seconds < 60 do
        local dt = 1 / fps
        seconds = seconds + dt
        now = now + dt
        while (ticks + 1) * TICK <= seconds do
            ticks = ticks + 1
            if silent_first then fill(silent * TICK) end
            if captured > 0 then
                counted = counted + H.take(captured * TICK, true)
                truth = truth + fill(captured * TICK)
            end
            if not silent_first then fill(silent * TICK) end
            local t = ticks * TICK
            if t >= next_hit then
                next_hit = next_hit + 2
                bar.damage = hit
            end
            if ticks % 104 == 104 - 4 then
                truth = truth + fill(5)
                counted = counted + H.take(5)
                kills = kills + 1
            end
        end
        H.track(bar.damage, MAX)
    end
    return (counted - truth) / kills, truth / kills
end

for _, fps in ipairs({ 20, 30, 60, 144 }) do
    for _, silent_first in ipairs({ true, false }) do
        local error, truth = regeneration(fps, 5, 3, silent_first, 12)
        check(string.format("captured beside silent regeneration, %d fps, silent first %s", fps, tostring(silent_first)), near(error, 0, 0.35), string.format("%.2f per kill of %.2f", error, truth))
    end
    local error, truth = regeneration(fps, 0, 20, true, 20)
    -- What regenerates within the kill's own frame cannot be told from its restore: at most three ticks.
    check("strong regeneration, " .. fps .. " fps", near(error, 0, 20 * 3 / 52), string.format("%.2f per kill of %.2f", error, truth))
end

-- ------------------------------------------------- Quietude
do
    local quiet = { psyker_toughness_on_warp_generation = 1, psyker_toughness_on_vent = 1 }
    local function psyker(damage)
        local A = world("psyker", { max = 100, damage = damage, tiers = quiet }, function(P) P.components.warp_charge = { current_percentage = 0.8, state = "idle" } end)
        A.frames(60, 1 / 60)
        return A
    end
    local multiplier = psyker(0).mod._sources_psyker.quietude_multiplier
    local restored = 0.25 * multiplier * 100

    -- A reported change: the restore is still to come, so a rise just before it belongs to something else.
    local A = psyker(6)
    A.P.toughness.damage = 0
    local before = A.Stats.overflowed
    A.P.components.warp_charge.current_percentage = 0.55
    CLASS.PlayerUnitBuffExtension.add_proc_event(A.P.buff, "on_warp_charge_changed", { percentage_change = 0.25 })
    A.frames(30, 1 / 60)
    check("Quietude: a rise before the event is not its own", near(A.Stats.overflowed - before, restored), A.Stats.overflowed - before .. " of " .. restored)

    -- A correction without a report: the bar may show the restore a frame before or after the Peril.
    for _, bar_first in ipairs({ true, false }) do
        A = psyker(10)
        before = A.Stats.overflowed
        if bar_first then A.P.toughness.damage = 0 A.frames(1, 1 / 60) end
        A.P.components.warp_charge.current_percentage = 0.55
        A.frames(1, 1 / 60)
        A.P.toughness.damage = 0
        A.frames(30, 1 / 60)
        check("Quietude: a corrected change, bar first " .. tostring(bar_first), near(A.Stats.overflowed - before, restored - 10), A.Stats.overflowed - before)
    end
end

-- ------------------------------------------------- Executioner's Stance: which kills refresh it
do
    local OGRYN, ROAMER = "veteran_combat_ability_ogryn_outlines", "veteran_combat_ability_ranged_roamer_outlines"
    local cases = {
        { "an elite", { tags = { elite = true } }, true, true, true },
        { "a specialist", { tags = { special = true } }, true, true, true },
        { "a Crusher", { tags = { elite = true, ogryn = true } }, false, true, false },
        { "a monster", { tags = { monster = true } }, false, true, false },
        { "a captain", { tags = { captain = true } }, false, true, false },
        { "a rifleman", { tags = { roamer = true }, volley_fire_target = true }, false, false, true },
        { "a poxwalker", { tags = { horde = true } }, false, false, false }
    }
    for i, rules in ipairs({ {}, { [OGRYN] = true }, { [ROAMER] = true } }) do
        local name = ({ "neither talent", "the ogryn talent", "the ranged talent" })[i]
        local A = world("veteran", { max = 100, damage = 0 }, function(P, A)
            local Sources = A.mod._sources_veteran
            P.talent.tiers[Sources.stance_augment_buff_name] = 1
            P.talent.rules[Sources.stance_refresh_rule] = true
            for rule in pairs(rules) do P.talent.rules[rule] = true end
        end)
        A.frames(5, 0.25)
        local Pulses = A.mod._pulses_veteran
        for _, case in ipairs(cases) do
            Pulses.stance_active_until = A.W.t + 1
            A.kill(case[2], "ranged")
            local refreshed = Pulses.stance_active_until > A.W.t + 1.01
            check("the stance with " .. name .. ", " .. case[1], refreshed == case[2 + i], refreshed)
        end
    end
end

-- ------------------------------------------------- the dead restore nothing
do
    local A = world("veteran", { max = 100, damage = 0 }, function(P, A) P.talent.tiers[A.mod._sources_veteran.catch_a_breath_talent_buff_name] = 1 end)
    A.frames(40, 0.25)
    check("Catch a Breath runs while alive", A.mod._pulses_veteran.active_continuous_fraction() > 0)
    A.P.components.character_state.state_name = "dead"
    local before = A.Stats.overflowed
    A.frames(20, 0.25)
    check("nothing is restored while dead", near(A.Stats.overflowed - before, 0), A.Stats.overflowed - before)
end

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
