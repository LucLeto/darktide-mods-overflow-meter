-- Checks the Arbitrator (`adamant`) source and pulse modules through the whole mod: every single restore at
-- full, partly full and below full, as host and as client, the at-full regeneration, the drone share, the
-- estimate for Force of Will, refused restores, re-simulation, events of other units, and class switches.
-- Usage: luajit -joff adamant.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1] or (here .. "/../..")
local W = dofile(here .. "/env.lua")(root)
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local Stats = mod._stats
local Sources = mod._sources_adamant
local Pulses = mod._pulses_adamant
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
-- Whoever exists lives, unless a test says otherwise.
HEALTH_ALIVE = setmetatable({}, { __index = function (_, unit) return ALIVE[unit] end })

local P, hud

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

--- One short frame without a sample.
local function frame()
    W.t = W.t + 1 / 52
    hud:_track_bar_gain()
end

--- Ends the frame of a client's own action and runs those of 1/52 s until the server's bar comes back with it.
-- number: damage missing Toughness that bar shows
-- ?number: round_trip seconds; without a connection the mod takes 0.08
local function travel(damage, round_trip)
    local frames = math.floor((round_trip or 0.08) * 52 + 0.5) + 4

    hud:update(0, W.t)

    for i = 1, frames do
        if i == frames then
            P.toughness.damage = damage
        end

        W.t = W.t + 1 / 52
        hud:update(1 / 52, W.t)
    end
end

local ALL_TIERS = {
    [Sources.charge_buff_name] = 1,
    [Sources.elite_kill_buff_name] = 1,
    [Sources.close_kill_buff_name] = 1,
    [Sources.stagger_buff_name] = 1,
    [Sources.shield_plates_buff_name] = 1,
    [Sources.companion_buff_name] = 1,
    [Sources.canine_morale_buff_name] = 1
}
local ALL_RULES = {
    [Sources.terminal_decree_rule] = true,
    [Sources.forceful_rule] = true
}

--- Starts a mission as an Arbitrator with 100 maximum Toughness, so percent and points are the same.
local function build(tiers, rules, options)
    options = options or {}
    P = F.make_player(W, "adamant", { max = 100, damage = options.damage or 0, tiers = tiers, rules = rules })
    P.components.inventory = { wielded_slot = "slot_primary" }
    P.buff._is_server = options.host or nil
    P.action = {}
    P.unit.ext.weapon_system = { running_action_settings = function () return P.action end }
    W.positions = { [P.unit] = 0 }
    W.stagger_result = nil
    Managers.state.game_session = { is_server = function () return options.host or false end }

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

--- Lets every memory of earlier restores run out.
local function settle()
    step(6)
end

local PLAIN = { name = "plain" }
local CHARGE = { name = "adamant_charge_impact" }

local function enemy(tags, breed)
    local unit = F.enemy({})

    breed = breed or {}
    breed.breed_type = breed.breed_type or "minion"
    breed.tags = tags or {}
    unit.ext.unit_data_system._breed = breed
    unit.ext.buff_system = F.buff_ext()

    return unit
end

local function report(attack_type, result, options)
    options = options or {}

    local target = not options.no_target and (options.target or enemy(options.tags)) or nil

    CLASS.AttackReportManager.add_attack_result({}, options.profile or PLAIN, target, options.attacker or P.unit, nil, options.at, options.weakspot or false, 10, result, attack_type, 1, false)
end

local function event(name, params, buff)
    CLASS.PlayerUnitBuffExtension.add_proc_event(buff or P.buff, name, params or {})
end

local function buff_added(name, options)
    options = options or {}
    event(options.renewed and "on_max_stack_refresh_buff" or "on_buff_added", { template_name = name, unit = options.unit or P.unit }, options.buff)
end

--- The server renewed a buff that was still running: the host queues an event, a client gets its new start time.
local function buff_renewed(name, options)
    options = options or {}

    if Pulses.is_host then
        options.renewed = true

        return buff_added(name, options)
    end

    local buff = options.buff or P.buff

    buff._buffs_by_index[7] = F.buff_instance(name)
    CLASS.PlayerUnitBuffExtension._set_start_time_from_rpc(buff, options.index or 7, W.t)
    buff._buffs_by_index[7] = nil
end

local function replenish(fraction, reason, unit)
    W.Toughness.replenish_percentage(unit or P.unit, fraction, false, reason)
end

local function sound(name, unit)
    CLASS.PlayerUnitFxExtension.trigger_exclusive_wwise_event({ _unit = unit or P.unit }, name or Sources.perfect_block_sound_event)
end

local function hit(options)
    options = options or {}
    event("on_hit", {
        attack_type = options.attack_type or "melee",
        attacked_unit = options.target or enemy({}, options.breed),
        breed_name = "some_breed",
        damage_profile = options.profile or PLAIN,
        target_number = options.target_number,
        target_index = options.target_index or 1,
        hit_weakspot = options.weakspot or false,
        hit_zone_name = options.zone,
        is_critical_strike = options.crit or false,
        charge_level = options.charge_level,
        stagger_result = options.result
    })
end

local STANCE = Sources.stance_buff_name
local EXECUTION = Sources.execution_order_kill_buff_name
local ELITE_EFFECT = Sources.elite_kill_regen_buff_name
local MELEE_STAT, RANGED_STAT = Sources.terminal_decree_melee_buff_name, Sources.terminal_decree_ranged_buff_name
local MELEE_STACKS, RANGED_STACKS = Sources.terminal_decree_melee_stack_buff_name, Sources.terminal_decree_ranged_stack_buff_name

-- ---------------------------------------------------------------------------- registration and settings
check("no warnings at load", #W.warnings == 0, table.concat(W.warnings, "; "))
check("registered", mod._sources_by_archetype.adamant == Sources and mod._pulses_by_archetype.adamant == Pulses)
check("shares nothing", Sources.share_fraction == 0 and next(Sources.adapters) == nil and Sources.available_max_fraction({}) == 0)
check("Born Leader's model", Sources.continuous_when_full == false and Sources.has_inactive_state == false)

do
    local blessings, continuous = 0, 0

    for name in pairs(Sources.weapon_toughness_proc_templates) do
        blessings = blessings + 1
        check("the Zealot knows " .. name, mod._sources_zealot.weapon_toughness_proc_templates[name] == true)
    end

    for name in pairs(Sources.continuous_fire_templates) do
        continuous = continuous + 1
        check("a blessing: " .. name, Sources.weapon_toughness_proc_templates[name] == true)
    end

    check("eleven blessings, four of continuous fire, none of multiple hits", blessings == 11 and continuous == 4 and next(Sources.multiple_hits_templates) == nil, blessings .. " " .. continuous)

    local expected = {
        "adamant_forceful_stacks", "adamant_elite_special_kills_replenish_toughness", "adamant_toughness_on_elite_kill_effect",
        "adamant_close_kills_restore_toughness", "adamant_staggers_replenish_toughness", "adamant_shield_plates",
        "adamant_shield_plates_buff", "adamant_terminus_warrant"
    }
    local count = 0

    for _ in pairs(Sources.nil_reason_templates) do
        count = count + 1
    end

    for _, name in ipairs(expected) do
        check("restores without a reason: " .. name, Sources.nil_reason_templates[name] == true)
    end

    check("and no other", count == #expected, count)
end

-- The numbers come from the game's settings: other values there change the sources.
do
    local talent_settings = W.modules["scripts/settings/talent/talent_settings"]
    local templates = W.modules["scripts/settings/toughness/archetype_toughness_templates"]
    local saved_settings, saved_template = talent_settings.adamant, templates.adamant

    talent_settings.adamant = {
        combat_ability = { charge = { toughness = 0.3, toughness_max = 0.9 } },
        blitz_ability = { drone = { toughness = 0.06, toughness_improved = 0.08 } },
        execution_order = { toughness = 0.16 },
        terminus_warrant = { toughness_replenish = 0.02, max_stacks = 30 },
        forceful = { toughness = 0.006, stacks = 12 },
        elite_special_kills_replenish_toughness = { instant_toughness = 0.11, toughness = 0.03 },
        close_kills_restore_toughness = { toughness = 0.07 },
        staggers_replenish_toughness = { toughness = 0.08 },
        shield_plates = { toughness = 0.2, duration = 4, perfect_toughness = 0.12, icd = 2 },
        stamina_spent_replenish_toughness = { toughness = 0.2, duration = 4 },
        toughness_regen_near_companion = { toughness_percentage_per_second = 0.04 },
        pinning_dog_kills_buff_allies = { toughness = 0.3, duration = 5 }
    }
    templates.adamant = { recovery_percentages = { melee_kill = 0.06 } }

    local s = mod:io_dofile("OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_sources_adamant")
    local read = {
        s.charge_hit_fraction, 0.3, s.charge_max_fraction, 0.9, s.drone_rate, 0.06, s.drone_improved_rate, 0.08, s.execution_order_fraction, 0.16,
        s.terminal_decree_fraction_per_stack, 0.02, s.terminal_decree_max_stacks, 30, s.forceful_rate_per_stack, 0.006, s.forceful_max_stacks, 12,
        s.elite_kill_fraction, 0.11, s.elite_kill_rate, 0.03, s.close_kill_fraction, 0.07, s.stagger_fraction, 0.08, s.block_rate, 0.05,
        s.perfect_block_fraction, 0.12, s.perfect_block_cooldown, 2, s.companion_rate, 0.04, s.melee_kill_base_fraction, 0.06,
        s.max_regeneration_rate, 0.06 + 0.08 + 0.072 + 0.09 + 0.05 + 0.05 + 0.04 + 0.06
    }

    for i = 1, #read, 2 do
        eq("settings value " .. (i + 1) / 2, read[i], read[i + 1])
    end

    talent_settings.adamant = saved_settings
    templates.adamant = saved_template
end

-- ---------------------------------------------------------------------------- the class
build(ALL_TIERS, ALL_RULES)
check("supported, statistics only", hud._supported == true and hud._sharing == false and Stats.has_share_metrics == false)
check("active pulses", mod._active_pulses == Pulses and Pulses.enabled and Pulses.is_host == false)
check("meter hidden", hud._widgets_by_name.meter.content.visible == false)

--- Every restore that comes at once, with what it gives at full, whether fire or gas lets it through, and whether a
-- client sees it in its own game, a round trip before the bar moves. The setup runs before the mission starts.
local RESTORES = {
    { name = "melee kill", points = 5, fire = false, run = function () report("melee", "died") end },
    { name = "Castigator's Stance", points = 100, fire = true, run = function () buff_added(STANCE) end },
    { name = "Execution Order", points = 15, fire = false, run = function () buff_added(EXECUTION) end },
    { name = "Execution Order, buff still up", points = 15, fire = false, run = function () buff_renewed(EXECUTION) end },
    { name = "Target Neutralised", points = 10, fire = false, run = function () buff_added(ELITE_EFFECT) end },
    { name = "Terminal Decree, melee", points = 12, fire = false, run = function () P.buff.stacks[MELEE_STACKS] = 12 buff_added(MELEE_STAT) P.buff.stacks[MELEE_STACKS] = nil end },
    { name = "Terminal Decree, ranged", points = 20, fire = false, run = function () P.buff.stacks[RANGED_STACKS] = 20 buff_added(RANGED_STAT) P.buff.stacks[RANGED_STACKS] = nil end },
    { name = "Up Close", points = 5, fire = false, run = function () report("ranged", "died", { at = 5 }) end },
    { name = "Commendation from Condemnation", points = 20, fire = true, run = function () report("melee", "damaged", { profile = CHARGE, tags = { elite = true } }) end },
    { name = "Force of Will", points = 7.5, fire = false, is_predicted = true, run = function () W.stagger_result = "light" hit({ result = "stagger" }) end },
    { name = "Perfect Block", points = 10, fire = false, run = function () sound() end },
    { name = "Walk It Off", points = 2, fire = false, run = function () replenish(0.02, "stamina_spent_replenish_toughness") end },
    { name = "Canine Morale", points = 2, fire = false, run = function () replenish(0.02, "pinning_dog_kills_buff_allies") end },
    { name = "own Nuncio-Aquila", points = 2, fire = true, run = function () replenish(0.02, "adamant_buff_drone") end }
}

local function own_drone(name)
    local drone = F.buff_instance(name or Sources.drone_buff_name)

    drone._ctx.player = W.player
    drone._ctx.owner_player = W.player

    return drone
end

local function add_own_drone(player)
    player.buff:add(own_drone())
end

for _, host in ipairs({ false, true }) do
    local side = host and "host" or "client"

    for _, restore in ipairs(RESTORES) do
        local name = side .. ", " .. restore.name
        local points = restore.points

        -- At full everything overflows; below full nothing; partly full the rest.
        build(ALL_TIERS, ALL_RULES, { host = host, setup = add_own_drone })
        eq(name .. ", full", counted(restore.run), points)
        settle()
        P.toughness.damage = points * 0.4
        settle()
        eq(name .. ", partly full, the restore before the bar", counted(function ()
            restore.run()

            if restore.is_predicted and not host then
                travel(0)
            end

            P.toughness.damage = 0
        end), points * 0.6)
        eq(name .. ", nothing left over for the next", counted(function ()
            settle()
            restore.run()
        end), points)
        P.toughness.damage = 100
        settle()
        eq(name .. ", below full", counted(function ()
            restore.run()
            P.toughness.damage = 100 - points
        end), 0)

        -- The Toughness stat buffs scale every one but the stance.
        build(ALL_TIERS, ALL_RULES, { host = host, setup = add_own_drone })
        P.buff.sb.toughness_replenish_modifier = 1.2
        P.buff.sb.toughness_replenish_multiplier = 0.5
        eq(name .. ", stat buffs", counted(restore.run), restore.name == "Castigator's Stance" and 100 or points * 0.6)

        -- Refused restores.
        for _, state in ipairs({
            { "fire or gas", function () P.buff.keywords.prevent_toughness_replenish_except_abilities = true end, restore.fire },
            { "except combat abilities", function () P.buff.keywords.prevent_toughness_replenish_except_all_combat_abilities = true end, restore.fire },
            { "prevented", function () P.buff.keywords.prevent_toughness_replenish = true end, false },
            { "knocked down", function () P.components.character_state.state_name = "knocked_down" end, false },
            { "dead", function () P.components.character_state.state_name = "dead" end, false }
        }) do
            build(ALL_TIERS, ALL_RULES, { host = host, setup = add_own_drone })
            state[2]()
            eq(name .. ", " .. state[1], counted(restore.run), state[3] and points or 0)
        end
    end
end

-- A client learns of most restores from the server, when the bar may already show them. His own hits and the
-- replenish calls come before the bar on every machine, and when hosting everything but the kills does.
local EARLY_ON_CLIENT = {
    ["Force of Will"] = true,
    ["Walk It Off"] = true,
    ["Canine Morale"] = true,
    ["own Nuncio-Aquila"] = true
}
local LATE_ON_HOST = {
    ["melee kill"] = true,
    ["Up Close"] = true
}

for _, host in ipairs({ false, true }) do
    local side = host and "host" or "client"

    for _, restore in ipairs(RESTORES) do
        local early = host and not LATE_ON_HOST[restore.name] or not host and EARLY_ON_CLIENT[restore.name]

        build(ALL_TIERS, ALL_RULES, { host = host, damage = restore.points * 0.4, setup = add_own_drone })
        settle()

        -- An early one finds the bar full from something else; a late one takes the rise for its own.
        eq(side .. ", " .. restore.name .. ", after the bar rose", counted(function ()
            P.toughness.damage = 0
            frame()
            restore.run()
        end), early and restore.points or restore.points * 0.6)
    end
end

-- A client's own game shows his hits, sweeps and shots a round trip before the server restores. A kill reported in
-- between finds the bar as it is, and what he is hit for in between is room for the restore.
do
    local PREFIX = "weapon_trait_bespoke_"

    local function with_blessing(name, template, data)
        return function (player)
            local instance = F.buff_instance(PREFIX .. name, template, { data = data })

            instance._ctx.item_slot_name = "slot_primary"
            player.buff:add(instance)
        end
    end

    local shots = { num_shots = 0 }
    local chained = with_blessing("powermaul_p2_toughness_recovery_on_chained_attacks", { toughness_fixed_percentage = 0.08 })
    local barrage = with_blessing("bolter_p1_toughness_on_continuous_fire", { toughness_fixed_percentage = 0.04, continuous_fire_step = 2 }, { shooting_status_component = shots })

    local function finish_sweep()
        event("on_sweep_finish", { num_hit_units = 1, combo_count = 1 })
    end

    for _, case in ipairs({
        { "Force of Will", 7.5, nil, nil, function () W.stagger_result = "light" hit() end },
        { "Confident Strike", 8, chained, finish_sweep, finish_sweep },
        { "Inspiring Barrage", 4, barrage, nil, function () shots.num_shots = 2 event("on_ammo_consumed") shots.num_shots = 0 end }
    }) do
        local name, points, setup, prepare, run = unpack(case, 1, 5)

        for _, round_trip in ipairs({ 0, 0.04, 0.08, 0.19, 0.3 }) do
            Managers.connection = { is_client = function () return true end, host = function () return "server" end }
            Network = { ping = function () return round_trip end }

            for _, damage in ipairs({ points / 2, points, 15 }) do
                local label = string.format("client, %s, %d ms, hit for %s before the restore", name, round_trip * 1000, damage)

                build(ALL_TIERS, ALL_RULES, { setup = setup })

                if prepare then
                    prepare()
                    settle()
                end

                local replenished = Stats.replenished
                local got = counted(function ()
                    run()
                    frame()
                    report("melee", "died")
                    P.toughness.damage = damage
                    travel(math.max(damage - points, 0), round_trip)
                end)

                eq(label .. ": overflow", got, 5 + math.max(points - damage, 0))
                eq(label .. ": replenished", Stats.replenished - replenished, math.min(points, damage))
            end
        end
    end

    -- Dead, he gets nothing any more, and neither does the next unit.
    build(ALL_TIERS, ALL_RULES)
    W.stagger_result = "light"
    eq("client, dead before the restore", counted(function ()
        hit()
        P.components.character_state.state_name = "dead"
        travel(0, 0.3)
        P.components.character_state.state_name = "walking"
    end), 0)
    hit()
    build(ALL_TIERS, ALL_RULES)
    eq("client, nothing waits across missions", Stats.overflowed, 0)
    W.stagger_result = "light"
    hit()
    ALIVE[P.unit] = nil
    P = F.make_player(W, "adamant", { max = 100 })
    eq("client, nothing waits across units", counted(function () step(5) end), 0)

    Managers.connection = nil
    Network = nil
end

-- One melee kill of a marked Elite nearby: 5 + 5 + 15 + 10 at once.
for _, host in ipairs({ false, true }) do
    build(ALL_TIERS, ALL_RULES, { host = host, damage = 20 })
    settle()
    eq((host and "host" or "client") .. ", one kill with four restores, 20 missing", counted(function ()
        if host then
            P.toughness.damage = 15
        end

        report("melee", "died", { at = 1, tags = { elite = true } })
        frame()
        buff_added(EXECUTION)
        P.toughness.damage = 0
        buff_added(ELITE_EFFECT)
    end), 15)
end

-- ---------------------------------------------------------------------------- events of others
build(ALL_TIERS, ALL_RULES)
eq("another player's kills, charges and stagger: nothing", counted(function ()
    report("melee", "died", { attacker = P.ally1, at = 0 })
    report("melee", "damaged", { attacker = P.ally1, profile = CHARGE, tags = { elite = true } })
    event("on_hit", { attack_type = "melee", stagger_result = "stagger", damage_profile = PLAIN, attacked_unit = enemy() }, F.buff_ext())
end), 0)
eq("a teammate's buff events: nothing", counted(function ()
    buff_added(STANCE, { buff = F.buff_ext(), unit = P.ally1 })
    buff_added(EXECUTION, { buff = F.buff_ext(), unit = P.ally1 })
    buff_renewed(EXECUTION, { buff = F.buff_ext() })
end), 0)
eq("buffs he puts on others arrive with their unit: nothing", counted(function ()
    buff_added(EXECUTION, { unit = P.ally1 })
    buff_added(ELITE_EFFECT, { unit = enemy() })
end), 0)
eq("other buffs: nothing", counted(function ()
    buff_added("adamant_execution_order_companion_buff")
    buff_added("adamant_shield_plates_buff")
    buff_added(MELEE_STACKS)
    buff_renewed("adamant_execution_order_companion_buff")
    buff_renewed("adamant_forceful_stacks")
end), 0)
eq("a client's buff that only got a new start time: nothing", counted(function ()
    P.buff.stacks[MELEE_STACKS] = 20
    buff_renewed(MELEE_STAT)
    buff_renewed(STANCE)
    buff_renewed(ELITE_EFFECT)
    P.buff.stacks[MELEE_STACKS] = nil
end), 0)
eq("a renewed buff the client does not know: nothing", counted(function ()
    buff_renewed(EXECUTION, { index = 8 })
    CLASS.PlayerUnitBuffExtension._set_start_time_from_rpc(P.buff, nil, W.t)
end), 0)

-- Execution Order: a marked kill every two seconds, so its buff of eight seconds is added once and then renewed.
for _, is_host in ipairs({ true, false }) do
    build(ALL_TIERS, ALL_RULES, { host = is_host })
    eq((is_host and "host" or "client") .. ": ten marked kills while the buff runs", counted(function ()
        buff_added(EXECUTION)
        step(8)

        for _ = 2, 10 do
            buff_renewed(EXECUTION)
            step(8)
        end
    end), 150)
end

build(ALL_TIERS, ALL_RULES)
eq("a teammate's replenish calls: nothing", counted(function () replenish(0.1, "stamina_spent_replenish_toughness", P.ally1) end), 0)
eq("a teammate's Perfect Block: nothing", counted(function () sound(nil, P.ally1) end), 0)
eq("another sound of his own: nothing", counted(function () sound("wwise/events/player/play_coherency") end), 0)

-- The Cyber-Mastiff's kills carry him as the attacker: his talents, not the melee kill.
eq("the dog's kill nearby: Up Close only", counted(function () report("companion_dog", "died", { at = 5, tags = { elite = true } }) end), 5)
eq("the dog's kill far away: nothing", counted(function () report("companion_dog", "died", { at = 20 }) end), 0)

-- ---------------------------------------------------------------------------- the talents one by one
eq("three Target Neutralised kills in one tick", counted(function () for _ = 1, 3 do buff_added(ELITE_EFFECT) end end), 30)
eq("Up Close at 12.5 m", counted(function () report("ranged", "died", { at = 12.5 }) end), 5)
eq("Up Close beyond 12.5 m", counted(function () report("ranged", "died", { at = 12.6 }) end), 0)
eq("damage over time has no position: nothing", counted(function () report("buff", "died") end), 0)
eq("Up Close without the enemy's unit", counted(function () report("ranged", "died", { at = 2, no_target = true }) end), 5)
eq("a hit without a kill: nothing", counted(function () report("ranged", "damaged", { at = 2 }) end), 0)

for _, case in ipairs({ { 0, 0 }, { 1, 1 }, { 20, 20 }, { 23, 20 } }) do
    eq("Terminal Decree with " .. case[1] .. " stacks", counted(function ()
        P.buff.stacks[MELEE_STACKS] = case[1]
        buff_added(MELEE_STAT)
        P.buff.stacks[MELEE_STACKS] = nil
    end), case[2])
end

eq("drawing the melee weapon with stacks for the ranged one: nothing", counted(function ()
    P.buff.stacks[RANGED_STACKS] = 15
    buff_added(MELEE_STAT)
    P.buff.stacks[RANGED_STACKS] = nil
end), 0)

-- Commendation from Condemnation.
local function charge(target)
    report("melee", "damaged", { profile = CHARGE, target = target })
end

local function shout(target)
    report("shout", "damaged", { profile = CHARGE, target = target })
end

for _, host in ipairs({ false, true }) do
    local side = host and "host" or "client"

    build(ALL_TIERS, ALL_RULES, { host = host })
    eq(side .. ", charge: each enemy once, body hit and shout alike", counted(function ()
        local elite, special, monster = enemy({ elite = true }), enemy({ special = true }), enemy({ monster = true })

        charge(elite)
        shout(elite)
        shout(special)
        shout(monster)
        shout(elite)
    end), 60)
    settle()
    eq(side .. ", charge: horde, captains, roamers and unknown enemies: nothing", counted(function ()
        charge(enemy({ horde = true }))
        shout(enemy({ captain = true }))
        shout(enemy({ cultist_captain = true }))
        shout(enemy({ roamer = true }))
        report("shout", "damaged", { profile = CHARGE, no_target = true })
    end), 0)
    settle()
    eq(side .. ", charge: seven Elites, at most 100", counted(function ()
        for _ = 1, 7 do
            shout(enemy({ elite = true }))
        end
    end), 100)
    settle()

    local again = enemy({ elite = true })

    eq(side .. ", charge: the same Elite in the next charge", counted(function () charge(again) end) + (function () settle() return counted(function () charge(again) end) end)(), 40)
    settle()
    eq(side .. ", charge: context calls do not start it over", counted(function ()
        charge(again)
        Pulses.set_context(P.unit, P.buff, P.toughness, P.talent)
        shout(again)
    end), 20)
end

eq("an Elite killed by another weapon's hit is no charge hit", counted(function () report("ranged", "damaged", { tags = { elite = true } }) end), 0)

-- Shield Plates, Perfect Block: at most once a second, by the game's time.
build(ALL_TIERS, ALL_RULES)
eq("two Perfect Blocks within a second", counted(function ()
    sound()
    W.t = W.t + 0.9
    hud:_track_bar_gain()
    Pulses.set_context(P.unit, P.buff, P.toughness, P.talent)
    sound()
end), 10)
settle()
eq("two Perfect Blocks more than a second apart", counted(function ()
    sound()
    W.t = W.t + 1.1
    hud:_track_bar_gain()
    sound()
end), 20)
settle()
eq("a refused one starts the second as well", counted(function ()
    P.buff.keywords.prevent_toughness_replenish = true
    sound()
    P.buff.keywords.prevent_toughness_replenish = nil
    sound()
end), 0)

-- ---------------------------------------------------------------------------- without the talents
build({}, {})
P.buff.stacks[MELEE_STACKS] = 20
P.buff.stacks[Sources.forceful_stack_buff_name] = 10
W.stagger_result = "heavy"
W.stagger_calls = 0
eq("no talents: only the melee kill", counted(function ()
    report("melee", "died", { at = 0, tags = { elite = true } })
    charge(enemy({ elite = true }))
    buff_added(MELEE_STAT)
    hit({ result = "stagger" })
    sound()
    replenish(0.1, "pinning_dog_kills_buff_allies")
end), 5)
eq("no stagger calculation without the talent", W.stagger_calls, 0)
eq("no regeneration", Pulses.active_continuous_fraction(), 0)

-- The passive buff on the unit counts as the talent when the game keeps no tier.
build({}, {}, { setup = function (player) player.buff:add(F.buff_instance(Sources.shield_plates_buff_name)) end })
eq("talent known by its buff", counted(function () sound() end), 10)

-- ---------------------------------------------------------------------------- Force of Will
build(ALL_TIERS, ALL_RULES, { host = true })
W.stagger_result = "light"
eq("host: the game's result counts, not the estimate", counted(function ()
    hit({ result = "no_stagger" })
    hit({})
end), 0)
W.stagger_result = nil
eq("host: staggered against the estimate", counted(function () hit({ result = "stagger" }) end), 7.5)
eq("host: second enemy of the sweep: nothing", counted(function () hit({ result = "stagger", target_number = 2 }) end), 0)
eq("host: first enemy, and each hit in a charge, which has no number", counted(function ()
    hit({ result = "stagger", target_number = 1 })
    hit({ result = "stagger", target_number = 0, profile = CHARGE })
    hit({ result = "stagger", profile = CHARGE })
end), 22.5)
eq("host: pushes, shouts, shots, explosions and the dog: nothing", counted(function ()
    for _, attack_type in ipairs({ "push", "shout", "ranged", "explosion", "companion_dog", "buff" }) do
        hit({ result = "stagger", attack_type = attack_type })
    end
end), 0)
eq("host: weakspot hit without Concussive: nothing", counted(function () hit({ result = "no_stagger", weakspot = true }) end), 0)

build(ALL_TIERS, { [Sources.concussive_rule] = true }, { host = true })
eq("host, Concussive: a weakspot hit counts, once", counted(function ()
    hit({ result = "no_stagger", weakspot = true })
    hit({ result = "stagger", weakspot = true })
    hit({ result = "no_stagger" })
    hit({ result = "no_stagger", weakspot = true, attack_type = "ranged" })
    hit({ result = "no_stagger", weakspot = true, target_number = 2 })
end), 15)

build(ALL_TIERS, { [Sources.concussive_rule] = true })
W.stagger_calls = 0
eq("client, Concussive: a weakspot hit is certain", counted(function () hit({ weakspot = true }) end), 7.5)
eq("and needs no estimate", W.stagger_calls, 0)
eq("client, Concussive: another hit uses the estimate", counted(function () hit() end), 0)
eq("one calculation", W.stagger_calls, 1)

build(ALL_TIERS, ALL_RULES)
W.stagger_result = "medium"
eq("client: estimated stagger", counted(function () hit() end), 7.5)
W.stagger_result = nil
eq("client: estimated no stagger", counted(function () hit() end), 0)
W.stagger_result = "medium"
W.stagger_calls = 0
eq("client: props and players never stagger", counted(function ()
    hit({ breed = { breed_type = "objective_prop" } })
    hit({ breed = { breed_type = "player" } })
    hit({ target = {} })
end), 0)
eq("and are not calculated", W.stagger_calls, 0)

local shielded = enemy({ captain = true }, { toughness_template = { stagger_immune_while_active = true } })
local shield = 0.4

shielded.ext.toughness_system = { current_toughness_percent = function () return shield end }
eq("client: a void shield stops the stagger", counted(function () hit({ target = shielded }) end), 0)
shield = 0
eq("client: a broken one does not", counted(function () hit({ target = shielded }) end), 7.5)
check("no bonus without one in the template", W.stagger_args[16] == nil, W.stagger_args[16])

-- A broken void shield makes hits stagger far more easily. Enemies that start without theirs are left out.
do
    local function asked(template, share)
        local target = enemy({ captain = true }, { toughness_template = template })

        target.ext.toughness_system = share and { current_toughness_percent = function () return share end } or nil
        W.stagger_args[16] = "not asked"
        hit({ target = target })

        return W.stagger_args[16]
    end

    local BONUS = { stagger_strength_multiplier = 9 }

    check("broken void shield: the bonus", asked({ stagger_immune_while_active = true, depleted_settings = BONUS }, 0) == 9)
    check("void shield up: no calculation", asked({ stagger_immune_while_active = true, depleted_settings = BONUS }, 0.01) == "not asked")
    check("starts without one: no bonus", asked({ stagger_immune_while_active = true, start_depleted = true, depleted_settings = BONUS }, 0) == nil)
    check("starts without one, now up: no calculation", asked({ stagger_immune_while_active = true, start_depleted = true, depleted_settings = BONUS }, 1) == "not asked")
    check("settings without a bonus", asked({ stagger_immune_while_active = true, depleted_settings = {} }, 0) == nil)
    check("no extension: no bonus", asked({ stagger_immune_while_active = true, depleted_settings = BONUS }) == nil)
    check("another kind of Toughness: no bonus", asked({ depleted_settings = BONUS }, 0) == nil)

    local loaded = "mutator_depleted_captain_shields"

    Managers.state.mutator = { mutator = function (_, name) return name == loaded and {} or nil end }
    check("first story mission, no void shields: no bonus", asked({ stagger_immune_while_active = true, depleted_settings = BONUS }, 0) == nil)
    check("nor a stagger while one is up", asked({ stagger_immune_while_active = true, depleted_settings = BONUS }, 1) == "not asked")
    loaded = "another_mutator"
    check("another mutator: the bonus", asked({ stagger_immune_while_active = true, depleted_settings = BONUS }, 0) == 9)
    Managers.state.mutator = nil
    settle()
end

-- Every melee hit on a raised shield is a stagger; the calculation would say no.
do
    local breed = { hit_zone_weakspot_types = { shield = "shield", head = "headshot" } }
    local bulwark = enemy({ elite = true }, breed)
    local is_raised = true

    bulwark.ext.shield_system = {
        is_blocking = function () return is_raised end,
        template = function () return {} end
    }
    bulwark.ext.visual_loadout_system = { can_drop_slot = function () return true end }
    W.stagger_result = nil
    W.stagger_calls = 0
    eq("client: a raised shield always staggers", counted(function () hit({ target = bulwark, zone = "shield" }) end), 7.5)
    eq("without a calculation", W.stagger_calls, 0)
    eq("client: the body behind it is calculated", counted(function () hit({ target = bulwark, zone = "torso" }) end), 0)
    eq("client: so are the head and an unknown zone", counted(function ()
        hit({ target = bulwark, zone = "head", weakspot = true })
        hit({ target = bulwark })
    end), 0)
    eq("client: and a hit that ignores shields", counted(function () hit({ target = bulwark, zone = "shield", profile = { name = "shout", ignore_shield = true } }) end), 0)
    eq("four calculations", W.stagger_calls, 4)
    eq("client: only the first enemy of a swing", counted(function () hit({ target = bulwark, zone = "shield", target_number = 2 }) end), 0)
    eq("client: only melee", counted(function () hit({ target = bulwark, zone = "shield", attack_type = "ranged" }) end), 0)
    is_raised = false
    eq("client: a lowered shield is calculated", counted(function () hit({ target = bulwark, zone = "shield" }) end), 0)
    W.stagger_result = "light"
    eq("client: and may stagger", counted(function () hit({ target = bulwark, zone = "shield" }) end), 7.5)
    bulwark.ext.shield_system = nil
    eq("client: no shield left, which may stagger too", counted(function () hit({ target = bulwark, zone = "shield" }) end), 7.5)
    W.stagger_result = nil
    eq("client: or not", counted(function () hit({ target = bulwark, zone = "shield" }) end), 0)
    settle()
end

-- A Vanguard's shield makes every hit on him a stagger until it breaks, also one that ignores shields.
do
    local vanguard = enemy({ elite = true }, { hit_zone_weakspot_types = { shield = "shield" } })
    local is_raised, is_held = true, true

    vanguard.ext.shield_system = {
        is_blocking = function () return is_raised end,
        template = function () return { always_override_stagger_type = "shield_block" } end,
        current_health = function () return 0 end -- what a client reads before the first damage
    }
    vanguard.ext.visual_loadout_system = { can_drop_slot = function (_, slot_name) return is_held and slot_name == "slot_shield" end }
    W.stagger_result = nil
    W.stagger_calls = 0
    eq("client: a Vanguard with a shield always staggers", counted(function ()
        hit({ target = vanguard, zone = "shield" })
        hit({ target = vanguard, zone = "torso" })
        hit({ target = vanguard })
        hit({ target = vanguard, zone = "torso", profile = { name = "saw", ignore_shield = true } })
    end), 30)
    is_raised = false
    eq("client: with a lowered one too", counted(function () hit({ target = vanguard, zone = "torso" }) end), 7.5)
    eq("without a calculation for any", W.stagger_calls, 0)
    eq("client: only the first enemy of a swing, only melee", counted(function ()
        hit({ target = vanguard, zone = "torso", target_number = 2 })
        hit({ target = vanguard, zone = "torso", attack_type = "ranged" })
    end), 0)
    is_held = false
    eq("client: not once it is broken", counted(function () hit({ target = vanguard, zone = "torso" }) end), 0)
    eq("then it is calculated", W.stagger_calls, 1)
    vanguard.ext.visual_loadout_system = nil
    eq("client: nor when nothing tells", counted(function () hit({ target = vanguard, zone = "torso" }) end), 0)
    eq("which is calculated too", W.stagger_calls, 2)
    settle()
end

W.stagger_result = "medium"

-- What the calculation is asked: the order of the game's own parameters.
do
    local breed = { armor_type = "armored", hit_zone_weakspot_types = { shield = "shield", head = "headshot" } }
    local target = enemy({ elite = true }, breed)
    local first, other = {}, {}
    local profile = { name = "powermaul_light", targets = { first, default_target = other } }
    local overrides = { stagger_thresholds = {} }
    local args = W.stagger_args

    target.ext.buff_system.sb = { impact_modifier = 1.1 }
    P.action.power_level = 550
    Managers.state.mutator = {
        mutator = function (_, name)
            return name == "mutator_higher_stagger_thresholds" and { stagger_overrides = function () return overrides end } or nil
        end
    }
    hit({ target = target, profile = profile, crit = true, zone = "shield", charge_level = 0.7 })
    check("24 parameters", args.n == 24, args.n)
    check("profile and target settings", args[1] == profile and args[2] == first)
    check("lerp values of the unit's weapon", args[3] and args[3].profile == profile and args[3].unit == P.unit and args[3].target_index == 1)
    check("the action's power level", args[4] == 550, args[4])
    check("charge level, breed and critical hit", args[5] == 0.7 and args[6] == breed and args[7] == true)
    check("no flank, no dropoff, no override, no count", args[9] == false and args[11] == nil and args[12] == nil and args[13] == 0)
    check("attack type and armour", args[14] == "melee" and args[15] == "armored")
    check("empty pool", args[16] == nil and args[17] == 0)
    check("stat buffs of the enemy, then of the player", args[18] == target.ext.buff_system.sb and args[19] == P.buff.sb)
    check("shield hit", args[20] == true)
    check("mutator and units", args[22] == overrides and args[23] == P.unit and args[24] == target)
    Managers.state.mutator = nil

    hit({ target = target, profile = profile, zone = "head", weakspot = true, target_index = 3 })
    check("weakspot, no shield, other target settings, no mutator", args[10] == true and args[20] == false and args[2] == other and args[22] == nil)
    hit({ target = target, profile = CHARGE })
    check("the charge's own power level", args[4] == 1000, args[4])
    P.action = nil
    hit({ target = target, profile = profile })
    check("the default power level without an action", args[4] == 500, args[4])
    P.unit.ext.weapon_system = nil
    hit({ target = target, profile = profile })
    check("and without a weapon", args[4] == 500, args[4])
    settle()
end

W.stagger_result = "error"
W.infos = {}
eq("client: a failed calculation counts nothing", counted(function ()
    hit()
    hit()
end), 0)
check("and raises no error", #W.warnings == 0, W.warnings[1])

do
    local log = table.concat(W.infos, "\n")
    local _, count = log:gsub("Force of Will: the estimate failed", "")

    check("but is logged once, with the cause", count == 1 and log:find("the calculation failed", 1, true) ~= nil, log)
end

W.stagger_result = nil

-- TEMPORARY: the estimate against the game's result, logged at most once a minute while hosting.
do
    local function lines()
        local found = {}

        for i = 1, #W.infos do
            if W.infos[i]:find("Force of Will", 1, true) then
                found[#found + 1] = W.infos[i]
            end
        end

        return found
    end

    build(ALL_TIERS, ALL_RULES, { host = true })
    step(4 * 61)
    build(ALL_TIERS, ALL_RULES)
    W.infos = {}
    W.stagger_result = "light"
    hit()
    step(4 * 130)
    check("a client logs no comparison", #lines() == 0, lines()[1])

    build(ALL_TIERS, ALL_RULES, { host = true })
    step(4 * 61)
    W.infos = {}
    W.stagger_result = "light"
    hit({ result = "stagger", profile = { name = "right" } })
    hit({ result = "no_stagger", profile = { name = "too_high" } })
    W.stagger_result = nil
    hit({ result = "stagger", profile = { name = "too_low" } })
    hit({ result = "no_stagger", target_number = 2 })
    W.stagger_result = "error"
    hit({ result = "stagger" })
    step(4)

    local found = lines()

    check("one line for the hits", #found == 1, #found)
    check("with every count", (found[1] or ""):find("hits=4 staggered=3 estimated=2 missed=1 (last some_breed, too_low) wrong=1 (last some_breed, too_high) errors=1", 1, true) ~= nil, found[1])
    W.stagger_result = nil

    for _ = 1, 4 * 59 do
        hit({ result = "no_stagger" })
        step(1)
    end

    check("not twice in a minute", #lines() == 1, #lines())
    step(8)
    check("again after a minute", #lines() == 2 and lines()[2]:find("hits=236 staggered=0 estimated=0 missed=0", 1, true) ~= nil, lines()[2])
    step(4 * 130)
    check("nothing to log without new hits", #lines() == 2, #lines())
end

-- ---------------------------------------------------------------------------- the replenish calls
build(ALL_TIERS, ALL_RULES)
eq("reasons counted by other means, and none at all: nothing", counted(function ()
    replenish(0.1, "near_companion_toughness")
    replenish(0.1, "execution_order")
    replenish(0.1, "adamant_charge")
    replenish(0.1, "shared")
    replenish(0.1, "psyker_sphere")
    replenish(0.1, nil)
end), 0)
eq("no drone buff: nothing", counted(function () replenish(0.1, "adamant_buff_drone") end), 0)

do
    local OWN, OTHER = "own", "other"
    local teammate = { name = "teammate" }

    local function share(plain, improved)
        P.buff.list = {}

        for name, owner in pairs({ [Sources.drone_buff_name] = plain or false, [Sources.drone_improved_buff_name] = improved or false }) do
            if owner then
                local drone = own_drone(name)

                drone._ctx.owner_player = owner == OWN and W.player or owner == OTHER and teammate or nil
                P.buff:add(drone)
            end
        end

        return Pulses.own_drone_share()
    end

    eq("own drone", share(OWN), 1)
    eq("own augmented drone", share(nil, OWN), 1)
    eq("a teammate's drone", share(OTHER), 0)
    eq("a teammate's augmented drone", share(nil, OTHER), 0)
    eq("a drone without an owner", share("nobody"), 0)
    eq("own plain, a teammate's augmented: 5 of 12.5", share(OWN, OTHER), 0.4)
    eq("own augmented, a teammate's plain: 7.5 of 12.5", share(OTHER, OWN), 0.6)

    -- One second of ticks of both: what counts is his own drone's rate.
    share(OTHER, OWN)
    eq("a second under both drones counts 7.5", counted(function ()
        for _ = 1, 50 do
            replenish(0.05 / 50, "adamant_buff_drone")
            replenish(0.075 / 50, "adamant_buff_drone")
        end
    end), 7.5)
    P.buff.list = {}
end

-- ---------------------------------------------------------------------------- regeneration at full
do
    local LABELS = { "<nil>:adamant_forceful_stacks", "<nil>:adamant_toughness_on_elite_kill_effect", "<nil>:adamant_shield_plates_buff", "near_companion_toughness" }

    local function parts()
        local rates = {}

        for i = 1, #Pulses.continuous_parts do
            rates[Pulses.continuous_parts[i].label] = Pulses.continuous_parts[i].rate
        end

        return rates
    end

    local function with_data(instance)
        instance.template_data = function (self) return self._template_data end

        return instance
    end

    for _, host in ipairs({ false, true }) do
        local side = host and "host" or "client"
        local companion = with_data(F.buff_instance(Sources.companion_buff_name, nil, { data = { is_active = false } }))

        build(ALL_TIERS, ALL_RULES, { host = host, setup = function (player) player.buff:add(companion) end })
        eq(side .. ": nothing runs", Pulses.active_continuous_fraction(), 0)

        for i, label in ipairs(LABELS) do
            check(side .. ": part " .. label, Pulses.continuous_parts[i].label == label, Pulses.continuous_parts[i].label)
        end

        for _, case in ipairs({ { 1, 0.005 }, { 7, 0.035 }, { 10, 0.05 }, { 12, 0.05 }, { 0, 0 } }) do
            P.buff.stacks[Sources.forceful_stack_buff_name] = case[1]
            eq(side .. ": Will of the Lex with " .. case[1] .. " stacks", Pulses.active_continuous_fraction(), case[2])
            eq(side .. ": its part", parts()[LABELS[1]], case[2])
        end

        local first, second = F.buff_instance(ELITE_EFFECT), F.buff_instance(ELITE_EFFECT)

        P.buff:add(first)
        P.buff:add(second)
        eq(side .. ": Target Neutralised twice", Pulses.active_continuous_fraction(), 0.05)
        P.buff:remove(first)
        eq(side .. ": and once", Pulses.active_continuous_fraction(), 0.025)
        P.buff:remove(second)
        P.buff.stacks[Sources.block_regen_buff_name] = 1
        eq(side .. ": Shield Plates", Pulses.active_continuous_fraction(), 0.05)
        P.buff.stacks[Sources.block_regen_buff_name] = 0
        companion._template_data.is_active = true
        eq(side .. ": Man and Cyber-Mastiff", Pulses.active_continuous_fraction(), 0.05)

        P.buff.stacks[Sources.forceful_stack_buff_name] = 4
        P.buff.stacks[Sources.block_regen_buff_name] = 1
        P.buff:add(first)
        eq(side .. ": all four", Pulses.active_continuous_fraction(), 0.02 + 0.025 + 0.05 + 0.05)

        local rates = parts()

        check(side .. ": split by source", near(rates[LABELS[1]], 0.02) and near(rates[LABELS[2]], 0.025) and near(rates[LABELS[3]], 0.05) and near(rates[LABELS[4]], 0.05))
        step(1)
        eq(side .. ": a second at full: 14.5", counted(function () step(3) W.t = W.t - 2 / 52 end), 14.5)
        P.buff.sb.toughness_replenish_modifier = 1.5
        eq(side .. ": scaled by the stat buffs", counted(function () step(3) end), 21.75)
        P.buff.sb.toughness_replenish_modifier = 1
        P.toughness.damage = 40
        eq(side .. ": nothing below full", counted(function () step(3) end), 0)
        P.toughness.damage = 0
        step(4)

        -- When hosting, the game's own call for the dog's regeneration comes as well: it counts once.
        eq(side .. ": the call of Man and Cyber-Mastiff is not counted on top", counted(function () replenish(0.05, "near_companion_toughness") end), 0.145 * 25)

        for _, keyword in ipairs({ "prevent_toughness_replenish", "prevent_toughness_replenish_except_abilities", "prevent_toughness_replenish_except_all_combat_abilities" }) do
            P.buff.keywords[keyword] = true
            eq(side .. ": refused under " .. keyword, Pulses.active_continuous_fraction(), 0)
            eq(side .. ": and no part keeps a rate", parts()[LABELS[1]] + parts()[LABELS[2]] + parts()[LABELS[3]] + parts()[LABELS[4]], 0)
            P.buff.keywords[keyword] = nil
        end

        P.components.character_state.state_name = "knocked_down"
        eq(side .. ": refused while knocked down", Pulses.active_continuous_fraction(), 0)
        P.components.character_state.state_name = "walking"

        -- What the game's class system does to a deleted buff: any access but the raw flag raises an error.
        P.buff:remove(companion)

        for key in pairs(companion) do
            companion[key] = nil
        end

        companion.__deleted = true
        setmetatable(companion, { __index = function (_, key) error("Cannot access property " .. tostring(key)) end })

        local fine, rate = pcall(Pulses.active_continuous_fraction)

        check(side .. ": a deleted buff raises no error and gives nothing", fine and near(rate, 0.095), rate)
    end

    -- The stacks of a build without Will of the Lex, and of a teammate's talents, restore nothing.
    build({}, {})
    P.buff.stacks[Sources.forceful_stack_buff_name] = 10
    eq("Forceful without Will of the Lex", Pulses.active_continuous_fraction(), 0)
end

-- ---------------------------------------------------------------------------- the regeneration limit
do
    local Headroom = mod._headroom
    local start = Headroom.start
    local rate

    Headroom.start = function (extension, max_regeneration_rate)
        rate = max_regeneration_rate

        return start(extension, max_regeneration_rate)
    end
    build(ALL_TIERS, ALL_RULES)
    Headroom.start = start
    eq("the class's own regeneration limit", rate, 0.05 + 0.075 + 0.05 + 0.075 + 0.05 + 0.1 / 3 + 0.05 + 0.02)
    check("above everything his talents can add up to", rate > 0.278, rate)

    -- 30 % per second of regeneration is no credit for the kill that follows.
    build(ALL_TIERS, ALL_RULES, { damage = 40 })
    settle()

    for _ = 1, 20 do
        W.t = W.t + 0.05
        P.toughness.damage = P.toughness.damage - 1.5
        hud:_track_bar_gain()
    end

    eq("fast regeneration does not pass for the kill's own restore", counted(function ()
        P.toughness.damage = 2
        W.t = W.t + 0.5
        hud:_track_bar_gain()
        report("melee", "died")
        P.toughness.damage = 0
    end), 3)
end

-- ---------------------------------------------------------------------------- weapon blessings
do
    local PREFIX = "weapon_trait_bespoke_"

    local function blessing(name, percentage, slot)
        local instance = F.buff_instance(PREFIX .. name, { toughness_fixed_percentage = 0.01 }, { override = { toughness_fixed_percentage = percentage } })

        instance._ctx.item_slot_name = slot

        return instance
    end

    for _, host in ipairs({ false, true }) do
        local side = host and "host" or "client"

        build({}, {}, { host = host, setup = function (player)
            player.components.inventory.wielded_slot = "slot_secondary"
            player.buff:add(blessing("boltpistol_p1_toughness_on_elite_kills", 0.3, "slot_secondary"), 3)
            player.buff:add(blessing("powermaul_shield_p1_toughness_recovery_on_chained_attacks", 0.08, "slot_primary"), 4)
        end })
        P.buff.sb.toughness_replenish_modifier = 2
        eq(side .. ", Gloryhunter: 30, without the stat buffs", counted(function () report("ranged", "died", { tags = { elite = true } }) end), 30)
        eq(side .. ", its activation counts nothing more", counted(function () CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 3, W.t, false) end), 0)
        P.components.inventory.wielded_slot = "slot_primary"
        eq(side .. ", Confident Strike: the second hit of a chain", counted(function ()
            event("on_sweep_start", {})
            event("on_sweep_finish", { num_hit_units = 1, combo_count = 0 })
            event("on_sweep_start", {})
            event("on_sweep_finish", { num_hit_units = 1, combo_count = 1 })
        end), 8)
    end

    -- A blessing the game may have applied already is not one seen before the bar.
    local Blessings = mod._blessings
    local on_event = Blessings.on_event
    local late = false

    Blessings.on_event = function () return 0.2, late end

    for _, case in ipairs({ { false, 20 }, { true, 10 } }) do
        build({}, {}, { host = true, damage = 10 })
        settle()
        late = case[1]
        eq("a blessing " .. (late and "that may be applied already" or "still to come") .. " after the bar rose by 10", counted(function ()
            P.toughness.damage = 0
            frame()
            event("on_sweep_finish", {})
        end), case[2])
    end

    Blessings.on_event = on_event
end

-- ---------------------------------------------------------------------------- re-simulation
do
    build(ALL_TIERS, ALL_RULES, { setup = add_own_drone })
    W.stagger_result = "light"
    P.unit.ext.unit_data_system.is_resimulating = true
    eq("what a re-simulation repeats counts nothing", counted(function ()
        hit()
        buff_added(EXECUTION)
        buff_added(EXECUTION, { renewed = true })
        sound()
        replenish(0.1, "stamina_spent_replenish_toughness")
        replenish(0.1, "adamant_buff_drone")
        replenish(0.1, "pinning_dog_kills_buff_allies")
    end), 0)
    P.unit.ext.unit_data_system.is_resimulating = false
    eq("and does not start the Perfect Block's second", counted(function () sound() end), 10)
end

-- ---------------------------------------------------------------------------- context every second, class switch
build(ALL_TIERS, ALL_RULES, { damage = 50 })
settle()
eq("a restore counted across context calls", counted(function ()
    buff_added(STANCE)

    for _ = 1, 3 do
        Pulses.set_context(P.unit, P.buff, P.toughness, P.talent)
    end

    P.toughness.damage = 0
end), 50)

charge(enemy({ elite = true }))
sound()

local arbitrator = P

P = F.make_player(W, "zealot", { max = 100, damage = 0, tiers = {} })
step(5)
check("switched to the Zealot", mod._active_pulses == mod._pulses_zealot)
check("nothing left enabled", Pulses.enabled == false and Pulses.unit == nil and Pulses.buff_extension == nil and Pulses.companion_instance == nil and Pulses.has_shield_plates == false)
check("nothing left queued or remembered", Pulses.pending_excess == 0 and Pulses.charge_fraction == 0 and Pulses.perfect_block_ready_t == -math.huge)
eq("no regeneration left", Pulses.active_continuous_fraction(), 0)
W.warnings = {}
eq("the Zealot gets none of it", counted(function ()
    sound()
    buff_added(EXECUTION)
    buff_renewed(EXECUTION)
    report("melee", "damaged", { profile = CHARGE, tags = { elite = true } })
end), 0)
check("and a class that follows no renewals raises no error", #W.warnings == 0, W.warnings[1])

do
    local pending = Pulses.pending_excess

    CLASS.PlayerUnitFxExtension.trigger_exclusive_wwise_event({ _unit = arbitrator.unit }, Sources.perfect_block_sound_event)
    Pulses.on_attack_result(PLAIN, enemy(), arbitrator.unit, nil, 0, false, 10, "died", "melee", 1, false)
    Pulses.on_proc_event(arbitrator.buff, "on_buff_added", { template_name = EXECUTION, unit = arbitrator.unit })
    Pulses.on_proc_event(arbitrator.buff, "on_max_stack_refresh_buff", { template_name = EXECUTION, unit = arbitrator.unit })
    arbitrator.buff._buffs_by_index[7] = F.buff_instance(EXECUTION)
    Pulses.on_buff_renewed(arbitrator.buff, 7)
    Pulses.on_replenish_percentage(arbitrator.unit, 0.1, false, "stamina_spent_replenish_toughness")
    Pulses.on_proc_active(arbitrator.buff, 1)
    eq("the disabled module ignores every event", Pulses.pending_excess, pending)
end

-- A new unit starts over: the Perfect Block's second and the charge belong to the old one.
build(ALL_TIERS, ALL_RULES)

local elite = enemy({ elite = true })

sound()
charge(elite)
settle()
sound()
charge(elite)
P = F.make_player(W, "adamant", { max = 100, damage = 0, tiers = ALL_TIERS, rules = ALL_RULES })
W.positions[P.unit] = 0
Pulses.set_context(P.unit, P.buff, P.toughness, P.talent)
Pulses.consume()
sound()
charge(elite)
eq("a new unit's Perfect Block and charge", Pulses.consume(), 30)

-- ---------------------------------------------------------------------------- TEMPORARY comparison labels
do
    local truth = mod._debug_truth
    local record = truth.record_mod
    local seen = {}

    truth.record_mod = function (source, wanted, excess)
        seen[source] = (seen[source] or 0) + wanted

        return record(source, wanted, excess)
    end
    build(ALL_TIERS, ALL_RULES, { host = true, setup = add_own_drone })

    for _, restore in ipairs(RESTORES) do
        counted(restore.run)
    end

    truth.record_mod = record

    for label, points in pairs({
        melee_kill = 5,
        ability_stance = 100,
        execution_order = 30,
        adamant_charge = 20,
        adamant_buff_drone_own = 2,
        pinning_dog_kills_buff_allies_own = 2,
        stamina_spent_replenish_toughness = 2,
        ["<nil>:adamant_elite_special_kills_replenish_toughness"] = 10,
        ["<nil>:adamant_terminus_warrant"] = 32,
        ["<nil>:adamant_close_kills_restore_toughness"] = 5,
        ["<nil>:adamant_staggers_replenish_toughness"] = 7.5,
        ["<nil>:adamant_shield_plates"] = 10
    }) do
        eq("label " .. label, seen[label], points)
        seen[label] = nil
    end

    check("no other label", next(seen) == nil, next(seen))
end

-- ---------------------------------------------------------------------------- no garbage in the hot paths
do
    build(ALL_TIERS, ALL_RULES, { setup = add_own_drone })

    local debug_truth, buffs = mod._debug_truth, P.buff
    local params = { template_name = EXECUTION, unit = P.unit }
    local ranged_hit = { attack_type = "ranged", damage_profile = PLAIN }
    local melee_hit = { attack_type = "melee", damage_profile = PLAIN, hit_weakspot = true, target_index = 1 }
    local target = enemy({ elite = true })
    local fx = { _unit = P.unit }

    P.buff.stacks[Sources.forceful_stack_buff_name] = 10
    P.buff:add(F.buff_instance(ELITE_EFFECT))
    P.buff._buffs_by_index[7] = F.buff_instance(EXECUTION)

    local function work()
        W.t = W.t + 1.1
        Pulses.active_continuous_fraction()
        Pulses.on_proc_event(buffs, "on_buff_added", params)
        Pulses.on_proc_event(buffs, "on_max_stack_refresh_buff", params)
        Pulses.on_buff_renewed(buffs, 7)
        Pulses.on_proc_event(buffs, "on_hit", ranged_hit)
        Pulses.on_proc_event(buffs, "on_hit", melee_hit)
        Pulses.update()
        Pulses.on_attack_result(CHARGE, target, P.unit, nil, 1, false, 10, "damaged", "melee", 1, false)
        Pulses.on_attack_result(PLAIN, target, P.unit, nil, 1, false, 10, "died", "melee", 1, false)
        Pulses.on_replenish_percentage(P.unit, 0.001, false, "adamant_buff_drone")
        Pulses.own_drone_share()
        mod._active_pulses = Pulses
    end

    mod._debug_truth = nil
    work()
    collectgarbage()
    collectgarbage("stop")

    local before = collectgarbage("count")

    for _ = 1, 1000 do
        work()
    end

    local grown = collectgarbage("count") - before

    collectgarbage("restart")
    mod._debug_truth = debug_truth
    check("1000 rounds allocate nothing", grown < 1, grown .. " KB")
    check("the sound reaches the module", pcall(CLASS.PlayerUnitFxExtension.trigger_exclusive_wwise_event, fx, Sources.perfect_block_sound_event))
end

check("no warnings at the end", #W.warnings == 0, table.concat(W.warnings, "; "))
print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
