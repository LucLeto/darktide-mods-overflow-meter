-- Checks the Ogryn source and pulse modules through the whole mod: every single restore, Steady Grip at full,
-- No Pain!'s regeneration, blessings, refused restores, re-simulation, a partly full bar when hosting and as a
-- client, and class switches. With the decompiled game source beside the repository, or its path in
-- DARKTIDE_SOURCE, the game's own talent functions run next to the mod and both sums are compared.
-- Usage: luajit -joff ogryn.lua <root>
local lua_require = require
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1] or (here .. "/../..")
local W = dofile(here .. "/env.lua")(root)
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local Stats = mod._stats
local Sources = mod._sources_ogryn
local Pulses = mod._pulses_ogryn
local Headroom = mod._headroom
local Toughness = W.Toughness
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local function near(a, b)
    return type(a) == "number" and math.abs(a - b) < 1e-6
end

local function eq(name, got, want)
    check(name, near(got, want), tostring(got) .. ", expected " .. tostring(want))
end

-- ---------------------------------------------------------------------------- world
-- The game's fixed time, moved by hand: several events can fall into one fixed step.
local fixed_t = 0
local FIXED_STEP = 0.016

Managers.state.extension.latest_fixed_t = function () return fixed_t end

local function next_fixed_step()
    fixed_t = fixed_t + FIXED_STEP
end

local P, hud

--- Runs whole sample intervals.
local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        next_fixed_step()
        hud:update(0.25, W.t)
    end
end

--- Runs one short frame.
local function frame()
    W.t = W.t + 1 / 52
    next_fixed_step()
    hud:update(1 / 52, W.t)
end

--- Ends the frame of a client's own action and runs those of 1/52 s until the server's bar comes back with it, less
-- the last one.
-- number: round_trip seconds; without a connection the mod takes 0.08
local function travel(round_trip)
    hud:update(0, W.t)

    for _ = 1, math.floor((round_trip or 0.08) * 52 + 0.5) + 3 do
        frame()
    end
end

--- Starts a mission as an Ogryn with 100 maximum Toughness, so percent and points are the same.
local function build(options)
    P = F.make_player(W, "ogryn", { max = 100, damage = options.damage or 0, tiers = options.tiers, rules = options.rules })
    P.components.inventory = { wielded_slot = "slot_primary" }
    P.components.lunge_character_state = { is_lunging = false }
    P.components.knocked_down_state_input = { knock_down = false }
    P.components.alternate_fire = { is_active = false }
    P.components.shooting_status = { shooting = false, shooting_end_time = -100, num_shots = 0 }
    P.buff._is_server = options.host or nil

    if options.setup then
        options.setup(P)
    end

    mod.on_game_state_changed("enter", "StateGameplay")
    hud = W.new_hud()
    step(5)
end

--- Returns what `fn` adds to Overflowed, including two short frames and the sample after it.
local function counted(fn)
    local before = Stats.overflowed

    fn()
    frame()
    frame()
    step(1)

    return Stats.overflowed - before
end

local function event(name, params, buff_extension)
    CLASS.PlayerUnitBuffExtension.add_proc_event(buff_extension or P.buff, name, params or {})
end

local function add_buff(template_name, buff_extension)
    CLASS.PlayerUnitBuffExtension._on_add_buff(buff_extension or P.buff, F.buff_instance(template_name))
end

local function activate(index)
    CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, index, W.t, false)
end

local PLAIN = { name = "plain" }

local function report(attack_type, result, options)
    options = options or {}

    CLASS.AttackReportManager.add_attack_result({}, options.profile or PLAIN, options.target or F.enemy({}), options.attacker or P.unit, nil, options.at, false, 10, result, attack_type, 1, options.critical or false)
end

local function resimulated(fn)
    P.unit.ext.unit_data_system.is_resimulating = true
    fn()
    P.unit.ext.unit_data_system.is_resimulating = false
end

local SINGLE = { [Sources.single_hit_buff_name] = 1 }
local MULTIPLE = { [Sources.multiple_hits_buff_name] = 1 }
local BOTH = { [Sources.single_hit_buff_name] = 1, [Sources.multiple_hits_buff_name] = 1 }
local CHARGE = { [Sources.charge_buff_name] = 1 }
local SHOUT = { [Sources.shout_buff_name] = 1 }
local BRACE = { [Sources.brace_buff_name] = 1 }
local STANCE_RULES = { [Sources.stance_rule] = true }

local function with_stance(player)
    player.stance = player.buff:add(F.buff_instance(Sources.stance_buff_name))
end

-- ---------------------------------------------------------------------------- registration
check("no warnings at load", #W.warnings == 0, table.concat(W.warnings, "; "))
check("registered", mod._sources_by_archetype.ogryn == Sources and mod._pulses_by_archetype.ogryn == Pulses)
eq("shares nothing", Sources.share_fraction, 0)
eq("no ceiling", Sources.available_max_fraction({}), 0)
check("interface", Sources.continuous_when_full == false and Sources.has_inactive_state == false and next(Sources.adapters) == nil)
check("the names", Sources.single_hit_buff_name == "ogryn_heavy_hits_toughness"
    and Sources.multiple_hits_buff_name == "ogryn_multiple_enemy_heavy_hits_restore_toughness"
    and Sources.brace_buff_name == "ogryn_regen_toughness_on_braced"
    and Sources.charge_buff_name == "ogryn_bull_rush_hits_replenish_toughness"
    and Sources.shout_buff_name == "ogryn_taunt_restore_toughness"
    and Sources.repeat_shout_buff_name == "ogryn_repeat_taunt"
    and Sources.stance_rule == "ogryn_ranged_stance_toughness_regen"
    and Sources.stance_buff_name == "ogryn_ranged_stance"
    and Sources.outburst_buff_name == "ogryn_carapace_armor_explosion_on_zero_stacks_effect"
    and Sources.charge_damage_type == "ogryn_lunge")
check("templates without a reason", Sources.nil_reason_templates.ogryn_regen_toughness_on_braced == true)

-- The numbers come from the game's settings: other values there change the sources.
do
    local talent_settings = W.modules["scripts/settings/talent/talent_settings"]
    local templates = W.modules["scripts/settings/toughness/archetype_toughness_templates"]
    local saved_template = templates.ogryn
    local fallback = {
        Sources.melee_kill_base_fraction, 0.05, Sources.single_hit_heavy_fraction, 0.15, Sources.single_hit_light_fraction, 0.05,
        Sources.multiple_hits_heavy_fraction, 0.15, Sources.multiple_hits_light_fraction, 0.05, Sources.charge_hit_fraction, 0.1,
        Sources.brace_rate, 0.125, Sources.shout_fraction, 0.1, Sources.outburst_fraction, 0.5, Sources.brace_linger, 0.5,
        Sources.stance_shot_fraction, 0.025, Sources.stance_reload_fraction, 0.15
    }

    for i = 1, #fallback, 2 do
        eq("1.14 value " .. (i + 1) / 2, fallback[i], fallback[i + 1])
    end

    talent_settings.ogryn_shared = {
        ogryn_taunt_restore_toughness = { instant_toughness = 0.21 },
        ogryn_carapace_explosion = { toughness = 0.22 }
    }
    talent_settings.ogryn_1 = { defensive_3 = { braced_toughness_regen = 0.23 } }
    talent_settings.ogryn_2 = {
        toughness_2 = { toughness = 0.24, reduced_toughness = 0.25 },
        toughness_3 = { heavy_toughness = 0.26, toughness = 0.27 },
        combat_ability_3 = { toughness = 0.28 }
    }
    templates.ogryn = { recovery_percentages = { melee_kill = 0.29 } }

    local s = mod:io_dofile("OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_sources_ogryn")
    local read = {
        s.shout_fraction, 0.21, s.outburst_fraction, 0.22, s.brace_rate, 0.23, s.single_hit_heavy_fraction, 0.24, s.single_hit_light_fraction, 0.25,
        s.multiple_hits_heavy_fraction, 0.26, s.multiple_hits_light_fraction, 0.27, s.charge_hit_fraction, 0.28, s.melee_kill_base_fraction, 0.29
    }

    for i = 1, #read, 2 do
        eq("settings value " .. (i + 1) / 2, read[i], read[i + 1])
    end

    talent_settings.ogryn_shared = nil
    talent_settings.ogryn_1 = nil
    talent_settings.ogryn_2 = nil
    templates.ogryn = saved_template
end

build({})
check("tracked, not sharing", hud._supported == true and hud._sharing == false)
check("active pulses", mod._active_pulses == Pulses)
check("no meter, no share metrics", hud._widgets_by_name.meter.content.visible ~= true and Stats.has_share_metrics == false)
check("no bursts", Pulses.consume_burst() == 0 and Pulses.consume_burst_overflow() == 0)

for _, host in ipairs({ false, true }) do
    local machine = host and "hosting" or "client"

    -- ------------------------------------------------------------------------ melee kills
    build({ host = host })
    eq(machine .. ": melee kill: 5", counted(function () report("melee", "died") end), 5)
    eq(machine .. ": a charge's kill is a melee kill: 5", counted(function () report("melee", "died", { profile = { name = "ogryn_charge_impact" } }) end), 5)
    eq(machine .. ": ranged kill, melee hit, explosion: nothing", counted(function ()
        report("ranged", "died")
        report("melee", "damaged")
        report("explosion", "died")
    end), 0)
    eq(machine .. ": a teammate's kill: nothing", counted(function () report("melee", "died", { attacker = P.ally1 }) end), 0)
    P.buff.sb.toughness_melee_replenish = 2.2
    P.buff.sb.toughness_replenish_modifier = 1.3
    P.buff.sb.toughness_replenish_multiplier = 0.5
    eq(machine .. ": melee kill with Unstoppable, Feel No Pain and a penalty", counted(function () report("melee", "died") end), 5 * 2.5 * 0.5)

    -- ------------------------------------------------------------------------ Smash 'Em! and The Best Defence
    build({ host = host })
    eq(machine .. ": sweeps without the talents: nothing", counted(function ()
        event("on_sweep_finish", { num_hit_units = 1, is_heavy = true })
        event("on_sweep_finish", { num_hit_units = 3, is_heavy = true })
    end), 0)

    build({ host = host, tiers = SINGLE })
    eq(machine .. ": Smash 'Em!, heavy: 15", counted(function () event("on_sweep_finish", { num_hit_units = 1, is_heavy = true }) end), 15)
    eq(machine .. ": Smash 'Em!, light: 5", counted(function () event("on_sweep_finish", { num_hit_units = 1, is_heavy = false }) end), 5)
    eq(machine .. ": Smash 'Em!, no or two enemies: nothing", counted(function ()
        event("on_sweep_finish", { num_hit_units = 0, is_heavy = true })
        event("on_sweep_finish", { num_hit_units = 2, is_heavy = true })
    end), 0)
    eq(machine .. ": Smash 'Em!, a teammate's sweep: nothing", counted(function () event("on_sweep_finish", { num_hit_units = 1, is_heavy = true }, F.buff_ext()) end), 0)
    eq(machine .. ": Smash 'Em!, re-simulated: nothing", counted(function ()
        resimulated(function () event("on_sweep_finish", { num_hit_units = 1, is_heavy = true }) end)
    end), 0)
    P.buff.sb.toughness_replenish_modifier = 1.5
    P.buff.sb.toughness_melee_replenish = 2
    eq(machine .. ": Smash 'Em! with stat buffs", counted(function () event("on_sweep_finish", { num_hit_units = 1, is_heavy = true }) end), 22.5)

    build({ host = host, tiers = MULTIPLE })
    eq(machine .. ": The Best Defence, heavy, four enemies: 15 once", counted(function () event("on_sweep_finish", { num_hit_units = 4, is_heavy = true }) end), 15)
    eq(machine .. ": The Best Defence, light, two enemies: 5", counted(function () event("on_sweep_finish", { num_hit_units = 2 }) end), 5)
    eq(machine .. ": The Best Defence, one enemy: nothing", counted(function () event("on_sweep_finish", { num_hit_units = 1, is_heavy = true }) end), 0)

    build({ host = host, tiers = BOTH })
    eq(machine .. ": both talents: one of them per sweep", counted(function ()
        event("on_sweep_finish", { num_hit_units = 1, is_heavy = true })
        event("on_sweep_finish", { num_hit_units = 2, is_heavy = true })
    end), 30)
    eq(machine .. ": a killing heavy sweep: 5 + 15", counted(function ()
        report("melee", "died")
        event("on_sweep_finish", { num_hit_units = 1, is_heavy = true })
    end), 20)
end

-- A correction in the middle of a sweep resets the game's number on a client; the hits are counted here too.
build({ tiers = BOTH })

local function hit(target, attack_type, damage_type, target_index)
    event("on_hit", { attack_type = attack_type, damage_type = damage_type, attacked_unit = target, target_index = target_index, attack_result = "damaged" })
end

--- One sweep over some enemies, whose number the game reports as `reported`.
local function sweep(num_enemies, reported, is_heavy)
    event("on_sweep_start", {})

    for i = 1, num_enemies do
        hit(F.enemy({}), "melee", "blunt", i)
    end

    event("on_sweep_finish", { num_hit_units = reported, is_heavy = is_heavy })
end

eq("a sweep the game counts right: 15", counted(function () sweep(2, 2, true) end), 15)
eq("a sweep the game counts as a miss: 5", counted(function () sweep(1, 0, false) end), 5)
eq("a real miss after it: nothing", counted(function () sweep(0, 0, true) end), 0)
build({ tiers = MULTIPLE })
eq("two enemies, one of them forgotten: The Best Defence", counted(function () sweep(2, 1, true) end), 15)
build({ tiers = SINGLE })
eq("two enemies, one of them forgotten: not Smash 'Em!", counted(function () sweep(2, 1, true) end), 0)

-- The count is read after the blessings, which pass the event on to it.
do
    local Blessings, Sweeps = mod._blessings, mod._sweeps
    local on_event, hit_count = Blessings.on_event, Sweeps.hit_count
    local order = {}

    Blessings.on_event = function (...)
        order[#order + 1] = "blessings"

        return on_event(...)
    end
    Sweeps.hit_count = function (params)
        order[#order + 1] = "count"

        return hit_count(params)
    end
    event("on_sweep_finish", { num_hit_units = 1 })
    Blessings.on_event, Sweeps.hit_count = on_event, hit_count
    check("order of a finished sweep", table.concat(order, ",") == "blessings,count", table.concat(order, ","))
end

-- ---------------------------------------------------------------------------- Stomping Boots
local function charge_start(fn)
    event("on_lunge_start", {})
    P.components.lunge_character_state.is_lunging = true

    if fn then
        fn()
    end
end

local function charge_end()
    P.components.lunge_character_state.is_lunging = false
    event("on_lunge_end", {})
end

local function charge_hit(target)
    hit(target or F.enemy({}), "melee", "ogryn_lunge", 0)
end

for _, host in ipairs({ false, true }) do
    local machine = host and "hosting" or "client"

    build({ host = host })
    eq(machine .. ": a charge without Stomping Boots: nothing", counted(function ()
        charge_start(charge_hit)
        frame()
        charge_end()
    end), 0)

    build({ host = host, tiers = CHARGE })
    eq(machine .. ": three enemies: 30", counted(function ()
        charge_start()

        for _ = 1, 3 do
            charge_hit()
        end

        frame()
        charge_end()
    end), 30)
    eq(machine .. ": over several steps and frames: 40", counted(function ()
        charge_start(charge_hit)
        next_fixed_step()
        charge_hit()
        charge_hit()
        frame()
        charge_hit()
        frame()
        charge_end()
    end), 40)
    eq(machine .. ": the hits of the last step restore nothing", counted(function ()
        charge_start(charge_hit)
        frame()
        charge_hit()
        charge_hit()
        charge_end()
    end), 10)
    eq(machine .. ": last step in the same frame as the one before: only that one's", counted(function ()
        charge_start()
        charge_hit()
        charge_hit()
        next_fixed_step()
        charge_hit()
        charge_end()
    end), 20)
    eq(machine .. ": a charge that ends one step after its last hit: 10", counted(function ()
        charge_start(charge_hit)
        next_fixed_step()
        charge_end()
    end), 10)
    eq(machine .. ": the explosion at the end: nothing", counted(function ()
        charge_start()
        frame()
        charge_end()
        charge_hit()
        charge_hit()
    end), 0)
    eq(machine .. ": the same enemy again after a correction: once per charge", counted(function ()
        local target = F.enemy({})

        charge_start()
        charge_hit(target)
        frame()
        resimulated(function () event("on_lunge_start", {}) end)
        charge_hit(target)
        frame()
        charge_end()
    end), 10)
    eq(machine .. ": the same enemy in the next charge: again", counted(function ()
        local target = F.enemy({})

        for _ = 1, 2 do
            charge_start()
            charge_hit(target)
            frame()
            charge_end()
            frame()
        end
    end), 20)
    eq(machine .. ": other hits while charging: nothing", counted(function ()
        charge_start()
        hit(F.enemy({}), "ranged", "pellet", 1)
        hit(F.enemy({}), "melee", nil, 1)
        event("on_hit", { damage_type = "ogryn_lunge" })
        frame()
        charge_end()
    end), 0)
    eq(machine .. ": a teammate's charge: nothing", counted(function ()
        charge_start()
        event("on_hit", { attack_type = "melee", damage_type = "ogryn_lunge", attacked_unit = F.enemy({}) }, F.buff_ext())
        frame()
        event("on_lunge_end", {}, F.buff_ext())
        charge_end()
    end), 0)
    eq(machine .. ": re-simulated hits: nothing; a re-simulated end drops nothing", counted(function ()
        charge_start()
        resimulated(charge_hit)
        charge_hit()
        resimulated(function () event("on_lunge_end", {}) end)
        frame()
        charge_end()
    end), 10)
    P.buff.keywords.prevent_toughness_replenish_except_abilities = true
    P.buff.keywords.prevent_toughness_replenish_except_all_combat_abilities = true
    P.buff.sb.toughness_replenish_modifier = 1.5
    eq(machine .. ": in fire, with stat buffs: 15", counted(function ()
        charge_start(charge_hit)
        frame()
        charge_end()
    end), 15)
    P.buff.keywords.prevent_toughness_replenish = true
    eq(machine .. ": prevented entirely: nothing", counted(function ()
        charge_start(charge_hit)
        frame()
        charge_end()
    end), 0)
    build({ host = host, tiers = CHARGE })
    eq(machine .. ": knocked down out of the charge: the hits before still count", counted(function ()
        charge_start(charge_hit)
        next_fixed_step()
        charge_end()
        P.components.character_state.state_name = "knocked_down"
    end), 10)
end

-- ---------------------------------------------------------------------------- No Pain!
build({ tiers = SHOUT })
eq("client: the first shout comes with its buff: 10", counted(function () add_buff(Sources.repeat_shout_buff_name) end), 10)
eq("client: the two repeats: 20", counted(function ()
    event("on_ogryn_shout", { num_hits = 0 })
    frame()
    event("on_ogryn_shout", { num_hits = 5 })
end), 20)
eq("client: a teammate's shout: nothing", counted(function ()
    add_buff(Sources.repeat_shout_buff_name, F.buff_ext())
    event("on_ogryn_shout", { num_hits = 3 }, F.buff_ext())
end), 0)
eq("client: re-simulated: nothing", counted(function ()
    resimulated(function () event("on_ogryn_shout", { num_hits = 3 }) end)
end), 0)
eq("client: other buffs: nothing", counted(function ()
    add_buff("ogryn_taunt_restore_toughness_over_time")
    add_buff("ogryn_carapace_armor_child")
end), 0)
P.buff.keywords.prevent_toughness_replenish_except_abilities = true
P.buff.keywords.prevent_toughness_replenish_except_all_combat_abilities = true
P.buff.sb.toughness_replenish_modifier = 1.5
eq("client: in fire, with stat buffs: 15 + 15", counted(function ()
    add_buff(Sources.repeat_shout_buff_name)
    event("on_ogryn_shout", {})
end), 30)
P.components.character_state.state_name = "knocked_down"
eq("client: knocked down: nothing", counted(function ()
    add_buff(Sources.repeat_shout_buff_name)
    event("on_ogryn_shout", {})
end), 0)

build({ tiers = SHOUT, host = true })
eq("hosting: three events, the buff counts nothing: 30", counted(function ()
    add_buff(Sources.repeat_shout_buff_name)
    event("on_ogryn_shout", { num_hits = 1 })
    frame()
    event("on_ogryn_shout", { num_hits = 1 })
    frame()
    event("on_ogryn_shout", { num_hits = 1 })
end), 30)

for _, host in ipairs({ false, true }) do
    build({ host = host })
    eq("a shout without No Pain!: nothing", counted(function ()
        add_buff(Sources.repeat_shout_buff_name)
        event("on_ogryn_shout", { num_hits = 1 })
    end), 0)
    build({ host = host, tiers = SHOUT })

    local REASON = "ogryn_taunt_restore_toughness_over_time"
    local function ticks(n, unit)
        for _ = 1, n do
            Toughness.replenish_percentage(unit or P.unit, 0.001, false, REASON)
        end
    end

    eq("No Pain!'s regeneration: ten ticks", counted(function () ticks(10) end), 1)
    eq("another unit's: nothing", counted(function () ticks(10, P.ally1) end), 0)
    eq("re-simulated ticks: nothing", counted(function () resimulated(function () ticks(10) end) end), 0)
    P.buff.keywords.prevent_toughness_replenish_except_abilities = true
    P.buff.sb.toughness_replenish_modifier = 1.5
    eq("in fire, with stat buffs", counted(function () ticks(10) end), 1.5)
    P.buff.keywords.prevent_toughness_replenish = true
    eq("prevented", counted(function () ticks(10) end), 0)
    P.buff.keywords.prevent_toughness_replenish = nil
    P.buff.sb.toughness_replenish_modifier = 1
    P.components.character_state.state_name = "knocked_down"
    eq("knocked down", counted(function () ticks(10) end), 0)
end

-- A host sees the game's own calls for what is counted from its trigger, and must not count them again.
build({ host = true, tiers = BOTH, rules = STANCE_RULES })
eq("the game's other calls: nothing", counted(function ()
    for _, reason in ipairs({ "talent_toughness_2", "talent_toughness_3", "bull_rush_toughness_talent", "ogryn_taunt_restore_toughness", "ogryn_ranged_stance_shoot", "ogryn_ranged_stance_reload" }) do
        Toughness.replenish_percentage(P.unit, 0.5, false, reason)
    end

    Toughness.replenish_percentage(P.unit, 0.5)
    Toughness.replenish_percentage(P.unit, nil, false, "ogryn_taunt_restore_toughness_over_time")
end), 0)

-- ---------------------------------------------------------------------------- Bullet Bravado
for _, host in ipairs({ false, true }) do
    local machine = host and "hosting" or "client"

    build({ host = host, setup = with_stance })
    eq(machine .. ": Point-Blank Barrage without Bullet Bravado: nothing", counted(function ()
        event("on_shoot", {})
        event("on_reload", {})
    end), 0)
    build({ host = host, rules = STANCE_RULES })
    eq(machine .. ": outside Point-Blank Barrage: nothing", counted(function ()
        event("on_shoot", {})
        event("on_shoot_projectile", {})
        event("on_reload", {})
    end), 0)

    local stance = P.buff:add(F.buff_instance(Sources.stance_buff_name))

    eq(machine .. ": the reload in the moment it starts: 15", counted(function ()
        event("on_reload_start", {})
        event("on_reload", {})
    end), 15)
    eq(machine .. ": four shots: 10", counted(function ()
        for _ = 1, 4 do
            event("on_shoot", {})
        end
    end), 10)
    eq(machine .. ": a fired grenade: 2.5", counted(function () event("on_shoot_projectile", {}) end), 2.5)
    eq(machine .. ": a teammate's shots: nothing", counted(function () event("on_shoot", {}, F.buff_ext()) end), 0)
    eq(machine .. ": re-simulated: nothing", counted(function ()
        resimulated(function ()
            event("on_shoot_projectile", {})
            event("on_reload", {})
        end)
    end), 0)
    P.buff.sb.toughness_replenish_modifier = 2
    eq(machine .. ": with stat buffs: 5 + 30", counted(function ()
        event("on_shoot", {})
        event("on_reload", {})
    end), 35)
    P.buff.sb.toughness_replenish_modifier = 1
    P.buff.keywords.prevent_toughness_replenish_except_abilities = true
    eq(machine .. ": 'except abilities': both", counted(function ()
        event("on_shoot", {})
        event("on_reload", {})
    end), 17.5)
    P.buff.keywords.prevent_toughness_replenish_except_all_combat_abilities = true
    eq(machine .. ": 'except combat abilities': only the reload", counted(function ()
        event("on_shoot", {})
        event("on_reload", {})
    end), 15)
    P.buff.keywords.prevent_toughness_replenish_except_abilities = nil
    P.buff.keywords.prevent_toughness_replenish_except_all_combat_abilities = nil
    P.buff:remove(stance)
    eq(machine .. ": after the stance: nothing", counted(function () event("on_shoot", {}) end), 0)
end

-- ---------------------------------------------------------------------------- Pained Outburst
build({})
eq("client: 50", counted(function () add_buff(Sources.outburst_buff_name) end), 50)
eq("client: a teammate's: nothing", counted(function () add_buff(Sources.outburst_buff_name, F.buff_ext()) end), 0)
eq("client: kept through the once-a-second context", counted(function ()
    add_buff(Sources.outburst_buff_name)
    Pulses.set_context(P.unit, P.buff, P.toughness, P.talent)
end), 50)
eq("client: the knock-down arrives after the buff: nothing", counted(function ()
    add_buff(Sources.outburst_buff_name)
    P.components.character_state.state_name = "knocked_down"
end), 0)
P.components.assisted_state_input.force_assist = true
eq("client: knocked down, being revived by an ability: nothing either", counted(function () add_buff(Sources.outburst_buff_name) end), 0)
P.components.assisted_state_input.force_assist = false
P.components.character_state.state_name = "walking"
eq("client: about to go down: nothing", counted(function ()
    add_buff(Sources.outburst_buff_name)
    P.components.knocked_down_state_input.knock_down = true
end), 0)
P.components.knocked_down_state_input.knock_down = false
P.components.character_state.state_name = "dead"
eq("client: dead: nothing", counted(function () add_buff(Sources.outburst_buff_name) end), 0)
P.components.character_state.state_name = "netted"
P.buff.sb.toughness_replenish_modifier = 1.2
eq("client: netted, with stat buffs: 60", counted(function () add_buff(Sources.outburst_buff_name) end), 60)

--- Pained Outburst's buff arrives, and the fixed step after it takes the lost stack of Feel No Pain off the stat
-- buffs, which are 1.5 x 0.8 until then.
local function outburst_and_lost_stack()
    P.buff.sb.toughness_replenish_modifier = 1.5
    P.buff.sb.toughness_replenish_multiplier = 0.8
    add_buff(Sources.outburst_buff_name)
    P.buff.sb.toughness_replenish_modifier = 1.4
    P.buff.sb.toughness_replenish_multiplier = 0.5
end

eq("client: the stat buffs change before the frame ends: 60", counted(outburst_and_lost_stack), 60)
eq("client: the next one starts from the new ones: 35", counted(function () add_buff(Sources.outburst_buff_name) end), 35)
eq("client: the stat buffs change and he goes down: nothing", counted(function ()
    outburst_and_lost_stack()
    P.components.knocked_down_state_input.knock_down = true
end), 0)
P.components.knocked_down_state_input.knock_down = false
P.toughness.damage = 25
step(3)
eq("client: the stat buffs change, 25 missing: 35 over", counted(function ()
    outburst_and_lost_stack()
    frame()
    P.toughness.damage = 0
end), 35)
P.buff.keywords.prevent_toughness_replenish_except_abilities = true
eq("client: in fire: nothing", counted(function () add_buff(Sources.outburst_buff_name) end), 0)

build({ host = true })
eq("hosting: 50", counted(function () add_buff(Sources.outburst_buff_name) end), 50)
eq("hosting: the stat buffs change right after it: 60", counted(outburst_and_lost_stack), 60)
P.buff.sb.toughness_replenish_modifier = 1
P.buff.sb.toughness_replenish_multiplier = 1
eq("hosting: going down right after it: still 50", counted(function ()
    add_buff(Sources.outburst_buff_name)
    P.components.character_state.state_name = "knocked_down"
end), 50)
eq("hosting: knocked down: nothing", counted(function () add_buff(Sources.outburst_buff_name) end), 0)
P.components.character_state.state_name = "walking"
P.components.knocked_down_state_input.knock_down = true
eq("hosting: about to go down: nothing", counted(function () add_buff(Sources.outburst_buff_name) end), 0)
P.components.knocked_down_state_input.knock_down = false
eq("hosting: a bot's: nothing", counted(function () add_buff(Sources.outburst_buff_name, F.buff_ext()) end), 0)

-- One that waits does not reach the next mission, and neither do the hits of a charge.
build({ tiers = CHARGE })
add_buff(Sources.outburst_buff_name)
charge_start(charge_hit)
mod.on_game_state_changed("exit", "StateGameplay")
build({ tiers = CHARGE })
eq("nothing waits across missions", Stats.overflowed, 0)

-- ---------------------------------------------------------------------------- Steady Grip
build({})
P.components.alternate_fire.is_active = true
eq("bracing without Steady Grip: nothing", counted(function () step(3) end), 0)
build({ tiers = BRACE })
eq("Steady Grip: idle", counted(function () step(3) end), 0)
P.components.alternate_fire.is_active = true

--- Returns what one second at full gives.
local function second()
    local before = Stats.overflowed

    step(4)

    return Stats.overflowed - before
end

eq("bracing: 12.5 a second", second(), 12.5)
P.buff.sb.toughness_replenish_modifier = 2
eq("with stat buffs: 25", second(), 25)
P.buff.sb.toughness_replenish_modifier = 1
eq("the part for the comparison", Pulses.continuous_parts[1].rate, 0.125)
P.buff.keywords.prevent_toughness_replenish_except_abilities = true
eq("in fire: nothing", second(), 0)
eq("and no part", Pulses.continuous_parts[1].rate, 0)
P.buff.keywords.prevent_toughness_replenish_except_abilities = nil
P.components.character_state.state_name = "knocked_down"
eq("knocked down: nothing", second(), 0)
P.components.character_state.state_name = "walking"
P.toughness.damage = 40
step(1)
eq("below full the bar covers it", second(), 0)
P.toughness.damage = 0
step(1)
P.components.alternate_fire.is_active = false
P.components.shooting_status.shooting = true
eq("shooting from the hip: 12.5 a second", second(), 12.5)
P.components.shooting_status.shooting = false
P.components.shooting_status.shooting_end_time = W.t
P.components.inventory.wielded_slot = "slot_grenade_ability"
eq("half a second after the last shot, whatever he holds", second(), 6.25)
eq("and no longer", second(), 0)

-- ---------------------------------------------------------------------------- partly full bar
-- What one action asks for, how it is triggered on each machine, whether a host has restored already when it
-- is seen, and whether a client sees it in its own game, a round trip before the bar moves.
local ACTIONS = {
    {
        name = "heavy sweep", wanted = 15, tiers = BOTH, is_predicted = true,
        run = function () event("on_sweep_finish", { num_hit_units = 1, is_heavy = true }) end
    },
    {
        name = "melee kill", wanted = 5, is_applied = true,
        run = function () report("melee", "died") end
    },
    {
        name = "charge into three", wanted = 30, tiers = CHARGE, is_predicted = true,
        run = function ()
            charge_start()
            charge_hit()
            charge_hit()
            charge_hit()
        end
    },
    {
        name = "reload in the stance", wanted = 15, rules = STANCE_RULES, setup = with_stance, is_predicted = true,
        run = function () event("on_reload", {}) end
    },
    {
        name = "shot in the stance", wanted = 2.5, rules = STANCE_RULES, setup = with_stance, is_predicted = true,
        run = function () event("on_shoot", {}) end
    },
    {
        name = "shout", wanted = 10, tiers = SHOUT,
        run = function () event("on_ogryn_shout", { num_hits = 0 }) end
    },
    {
        name = "first shout", wanted = 10, tiers = SHOUT, client_only = true,
        run = function () add_buff(Sources.repeat_shout_buff_name) end
    },
    {
        name = "Pained Outburst", wanted = 50, is_applied = true,
        run = function () add_buff(Sources.outburst_buff_name) end
    }
}

for _, action in ipairs(ACTIONS) do
    local wanted = action.wanted

    for _, missing in ipairs({ 1, wanted / 2, wanted, wanted + 20 }) do
        local want = math.max(wanted - missing, 0)
        local restored = math.max(missing - wanted, 0)

        for _, host in ipairs({ false, true }) do
            if not (host and action.client_only) then
                local label = (host and "hosting, " or "client, ") .. action.name .. ", " .. missing .. " missing"

                build({ damage = missing, host = host, tiers = action.tiers, rules = action.rules, setup = action.setup })

                local replenished = Stats.replenished
                local got = counted(function ()
                    if host and action.is_applied then
                        P.toughness.damage = restored
                    end

                    action.run()

                    if action.is_predicted and not host then
                        travel()
                    end

                    if not (host and action.is_applied) then
                        frame()
                        P.toughness.damage = restored
                    end
                end)

                eq(label .. ": overflow", got, want)
                eq(label .. ": generated", got + Stats.replenished - replenished, wanted)
            end
        end
    end
end

-- One heavy sweep that kills, with 8 missing: 5 + 15 wanted. The host's bar shows the kill first. A client's own
-- game ends the sweep before the kill is reported, and both rises follow the report.
build({ damage = 8, host = true, tiers = BOTH })
eq("hosting: kill and sweep, 8 missing: 12 over", counted(function ()
    P.toughness.damage = 3
    report("melee", "died")
    event("on_sweep_finish", { num_hit_units = 1, is_heavy = true })
    frame()
    P.toughness.damage = 0
end), 12)

for _, lead in ipairs({ -2, 0, 1 }) do
    build({ damage = 8, tiers = BOTH })
    eq("client: kill and sweep, 8 missing, the report " .. lead .. " frames after the expected bar: 12 over", counted(function ()
        event("on_sweep_finish", { num_hit_units = 1, is_heavy = true })
        travel()

        if lead < 0 then
            report("melee", "died")
            P.toughness.damage = 3
        end

        for _ = 1, math.abs(lead) do
            frame()
        end

        if lead >= 0 then
            report("melee", "died")
            P.toughness.damage = 3
        end

        frame()
        P.toughness.damage = 0
        frame()
    end), 12)
end

-- A client's bar can move before the restore is seen: the rise is the restore's own.
build({ damage = 20 })
eq("client: Pained Outburst's rise comes first: 30 over", counted(function ()
    P.toughness.damage = 0
    add_buff(Sources.outburst_buff_name)
end), 30)

-- What is seen before the game restores cannot have raised the bar already: a rise just before is something
-- else's. A shout on a client can have, and a charge hit when hosting, which is counted one step later.
for _, case in ipairs({
    { "sweep", 15, BOTH, nil, function () event("on_sweep_finish", { num_hit_units = 1, is_heavy = true }) end },
    { "sweep over two", 15, BOTH, nil, function () event("on_sweep_finish", { num_hit_units = 2, is_heavy = true }) end },
    { "reload", 15, nil, STANCE_RULES, function () event("on_reload", {}) end },
    { "shot", 2.5, nil, STANCE_RULES, function () event("on_shoot", {}) end },
    { "tick of No Pain!", 10, SHOUT, nil, function () Toughness.replenish_percentage(P.unit, 0.1, false, "ogryn_taunt_restore_toughness_over_time") end },
    { "shout", 10, SHOUT, nil, function () event("on_ogryn_shout", {}) end, true },
    { "charge hit", 10, CHARGE, nil, function () charge_start(charge_hit) frame() charge_end() end, nil, true }
}) do
    local name, wanted, tiers, rules, run, client_is_late, host_is_late = unpack(case, 1, 7)

    for _, host in ipairs({ false, true }) do
        local is_late

        if host then
            is_late = host_is_late
        else
            is_late = client_is_late
        end

        build({ damage = 2, host = host, tiers = tiers, rules = rules, setup = rules and with_stance })
        eq((host and "hosting, " or "client, ") .. name .. ", a rise of 2 just before it", counted(function ()
            P.toughness.damage = 0
            run()
        end), is_late and wanted - 2 or wanted)
    end
end

-- A client's own game shows an action a round trip before the server restores. A kill reported in between finds the
-- bar as it is, and what he is hit for in between is room for the restore. A context that comes in between changes
-- nothing, and neither does a connection that answers with nonsense.
for _, case in ipairs({ { 0, 0 }, { 0.04, 0.04 }, { 0.08, 0.08 }, { 0.19, 0.19 }, { 0.3, 0.3 }, { -1, 0 } }) do
    local round_trip = case[2]

    Managers.connection = { is_client = function () return true end, host = function () return "server" end }
    Network = {
        ping = function (peer_id)
            check("the server's round trip is asked for", peer_id == "server", peer_id)

            return case[1]
        end
    }

    for _, action in ipairs(ACTIONS) do
        if action.is_predicted then
            for _, damage in ipairs({ action.wanted / 2, action.wanted, action.wanted + 10 }) do
                local label = string.format("client, %s, %d ms, hit for %s before the restore", action.name, case[1] * 1000, damage)

                build({ tiers = action.tiers, rules = action.rules, setup = action.setup })

                local replenished = Stats.replenished
                local got = counted(function ()
                    action.run()
                    frame()
                    report("melee", "died")
                    Pulses.set_context(P.unit, P.buff, P.toughness, P.talent)
                    P.toughness.damage = damage
                    travel(round_trip)
                    P.toughness.damage = math.max(damage - action.wanted, 0)
                end)

                eq(label .. ": overflow", got, 5 + math.max(action.wanted - damage, 0))
                eq(label .. ": replenished", Stats.replenished - replenished, math.min(action.wanted, damage))
            end
        end
    end

    -- Dead, he gets nothing any more.
    build({ tiers = BOTH })
    eq("client: dead before the restore: nothing", counted(function ()
        event("on_sweep_finish", { num_hit_units = 1, is_heavy = true })
        P.components.character_state.state_name = "dead"
        travel(round_trip)
        P.components.character_state.state_name = "walking"
    end), 0)

    Managers.connection = nil
    Network = nil
end

-- What waits stays behind with its mission or its unit.
build({ tiers = BOTH })
event("on_sweep_finish", { num_hit_units = 1, is_heavy = true })
build({ tiers = BOTH })
eq("no sweep waits across missions", Stats.overflowed, 0)
event("on_sweep_finish", { num_hit_units = 1, is_heavy = true })
ALIVE[P.unit] = nil
P = F.make_player(W, "ogryn", { max = 100, tiers = BOTH })
eq("nor across units", counted(function () step(5) end), 0)

-- No Pain!'s regeneration fills the last bit: what fits and what does not.
for _, host in ipairs({ false, true }) do
    build({ damage = 0.35, host = host, tiers = SHOUT })
    eq("regeneration over the cap", counted(function ()
        for _ = 1, 10 do
            Toughness.replenish_percentage(P.unit, 0.001, false, "ogryn_taunt_restore_toughness_over_time")
            P.toughness.damage = math.max(P.toughness.damage - 0.1, 0)
            frame()
        end
    end), 0.65)
end

-- Steady Grip and Coherency together regenerate more than 25 % a second. Such a rise is no restore of a kill's.
do
    local start = Headroom.start
    local limit

    Headroom.start = function (extension, max_regeneration_rate)
        limit = max_regeneration_rate

        return start(extension, max_regeneration_rate)
    end
    build({ damage = 60, tiers = BRACE })
    Headroom.start = start
    check("the limit for regeneration", limit == Sources.max_regeneration_rate and limit > 0.25, limit)
    P.components.alternate_fire.is_active = true

    local before = Stats.overflowed

    for _ = 1, 40 do
        W.t = W.t + 1 / 20
        next_fixed_step()
        P.toughness.damage = math.max(P.toughness.damage - 0.45 * 100 / 20, 4)
        hud:update(1 / 20, W.t)

        if P.toughness.damage <= 4 then
            break
        end
    end

    report("melee", "died")
    frame()
    P.toughness.damage = 0
    step(1)
    eq("a kill right after fast regeneration, 4 missing: 1 over", Stats.overflowed - before - 0.25 * 12.5, 1)
end

-- ---------------------------------------------------------------------------- blessings
local PREFIX = "weapon_trait_bespoke_ogryn_"

local function with_blessing(name, template, options)
    options = options or {}

    build({
        host = options.host,
        damage = options.damage,
        setup = function (player)
            local instance = F.buff_instance(PREFIX .. name, template, options)

            instance._ctx.item_slot_name = options.slot
            player.buff:add(instance, 3)
            player.buff.sb.toughness_replenish_modifier = 1.5
            player.components.inventory.wielded_slot = options.slot or "slot_primary"

            if options.data then
                options.data.shooting_status_component = player.components.shooting_status
            end
        end
    })
end

do
    local count = 0

    for name in pairs(Sources.weapon_toughness_proc_templates) do
        count = count + 1
        check("an Ogryn's blessing: " .. name, name:find("^" .. PREFIX) ~= nil)

        if name:find("toughness_recovery_on_chained_attacks", 1, true) then
            check("counted from the sweeps: " .. name, mod._chained_hits.templates[name] == true)
        end
    end

    check("number of blessings", count == 18, count)

    for name in pairs(Sources.multiple_hits_templates) do
        check("listed: " .. name, Sources.weapon_toughness_proc_templates[name] == true)
    end

    for name in pairs(Sources.continuous_fire_templates) do
        check("listed: " .. name, Sources.weapon_toughness_proc_templates[name] == true)
    end
end

for _, name in ipairs({ "club_p2", "combatblade_p1" }) do
    with_blessing(name .. "_toughness_recovery_on_multiple_hits", { buff_data = { replenish_percentage = 0.5 } }, { override = { buff_data = { replenish_percentage = 0.12 } } })
    eq("Momentum on " .. name .. ": the tier's 12 x 1.5", counted(function () activate(3) end), 18)
end

for _, name in ipairs({ "gauntlet_p1", "heavystubber_p2", "thumper_p2" }) do
    with_blessing(name .. "_toughness_on_elite_kills", { toughness_fixed_percentage = 0.05 }, { override = { toughness_fixed_percentage = 0.2 } })
    eq("Gloryhunter on " .. name .. ": 20 for an Elite, no stat buffs", counted(function ()
        report("ranged", "died", { target = F.enemy({ elite = true }) })
        report("ranged", "died")
    end), 20)
    eq("Gloryhunter on " .. name .. ": its activation counts nothing", counted(function () activate(3) end), 0)
end

with_blessing("gauntlet_p1_toughness_on_crit_kills", { toughness_fixed_percentage = 0.24 })
eq("Reassuringly Accurate: 24 for a critical kill", counted(function ()
    report("ranged", "died", { critical = true })
    report("ranged", "died")
end), 24)

with_blessing("rippergun_p1_toughness_on_close_range_kills", { toughness_fixed_percentage = 0.06 })
W.positions[P.unit] = 0
eq("Born in Blood: 6 for a kill nearby", counted(function ()
    report("ranged", "died", { at = 5 })
    report("ranged", "died", { at = 50 })
end), 6)

for _, name in ipairs({ "heavystubber_p1", "heavystubber_p2", "rippergun_p1" }) do
    with_blessing(name .. "_toughness_on_continuous_fire", { toughness_fixed_percentage = 0.02, continuous_fire_step = 2 }, { data = {}, slot = "slot_secondary" })
    eq("Inspiring Barrage on " .. name .. ": steps 1 and 2", counted(function ()
        for i = 1, 5 do
            P.components.shooting_status.num_shots = i
            event("on_ammo_consumed")
        end
    end), 2 + 4)
end

-- The Kickback and the Thugshot count the shots of a combo; at the highest count every shot restores.
NetworkConstants = { action_combo_count = { max = 7 } }

for _, name in ipairs({ "thumper_p1", "thumper_p3" }) do
    local weapon_action = { combo_count = 0 }

    with_blessing(name .. "_toughness_on_continuous_fire", { toughness_fixed_percentage = 0.02, use_combo = true }, { data = { weapon_action_component = weapon_action }, slot = "slot_secondary" })
    eq("Inspiring Barrage on " .. name .. ": combo 1, 2, 7 and 7", counted(function ()
        for _, combo_count in ipairs({ 1, 2, 7, 7 }) do
            weapon_action.combo_count = combo_count
            event("on_ammo_consumed")
        end
    end), 2 + 4 + 10 + 10)
end

for _, name in ipairs({ "club_p1", "club_p2", "combatblade_p1", "pickaxe_2h_p1", "powermaul_p1", "powermaul_slabshield_p1" }) do
    with_blessing(name .. "_toughness_recovery_on_chained_attacks", { toughness_fixed_percentage = 0.05 }, { host = true, slot = "slot_primary" })
    eq("Confident Strike on " .. name .. ": from the second chained hit, not from its activations", counted(function ()
        for combo_count = 0, 2 do
            event("on_sweep_finish", { num_hit_units = 1, combo_count = combo_count })
            activate(3)
        end
    end), 10)
end

for _, name in ipairs({ "hammer_2h_p1", "pickaxe_2h_p1" }) do
    for _, host in ipairs({ false, true }) do
        with_blessing(name .. "_toughness_on_hit_based_on_charge_time", { toughness_fixed_percentage = 0.08 }, { host = host, damage = 10, slot = "slot_primary" })
        eq((host and "hosting" or "client") .. ": Slow and Steady on " .. name .. ": two steps, 10 missing: 6 over", counted(function ()
            event("on_windup_trigger", {})
            event("on_windup_trigger", {})
            event("on_sweep_start", {})
            hit(F.enemy({}), "melee", "blunt", 1)
            activate(3)

            -- The game restores one step after the hit, when hosting before the end of the sweep.
            if host then
                frame()
                P.toughness.damage = 0
                frame()
            end

            event("on_sweep_finish", { num_hit_units = 1, combo_count = 0 })

            if not host then
                travel()
                frame()
                P.toughness.damage = 0
            end
        end), 6)
    end

    -- A client can find the enemy only while re-simulating. No event tells of such a hit, so it counts at the end of
    -- the sweep, and the bar may show its restore before that or after.
    for _, is_shown in ipairs({ false, true }) do
        with_blessing(name .. "_toughness_on_hit_based_on_charge_time", { toughness_fixed_percentage = 0.08 }, { damage = 10, slot = "slot_primary" })
        eq("client: Slow and Steady on " .. name .. ", a hit only re-simulated, the bar " .. (is_shown and "before" or "after") .. " the end: 6 over", counted(function ()
            event("on_windup_trigger", {})
            event("on_windup_trigger", {})
            event("on_sweep_start", {})
            resimulated(function () hit(F.enemy({}), "melee", "blunt", 1) end)

            if is_shown then
                P.toughness.damage = 0
                frame()
            end

            event("on_sweep_finish", { num_hit_units = 1, combo_count = 0 })
            frame()
            P.toughness.damage = 0
        end), 6)
    end
end

-- What the blessings return comes before the restore, or possibly after it when they say so.
do
    local Blessings = mod._blessings
    local on_event = Blessings.on_event

    for _, is_late in ipairs({ false, true }) do
        build({ damage = 10, host = true })
        Blessings.on_event = function (_, name)
            if name == "on_windup_trigger" then
                return 0.15, is_late or nil
            end
        end
        eq("a blessing seen " .. (is_late and "late: the rise is its own" or "early: the rise is something else's"), counted(function ()
            P.toughness.damage = 0
            event("on_windup_trigger", {})
        end), is_late and 5 or 15)
        Blessings.on_event = on_event
    end
end

-- ---------------------------------------------------------------------------- labels of the comparison
do
    local truth = mod._debug_truth

    if truth then
        local record_mod = truth.record_mod
        local labels = {}

        truth.record_mod = function (label)
            labels[label] = true
        end
        build({
            tiers = { [Sources.single_hit_buff_name] = 1, [Sources.multiple_hits_buff_name] = 1, [Sources.charge_buff_name] = 1, [Sources.shout_buff_name] = 1, [Sources.brace_buff_name] = 1 },
            rules = STANCE_RULES,
            setup = with_stance
        })
        P.components.alternate_fire.is_active = true
        report("melee", "died")
        event("on_sweep_finish", { num_hit_units = 1 })
        event("on_sweep_finish", { num_hit_units = 2 })
        event("on_shoot", {})
        event("on_reload", {})
        event("on_ogryn_shout", {})
        Toughness.replenish_percentage(P.unit, 0.001, false, "ogryn_taunt_restore_toughness_over_time")
        add_buff(Sources.outburst_buff_name)
        charge_start(charge_hit)
        frame()
        charge_end()
        step(1)
        truth.record_mod = record_mod

        local expected = {
            "melee_kill",
            "talent_toughness_2:ogryn_heavy_hits_toughness",
            "talent_toughness_2:ogryn_carapace_armor_explosion_on_zero_stacks_effect",
            "talent_toughness_3",
            "bull_rush_toughness_talent",
            "ogryn_taunt_restore_toughness",
            "ogryn_taunt_restore_toughness_over_time",
            "ogryn_ranged_stance_shoot",
            "ogryn_ranged_stance_reload",
            "<nil>:ogryn_regen_toughness_on_braced"
        }

        for i = 1, #expected do
            check("label " .. expected[i], labels[expected[i]] == true)

            labels[expected[i]] = nil
        end

        check("no other labels", next(labels) == nil, next(labels))
    end
end

-- ---------------------------------------------------------------------------- disabled, other class, garbage
build({ tiers = BOTH })
add_buff(Sources.outburst_buff_name)
Pulses.disable()
check("disabled: nothing waits", Pulses.pending_outburst_fraction == 0)
event("on_sweep_finish", { num_hit_units = 1, is_heavy = true })
Pulses.on_proc_event(P.buff, "on_sweep_finish", { num_hit_units = 1, is_heavy = true })
Pulses.on_buff_added(P.buff, F.buff_instance(Sources.outburst_buff_name))
Pulses.on_attack_result(PLAIN, F.enemy({}), P.unit, nil, nil, false, 10, "died", "melee", 1, false)
Pulses.on_replenish_percentage(P.unit, 0.5, false, "ogryn_taunt_restore_toughness_over_time")
Pulses.on_proc_active(P.buff, 1)
Pulses.update()
check("disabled: nothing counted, nothing kept", Pulses.pending_excess == 0 and Pulses.unit == nil and Pulses.active_continuous_fraction() == 0)

-- Nothing is allocated for the events that come most often, nor per frame.
build({ tiers = { [Sources.single_hit_buff_name] = 1, [Sources.multiple_hits_buff_name] = 1, [Sources.charge_buff_name] = 1, [Sources.shout_buff_name] = 1, [Sources.brace_buff_name] = 1 }, rules = STANCE_RULES, setup = with_stance })
P.components.lunge_character_state.is_lunging = true

do
    local target = F.enemy({})
    local charge_params = { attack_type = "melee", damage_type = "ogryn_lunge", attacked_unit = target, target_index = 0 }
    local sweep_params = { num_hit_units = 1, is_heavy = true }

    local function work(n)
        for _ = 1, n do
            Pulses.on_proc_event(P.buff, "on_lunge_start", sweep_params)
            Pulses.on_proc_event(P.buff, "on_hit", charge_params)
            Pulses.on_proc_event(P.buff, "on_sweep_finish", sweep_params)
            Pulses.on_proc_event(P.buff, "on_shoot", sweep_params)
            Pulses.on_replenish_percentage(P.unit, 0.001, false, "ogryn_taunt_restore_toughness_over_time")
            Pulses.active_continuous_fraction()
            Pulses.update()
        end
    end

    -- Enough to count each source once: the comparison makes an entry for it.
    work(100)
    collectgarbage()
    collectgarbage("stop")

    local before = collectgarbage("count")

    work(1000)

    local growth = collectgarbage("count") - before

    collectgarbage("restart")
    check("no garbage", growth < 1, growth .. " KB")
end

-- ---------------------------------------------------------------------------- against the game's own code
local SOURCE

do
    local given = os.getenv("DARKTIDE_SOURCE")

    for _, place in ipairs(given and { given, root .. "/" .. given } or { root .. "/../Darktide-Source-Code", root .. "/../../../../Darktide-Source-Code" }) do
        local file = io.open(place .. "/scripts/settings/buff/archetype_buff_templates/ogryn_buff_templates.lua", "rb")

        if file then
            file:close()
            SOURCE = place

            break
        end
    end
end

--- Runs the game's Ogryn buff templates as a host's or a client's machine does: what is queued in one fixed step
-- reaches the buffs in the next, before the character moves. Everything but the templates' functions and the
-- settings is a stand-in. Every restore they ask for goes through the hooked `Toughness.replenish_percentage`,
-- as in the game.
local function compare_with_game()
    -- Any game module or engine table without a part in the restores.
    local anything_mt = {}
    local function anything() return setmetatable({}, anything_mt) end
    local function same(a) return a end

    anything_mt.__index = function (t, k) local v = anything() rawset(t, k, v) return v end
    anything_mt.__call = anything
    anything_mt.__add, anything_mt.__sub, anything_mt.__mul, anything_mt.__div, anything_mt.__unm = same, same, same, same, same

    local wanted = 0
    local G = setmetatable({}, { __index = _G })
    local real = {}
    local loaded = {
        ["scripts/utilities/fixed_frame"] = { get_latest_fixed_time = function () return fixed_t end },
        ["scripts/extension_systems/ability/utilities/shout_ability"] = { execute = function () return 3 end },
        ["scripts/utilities/toughness/toughness"] = {
            replenish_percentage = function (unit, fraction, ignore_stat_buffs, reason)
                local modifier = ignore_stat_buffs and 1 or P.buff.sb.toughness_replenish_modifier

                if P.buff._is_server then
                    wanted = wanted + fraction * P.toughness.max * modifier
                end

                return Toughness.replenish_percentage(unit, fraction, ignore_stat_buffs, reason)
            end
        }
    }

    for path in ([[
        foundation/utilities/table foundation/utilities/math settings/buff/buff_settings settings/ability/special_rules_settings
        settings/talent/talent_settings settings/talent/talent_settings_shared settings/talent/talent_settings_ogryn
        settings/damage/attack_settings settings/damage/damage_settings settings/toughness/toughness_settings
        utilities/attack/player_unit_status settings/buff/archetype_buff_templates/ogryn_buff_templates
    ]]):gmatch("%S+") do
        real["scripts/" .. path] = true
    end

    for _, name in ipairs({ "Vector3", "Quaternion", "World", "Log", "Wwise", "Script", "GameParameters", "EngineOptimized" }) do
        G[name] = anything()
    end

    G.Unit = anything()
    G.HEALTH_ALIVE = setmetatable({}, { __index = function () return true end })
    G.settings = function (_, values) return values end
    G.require = function (path)
        if path:find("^table%.") then
            return lua_require(path)
        end

        if loaded[path] == nil then
            local file = real[path] and io.open(SOURCE .. "/" .. path .. ".lua", "rb")

            if file then
                local text = file:read("*a"):gsub("^\239\187\191", "")

                file:close()

                loaded[path] = setfenv(assert(loadstring(text, "@" .. path .. ".lua")), G)() or true
            else
                loaded[path] = anything()
            end
        end

        return loaded[path]
    end

    G.require("scripts/foundation/utilities/table")
    G.require("scripts/foundation/utilities/math")

    -- The game names one stat buff per enemy from its breeds, which are not loaded here.
    setmetatable(G.require("scripts/settings/buff/buff_settings").stat_buffs, { __index = function (_, name) return name end })

    local templates = G.require("scripts/settings/buff/archetype_buff_templates/ogryn_buff_templates")
    local buffs, queue = {}, {}
    local controls = {}

    --- Adds one of the game's buffs, on a client only what the server would sync or the client predict.
    function controls.add(name)
        local template = assert(templates[name], name)
        local context = { unit = P.unit, is_server = P.buff._is_server or false, buff_extension = P.buff, template = template, stack_count = 1 }
        local buff = { name = name, template = template, data = {}, context = context }

        template.name = name

        if template.start_func then
            template.start_func(buff.data, context)
        end

        buffs[#buffs + 1] = buff
        P.buff:add(F.buff_instance(name))
        add_buff(name)

        return buff
    end

    function controls.remove(buff)
        for i = #buffs, 1, -1 do
            if buffs[i] == buff then
                table.remove(buffs, i)
            end
        end

        if buff.template.stop_func then
            buff.template.stop_func(buff.data, buff.context)
        end
    end

    --- One fixed step: the buffs update, then see what the last step queued, then `act` moves the character.
    function controls.step(act)
        next_fixed_step()
        W.t = W.t + FIXED_STEP

        for i = 1, #buffs do
            local buff = buffs[i]

            if buff.template.update_func then
                buff.template.update_func(buff.data, buff.context, FIXED_STEP, fixed_t)
            end
        end

        local events = queue

        queue = {}

        for i = 1, #events do
            for j = 1, P.buff._is_server and #buffs or 0 do
                local buff, name, params = buffs[j], events[i][1], events[i][2]
                local template = buff.template
                local proc_func = template.specific_proc_func and template.specific_proc_func[name] or template.proc_func

                if template.class_name == "proc_buff" and template.proc_events[name] and proc_func and (not template.check_proc_func or template.check_proc_func(params, buff.data, buff.context, fixed_t)) then
                    proc_func(params, buff.data, buff.context, fixed_t)
                end
            end
        end

        if act then
            act()
        end
    end

    -- What the unit's extension queues goes to both sides.
    local hooked_add_proc_event = CLASS.PlayerUnitBuffExtension.add_proc_event

    CLASS.PlayerUnitBuffExtension.add_proc_event = function (self, name, params)
        if self == P.buff then
            queue[#queue + 1] = { name, params }
        end

        return hooked_add_proc_event(self, name, params)
    end

    --- Builds the Ogryn with the game's own talent buffs on him.
    function controls.build(options)
        buffs, queue = {}, {}

        build(options)

        local ext = P.buff

        function ext:request_proc_event_param_table() return {} end
        function ext:add_proc_event(name, params) return CLASS.PlayerUnitBuffExtension.add_proc_event(self, name, params) end
        function ext:add_internally_controlled_buff(name)
            -- Only the server adds a buff the client does not predict. The rest of the stance restores nothing.
            if self._is_server and name:find("toughness", 1, true) then
                controls.add(name)
            end
        end
        function ext:add_internally_controlled_buff_with_stacks(name, num_stacks)
            if self._is_server then
                controls.add(name).context.stack_count = num_stacks
            end
        end

        P.unit.ext.fx_system = anything()
        P.components.first_person = { rotation = 0 }
        P.components.locomotion = anything()

        for _, name in ipairs(options.buffs or {}) do
            controls.add(name)
        end

        step(1)
        wanted = 0
    end

    --- Returns what the game's functions have asked for since the last comparison.
    function controls.wanted()
        return wanted
    end

    --- Checks that game and mod get the same sum for what `fn` does.
    function controls.compare(name, fn, expected)
        local before = Stats.overflowed

        wanted = 0
        fn()

        for _ = 1, 3 do
            controls.step()
        end

        step(1)

        local got = Stats.overflowed - before

        eq("game, " .. name, wanted, expected)
        check("mod, " .. name, math.abs(got - wanted) < 1e-6, tostring(got) .. ", game " .. tostring(wanted))
    end

    return controls
end

if SOURCE then
    local game = compare_with_game()

    game.build({ host = true, tiers = BOTH, buffs = { Sources.single_hit_buff_name, Sources.multiple_hits_buff_name } })
    P.buff.sb.toughness_replenish_modifier = 1.2

    for _, case in ipairs({ { 0, true, 0 }, { 1, true, 18 }, { 1, false, 6 }, { 2, true, 18 }, { 6, false, 6 } }) do
        game.compare("sweep over " .. case[1] .. (case[2] and ", heavy" or ", light"), function ()
            event("on_sweep_finish", { num_hit_units = case[1], is_heavy = case[2] })
        end, case[3])
    end

    game.build({ host = true, tiers = CHARGE, buffs = { Sources.charge_buff_name } })
    game.compare("charge: two hits, one step later one, then two in its last step", function ()
        game.step(function () charge_start() end)
        game.step(function () charge_hit() charge_hit() end)
        game.step(charge_hit)
        game.step()
        game.step(function () charge_hit() charge_hit() charge_end() charge_hit() end)
    end, 30)
    game.compare("charge: the last hit one step before the end", function ()
        game.step(function () charge_start() end)
        game.step(charge_hit)
        game.step(charge_end)
    end, 10)
    game.compare("charge: other damage", function ()
        game.step(function () charge_start() end)
        game.step(function () hit(F.enemy({}), "melee", "blunt", 1) hit(F.enemy({}), "melee", nil, 1) end)
        game.step(charge_end)
    end, 0)

    -- Loyal Protector: three enemies near give 1.5 a second for as long as the buff is there.
    game.build({ host = true, tiers = SHOUT, buffs = { Sources.shout_buff_name } })
    game.compare("the shout and its two repeats, without the regeneration", function ()
        local repeat_shout

        P.buff.add_internally_controlled_buff_with_stacks = function () end
        game.step(function ()
            repeat_shout = game.add(Sources.repeat_shout_buff_name)
            event("on_ogryn_shout", { num_hits = 3 })
        end)

        for _ = 1, 375 do
            game.step()
        end

        game.step(function () game.remove(repeat_shout) end)
    end, 30)
    game.build({ host = true, tiers = SHOUT, buffs = { Sources.shout_buff_name } })
    game.compare("one shout with its regeneration", function ()
        game.step(function () event("on_ogryn_shout", { num_hits = 3 }) end)

        for _ = 1, 100 do
            game.step()
        end
    end, 10 + 0.5 * 3 * FIXED_STEP * 102)

    game.build({ tiers = SHOUT })

    do
        local before = Stats.overflowed
        local repeat_shout = game.add(Sources.repeat_shout_buff_name)

        for _ = 1, 375 do
            game.step()
        end

        game.remove(repeat_shout)
        step(1)
        eq("client: the synced buff brings all three shouts", Stats.overflowed - before, 30)
        game.add("ogryn_taunt_restore_toughness_over_time").context.stack_count = 20
        before = Stats.overflowed

        for _ = 1, 100 do
            game.step()
        end

        step(1)
        eq("client: the synced regeneration at 20 stacks", Stats.overflowed - before, 10 * FIXED_STEP * 100)
    end

    game.build({ host = true, rules = STANCE_RULES })
    game.compare("Point-Blank Barrage: its reload, three shots, a grenade", function ()
        game.step(function ()
            game.add(Sources.stance_buff_name)
            event("on_reload_start", {})
            event("on_reload", {})
        end)
        game.step(function () event("on_shoot", {}) end)
        game.step(function () event("on_shoot", {}) event("on_shoot", {}) end)
        game.step(function () event("on_shoot_projectile", {}) end)
    end, 15 + 4 * 2.5)

    game.build({ host = true })
    game.compare("Pained Outburst", function () game.step(function () game.add(Sources.outburst_buff_name) end) end, 50)
    P.components.knocked_down_state_input.knock_down = true
    game.compare("Pained Outburst, about to go down", function () game.step(function () game.add(Sources.outburst_buff_name) end) end, 0)
    P.components.knocked_down_state_input.knock_down = false
    P.components.character_state.state_name = "knocked_down"
    game.compare("Pained Outburst, knocked down", function () game.step(function () game.add(Sources.outburst_buff_name) end) end, 0)

    game.build({ host = true, tiers = BRACE, buffs = { Sources.brace_buff_name } })
    P.components.alternate_fire.is_active = true

    do
        local before = Stats.overflowed

        for _ = 1, 60 do
            game.step()
        end

        for _ = 1, 4 do
            hud:update(0.25, W.t)
        end

        eq("game, Steady Grip, a second", game.wanted() / (60 * FIXED_STEP), 12.5)
        eq("mod, Steady Grip, a second", Stats.overflowed - before, 12.5)
    end
else
    print("comparison with the game's own code skipped: no game source (set DARKTIDE_SOURCE)")
end

check("no warnings at end", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
