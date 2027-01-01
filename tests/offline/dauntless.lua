-- Checks the Sister Novitiate (`dauntless`) source and pulse modules through the whole mod: every single
-- restore, the at-full regeneration, blessings, refused restores, re-simulation, Shared Boon on and off,
-- and class switches. Usage: luajit -joff dauntless.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1] or (here .. "/../..")
local W = dofile(here .. "/env.lua")(root)
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local Stats = mod._stats
local Sources = mod._sources_dauntless
local Pulses = mod._pulses_dauntless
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
HEALTH_ALIVE = {}

local nearby = {}
local searches = 0
local enemy_side = { "chaos" }
local side = { relation_side_names = function () return enemy_side end }
local broadphase_system = {
    broadphase = {
        query = function (_, position, radius, results, side_names)
            assert(side_names == enemy_side and near(radius, 12.5), "wrong search")
            searches = searches + 1

            for i = 1, #nearby do
                results[i] = nearby[i]
            end

            return #nearby
        end
    }
}
local side_system = { side_by_unit = setmetatable({}, { __index = function () return side end }) }

Managers.state.extension.system = function (_, name)
    return name == "broadphase_system" and broadphase_system or name == "side_system" and side_system or nil
end

-- The game's fixed time; here every new time has had its fixed step.
Managers.state.extension.latest_fixed_t = function () return W.t end

local P, hud

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

--- Starts a mission as a Sister Novitiate with the given talents.
local function build(tiers, rules, damage, setup)
    P = F.make_player(W, "dauntless", { max = 100, damage = damage or 0, tiers = tiers, rules = rules })
    P.components.inventory = { wielded_slot = "slot_primary" }

    if setup then
        setup(P)
    end

    mod.on_game_state_changed("enter", "StateGameplay")
    hud = W.new_hud()
    step(5)
end

--- One short frame without a sample: the bar and what is followed every frame.
local function frame()
    W.t = W.t + 1 / 52
    hud:_track_bar_gain()
    Pulses.update()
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

local PLAIN = { name = "plain" }

local function enemy(stacks, breed)
    local unit = F.enemy({})

    unit.ext.unit_data_system._breed = breed or { breed_type = "minion", tags = {} }
    unit.ext.buff_system = F.buff_ext()
    unit.ext.buff_system.stacks = stacks or {}
    HEALTH_ALIVE[unit] = true

    return unit
end

local function report(attack_type, result, options)
    options = options or {}

    local target = options.target or enemy(options.stacks)

    CLASS.AttackReportManager.add_attack_result({}, options.profile or PLAIN, target, options.attacker or P.unit, nil, options.at, options.weakspot or false, 10, result, attack_type, 1, false)
end

local function event(name, params)
    CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, name, params or {})
end

local function activate(index)
    CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, index, W.t, false)
end

local ALL_TIERS = {
    dauntless_passive_toughness_sharing = 1,
    [Sources.weakspot_kill_buff_name] = 1,
    [Sources.hit_buff_name] = 1,
    [Sources.burning_kill_buff_name] = 1
}
local ALL_RULES = {
    [Sources.chastise_rule] = true,
    [Sources.whip_rule] = true
}
local WHIP = { name = "dauntless_whip" }
local WHIP_FLAY = { name = "dauntless_whip_flay" }

-- ---------------------------------------------------------------------------- registration
check("no warnings at load", #W.warnings == 0, table.concat(W.warnings, "; "))
check("registered", mod._sources_by_archetype.dauntless == Sources and mod._pulses_by_archetype.dauntless == Pulses)
eq("Shared Boon shares 25 %", Sources.share_fraction, 0.25)
check("Born Leader's model", Sources.continuous_when_full == false and Sources.has_inactive_state == false)

-- The numbers come from the game's settings: other values there change the sources.
do
    local talent_settings = W.modules["scripts/settings/talent/talent_settings"]
    local templates = W.modules["scripts/settings/toughness/archetype_toughness_templates"]

    talent_settings.dauntless = {
        dauntless_passive_toughness_sharing = { shared_percent = 0.5 },
        dauntless_passive_weakspot_toughness = { toughness_replenish_percent = 0.11 },
        dauntless_passive_stacking_block_cost_reduction = { toughness_replenish_percent_on_block = 0.12 },
        dauntless_passive_toughness_on_hit = { toughness_percent_to_restore = 0.13, toughness_percent_lost_per_extra_target = 0.02 },
        dauntless_passive_ranged_kills_restore_toughness_over_time = { percent_toughness_regen_over_time = 0.4, active_duration = 4 },
        dauntless_passive_dodge_toughness = { percent_toughness_regen_over_time = 0.8, active_duration = 4 },
        dauntless_passive_sanctification_toughness_damage_taken = { percent_toughness_regen_over_time = 0.9, duration = 3 },
        dauntless_passive_toughness_and_tdr = { toughness_regen_on_proc = 0.8, toughness_regen_duration = 2 },
        dauntless_passive_spent_stamina_replenish_toughness = { toughness = 0.6, duration = 2 },
        dauntless_passive_toughness_share = { toughness = 0.04, interval = 2 },
        dauntless_passive_sanctification_toughness = { toughness_per_enemy = 0.03, max_toughness = 0.2, range = 9 },
        abilities = { whip_replenish_toughness = { toughness_percent_per_hit = 0.07, max_toughness_percent = 0.3 } },
        keystones = {
            radiance = { stamina_toughness_on_kill = { toughness_regen_owner = 0.14 } },
            auto_chastise = { toughness = { toughness_percent_per_kill = 0.15, target_stack_count = 6 } }
        }
    }
    templates.dauntless = { recovery_percentages = { melee_kill = 0.06 } }

    local s = mod:io_dofile("OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_sources_dauntless")
    local read = {
        s.share_fraction, 0.5, s.weakspot_kill_fraction, 0.11, s.block_fraction, 0.12, s.hit_first_fraction, 0.13, s.hit_fraction_lost, 0.02,
        s.proc_regenerations[1].rate, 0.1, s.proc_regenerations[2].rate, 0.2, s.proc_regenerations[3].rate, 0.3, s.proc_regenerations[4].rate, 0.4,
        s.stamina_rate, 0.3, s.coherency_rate_per_ally, 0.02, s.sanctified_rate_per_enemy, 0.03, s.sanctified_max_rate, 0.2, s.sanctified_range, 9,
        s.whip_hit_fraction, 0.07, s.whip_max_fraction, 0.3, s.burning_kill_fraction, 0.14, s.chastise_kill_fraction, 0.15,
        s.chastise_needed_stacks, 6, s.melee_kill_base_fraction, 0.06
    }

    for i = 1, #read, 2 do
        eq("settings value " .. (i + 1) / 2, read[i], read[i + 1])
    end

    talent_settings.dauntless = nil
    templates.dauntless = nil
end

-- ---------------------------------------------------------------------------- Shared Boon on
build(ALL_TIERS, ALL_RULES)
check("supported and sharing", hud._supported == true and hud._sharing == true)
check("active pulses", mod._active_pulses == Pulses)
check("share metrics apply", Stats.has_share_metrics == true)
check("meter shown", hud._widgets_by_name.meter.content.visible == true)
check("title", hud._widgets_by_name.meter.content.title == "<hud_title_dauntless>", hud._widgets_by_name.meter.content.title)

-- Single restores at full, each alone: 100 maximum Toughness, so percent and points are the same.
eq("melee kill: 5", counted(function () report("melee", "died") end), 5)
eq("ranged kill without a matching talent: nothing", counted(function () report("ranged", "died") end), 0)
eq("Punishing Shot, ranged weakspot kill: 5", counted(function () report("ranged", "died", { weakspot = true }) end), 5)
eq("Punishing Shot, melee weakspot kill: 5 + 5", counted(function () report("melee", "died", { weakspot = true }) end), 10)
eq("weakspot hit without a kill: nothing", counted(function () report("ranged", "damaged", { weakspot = true }) end), 0)
eq("Revitalising Aura, sanctified enemy: 5", counted(function () report("ranged", "died", { stacks = { holy = 2 } }) end), 5)
eq("Revitalising Aura, burning enemy, any damage: 5", counted(function () report("buff", "died", { stacks = { flamer_assault = 1 } }) end), 5)

--- A burning enemy whose body the game takes away when `gone` is set.
local function collapsing()
    local target = enemy({ holy = 1 })

    target.gone = false
    target.ext.unit_data_system.is_owned_by_death_manager = function () return target.gone end

    return target
end

-- A body that is gone before the game looks for the burning restores nothing.
for _, attack in ipairs({ { "ranged", 0 }, { "shout", 0 }, { "melee", 5 }, { "explosion", 5 }, { "buff", 5 } }) do
    local attack_type, expected = attack[1], attack[2]

    eq("Revitalising Aura, client, body gone at once, " .. attack_type, counted(function ()
        local target = collapsing()

        target.gone = true
        report(attack_type, "died", { target = target })
    end), expected)
end

eq("Revitalising Aura, client, body gone after the death animation", counted(function ()
    local target = collapsing()

    report("ranged", "died", { target = target })
    frame()
    frame()
    target.gone = true
end), 5)
-- One server step later the game has given the restore, even when the next frame already shows the body gone.
for _, attack_type in ipairs({ "ranged", "melee", "shout" }) do
    eq("Revitalising Aura, client, body gone one frame after the report, " .. attack_type, counted(function ()
        local target = collapsing()

        report(attack_type, "died", { target = target })
        frame()
        target.gone = true
    end), attack_type == "melee" and 10 or 5)
end
eq("Revitalising Aura, client, a second kill while the first is undecided", counted(function ()
    report("ranged", "died", { stacks = { holy = 1 } })
    frame()
    report("ranged", "died", { stacks = { holy = 1 } })
end), 10)
eq("Revitalising Aura, client, the enemy no longer exists", counted(function ()
    local target = collapsing()

    report("ranged", "died", { target = target })
    target.ext = {}
end), 0)
eq("Revitalising Aura, client, three kills at once, one body gone", counted(function ()
    local target = collapsing()

    report("ranged", "died", { stacks = { holy = 1 } })
    report("ranged", "died", { target = target })
    report("ranged", "died", { stacks = { holy = 1 } })
    target.gone = true
end), 10)
P.buff._is_server = true
step(5)

for _, attack_type in ipairs({ "ranged", "explosion" }) do
    eq("Revitalising Aura, hosting, body gone before the next fixed step, " .. attack_type, counted(function ()
        local target = collapsing()

        report(attack_type, "died", { target = target })
        target.gone = true
        hud:_track_bar_gain()
        Pulses.update()
    end), 0)
    eq("Revitalising Aura, hosting, body gone after the next fixed step, " .. attack_type, counted(function ()
        local target = collapsing()

        report(attack_type, "died", { target = target })
        hud:_track_bar_gain()
        Pulses.update() -- the frame of the kill: no fixed step yet, the body still there
        target.gone = true
        frame()
    end), 5)
end

P.buff._is_server = nil
step(5)
eq("Revitalising Aura, hit without a kill: nothing", counted(function () report("ranged", "damaged", { stacks = { holy = 2 } }) end), 0)
eq("another player's kill: nothing", counted(function () report("melee", "died", { weakspot = true, stacks = { holy = 1 }, attacker = P.ally1 }) end), 0)

P.buff.sb.toughness_replenish_modifier = 1.15
P.buff.sb.toughness_melee_replenish = 1.5
eq("stat buffs: melee kill 5 x 1.65, talent 5 x 1.15", counted(function () report("melee", "died", { weakspot = true }) end), 8.25 + 5.75)
P.buff.sb.toughness_replenish_modifier = 1
P.buff.sb.toughness_melee_replenish = 1

-- Catechism of Repulsion: 8 stacks.
P.buff.stacks[Sources.chastise_stack_buff_name] = 7
eq("7 stacks, client: nothing from the keystone", counted(function () report("melee", "died") end), 5)
eq("7 stacks, ranged: nothing", counted(function () report("ranged", "died") end), 0)
P.buff.stacks[Sources.chastise_stack_buff_name] = 8
eq("8 stacks, ranged kill: 5", counted(function () report("ranged", "died") end), 5)
eq("8 stacks, melee kill: 5 + 5", counted(function () report("melee", "died") end), 10)
eq("8 stacks, damage over time: nothing", counted(function () report("buff", "died") end), 0)
eq("8 stacks, thrown weapon that counts as ranged: 5", counted(function () report("explosion", "died", { profile = { name = "x", count_as_ranged_attack = true } }) end), 5)
P.buff._is_server = true
step(5)
P.buff.stacks[Sources.chastise_stack_buff_name] = 7
eq("hosting: the melee kill's own stack is the 8th", counted(function () report("melee", "died") end), 10)
eq("hosting: a ranged kill adds no stack", counted(function () report("ranged", "died") end), 0)

for _, case in ipairs({ { 6, 3, 10 }, { 5, 4, 10 }, { 4, 3, 0 }, { 8, 2, 10 } }) do
    P.buff.stacks[Sources.chastise_stack_buff_name] = case[1]
    eq("hosting: " .. case[1] .. " stacks, one swing kills " .. case[2], counted(function ()
        for _ = 1, case[2] do
            report("melee", "died")
        end
    end) - 5 * case[2], case[3])
end

P.buff._is_server = nil
P.buff.stacks[Sources.chastise_stack_buff_name] = 0
step(5)

-- Restored by Violence: 4, 3, 2, 1, 0 per new enemy, from the start of each sweep or shot.
eq("a hit before any attack started: nothing", counted(function () report("melee", "damaged") end), 0)
eq("five enemies: 4 + 3 + 2 + 1 + 0", counted(function ()
    event("on_sweep_start")

    for _ = 1, 5 do
        report("melee", "damaged")
    end
end), 10)
eq("the same enemy twice: 4", counted(function ()
    local target = enemy()

    event("on_shoot_start")
    report("ranged", "damaged", { target = target })
    report("ranged", "damaged", { target = target })
end), 4)
eq("each attack starts over: 4 + 4", counted(function ()
    local target = enemy()

    event("on_shoot_start")
    report("ranged", "damaged", { target = target })
    event("on_shoot_start")
    report("ranged", "damaged", { target = target })
end), 8)
eq("no restore from explosions, damage over time, no-proc profiles, teammates or dogs", counted(function ()
    event("on_sweep_start")
    report("explosion", "damaged")
    report("buff", "damaged")
    report("melee", "damaged", { profile = { name = "x", skip_on_hit_proc = true } })
    report("melee", "damaged", { target = enemy(nil, { breed_type = "player" }) })
    report("melee", "damaged", { target = enemy(nil, { breed_type = "companion" }) })
end), 0)
eq("and those hits used nothing up: 4", counted(function () report("melee", "damaged") end), 4)

-- Invigorating Lashes: 5 per enemy, at most 25 per use.
local function whip_start()
    CLASS.ActionDauntlessWhip.start({ _player_unit = P.unit }, {}, W.t)
end

eq("whip hits are melee hits, so they use up what the last swing left: 5 + 4", counted(function ()
    event("on_sweep_start")
    whip_start()
    report("melee", "damaged", { profile = WHIP })
end), 9)
eq("whip electrocution is not a hit of the whip", counted(function ()
    whip_start()
    report("buff", "damaged", { profile = { name = "dauntless_whip_electrocution" } })
end), 0)

--- Uses up what Restored by Violence has left, so that only the whip restores.
local function exhaust_hits()
    for _ = 1, 4 do
        report("melee", "damaged")
    end
end

counted(exhaust_hits)
eq("whip, three enemies: 15", counted(function ()
    whip_start()

    for _ = 1, 3 do
        report("melee", "damaged", { profile = WHIP })
    end
end), 15)
eq("same use, four more: up to 25", counted(function ()
    for _ = 1, 4 do
        report("melee", "damaged", { profile = WHIP })
    end
end), 10)
eq("a teammate's whip does not start a new use", counted(function ()
    CLASS.ActionDauntlessWhip.start({ _player_unit = P.ally1 }, {}, W.t)
    report("melee", "damaged", { profile = WHIP })
end), 0)
eq("new use, focused variant: 5", counted(function ()
    whip_start()
    report("melee", "damaged", { profile = WHIP_FLAY })
end), 5)

-- Expert Duellist: 5 per block.
eq("block without the talent: nothing", counted(function () event("on_block") end), 0)
P.buff:add(F.buff_instance(Sources.block_buff_name), 7)
step(5)
eq("block: 5", counted(function () event("on_block") end), 5)
eq("two blocks in one step, one activation: 10", counted(function ()
    event("on_block")
    event("on_block")
    activate(7)
end), 10)
P.toughness.damage = 3
step(4)
P.toughness.damage = 3
step(4)
P.toughness.damage = 0
eq("block: a rise just before it is not its own", counted(function () event("on_block") end), 5)
P.toughness.damage = 3
step(4)
eq("block, 3 missing: 2", counted(function ()
    event("on_block")
    frame()
    P.toughness.damage = 0
end), 2)

-- What the meter offers: 25 % per ally, two allies.
do
    local before = Stats.shared_total

    counted(function () report("melee", "died") end)
    eq("Shared: 25 % of 5 for each of two allies", Stats.shared_total - before, 2.5)
end

-- Below full the bar's gain is shared as well, unlike Power Overflow.
P.toughness.damage = 60
step(4)

do
    local before, overflowed, replenished = Stats.shared_total, Stats.overflowed, Stats.replenished

    P.toughness.damage = 40
    step(1)
    eq("below full: 20 replenished", Stats.replenished - replenished, 20)
    eq("below full: 25 % of it for each of two allies", Stats.shared_total - before, 10)
    eq("below full: nothing overflows", Stats.overflowed - overflowed, 0)
    check("below full: not Inactive", hud._estimator.state ~= hud._estimator.STATE_INACTIVE and hud._estimator.state ~= "inactive", hud._estimator.state)
end

check("no warnings while sharing", #W.warnings == 0, table.concat(W.warnings, "; "))

-- ---------------------------------------------------------------------------- Shared Boon off
do
    local tiers = {}

    for name, tier in pairs(ALL_TIERS) do
        tiers[name] = tier
    end

    tiers.dauntless_passive_toughness_sharing = nil
    build(tiers, ALL_RULES)
end

check("without Shared Boon: tracked, not sharing", hud._supported == true and hud._sharing == false)
check("without Shared Boon: no meter", hud._widgets_by_name.meter.content.visible ~= true)
check("without Shared Boon: no share metrics", Stats.has_share_metrics == false)

do
    local before = Stats.shared_total

    eq("without Shared Boon: a kill still counts", counted(function () report("melee", "died", { weakspot = true }) end), 10)
    eq("without Shared Boon: nothing shared", Stats.shared_total - before, 0)
end

-- ---------------------------------------------------------------------------- partly full bar
-- One kill with everything: melee 5, Punishing Shot 5, Revitalising Aura 5, Catechism 5, Restored by
-- Violence 4 = 24.
local function big_kill()
    event("on_sweep_start")
    report("melee", "died", { weakspot = true, stacks = { holy = 1 } })
end

local function chastise_ready(player)
    player.buff.stacks[Sources.chastise_stack_buff_name] = 9
end

build(ALL_TIERS, ALL_RULES, 0, chastise_ready)
eq("five restores on one kill at full: 24", counted(big_kill), 24)

for _, missing in ipairs({ 3, 7, 12, 23, 24, 40 }) do
    local want = math.max(24 - missing, 0)

    -- Hosting: the game applies the melee restore, reports the kill, then applies the talents.
    build(ALL_TIERS, ALL_RULES, missing, function (player)
        chastise_ready(player)
        player.buff._is_server = true
    end)

    local replenished = Stats.replenished
    local got = counted(function ()
        P.toughness.damage = math.max(missing - 5, 0)
        big_kill()
        P.toughness.damage = math.max(missing - 24, 0)
    end)

    eq("hosting, " .. missing .. " missing: overflow", got, want)
    eq("hosting, " .. missing .. " missing: generated is 24", got + Stats.replenished - replenished, 24)

    -- Client: the report arrives first and the bar moves one frame later.
    build(ALL_TIERS, ALL_RULES, missing, chastise_ready)
    replenished = Stats.replenished
    got = counted(function ()
        big_kill()
        W.t = W.t + 0.016
        hud:update(0.016, W.t)
        P.toughness.damage = math.max(missing - 24, 0)
    end)
    step(1)
    eq("client, " .. missing .. " missing: overflow", got, want)
    eq("client, " .. missing .. " missing: generated is 24", got + Stats.replenished - replenished, 24)
end

-- A kill whose restore never reaches the bar must not take room from the kills after it for long.
build({}, {}, 5)
eq("5 missing: a kill's 5 fit", counted(function () report("melee", "died") end), 0)
step(3)
eq("the bar never moved: the next kill's 5 fit again", counted(function () report("melee", "died") end), 0)

-- ---------------------------------------------------------------------------- regeneration at full
local REGENERATIONS = {
    { "Emboldened by Persecution", "dauntless_passive_ranged_kills_restore_toughness_over_time", 5 },
    { "Unburdened", "dauntless_passive_dodge_toughness", 10 / 3 },
    { "Sanctified Retribution", "dauntless_passive_sanctification_toughness_damage_taken", 3 },
    { "Hardened Warrior", "dauntless_passive_toughness_and_tdr", 3 }
}

for _, regeneration in ipairs(REGENERATIONS) do
    local name, buff_name, rate = unpack(regeneration)
    local instance = F.buff_instance(buff_name)

    build({ [buff_name] = 1 }, {}, 0, function (player) player.buff:add(instance) end)
    eq(name .. ": idle", counted(function () end), 0)
    instance._proc_active = true
    eq(name .. ": runs", counted(function () end), rate / 4)
    P.toughness.damage = 30
    step(1)
    eq(name .. ": below full the bar covers it", counted(function () end), 0)
end

build({}, {})
P.buff.stacks[Sources.stamina_regen_buff_name] = 1
eq("Effort Brings Reward: 10 over 3 s", counted(function () end), 10 / 3 / 4)
P.buff.stacks[Sources.stamina_regen_buff_name] = 0
eq("Effort Brings Reward: ended", counted(function () end), 0)

build({ [Sources.coherency_buff_name] = 1 }, {})
eq("Strength in Congregation: 1 per second for each of two allies", counted(function () end), 0.5)
P.coherency.units = { [P.unit] = true }
eq("Strength in Congregation: alone", counted(function () end), 0)

build({ [Sources.sanctified_buff_name] = 1 }, {})
nearby = { enemy({ holy = 1 }), enemy({ flamer_assault = 3 }), enemy(), enemy({ holy = 1 }) }
HEALTH_ALIVE[nearby[4]] = nil
step(4)
eq("Sanctified Restoration: two living burning enemies", counted(function () end), 3 / 4)

for i = 1, 9 do
    nearby[i] = enemy({ holy = 1 })
end

step(4)
eq("Sanctified Restoration: at most 7.5 per second", counted(function () end), 7.5 / 4)

do
    local before = searches

    step(40)
    check("Sanctified Restoration: one search a second", searches - before >= 9 and searches - before <= 11, searches - before)
    P.toughness.damage = 50
    nearby = {}
end

build({}, {})

do
    local before = searches

    step(8)
    check("no search without the talent", searches == before, searches - before)
end

-- The gauge's ceiling: every regeneration at its highest rate, with three allies.
do
    local tiers = {
        [Sources.coherency_buff_name] = 1,
        [Sources.sanctified_buff_name] = 1,
        dauntless_passive_spent_stamina_replenish_toughness = 1
    }

    for _, regeneration in ipairs(REGENERATIONS) do
        tiers[regeneration[2]] = 1
    end

    eq("ceiling", Sources.available_max_fraction({ talent_extension = F.talent_ext(tiers) }), 0.05 + 0.1 / 3 + 0.03 + 0.03 + 0.1 / 3 + 0.03 + 0.075)
    eq("ceiling without talents", Sources.available_max_fraction({ talent_extension = F.talent_ext({}) }), 0)
end

-- ---------------------------------------------------------------------------- blessings
local PREFIX = "weapon_trait_bespoke_"

local function with_blessing(name, template, options)
    build({}, {}, 0, function (player)
        local instance = F.buff_instance(PREFIX .. name, template, options)

        instance._ctx.item_slot_name = options and options.slot
        instance._ctx.item = options and options.item
        player.buff._is_server = options and options.host
        player.buff:add(instance, 3)
    end)
end

for _, name in ipairs({ "crossbow_p1_toughness_on_elite_kills", "meltagun_p1_toughness_on_elite_kills", "stubrevolver_p1_toughness_on_elite_kills", "shotgun_p3_toughness_on_close_range_kills" }) do
    with_blessing(name, { toughness_fixed_percentage = 0.05 }, { override = { toughness_fixed_percentage = 0.18 } })
    P.buff.sb.toughness_replenish_modifier = 2
    W.positions[P.unit] = 0
    eq(name .. ": the tier's 18 per kill, no stat buffs", counted(function ()
        report("ranged", "died", { target = enemy(nil, { breed_type = "minion", tags = { elite = true } }), at = 5 })
    end), 18)
    eq(name .. ": its activation counts nothing", counted(function () activate(3) end), 0)
end

for _, name in ipairs({ "chainsword_2h_p1", "chainsword_2h_p2", "maul_2h_p1" }) do
    with_blessing(name .. "_toughness_recovery_on_multiple_hits", { buff_data = { replenish_percentage = 0.5 } }, { override = { buff_data = { replenish_percentage = 0.12 } } })
    P.buff.sb.toughness_replenish_modifier = 1.5
    eq("Momentum on " .. name .. ": the tier's 12 x 1.5", counted(function () activate(3) end), 18)
end

with_blessing("combatsword_shield_p1_toughness_recovery_on_chained_attacks", { toughness_fixed_percentage = 0.05 }, { slot = "slot_primary" })
eq("Confident Strike: its activation counts nothing", counted(function () activate(3) end), 0)
eq("Confident Strike: from the second chained hit", counted(function ()
    event("on_sweep_finish", { num_hit_units = 1, combo_count = 0 })
    event("on_sweep_finish", { num_hit_units = 1, combo_count = 1 })
    event("on_sweep_finish", { num_hit_units = 2, combo_count = 2 })
end), 10)

local shots = { num_shots = 0 }

with_blessing("flamer_p1_toughness_on_continuous_fire", { toughness_fixed_percentage = 0.02, continuous_fire_step = 2 }, { data = { shooting_status_component = shots }, slot = "slot_primary" })
eq("Inspiring Barrage: steps 1 and 2", counted(function ()
    for i = 1, 5 do
        shots.num_shots = i
        event("on_ammo_consumed")
    end
end), 2 + 4)

-- Slow and Steady: the tier's percentage times the wind-up steps (at most 3), on the first hit after them.
local CHARGE = "maul_2h_p1_toughness_on_hit_based_on_charge_time"
local MAUL = { name = "maul" }

local function maul_hit(target)
    event("on_hit", { attack_type = "melee", attacked_unit = target or enemy(), attacking_item = MAUL, target_index = 1, target_number = 1 })
end

local function swing(steps, hits)
    for _ = 1, steps do
        event("on_windup_trigger")
    end

    event("on_sweep_start")

    for _ = 1, hits do
        maul_hit()
    end

    event("on_sweep_finish", { num_hit_units = hits, combo_count = 0 })
end

for _, host in ipairs({ false, true }) do
    local machine = host and "host: " or "client: "

    Managers.state.game_session = { is_server = function () return host end }
    with_blessing(CHARGE, { toughness_fixed_percentage = 0.05 }, { slot = "slot_primary", item = MAUL, host = host, override = { toughness_fixed_percentage = 0.08 } })
    P.buff.sb.toughness_replenish_modifier = 2
    eq(machine .. "Slow and Steady: two steps, three enemies: 16, no stat buffs", counted(function () swing(2, 3) end), 16)
    eq(machine .. "Slow and Steady: five steps count as three", counted(function () swing(5, 1) end), 24)
    eq(machine .. "Slow and Steady: no wind-up", counted(function () swing(0, 1) end), 0)
    eq(machine .. "Slow and Steady: a miss forgets the wind-up", counted(function () swing(2, 0) swing(0, 1) end), 0)
    eq(machine .. "Slow and Steady: a weapon change forgets it", counted(function ()
        event("on_windup_trigger")
        event("on_wield")
        swing(0, 1)
    end), 0)
    eq(machine .. "Slow and Steady: its activations count nothing", counted(function () activate(3) end), 0)
    P.components.inventory.wielded_slot = "slot_secondary"
    eq(machine .. "Slow and Steady: another weapon in hand", counted(function () swing(2, 1) end), 0)
    P.components.inventory.wielded_slot = "slot_primary"
    eq(machine .. "Slow and Steady: kept through the once-a-second refresh", counted(function ()
        event("on_windup_trigger")
        step(5)
        swing(0, 1)
    end), 8)
    eq(machine .. "Slow and Steady: a barrel counts, and nothing is left for the enemy after it", counted(function ()
        event("on_windup_trigger")
        event("on_sweep_start")
        maul_hit(enemy(nil, { breed_type = "prop", tags = {} }))
        maul_hit()
        event("on_sweep_finish", { num_hit_units = 1, combo_count = 0 })
    end), 8)

    -- The bar shows the restore of the hit long before the sweep ends, or on a client after it.
    for _, case in ipairs(host and { { 1, 7 }, { 1, 12 } } or { { 1, 12 }, { 5, 12 }, { 5, 7 }, { 10, 7 } }) do
        local shown, length = case[1], case[2]

        for _, missing in ipairs({ 40, 24, 16, 10, 0 }) do
            P.toughness.damage = missing
            step(4)
            eq(string.format("%sSlow and Steady: %d missing, %d frames from the hit to the end, bar after %d", machine, missing, length, shown), counted(function ()
                event("on_windup_trigger")
                event("on_windup_trigger")
                event("on_sweep_start")
                maul_hit()

                for passed_frames = 1, math.max(shown, length) do
                    if passed_frames == shown then
                        P.toughness.damage = math.max(missing - 16, 0)
                    end

                    frame()

                    if passed_frames == length then
                        event("on_sweep_finish", { num_hit_units = 1, combo_count = 0 })
                    end
                end
            end), math.max(16 - missing, 0))
        end
    end

    -- An enemy the client only found while re-simulating: the game queued no hit, and the restore may be done.
    if not host then
        P.toughness.damage = 10
        step(4)
        eq("client: Slow and Steady: a hit without an event, 10 missing, the bar just before the end", counted(function ()
            event("on_windup_trigger")
            event("on_windup_trigger")
            event("on_sweep_start")
            P.toughness.damage = 0
            frame()
            event("on_sweep_finish", { num_hit_units = 1, combo_count = 0 })
        end), 6)
    end
end

Managers.state.game_session = nil

-- ---------------------------------------------------------------------------- the gauge
-- The ceiling the meter compares the rate with grows with her replenishment, as the rate does.
build({ dauntless_passive_toughness_sharing = 1, [Sources.coherency_buff_name] = 1 }, {})

do
    local estimator, ceilings = hud._estimator, {}
    local sample = estimator.sample

    estimator.sample = function (self, ...)
        ceilings[#ceilings + 1] = select(5, ...)

        return sample(self, ...)
    end
    step(1)
    P.buff.sb.toughness_replenish_modifier = 1.5
    step(1)
    P.buff.sb.toughness_replenish_modifier = 1
    estimator.sample = nil
    check("the ceiling grows with the replenishment", ceilings[1] > 0 and near(ceilings[2], 1.5 * ceilings[1]), tostring(ceilings[1]) .. " " .. tostring(ceilings[2]))
end

-- ---------------------------------------------------------------------------- buffs the game deleted
do
    --- What the game's class system does to a deleted object: any access but the raw flag raises an error.
    local function delete(instance)
        for key in pairs(instance) do
            instance[key] = nil
        end

        instance.__deleted = true
        setmetatable(instance, { __index = function (_, key) error("Cannot access property " .. tostring(key)) end })
    end

    local dodge = F.buff_instance("dauntless_passive_dodge_toughness", nil, { proc_active = true })
    local charge = F.buff_instance(PREFIX .. CHARGE, { toughness_fixed_percentage = 0.05 })

    build(ALL_TIERS, ALL_RULES, 0, function (player)
        player.buff:add(dodge)
        player.buff:add(charge)
    end)
    check("regeneration before a talent change", Pulses.active_continuous_fraction() > 0)
    event("on_windup_trigger")
    P.buff:remove(dodge)
    P.buff:remove(charge)
    delete(dodge)
    delete(charge)

    local fine, message = pcall(function ()
        event("on_sweep_start")
        event("on_windup_trigger")
        event("on_sweep_finish", { num_hit_units = 1, combo_count = 0 })

        return Pulses.active_continuous_fraction()
    end)

    check("deleted buffs raise no error", fine and #W.warnings == 0, message .. " " .. tostring(W.warnings[1]))
    W.warnings = {}
end

-- An undecided kill does not reach the next mission.
build(ALL_TIERS, ALL_RULES, 0, function (player) player.buff._is_server = true end)
report("ranged", "died", { stacks = { holy = 1 } })
mod.on_game_state_changed("exit", "StateGameplay")
build(ALL_TIERS, ALL_RULES, 0, function (player) player.buff._is_server = true end)
eq("an undecided kill is forgotten with the mission", Stats.overflowed, 0)

-- ---------------------------------------------------------------------------- refused restores
local STATES = {
    { "fire or gas", function () P.buff.keywords.prevent_toughness_replenish_except_abilities = true end, 0, 1 },
    { "except combat abilities", function () P.buff.keywords.prevent_toughness_replenish_except_all_combat_abilities = true end, 0, 1 },
    { "prevented", function () P.buff.keywords.prevent_toughness_replenish = true end, 0, 0 },
    { "knocked down", function () P.components.character_state.state_name = "knocked_down" end, 0, 0 }
}

for _, state in ipairs(STATES) do
    local name, enter, plain, whip = unpack(state)
    local regeneration = F.buff_instance("dauntless_passive_dodge_toughness", nil, { proc_active = true })

    build(ALL_TIERS, ALL_RULES, 0, function (player)
        chastise_ready(player)
        player.buff:add(F.buff_instance(Sources.block_buff_name), 7)
        player.buff:add(F.buff_instance(PREFIX .. "crossbow_p1_toughness_on_elite_kills", { toughness_fixed_percentage = 0.18 }), 3)
    end)
    enter()
    eq(name .. ": kill, block and blessing", counted(function ()
        big_kill()
        report("ranged", "died", { target = enemy(nil, { breed_type = "minion", tags = { elite = true } }) })
        event("on_block")
    end), plain)
    eq(name .. ": Neural Whip", counted(function ()
        whip_start()
        report("melee", "damaged", { profile = WHIP })
    end), whip * 5)
    P.buff:add(regeneration)
    step(5)
    eq(name .. ": regeneration", counted(function () end), plain)
end

for _, reason in ipairs({ "dauntless_banner", "dauntless_whip" }) do
    for _, keyword in ipairs({ "prevent_toughness_replenish_except_abilities", "prevent_toughness_replenish_except_all_combat_abilities" }) do
        local buff = F.buff_ext()

        buff.keywords[keyword] = true
        check(reason .. " passes " .. keyword, mod._blocked_replenish.is_blocked(nil, nil, buff, reason) == false)
    end
end

-- ---------------------------------------------------------------------------- re-simulation
build(ALL_TIERS, ALL_RULES, 0, function (player)
    local charge = F.buff_instance(PREFIX .. CHARGE, { toughness_fixed_percentage = 0.05 })
    local chain = F.buff_instance(PREFIX .. "combatsword_shield_p1_toughness_recovery_on_chained_attacks", { toughness_fixed_percentage = 0.05 })

    player.buff:add(charge, 3)
    player.buff:add(chain, 4)
end)

local unit_data = P.unit.ext.unit_data_system

eq("re-simulated wind-ups and sweeps count nothing", counted(function ()
    unit_data.is_resimulating = true
    swing(2, 1)
    event("on_sweep_finish", { num_hit_units = 1, combo_count = 1 })
    event("on_sweep_finish", { num_hit_units = 1, combo_count = 2 })
    unit_data.is_resimulating = false
end), 0)
eq("a re-simulated sweep start does not renew Restored by Violence", counted(function ()
    local target = enemy()

    event("on_sweep_start")
    report("melee", "damaged", { target = target })
    unit_data.is_resimulating = true
    event("on_sweep_start")
    unit_data.is_resimulating = false
    report("melee", "damaged", { target = target })
end), 4)
counted(exhaust_hits)
eq("a re-simulated whip start does not renew the limit", counted(function ()
    whip_start()

    for _ = 1, 5 do
        report("melee", "damaged", { profile = WHIP })
    end

    unit_data.is_resimulating = true
    whip_start()
    unit_data.is_resimulating = false
    report("melee", "damaged", { profile = WHIP })
end), 25)

-- ---------------------------------------------------------------------------- class switch
build(ALL_TIERS, ALL_RULES, 0, function (player)
    chastise_ready(player)
    player.buff:add(F.buff_instance(PREFIX .. CHARGE, { toughness_fixed_percentage = 0.05 }), 3)
    player.buff:add(F.buff_instance("dauntless_passive_dodge_toughness", nil, { proc_active = true }))
end)
event("on_sweep_start")
event("on_windup_trigger")
whip_start()
report("melee", "damaged", { profile = WHIP })

local sister = P

P = F.make_player(W, "zealot", { max = 100, damage = 0, tiers = {} })
step(5)
check("switched to the Zealot", mod._active_pulses == mod._pulses_zealot and hud._sharing == false)
check("nothing left enabled", Pulses.enabled == false and Pulses.unit == nil and Pulses.buff_extension == nil)
eq("nothing left queued", Pulses.pending_excess, 0)
eq("no trackers left", Pulses.hit_fraction + Pulses.whip_fraction, 0)
eq("no regeneration left", Pulses.active_continuous_fraction(), 0)
eq("the Zealot's melee kill: 5, none of the Sister's talents", counted(function () report("melee", "died", { weakspot = true, stacks = { holy = 1 } }) end), 5)
eq("the old unit's kills count nothing", counted(function () report("melee", "died", { attacker = sister.unit }) end), 0)

P = F.make_player(W, "dauntless", { max = 100, damage = 0, tiers = ALL_TIERS, rules = ALL_RULES })
step(5)
check("back to the Sister Novitiate", mod._active_pulses == Pulses and hud._sharing == true)
eq("a hit before the new unit attacks: nothing", counted(function () report("melee", "damaged") end), 0)
eq("and her kill: 5 + 5", counted(function () report("melee", "died", { weakspot = true }) end), 10)

-- ---------------------------------------------------------------------------- TEMPORARY solo comparison
do
    local truth = mod._debug_truth
    local game = W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler
    local toughness_extension = { _unit = P.unit, max_toughness = function () return 100 end }
    local proc = loadstring("local game, ext = ... return function (params, template_data, template_context) game(ext, 5, 0, params) return end", "@scripts/settings/buff/dauntless_buff_templates.lua")(game, toughness_extension)

    truth.reset()
    W.infos = {}

    for _, name in ipairs({ Sources.weakspot_kill_buff_name, Sources.burning_kill_buff_name, "dauntless_keystone_auto_chastise" }) do
        proc("dauntless_talent", nil, { template = { name = name } })
    end

    game(toughness_extension, 5, 0, "dauntless_whip")
    game(toughness_extension, 5, 0, "dauntless_banner")
    P.buff.stacks[Sources.chastise_stack_buff_name] = 9
    report("ranged", "died", { weakspot = true, stacks = { holy = 1 } })
    frame()
    frame()
    whip_start()
    report("melee", "damaged", { profile = WHIP })
    truth.report()

    local log = table.concat(W.infos, "\n")

    for _, key in ipairs({ "dauntless_talent:" .. Sources.weakspot_kill_buff_name, "dauntless_talent:" .. Sources.burning_kill_buff_name, "dauntless_talent:dauntless_keystone_auto_chastise", "dauntless_whip" }) do
        local line = log:match("truth reason=" .. key:gsub("%p", "%%%0") .. " [^\n]*")

        check("comparison: " .. key .. " has the game's and the mod's figure", line ~= nil and line:find("calls=1", 1, true) and line:find("5.0", line:find("|", 1, true), true) ~= nil, line or log)
    end

    local banner = log:match("truth reason=dauntless_banner [^\n]*")

    check("comparison: Icon of Purity is ally support", banner ~= nil and banner:find("(ally)", 1, true) ~= nil, banner)
end

-- ---------------------------------------------------------------------------- localization
do
    local saved = Localize

    Localize = function (key) return "[" .. key .. "]" end

    local fallback = dofile(root .. "/OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_localization.lua")

    check("an unresolved name falls back to Shared Boon", fallback.hud_title_dauntless.en == "Shared Boon", fallback.hud_title_dauntless.en)
    Localize = function (key) return ({ loc_dauntless_passive_toughness_sharing_name = "Geteilter Segen" })[key] or key end

    local texts = dofile(root .. "/OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_localization.lua")

    check("the game's own name is the title", texts.hud_title_dauntless.en == "Geteilter Segen", texts.hud_title_dauntless.en)

    for _, language in ipairs({ "en", "fr", "de", "it", "es", "pl", "pt-br", "ru", "ja", "ko", "zh-cn", "zh-tw" }) do
        for _, key in ipairs({ "mod_description", "overflow_meter_group_tooltip" }) do
            local text = texts[key][language]

            check(key .. " names all three talents in " .. language, text and text:find("Geteilter Segen", 1, true) and text:find("Power Overflow", 1, true) and text:find("Born Leader", 1, true) and true or false, text)
        end
    end

    Localize = saved
end

-- ---------------------------------------------------------------------------- no garbage per sample
do
    build({ [Sources.coherency_buff_name] = 1, [Sources.sanctified_buff_name] = 1 }, {}, 0, function (player)
        player.buff:add(F.buff_instance("dauntless_passive_dodge_toughness", nil, { proc_active = true }))
    end)
    nearby = { enemy({ holy = 1 }), enemy({ holy = 1 }) }
    Pulses.active_continuous_fraction()
    collectgarbage()
    collectgarbage("stop")

    local before = collectgarbage("count")

    for i = 1, 1000 do
        W.t = W.t + 0.25
        Pulses.active_continuous_fraction()
    end

    local grown = collectgarbage("count") - before

    collectgarbage("restart")
    check("1000 samples allocate nothing", grown < 1, grown .. " KB")
    nearby = {}
end

check("no warnings at the end", #W.warnings == 0, table.concat(W.warnings, "; "))
print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
