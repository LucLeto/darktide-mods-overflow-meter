-- Checks the Hive Scum (`broker`) source and pulse modules through the whole mod: every restore at full,
-- partly full and below full, as host and as client, refused restores, re-simulation, other units, and the
-- tick counts, Vulture's Mark and Precision Violence against small simulations of the game's own rules.
-- Usage: luajit -joff broker.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1] or (here .. "/../..")
local W = dofile(here .. "/env.lua")(root)
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local Stats = mod._stats
local Sources = mod._sources_broker
local Pulses = mod._pulses_broker
local PlayerUnitBuffExtension = CLASS.PlayerUnitBuffExtension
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

-- Ten minutes into a mission. The step times are products of a step number and 1/52, and in the first minute
-- their rounding makes a few periods of an interval buff one step shorter.
W.t = 600

local function eq(name, got, want)
    check(name, near(got, want), tostring(got) .. ", expected " .. tostring(want))
end

-- ---------------------------------------------------------------------------- world
local DT = 1 / 52
local FRAME = 1 / 120
local HOSTS = { false, true }
local MACHINES = { [false] = "client", [true] = "host" }

local CLOSE_KILL = "broker_passive_restore_toughness_on_close_ranged_kill"
local MELEE_HIT = "broker_passive_restore_toughness_on_weakspot_kill"
local TOXIN = "broker_passive_replenish_toughness_while_toxined_enemies_in_proximity"
local BROKEN = "broker_passive_stun_immunity_on_toughness_broken"
local MARK_TALENT = "broker_keystone_vultures_mark_on_kill"
local MARK = "vultures_mark"
local FRENZY = "broker_keystone_adrenaline_junkie_proc"
local FRENZY_RULE = "broker_keystone_adrenaline_junkie_restore_toughness"
local SYRINGE = "broker_keystone_chemical_dependency"
local SYRINGE_RULE = "broker_keystone_chemical_dependency_sub_2_toughness"
local INJECTION = "syringe_broker_buff"
local FIELD = "syringe_broker_buff_stimm_field"
local BARRAGE = "broker_syringe_toughness_restore"
local REGAIN = "broker_syringe_toughness_over_time"
local LINGER_RULE = "broker_stimm_field_linger"

local is_host = false
local P, hud

Managers.state.game_session = { is_server = function () return is_host end }

-- The last fixed step before the current frame's time.
Managers.state.extension.latest_fixed_t = function () return math.floor(W.t / DT + 1e-6) * DT end

--- Runs frames for a while. `each` is called at the start of every frame, before the bar is read.
local function run(seconds, each)
    local stop = W.t + seconds - 1e-9

    while W.t < stop do
        W.t = W.t + FRAME

        if each then
            each()
        end

        hud:update(FRAME, W.t)
    end
end

--- Runs until the server's bar comes back with a client's own action.
-- number: round_trip seconds; without a connection the mod takes 0.08
local function travel(round_trip)
    hud:update(0, W.t)
    run((round_trip or 0.08) + 3 * DT)
end

local deleted_mt = { __index = function (_, k) error("access to " .. tostring(k) .. " of a deleted buff") end }

--- A buff instance with what the game's classes offer, on the unit unless `loose` is set.
local function buff(name, options)
    options = options or {}

    local instance = F.buff_instance(name, nil, { owner = options.owner, data = options.data })
    local start_t = options.start_t or Managers.state.extension:latest_fixed_t()

    instance._ctx.first_time_affected = options.first_time_affected
    instance._start_time = start_t
    instance._next_interval_t = start_t + 1
    instance._active_start_time = options.active_t or start_t
    instance.owner_unit = function (self) return self._ctx.owner_unit end
    instance.template_data = function (self) return self._template_data end
    instance.start_time = function (self) return self._start_time end
    instance.active_start_time = function (self) return self._active_start_time end

    return instance
end

--- The unit gets a buff, as `_add_buff` does it: the hook runs before the buff is in the list.
local function add(instance, extension)
    extension = extension or P.buff
    PlayerUnitBuffExtension._on_add_buff(extension, instance)
    extension:add(instance)

    return instance
end

--- The game removes and deletes a buff: nothing but the raw fields can be read afterwards.
local function remove(instance)
    P.buff:remove(instance)

    for k, v in pairs(instance) do
        if type(v) == "function" then
            instance[k] = nil
        end
    end

    instance.__deleted = true
    setmetatable(instance, deleted_mt)
end

--- Starts a mission as a Hive Scum.
local function build(host, options)
    options = options or {}
    is_host = host
    P = F.make_player(W, "broker", { max = 100, damage = options.damage or 0, tiers = options.tiers, rules = options.rules })
    P.buff._is_server = host
    P.components.inventory = { wielded_slot = "slot_primary" }
    W.positions = { [P.unit] = 0 }

    if options.setup then
        options.setup(P)
    end

    mod.on_game_state_changed("enter", "StateGameplay")
    hud = W.new_hud()
    run(1.5)
end

--- Returns what `fn` adds to Overflowed, the samples after it included.
local function counted(fn)
    local before = Stats.overflowed

    fn()
    run(1)

    return Stats.overflowed - before
end

local PLAIN = { name = "plain" }
local COUNTS_AS_RANGED = { name = "thrown", count_as_ranged_attack = true }
-- A second attack that finishes an enemy, for Hyper-Critical or a blessing, and the Saw's tick.
local HYPER_CRITICAL = { name = "default" }
local KILLING_BLOW = { name = "killing_blow" }
local SAW_TICK = { name = "saw_heavy_sticky_rip", skip_on_hit_proc = true }

local function report(attack_type, options)
    options = options or {}

    local target = options.target

    if target == nil then
        target = F.enemy(options.tags)
    elseif target == false then
        target = nil
    end

    -- Units stand where `W.positions` says; the local one at 0.
    CLASS.AttackReportManager.add_attack_result({}, options.profile or PLAIN, target, options.attacker or P.unit, nil, options.at, options.weakspot or false, 10, options.result or "died", attack_type, 1, options.crit or false)
end

local function event(name, params, extension)
    PlayerUnitBuffExtension.add_proc_event(extension or P.buff, name, params or {})
end

--- The event of an own melee hit, which every machine queues itself.
local function hit_event(index, weakspot, crit, more)
    local params = { attack_type = "melee", target_index = index, hit_weakspot = weakspot, is_critical_strike = crit, is_instakill = false }

    for k, v in pairs(more or {}) do
        params[k] = v
    end

    event("on_hit", params)
end

--- The server's report of an own melee hit that does not kill. Only a client needs it for Precision Violence.
local function hit_report(target, weakspot, crit, profile)
    report("melee", { target = target, weakspot = weakspot, crit = crit, profile = profile, result = "damaged" })
end

--- An own melee hit as the game deals it: the event, and the report the server sends for it.
local function hit(index, weakspot, crit)
    local target = F.enemy()

    hit_event(index, weakspot, crit, { attacked_unit = target })
    hit_report(target, weakspot, crit)
end

local ALL_TIERS = {
    [CLOSE_KILL] = 1,
    [MELEE_HIT] = 1,
    [TOXIN] = 1,
    [BROKEN] = 1,
    [MARK_TALENT] = 1
}
local ALL_RULES = {
    [FRENZY_RULE] = true,
    [SYRINGE_RULE] = true
}

--- Checks one restore on both machines: all of it overflows at full, the rest of it when partly full, and
-- nothing below full. `fn` triggers it once and leaves the bar alone; the bar moves a frame later, or after the
-- round trip where a client's own game shows it first.
local function check_restore(name, options, points, fn, is_predicted)
    local function wait(host)
        if is_predicted and not host then
            travel()
        else
            hud:_track_bar_gain()
        end
    end

    for i = 1, 2 do
        local host = HOSTS[i]
        local label = name .. " (" .. MACHINES[host] .. ") "

        build(host, options)
        eq(label .. "at full", counted(fn), points)

        build(host, options)
        P.toughness.damage = 1.5
        run(0.5)
        eq(label .. "with 1.5 missing", counted(function ()
            fn()
            wait(host)
            P.toughness.damage = 0
        end), math.max(points - 1.5, 0))

        build(host, options)
        P.toughness.damage = 100
        run(0.5)
        eq(label .. "on an empty bar", counted(function ()
            fn()
            wait(host)
            P.toughness.damage = math.max(100 - points, 0)
        end), math.max(points - 100, 0))
    end
end

--- Checks that the game's refusals are followed: none of these restores counts.
local function check_refused(name, options, points, fn, given_in_fire)
    build(false, options)
    P.components.character_state.state_name = "knocked_down"
    eq(name .. " while knocked down", counted(fn), 0)
    P.components.character_state.state_name = "dead"
    eq(name .. " while dead", counted(fn), 0)
    P.components.character_state.state_name = "walking"

    for _, keyword in ipairs({ "prevent_toughness_replenish_except_abilities", "prevent_toughness_replenish_except_all_combat_abilities" }) do
        build(false, options)
        P.buff.keywords[keyword] = true
        eq(name .. " with " .. keyword, counted(fn), given_in_fire and points or 0)
    end

    build(false, options)
    P.buff.keywords.prevent_toughness_replenish = true
    eq(name .. " with every restore refused", counted(fn), 0)
end

-- ---------------------------------------------------------------------------- registration and settings
check("no warnings at load", #W.warnings == 0, table.concat(W.warnings, "; "))
check("registered", mod._sources_by_archetype.broker == Sources and mod._pulses_by_archetype.broker == Pulses)
eq("nothing is shared", Sources.share_fraction, 0)
check("no replenish handler", Pulses.on_replenish_percentage == nil)
check("statistics only", Sources.continuous_when_full == false and Sources.has_inactive_state == false and #Sources.adapters == 0 and Sources.available_max_fraction({}) == 0)

do
    local blessings, continuous = 0, 0

    for name in pairs(Sources.weapon_toughness_proc_templates) do
        blessings = blessings + 1
        continuous = continuous + (Sources.continuous_fire_templates[name] and 1 or 0)
    end

    check("ten blessings, four of them continuous fire", blessings == 10 and continuous == 4)
    check("no blessing without a buff", Sources.weapon_toughness_proc_templates.weapon_trait_bespoke_needlepistol_p1_toughness_on_crit_kills == nil)
    check("no multi-hit blessing", next(Sources.multiple_hits_templates) == nil)

    for _, name in ipairs({ CLOSE_KILL, MELEE_HIT, TOXIN, BROKEN, MARK, FRENZY, SYRINGE }) do
        check("restores without a reason: " .. name, Sources.nil_reason_templates[name] == true)
    end

    check("Barrage and Regain have a reason", not Sources.nil_reason_templates[BARRAGE] and not Sources.nil_reason_templates[REGAIN])
end

-- The numbers come from the game's settings: other values there change the sources.
do
    local talent_settings = W.modules["scripts/settings/talent/talent_settings"]
    local templates = W.modules["scripts/settings/toughness/archetype_toughness_templates"]
    local saved_broker, saved_stimm, saved_template = talent_settings.broker, talent_settings.broker_stimm, templates.broker

    local function stimm(bonus, amount)
        return { buff_data = { stat_buffs = bonus and { toughness_replenish_modifier = bonus }, buff_params = amount and { toughness_amount = amount } } }
    end

    talent_settings.broker = {
        [CLOSE_KILL] = { toughness_percentage = 0.11, toughness_elites = 0.12 },
        [MELEE_HIT] = { default = 0.13, weakspot = 0.14, critical = 0.15 },
        [TOXIN] = { toughness_amount = 0.02, max_enemies = 7 },
        [BROKEN] = { toughness = 0.6 },
        [MARK_TALENT] = { toughness_percent = 0.16, max_stacks = 4 },
        [SYRINGE] = { sub_2_toughness_grant = 0.7 },
        broker_keystone_adrenaline_junkie = { sub_5_toughness_per_tick = 0.08 },
        combat_ability = { stimm_field = { life_time = 21, sub_1_life_time = 6 } }
    }
    talent_settings.broker_stimm = {
        broker_stimm_durability_1 = stimm(0.01, 0.09),
        broker_stimm_durability_2 = stimm(0.02),
        broker_stimm_durability_3 = stimm(0.03),
        broker_stimm_durability_4 = stimm(0.04),
        broker_stimm_durability_5a = stimm(0.05),
        broker_stimm_durability_5b = stimm(nil, 0.17)
    }
    templates.broker = { recovery_percentages = { melee_kill = 0.18 } }

    local s = mod:io_dofile("OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_sources_broker")
    local read = {
        s.close_kill_fraction, 0.11, s.close_kill_elite_fraction, 0.12, s.melee_hit_fraction, 0.13, s.melee_hit_weakspot_fraction, 0.14,
        s.melee_hit_critical_weakspot_fraction, 0.15, s.toxin_fraction_per_enemy, 0.02, s.toxin_max_enemies, 7, s.broken_fraction, 0.6,
        s.mark_kill_fraction, 0.16, s.marks_needed, 4, s.syringe_fraction, 0.7, s.frenzy_tick_fraction, 0.08, s.field_life_time, 21,
        s.field_linger_life_time, 6, s.barrage_fraction, 0.09, s.regain_fraction, 0.17, s.melee_kill_base_fraction, 0.18
    }

    for i = 1, #read, 2 do
        eq("settings value " .. (i + 1) / 2, read[i], read[i + 1])
    end

    for i = 1, 5 do
        eq("stimm bonus " .. i, s.stimm_bonuses[i].bonus, i / 100)
    end

    talent_settings.broker, talent_settings.broker_stimm, templates.broker = saved_broker, saved_stimm, saved_template
end

-- ---------------------------------------------------------------------------- kills
local KILLS = { tiers = { [CLOSE_KILL] = 1 } }

check_restore("melee kill", {}, 5, function () report("melee") end)
check_restore("Voice of Tertium", KILLS, 8, function () report("ranged", { at = 5 }) end)
check_restore("Voice of Tertium, Elite", KILLS, 15, function () report("ranged", { at = 5, tags = { elite = true } }) end)
check_restore("Voice of Tertium, Specialist", KILLS, 15, function () report("ranged", { at = 5, tags = { special = true } }) end)
check_restore("Voice of Tertium, counts as ranged", KILLS, 8, function () report("explosion", { at = 5, profile = COUNTS_AS_RANGED }) end)
check_refused("melee kill", {}, 5, function () report("melee") end)
check_refused("Voice of Tertium", KILLS, 8, function () report("ranged", { at = 5 }) end)

for i = 1, 2 do
    local label = " (" .. MACHINES[HOSTS[i]] .. ")"

    build(HOSTS[i], { tiers = ALL_TIERS, rules = ALL_RULES })
    W.positions[P.unit] = 100
    eq("at exactly 12.5 m" .. label, counted(function () report("ranged", { at = 112.5 }) end), 8)
    eq("beyond 12.5 m" .. label, counted(function () report("ranged", { at = 112.6 }) end), 0)
    eq("place unknown" .. label, counted(function () report("ranged") end), 0)
    eq("enemy unknown counts as an ordinary one" .. label, counted(function () report("ranged", { at = 100, target = false }) end), 8)
    eq("a hit is no kill" .. label, counted(function () report("ranged", { at = 100, result = "damaged" }) end), 0)
    eq("toxin kill" .. label, counted(function () report("buff", { at = 100, tags = { elite = true }, profile = { name = "toxin_variant_3" } }) end), 0)
    eq("explosion kill" .. label, counted(function () report("explosion", { at = 100, tags = { elite = true } }) end), 0)
    eq("a teammate's kills" .. label, counted(function ()
        report("ranged", { at = 100, attacker = P.ally1 })
        report("melee", { at = 100, attacker = P.ally1 })
    end), 0)
    eq("two kills of one shot" .. label, counted(function ()
        report("ranged", { at = 100 })
        report("ranged", { at = 101, tags = { elite = true } })
    end), 23)
end

build(false, {})
eq("a melee hit is no kill", counted(function () report("melee", { result = "damaged" }) end), 0)
eq("ranged kill without the talent", counted(function () report("ranged", { at = 0, tags = { elite = true } }) end), 0)

build(false, KILLS)
P.buff.sb.toughness_replenish_modifier = 1.3
P.buff.sb.toughness_replenish_multiplier = 0.5
P.buff.sb.toughness_melee_replenish = 1.2
eq("melee kill with stat buffs", counted(function () report("melee") end), 5 * 1.5 * 0.5)
eq("Voice of Tertium with stat buffs", counted(function () report("ranged", { at = 0 }) end), 8 * 1.3 * 0.5)

-- ---------------------------------------------------------------------------- Precision Violence
local HITS = { tiers = { [MELEE_HIT] = 1 } }

check_restore("Precision Violence", HITS, 4, function () hit(1) end)
check_restore("Precision Violence, weakspot", HITS, 8, function () hit(1, true) end)
check_restore("Precision Violence, critical hit", HITS, 8, function () hit(1, false, true) end)
check_restore("Precision Violence, both", HITS, 12, function () hit(1, true, true) end)
check_refused("Precision Violence", HITS, 4, function () hit(1) end)

for i = 1, 2 do
    local label = " (" .. MACHINES[HOSTS[i]] .. ")"

    build(HOSTS[i], HITS)
    eq("body then weakspot pays 4 + 8" .. label, counted(function () hit(1) hit(2, true) hit(3) hit(4, true) end), 12)
    eq("critical swing pays 8 + 12" .. label, counted(function () hit(1, false, true) hit(2, true, true) hit(3, true, true) end), 20)
    eq("weakspot then body pays once" .. label, counted(function () hit(1, true) hit(2) hit(3) end), 8)
    eq("every swing starts at 1" .. label, counted(function () hit(1) hit(2) hit(1) hit(2) end), 8)
    eq("every tick of a stuck weapon counts" .. label, counted(function () hit(1) hit(3) hit(1) hit(1) hit(1) end), 16)
    eq("only melee hits" .. label, counted(function ()
        hit_event(1, true, true, { attack_type = "ranged" })
        report("ranged", { weakspot = true, crit = true, result = "damaged" })
        hit_event(1, false, false, { attack_type = "push" })
        report("push", { result = "damaged" })
    end), 0)
    eq("a swing across context refreshes" .. label, counted(function () hit(1) run(2.5) hit(2) hit(3, true) end), 12)
    eq("a teammate's hits" .. label, counted(function ()
        event("on_hit", { attack_type = "melee", target_index = 1 }, F.buff_ext())
        report("melee", { attacker = P.ally1, result = "damaged" })
    end), 0)
    P.buff.sb.toughness_replenish_modifier = 1.5
    eq("with stat buffs" .. label, counted(function () hit(1) end), 6)

    build(HOSTS[i], {})
    eq("hits without the talent" .. label, counted(function () hit(1, true, true) end), 0)
end

-- The second attack that finishes an enemy: the server gets an event marked as such, a client only its
-- report. It restores as a melee kill and leaves the running attack alone.
build(true, HITS)
eq("Hyper-Critical's kill (host)", counted(function () hit(1, false, true) hit_event(1, false, true, { is_instakill = true }) hit(2, false, true) end), 8)

for _, profile in ipairs({ HYPER_CRITICAL, KILLING_BLOW }) do
    build(false, HITS)
    eq("a finishing attack (client): " .. profile.name, counted(function ()
        hit(1, false, true)
        run(DT)
        report("melee", { crit = true, weakspot = true, profile = profile })
        hit(2, false, true)
    end), 8 + 5)
    eq("a finishing attack before the next swing (client): " .. profile.name, counted(function ()
        hit(1, false, true)
        run(0.5)
        report("melee", { crit = true, profile = profile })
        hit(1)
    end), 8 + 5 + 4)
end

build(false, HITS)
eq("the Saw's tick sends no event", counted(function () hit(1) run(0.4) hit_report(nil, true, true, SAW_TICK) end), 4)
eq("and leaves the hits that wait alone", counted(function ()
    local target = F.enemy()

    hit(1)
    run(0.3)
    hit_event(1, false, false, { attacked_unit = target })
    hit_report(target, true, true, SAW_TICK)
    run(0.1)
    hit_report(target)
end), 8)

-- A host sees the event before the restore, so a rise of the bar just before it is a teammate's.
build(true, HITS)
P.toughness.damage = 4
run(0.5)
eq("a teammate's restore just before the hit (host)", counted(function ()
    P.toughness.damage = 0
    run(FRAME)
    hit(1)
end), 4)

-- ---------------------------------------------------------------------------- Precision Violence on a client
--- Queues the events of one swing; `...` are the enemies it hits.
local function swing(...)
    for i = 1, select("#", ...) do
        hit_event(i, false, false, { attacked_unit = (select(i, ...)) })
    end
end

local A, B, C, D = F.enemy(), F.enemy(), F.enemy(), F.enemy()

build(false, HITS)
eq("a hit without a report is none", counted(function () swing(A) end), 0)
run(1)
P.unit.ext.unit_data_system.is_resimulating = true
eq("the event alone while re-simulating", counted(function () swing(A) end), 0)
P.unit.ext.unit_data_system.is_resimulating = false

-- Damage that reaches the server between the own hit and the restore leaves room for it.
build(false, HITS)
eq("damage before the report", counted(function ()
    swing(A)
    run(0.1)
    P.toughness.damage = 15
    run(0.09)
    hit_report(A)
    run(DT)
    P.toughness.damage = 11
end), 0)

-- The bar can be ahead of the report when both arrive in one frame.
build(false, HITS)
P.toughness.damage = 4
run(0.5)
eq("the bar already shows the restore", counted(function ()
    swing(A)
    run(0.1)
    P.toughness.damage = 0
    hit_report(A)
end), 0)

-- The kill's own restore and that of the hit both fit.
build(false, HITS)
P.toughness.damage = 10
run(0.5)
eq("a killing hit", counted(function ()
    swing(A)
    run(0.1)
    P.toughness.damage = 5
    report("melee", { target = A })
    run(DT)
    P.toughness.damage = 1
end), 0)

-- The server's weakspot and critical hit count.
build(false, HITS)
eq("a weakspot only the server saw", counted(function () swing(A) run(0.1) hit_report(A, true) end), 8)
run(0.5)
eq("a weakspot only the own game saw", counted(function () hit_event(1, true, true, { attacked_unit = A }) run(0.1) hit_report(A) end), 4)

-- An enemy that was dead on the server already gets no report, and the next one starts the attack there.
build(false, HITS)
eq("the first enemy was dead", counted(function () swing(A, B, C) run(0.1) hit_report(B) hit_report(C) end), 4)
eq("the swing after it", counted(function () swing(D, A) run(0.1) hit_report(D) hit_report(A) end), 4)
eq("the last enemy was dead", counted(function ()
    swing(A, B)
    run(0.1)
    hit_report(A)
    run(0.4)
    swing(C, D)
    run(0.1)
    hit_report(C)
    hit_report(D)
end), 8)
eq("the server hit them in another order", counted(function () swing(A, B) run(0.1) hit_report(B) hit_report(A) end), 4)

-- An enemy the report no longer names stands for the oldest hit.
eq("unknown enemies", counted(function ()
    swing(A, B)
    run(0.1)
    hit_report(false)
    hit_report(false)
    run(0.4)
    swing(C, D)
    run(0.1)
    hit_report(false)
    hit_report(D)
end), 8)

-- Hits only the server saw.
eq("another enemy than the own game", counted(function () swing(A) run(0.1) hit_report(B) end), 4)
run(0.5)
eq("one more enemy, after the own one", counted(function () swing(A) run(0.1) hit_report(A) run(DT) hit_report(B) end), 4)
run(0.5)
eq("a better hit on one more enemy", counted(function () swing(A) run(0.1) hit_report(A) run(DT) hit_report(B, true) end), 12)
run(0.5)
eq("a whole swing", counted(function () hit_report(A) run(DT) hit_report(B) end), 4)
run(0.5)
eq("a swing the own game was late for", counted(function () hit_report(B) swing(A) run(DT) hit_report(A) end), 4)

-- Hits that never get a report are forgotten, by time and by number.
build(false, HITS)
eq("old hits stand for nothing", counted(function ()
    swing(A)
    run(1.1)
    swing(C, D)
    run(0.1)
    hit_report(false)
    hit_report(false)
end), 4)
run(0.5)
eq("nor do those from before tracking started again", counted(function ()
    swing(A)
    hit_report(A)
    swing(A)
    Pulses.disable()
    Pulses.set_context(P.unit, P.buff, P.toughness, P.talent)
    swing(B, C)
    run(0.1)
    hit_report(false)
    hit_report(C)
end), 4)
eq("more hits than can wait", counted(function ()
    for _ = 1, 40 do
        swing(A, B)
    end

    swing(C, D)
    run(0.1)
    hit_report(C)
    hit_report(D)
    run(0.4)
    swing(C)
    run(0.1)
    hit_report(C)
end), 8)
eq("the slots turn over", counted(function ()
    for _ = 1, 50 do
        swing(A, B)
        hit_report(A)
        hit_report(B)
    end
end), 200)

-- ---------------------------------------------------------------------------- Rampage! and Desperado
check_restore("combat ability", {}, 100, function () event("on_combat_ability") end, true)
check_refused("combat ability", {}, 100, function () event("on_combat_ability") end, true)

for i = 1, 2 do
    local label = " (" .. MACHINES[HOSTS[i]] .. ")"

    build(HOSTS[i], { damage = 60 })
    P.buff.sb.toughness_replenish_modifier = 1.5
    eq("combat ability at 60 missing, no stat buffs" .. label, counted(function ()
        if HOSTS[i] then
            P.toughness.damage = 0
            event("on_combat_ability")
        else
            event("on_combat_ability")
            travel()
            P.toughness.damage = 0
        end
    end), 40)
    eq("another unit's combat ability" .. label, counted(function () event("on_combat_ability", {}, F.buff_ext()) end), 0)
end

build(false, {})
P.unit.ext.unit_data_system.is_resimulating = true
eq("combat ability while re-simulating", counted(function () event("on_combat_ability") end), 0)
P.unit.ext.unit_data_system.is_resimulating = false

-- ---------------------------------------------------------------------------- Burst of Energy
local function burst()
    P.buff._buffs_by_index[7] = buff(BROKEN)
    PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 7, W.t, false)
end

for i = 1, 2 do
    local label = " (" .. MACHINES[HOSTS[i]] .. ")"

    build(HOSTS[i], { damage = 100 })
    eq("Burst of Energy fits on the empty bar" .. label, counted(function () burst() hud:_track_bar_gain() P.toughness.damage = 50 end), 0)

    build(HOSTS[i], { damage = 100 })
    P.buff.sb.toughness_replenish_modifier = 2.2
    eq("Burst of Energy above 100 %" .. label, counted(function () burst() hud:_track_bar_gain() P.toughness.damage = 0 end), 10)

    -- The bar was full a moment ago and does not show the break yet.
    build(HOSTS[i], {})
    eq("Burst of Energy before the bar shows the break" .. label, counted(function () burst() hud:_track_bar_gain() P.toughness.damage = 50 end), 0)

    -- The rise it explains is not free for the next kill to take.
    build(HOSTS[i], { damage = 100 })
    P.buff.sb.toughness_replenish_modifier = 2
    eq("a kill right after a Burst that filled the bar" .. label, counted(function ()
        P.toughness.damage = 0
        burst()
        report("melee")
    end), 10)

    build(HOSTS[i], { damage = 100 })
    P.components.character_state.state_name = "knocked_down"
    P.buff.sb.toughness_replenish_modifier = 3
    eq("Burst of Energy refused" .. label, counted(burst), 0)

    build(HOSTS[i], {})
    P.buff._buffs_by_index[3] = buff(CLOSE_KILL)
    P.buff.sb.toughness_replenish_modifier = 3
    eq("another proc" .. label, counted(function () PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 3, W.t, false) end), 0)

    local other = F.buff_ext()

    other._buffs_by_index[7] = buff(BROKEN)
    eq("a teammate's Burst of Energy" .. label, counted(function () PlayerUnitBuffExtension._set_proc_active_start_time(other, 7, W.t, false) end), 0)
end

-- ---------------------------------------------------------------------------- Chem Fortified
local FORTIFIED = { rules = { [SYRINGE_RULE] = true } }

check_restore("Chem Fortified", FORTIFIED, 50, function () event("on_syringe_used") end, true)
check_refused("Chem Fortified", FORTIFIED, 50, function () event("on_syringe_used") end)
build(false, {})
eq("a stimm without Chem Fortified", counted(function () event("on_syringe_used") end), 0)

-- The own use moves the buff's time as well; a correction shifts it a little.
build(false, FORTIFIED)

local keystone = add(buff(SYRINGE))

eq("the buff alone is no use", counted(function () end), 0)
eq("own use on a client counts once", counted(function ()
    event("on_syringe_used")
    keystone._active_start_time = Managers.state.extension:latest_fixed_t() + DT
    run(0.2)
    keystone._active_start_time = keystone._active_start_time - 4 * DT
    run(0.2)
    keystone._active_start_time = keystone._active_start_time + 9 * DT
end), 50)
P.unit.ext.unit_data_system.is_resimulating = true
eq("own use while re-simulating", counted(function () event("on_syringe_used") end), 0)
P.unit.ext.unit_data_system.is_resimulating = false

-- Stimm Supply on a client: the server's time comes before or after the Stimm Supply's buff, which raises the
-- stat buffs. The restore uses those from before.
for _, order in ipairs({ "buff first", "time first" }) do
    build(false, FORTIFIED)
    keystone = add(buff(SYRINGE))
    run(3)
    P.buff.sb.toughness_replenish_modifier = 1.2

    eq("Stimm Supply's stimm on a client, " .. order, counted(function ()
        local used_t = Managers.state.extension:latest_fixed_t() - 0.1

        if order == "time first" then
            keystone._active_start_time = used_t
            run(0.05)
        end

        add(buff(FIELD, { owner = P.ally1, data = { talent_tiers = {} } }))
        P.buff.sb.toughness_replenish_modifier = 1.7
        run(0.05)
        keystone._active_start_time = used_t
    end), 60)
end

build(false, FORTIFIED)
keystone = add(buff(SYRINGE))
run(3)
eq("a second entry changes no time", counted(function () add(buff(FIELD, { owner = P.unit, data = { talent_tiers = {} } })) end), 0)
eq("a corrected time without a Stimm Supply is no use", counted(function ()
    run(2)
    keystone._active_start_time = W.t
end), 0)
run(2)
eq("and stays none at the next one", counted(function () add(buff(FIELD, { owner = P.unit, data = { talent_tiers = {} } })) end), 0)
eq("a deleted buff is dropped", counted(function () remove(keystone) end), 0)

-- The mod starts while the buff has been used before.
build(false, { rules = { [SYRINGE_RULE] = true }, setup = function (player)
    player.buff:add(buff(SYRINGE, { active_t = W.t - 0.1 }))
    player.buff:add(buff(FIELD, { owner = player.unit, data = { talent_tiers = {} } }))
end })
eq("a use before the start is none", counted(function () end), 0)
eq("not even in the first second", Stats.overflowed, 0)

-- Tracking starts again right after a use, and the next moment the unit enters its Stimm Supply once more.
build(false, FORTIFIED)
keystone = add(buff(SYRINGE))
keystone._active_start_time = W.t
Pulses.disable()
Pulses.set_context(P.unit, P.buff, P.toughness, P.talent)
eq("a use just before the start is none either", counted(function ()
    run(0.05)
    add(buff(FIELD, { owner = P.unit, data = { talent_tiers = {} } }))
end), 0)

-- An own use right after a further entry: its time, and the correction of that, are no use of their own.
build(false, FORTIFIED)
keystone = add(buff(SYRINGE))
run(3)
eq("own use right after an entry counts once", counted(function ()
    add(buff(FIELD, { owner = P.unit, data = { talent_tiers = {} } }))
    run(0.1)
    event("on_syringe_used")
    keystone._active_start_time = Managers.state.extension:latest_fixed_t() + DT
    run(0.1)
    keystone._active_start_time = keystone._active_start_time + 5 * DT
end), 50)

-- A host gets the event for a Stimm Supply too, and does not look at the time.
build(true, FORTIFIED)
keystone = add(buff(SYRINGE))
run(3)
eq("Stimm Supply's stimm on a host counts once", counted(function ()
    add(buff(FIELD, { owner = P.unit, data = { talent_tiers = {} } }))
    event("on_syringe_used")
    run(DT)
    keystone._active_start_time = W.t
end), 50)

-- ---------------------------------------------------------------------------- Cartel Special: Barrage
local FULL_TIERS = {
    broker_stimm_durability_1 = 1,
    broker_stimm_durability_2 = 1,
    broker_stimm_durability_3 = 1,
    broker_stimm_durability_4 = 1,
    broker_stimm_durability_5a = 1
}

--- Adds the four Barrage buffs of one Cartel Special.
local function add_barrage(owner, first_time_affected, buffs)
    for _ = 1, 4 do
        local instance = add(buff(BARRAGE, { owner = owner, first_time_affected = first_time_affected }))

        if buffs then
            buffs[#buffs + 1] = instance
        end
    end
end

check_restore("Barrage", {}, 25, function () add_barrage(P.unit) end)
check_refused("Barrage", {}, 25, function () add_barrage(P.unit) end)

-- An injection on a client: the predicted buff raises the stat buffs before the server's Barrage arrives.
build(false, {})
P.buff.sb.toughness_replenish_modifier = 1.2

local function inject(start_t)
    return add(buff(INJECTION, { owner = P.unit, data = { talent_tiers = FULL_TIERS }, start_t = start_t }))
end

eq("Barrage of an injection uses the stat buffs from before", counted(function ()
    inject()
    run(DT)
    P.buff.sb.toughness_replenish_modifier = 1.7
    run(0.15)
    add_barrage(P.unit)
end), 25 * 1.2)

-- A correction adds the injection's buff again, now with the raised stat buffs.
build(false, {})
eq("a corrected injection keeps them", counted(function ()
    local first = inject()
    local start_t = first:start_time()

    run(DT)
    P.buff.sb.toughness_replenish_modifier = 1.5
    remove(first)
    inject(start_t + DT)
    run(0.1)
    add_barrage(P.unit)
end), 25)
eq("an old injection added again is none", counted(function ()
    run(3)
    inject(W.t - 3)
    P.buff.sb.toughness_replenish_modifier = 1.1
    add_barrage(P.unit)
end), 25 * 1.1)

-- A client counts one entry into a Stimm Supply and every injection.
build(false, {})
eq("first entry", counted(function () add_barrage(P.unit) end), 25)
eq("second entry", counted(function () add_barrage(P.unit) end), 0)
eq("an injection in between", counted(function () inject() run(0.1) add_barrage(P.unit) end), 25)
run(12)
eq("third entry after 15 s", counted(function () add_barrage(P.unit) end), 0)
run(4)
eq("a new Stimm Supply after 20 s", counted(function () add_barrage(P.unit) end), 25)
eq("and its second entry", counted(function () add_barrage(P.unit) end), 0)
build(false, { rules = { [LINGER_RULE] = true } })
eq("first entry with Fast Acting Stimms", counted(function () add_barrage(P.unit) end), 25)
eq("second entry with Fast Acting Stimms", counted(function () run(2) add_barrage(P.unit) end), 0)
eq("a new Stimm Supply after 5 s", counted(function () run(2) add_barrage(P.unit) end), 25)

-- The buffs of one entry can come in two packets.
build(false, {})
eq("the tiers of one entry belong together", counted(function ()
    add(buff(BARRAGE, { owner = P.unit }))
    run(0.05)
    add(buff(BARRAGE, { owner = P.unit }))
    add(buff(BARRAGE, { owner = P.unit }))
    add(buff(BARRAGE, { owner = P.unit }))
end), 25)

-- A host reads from the buff whether it restores.
build(true, {})
P.buff.sb.toughness_replenish_modifier = 1.3
eq("host: injection", counted(function () add_barrage(P.unit, nil) inject() end), 25 * 1.3)
eq("host: first entry", counted(function () add_barrage(P.unit, true) end), 25 * 1.3)
eq("host: second entry", counted(function () add_barrage(P.unit, false) end), 0)
eq("host: another Stimm Supply right after", counted(function () add_barrage(P.unit, true) end), 25 * 1.3)

for i = 1, 2 do
    local label = " (" .. MACHINES[HOSTS[i]] .. ")"

    build(HOSTS[i], {})
    eq("a teammate's Barrage on the unit" .. label, counted(function () add_barrage(P.ally1, true) end), 0)
    eq("the own Barrage on a teammate" .. label, counted(function ()
        local other = F.buff_ext()

        add(buff(BARRAGE, { owner = P.unit, first_time_affected = true }), other)
    end), 0)
end

-- ---------------------------------------------------------------------------- replenish multiplier in Stimm Supply
for i = 1, 2 do
    local host = HOSTS[i]
    local label = " (" .. MACHINES[host] .. ")"

    --- A melee kill, in percent of its plain 5 points.
    local function kill_percent()
        return counted(function () report("melee") end) / 5 * 100
    end

    -- The Cartel Special was on cooldown: no Barrage buff comes with the Stimm Supply. A client's stat buffs
    -- rise all the same, a host's do not.
    build(host, {})
    P.buff.sb.toughness_replenish_modifier = 1.2

    local field = add(buff(FIELD, { owner = P.unit, data = { talent_tiers = host and {} or FULL_TIERS } }))

    if not host then
        P.buff.sb.toughness_replenish_modifier = 1.7
    end

    eq("Stimm Supply without talents" .. label, kill_percent(), 120)

    -- An injection on top gives the bonus.
    inject()
    P.buff.sb.toughness_replenish_modifier = 1.7
    eq("with an injection on top" .. label, kill_percent(), 170)

    -- The Stimm Supply had the Cartel Special: its Barrage buffs are there.
    build(host, {})

    local barrages = {}

    add_barrage(P.unit, true, barrages)
    field = add(buff(FIELD, { owner = P.unit, data = { talent_tiers = FULL_TIERS } }))
    P.buff.sb.toughness_replenish_modifier = 1.5
    run(1)
    eq("Stimm Supply with talents" .. label, kill_percent(), 150)

    for j = 1, 4 do
        remove(barrages[j])
    end

    remove(field)
    P.buff.sb.toughness_replenish_modifier = 1
    eq("after leaving it" .. label, kill_percent(), 100)
end

build(false, {})
add(buff(FIELD, { owner = P.ally1, data = { talent_tiers = FULL_TIERS } }))
P.buff.sb.toughness_replenish_modifier = 1.5
eq("a teammate's Stimm Supply without talents", counted(function () report("melee") end), 5)

-- The own injection has Barrage I only, so the empty Stimm Supply's other tiers are too much.
inject()
P.buff.list[#P.buff.list]._template_data = { talent_tiers = { broker_stimm_durability_1 = 1 } }
eq("only what no other buff gives is taken off", counted(function () report("melee") end), 5 * 1.05)

build(false, {})
add(buff(FIELD, { owner = P.unit, data = { talent_tiers = { broker_stimm_celerity_1 = 1 } } }))
P.buff.sb.toughness_replenish_modifier = 1.25
eq("an owner without Barrage has nothing to take off", counted(function () report("melee") end), 6.25)

build(false, { setup = function (player)
    player.buff:add(buff(FIELD, { owner = player.unit, data = { talent_tiers = FULL_TIERS } }))
    player.buff.sb.toughness_replenish_modifier = 1.5
end })
eq("a Stimm Supply the unit was in at the start", counted(function () report("melee") end), 5)

-- Chem Fortified for an injection inside a Stimm Supply without talents: the injection's buff comes in the same
-- step just before the event, and the server still restores with the stat buffs from before it.
for i = 1, 2 do
    local host = HOSTS[i]
    local label = " (" .. MACHINES[host] .. ")"

    build(host, { rules = { [SYRINGE_RULE] = true } })
    P.buff.sb.toughness_replenish_modifier = 1.2
    add(buff(FIELD, { owner = P.unit, data = { talent_tiers = host and {} or FULL_TIERS } }))
    P.buff.sb.toughness_replenish_modifier = host and 1.2 or 1.7
    run(3)

    eq("a found stimm inside an empty Stimm Supply" .. label, counted(function () event("on_syringe_used") end), 60)
    run(3)
    eq("an injection inside an empty Stimm Supply" .. label, counted(function ()
        inject()
        event("on_syringe_used")
    end), 60)
    P.buff.sb.toughness_replenish_modifier = 1.7
    run(3)
    eq("a found stimm with the injection's bonus" .. label, counted(function () event("on_syringe_used") end), 85)
end

-- ---------------------------------------------------------------------------- weapon blessings
do
    local gun = { item_slot_name = "slot_secondary", item = { weapon_template = "broker_gun" }, template_override_data = { toughness_fixed_percentage = 0.18 } }
    local shot = { name = "broker_gun_shot" }

    W.modules["scripts/settings/damage/damage_profile_templates"].broker_gun_shot = shot
    W.modules["scripts/settings/equipment/weapon_templates/weapon_templates"].broker_gun = { actions = { shoot = { damage_profile = shot } } }

    for i = 1, 2 do
        local label = " (" .. MACHINES[HOSTS[i]] .. ")"

        build(HOSTS[i], { tiers = { [CLOSE_KILL] = 1 }, setup = function (player)
            local blessing = buff("weapon_trait_bespoke_stubrevolver_p1_toughness_on_elite_kills")

            blessing._ctx = gun
            player.buff:add(blessing)
            player.components.inventory.wielded_slot = "slot_secondary"
        end })
        P.buff.sb.toughness_replenish_modifier = 2
        eq("Gloryhunter and Voice of Tertium for one kill" .. label, counted(function () report("ranged", { at = 0, tags = { elite = true }, profile = shot }) end), 18 + 30)
        eq("Gloryhunter needs an Elite" .. label, counted(function () report("ranged", { at = 0, tags = { special = true }, profile = shot }) end), 30)
    end

    -- What `Blessings.on_event` returns is recorded without stat buffs, as seen before the restore unless it
    -- says otherwise.
    local Blessings = mod._blessings
    local on_event, take = Blessings.on_event, mod._headroom.take
    local seen_before

    build(true, {})
    P.buff.sb.toughness_replenish_modifier = 2
    mod._headroom.take = function (wanted, before_applied)
        seen_before = before_applied

        return take(wanted, before_applied)
    end

    for _, is_late in ipairs({ false, true }) do
        Blessings.on_event = function (_, name) if name == "on_ammo_consumed" then return 0.03, is_late or nil end end
        eq("continuous fire, late: " .. tostring(is_late), counted(function () event("on_ammo_consumed") end), 3)
        check("seen before the restore, late: " .. tostring(is_late), (seen_before or false) == not is_late, seen_before)
    end

    -- A client's own game shows shots, abilities and stimms a round trip before the server restores. A kill reported in
    -- between finds the bar as it is, and what he is hit for in between is room for the restore.
    mod._headroom.take = take
    Blessings.on_event = function (_, name) if name == "on_ammo_consumed" then return 0.03 end end

    for _, case in ipairs({ { "on_combat_ability", 100 }, { "on_syringe_used", 50 }, { "on_ammo_consumed", 3 } }) do
        local name, points = case[1], case[2]

        for _, round_trip in ipairs({ 0, 0.04, 0.08, 0.19, 0.3 }) do
            Managers.connection = { is_client = function () return true end, host = function () return "server" end }
            Network = { ping = function () return round_trip end }

            for _, damage in ipairs({ points / 2, points, 30 }) do
                build(false, FORTIFIED)

                local label = string.format("client, %s, %d ms, hit for %s before the restore", name, round_trip * 1000, damage)
                local replenished = Stats.replenished
                local got = counted(function ()
                    event(name)
                    run(FRAME)
                    report("melee")
                    P.toughness.damage = damage
                    travel(round_trip)
                    P.toughness.damage = math.max(damage - points, 0)
                end)

                eq(label .. ": overflow", got, 5 + math.max(points - damage, 0))
                eq(label .. ": replenished", Stats.replenished - replenished, math.min(points, damage))
            end
        end
    end

    -- Dead, he gets nothing any more, and neither does the next unit.
    build(false, {})
    eq("client, dead before the restore", counted(function ()
        event("on_combat_ability")
        P.components.character_state.state_name = "dead"
        run(0.5)
        P.components.character_state.state_name = "walking"
    end), 0)
    event("on_combat_ability")
    build(false, {})
    eq("client, nothing waits across missions", Stats.overflowed, 0)
    event("on_combat_ability")
    ALIVE[P.unit] = nil
    P = F.make_player(W, "broker", { max = 100 })
    eq("client, nothing waits across units", counted(function () end), 0)

    Managers.connection = nil
    Network = nil
    Blessings.on_event = on_event
end

-- ---------------------------------------------------------------------------- one machine's view of the server
--- Messages from the server, in the order they were sent. A host sees them at once.
local messages, first_message, num_messages, last_arrival
local latency, jitter

local function reset_net(seconds, spread)
    messages, first_message, num_messages, last_arrival = {}, 1, 0, 0
    latency, jitter = seconds, spread
end

local function send(server_t, fn, value)
    if is_host then
        fn(value)

        return
    end

    num_messages = num_messages + 1
    last_arrival = math.max(last_arrival, server_t + latency + math.random() * jitter)
    messages[num_messages] = { t = last_arrival, fn = fn, value = value }
end

local function receive()
    while first_message <= num_messages and messages[first_message].t <= W.t do
        messages[first_message].fn(messages[first_message].value)
        messages[first_message] = false
        first_message = first_message + 1
    end
end

--- Runs `server_step(t)` for every fixed step of the server and `local_step(t)` for every one of this
-- machine, frame by frame with uneven frames, for a while.
local function simulate(seconds, server_step, local_step)
    local steps = math.floor(W.t / DT + 1e-6)
    local stop = W.t + seconds

    while W.t < stop do
        local frame = FRAME * (0.7 + 0.8 * math.random())

        W.t = W.t + frame
        receive()

        while (steps + 1) * DT <= W.t do
            steps = steps + 1

            local t = steps * DT

            server_step(t)

            if local_step then
                local_step(t)
            end
        end

        hud:update(frame, W.t)
    end
end

math.randomseed(1143)

-- ---------------------------------------------------------------------------- interval buffs
--- `IntervalBuff.update`: returns whether the buff ticks in this step.
local function interval_ticks(instance, t)
    if instance._next_interval_t < t then
        instance._next_interval_t = t + 1

        return true
    end

    return false
end

-- Regain: 14 ticks for the 15 s of an injection, 19 with Long Lasting's 20 s.
for i = 1, 2 do
    for _, case in ipairs({ { 15, 14 }, { 20, 19 } }) do
        local duration, expected = case[1], case[2]

        for round = 1, 6 do
            local label = string.format("Regain for %d s (%s, round %d)", duration, MACHINES[HOSTS[i]], round)
            local server_buff, local_buff, start_t
            local server_ticks, last_tick_step, short_periods, odd_periods = 0, nil, 0, 0

            build(HOSTS[i], {})
            run(math.random())
            reset_net(0.02 + 0.1 * math.random(), 0.05)

            local before = Stats.overflowed

            simulate(duration + 3, function (t)
                if not start_t then
                    start_t = t
                    server_buff = buff(REGAIN, { owner = P.unit, start_t = t })
                    send(t, function ()
                        local_buff = is_host and server_buff or buff(REGAIN, { owner = P.unit })
                        add(local_buff)
                    end)
                elseif server_buff then
                    if interval_ticks(server_buff, t) then
                        local step = math.floor(t / DT + 0.5)

                        if last_tick_step and step - last_tick_step == 52 then
                            short_periods = short_periods + 1
                        elseif last_tick_step and step - last_tick_step ~= 53 then
                            odd_periods = odd_periods + 1
                        end

                        last_tick_step = step
                        server_ticks = server_ticks + 1
                    end

                    if t > start_t + duration then
                        server_buff = nil
                        send(t, function () remove(local_buff) local_buff = nil end)
                    end
                end
            end, not HOSTS[i] and function (t)
                if local_buff then
                    interval_ticks(local_buff, t)
                end
            end)

            check(label .. ": the game ticks " .. expected .. " times", server_ticks == expected, server_ticks)
            check(label .. ": every 53 steps, one less when the rounding falls so", odd_periods == 0 and short_periods <= 1, short_periods)
            eq(label .. ": counted", Stats.overflowed - before, expected * 5)
        end
    end
end

check_restore("a tick of Regain", { setup = function (player) player.buff:add(buff(REGAIN, { owner = player.unit })) end }, 5, function ()
    P.buff.list[1]._next_interval_t = W.t + 1
end)
check_refused("a tick of Regain", { setup = function (player) player.buff:add(buff(REGAIN, { owner = player.unit })) end }, 5, function ()
    P.buff.list[1]._next_interval_t = W.t + 1
end)

for i = 1, 2 do
    local label = " (" .. MACHINES[HOSTS[i]] .. ")"

    build(HOSTS[i], {})

    local own, second, foreign = add(buff(REGAIN, { owner = P.unit })), add(buff(REGAIN, { owner = P.unit })), add(buff(REGAIN, { owner = P.ally1 }))

    eq("a new Regain has not ticked" .. label, counted(function () end), 0)
    eq("a teammate's Regain" .. label, counted(function () foreign._next_interval_t = W.t end), 0)
    P.buff.sb.toughness_replenish_modifier = 1.5
    eq("injection and Stimm Supply side by side" .. label, counted(function () own._next_interval_t = W.t second._next_interval_t = W.t + 0.3 end), 15)
    remove(own)
    eq("one of them ended" .. label, counted(function () second._next_interval_t = W.t end), 7.5)
    eq("and a new one in its place" .. label, counted(function ()
        local third = add(buff(REGAIN, { owner = P.unit }))

        run(0.1)
        third._next_interval_t = W.t + 7
        second._next_interval_t = W.t + 8
    end), 15)

    -- A tick refused in fire is lost; the timer goes on.
    P.buff.keywords.prevent_toughness_replenish_except_abilities = true
    eq("refused tick" .. label, counted(function () second._next_interval_t = W.t + 9 end), 0)
    P.buff.keywords.prevent_toughness_replenish_except_abilities = nil
    eq("the tick after it" .. label, counted(function () second._next_interval_t = W.t + 10 end), 7.5)
end

-- Toxic Renewal: 1 % for every poisoned enemy, at most 10, every 53 steps.
local function toxin_setup(player)
    player.buff:add(buff(TOXIN, { data = { num_toxined_in_range = 0 } }))
end

local POISON = { tiers = { [TOXIN] = 1 }, setup = toxin_setup }

local function poison(enemies)
    return function ()
        P.buff.list[1]._template_data.num_toxined_in_range = enemies
        P.buff.list[1]._next_interval_t = W.t + 1
    end
end

check_restore("Toxic Renewal, 1 enemy", POISON, 1, poison(1))
check_restore("Toxic Renewal, 7 enemies", POISON, 7, poison(7))
check_restore("Toxic Renewal, 25 enemies", POISON, 10, poison(25))
check_restore("Toxic Renewal, no enemy", POISON, 0, poison(0))
check_refused("Toxic Renewal", POISON, 7, poison(7))

for i = 1, 2 do
    local label = "Toxic Renewal for a minute (" .. MACHINES[HOSTS[i]] .. ")"
    local first_step, last_step, ticks = nil, nil, 0

    build(HOSTS[i], POISON)
    P.buff.list[1]._template_data.num_toxined_in_range = 4
    P.buff.sb.toughness_replenish_modifier = 1.25

    local before = Stats.overflowed

    simulate(60, function (t)
        if interval_ticks(P.buff.list[1], t) then
            last_step = math.floor(t / DT + 0.5)
            first_step = first_step or last_step
            ticks = ticks + 1
        end
    end)
    run(0.5)

    local short_periods = (ticks - 1) * 53 - (last_step - first_step)

    check(label .. ": every 53 steps, one less when the rounding falls so", short_periods >= 0 and short_periods <= 1 and (ticks == 58 or ticks == 59), ticks .. " ticks, " .. short_periods .. " short")
    eq(label .. ": counted", Stats.overflowed - before, ticks * 5)
end

build(false, {})
eq("Toxic Renewal chosen during the mission", counted(function ()
    local instance = add(buff(TOXIN, { data = { num_toxined_in_range = 3 } }))

    run(0.1)
    instance._next_interval_t = W.t + 1
    run(0.1)
    remove(instance)
    run(0.1)
    add(buff(TOXIN, { data = { num_toxined_in_range = 5 } }))
end), 3)

-- ---------------------------------------------------------------------------- Adrenaline Unbound
local UNBOUND = { rules = { [FRENZY_RULE] = true } }

--- Plays one Frenzy with the game's rules and returns the server's ticks and the counted ones.
-- `renewals` holds the times after the start at which it is renewed.
local function play_frenzy(host, duration, renewals)
    local start_t, renewed_t, next_tick
    local is_over = false
    local server_ticks = 0
    local renewal = 1
    local total = duration + (renewals and renewals[#renewals] or 0)

    build(host, UNBOUND)
    run(math.random())
    reset_net(0.02 + 0.1 * math.random(), 0.05)

    local before = Stats.overflowed

    simulate(total + 3, function (t)
        if not start_t then
            start_t, renewed_t = t, t
            send(t, function () P.buff.stacks[FRENZY] = 1 end)
        elseif not is_over then
            local is_finished = t > renewed_t + duration
            local due = next_tick or t

            if due <= t then
                next_tick = due + 1
                server_ticks = server_ticks + 1
            end

            if is_finished then
                is_over = true
                send(t, function () P.buff.stacks[FRENZY] = nil end)
            elseif renewals and renewals[renewal] and t >= start_t + renewals[renewal] then
                renewal = renewal + 1
                renewed_t = t
            end
        end
    end)

    return server_ticks, (Stats.overflowed - before) / 5
end

for i = 1, 2 do
    for _, case in ipairs({ { 10, 11 }, { 20, 21 } }) do
        local right, server_right = 0, 0
        local rounds = 25

        for _ = 1, rounds do
            local server_ticks, ticks = play_frenzy(HOSTS[i], case[1])

            right = right + (near(ticks, case[2]) and 1 or 0)
            server_right = server_right + (server_ticks == case[2] and 1 or 0)
        end

        local label = string.format("Frenzy for %d s (%s): ", case[1], MACHINES[HOSTS[i]])

        check(label .. case[2] .. " ticks counted", right == rounds, right .. " of " .. rounds)
        check(label .. "as in the game", server_right >= rounds - 2, server_right .. " of " .. rounds)
    end

    for _ = 1, 5 do
        local server_ticks, ticks = play_frenzy(HOSTS[i], 10, { 3.3, 9.4 })

        check("renewed Frenzy (" .. MACHINES[HOSTS[i]] .. ")", near(ticks, server_ticks) and server_ticks == 20, ticks .. ", game " .. server_ticks)
    end

    -- A tick refused in fire is lost; the ones after it come when they would have.
    build(HOSTS[i], UNBOUND)

    local label = " (" .. MACHINES[HOSTS[i]] .. ")"

    eq("first tick at once" .. label, counted(function () P.buff.stacks[FRENZY] = 1 run(0.3) end) / 5, 2)
    P.buff.keywords.prevent_toughness_replenish_except_abilities = true
    run(1)
    P.buff.keywords.prevent_toughness_replenish_except_abilities = nil

    local before = Stats.overflowed

    run(0.5)
    eq("no tick is made up for" .. label, Stats.overflowed - before, 0)
    run(0.5)
    eq("the next one comes in time" .. label, Stats.overflowed - before, 5)
    P.buff.stacks[FRENZY] = nil
    run(2)
    eq("removed long before the next tick" .. label, Stats.overflowed - before, 5)
end

check_restore("a tick of Adrenaline Unbound", UNBOUND, 5, function ()
    P.buff.stacks[FRENZY] = 1
    Pulses.update()
    P.buff.stacks[FRENZY] = nil
end)
build(false, {})
eq("Frenzy without Adrenaline Unbound", counted(function () P.buff.stacks[FRENZY] = 1 run(3) end), 0)

-- In the Psykhanium talents change on the living unit.
for i = 1, 2 do
    local label = " (" .. MACHINES[HOSTS[i]] .. ")"

    build(HOSTS[i], { rules = { [FRENZY_RULE] = true } })
    P.buff.stacks[FRENZY] = 1
    run(3.5)
    P.talent.rules[FRENZY_RULE] = nil
    run(1.1)
    check("the timer is forgotten without Adrenaline Unbound" .. label, Pulses.frenzy_next_t == nil)
    P.buff.stacks[FRENZY] = nil
    eq("Frenzy after Adrenaline Unbound was taken off" .. label, counted(function () run(30) P.buff.stacks[FRENZY] = 1 run(3) end), 0)

    local ticks = counted(function () P.talent.rules[FRENZY_RULE] = true run(1) end) / 5

    check("nothing is made up for when it is back during Frenzy" .. label, ticks <= 3, ticks)

    P.talent.rules[FRENZY_RULE] = nil
    run(1.1)
    P.buff.stacks[FRENZY] = nil
    run(30)
    eq("nor without Frenzy" .. label, counted(function () P.talent.rules[FRENZY_RULE] = true run(3) end), 0)
    eq("the next Frenzy ticks from its start" .. label, counted(function () P.buff.stacks[FRENZY] = 1 run(1.3) end), 15)
end

-- ---------------------------------------------------------------------------- Vulture's Mark
local MARKS = { tiers = { [MARK_TALENT] = 1 } }
local ELITE = { tags = { elite = true } }

local function marked(stacks)
    P.buff.stacks[MARK] = stacks
end

for i = 1, 2 do
    local host = HOSTS[i]
    local label = " (" .. MACHINES[host] .. ")"

    --- Kills in one step, at a number of marks; the marks for them come a step later.
    local function kills_at(marks, ...)
        build(host, MARKS)
        marked(marks)
        run(0.5)

        local total = marks
        local steps = { ... }

        return counted(function ()
            for j = 1, #steps do
                for _ = 1, steps[j] do
                    report("ranged", ELITE)
                end

                run(DT)
                total = total + steps[j]
                marked(total)
                run(0.05)
            end
        end) / 15
    end

    eq("one kill without marks" .. label, kills_at(0, 1), 0)
    eq("three kills in one step without marks" .. label, kills_at(0, 3), 0)
    eq("one kill at 1 mark" .. label, kills_at(1, 1), 0)
    eq("one kill at 2 marks" .. label, kills_at(2, 1), 1)
    eq("two kills in one step at 1 mark" .. label, kills_at(1, 2), 2)
    eq("three kills in one step at 1 mark" .. label, kills_at(1, 3), 3)
    eq("two kills one after the other at 1 mark" .. label, kills_at(1, 1, 1), 1)
    eq("four kills one after the other from none" .. label, kills_at(0, 1, 1, 1, 1), 2)
    eq("one kill at 5 marks" .. label, kills_at(5, 1), 1)

    -- The first kill's mark is still on its way when the second kill is reported.
    build(host, MARKS)
    marked(1)
    run(0.5)
    eq("two kills before the first mark" .. label, counted(function ()
        report("ranged", ELITE)
        run(2 * DT)
        report("ranged", ELITE)
        run(0.05)
        marked(2)
        run(0.02)
        marked(3)
    end) / 15, 1)

    build(host, MARKS)
    run(0.5)
    eq("three kills before the first mark, from none" .. label, counted(function ()
        for _ = 1, 3 do
            report("ranged", ELITE)
            run(2 * DT)
        end

        marked(1)
        run(0.02)
        marked(3)
    end) / 15, 1)

    -- Two packets are two steps of the server, even if they arrive within one fixed step of this machine.
    build(host, MARKS)
    marked(1)
    run(0.5)

    while W.t / DT % 1 > 0.3 do
        run(FRAME)
    end

    local step = Managers.state.extension:latest_fixed_t()

    eq("two kills in two frames of one step at 1 mark" .. label, counted(function ()
        report("ranged", ELITE)
        run(FRAME)
        check("still the same step" .. label, Managers.state.extension:latest_fixed_t() == step)
        report("ranged", ELITE)
        run(0.05)
        marked(3)
    end) / 15, 1)

    -- A mark that never comes is forgotten.
    build(host, MARKS)
    marked(1)
    run(0.5)
    eq("a kill without its mark" .. label, counted(function ()
        report("ranged", ELITE)
        run(0.4)
        report("ranged", ELITE)
        run(DT)
        marked(2)
    end) / 15, 0)

    -- What does not restore at 3 marks.
    build(host, MARKS)
    marked(3)
    run(0.5)
    eq("ordinary enemy" .. label, counted(function () report("ranged") end), 0)
    eq("Specialist" .. label, counted(function () report("ranged", { tags = { special = true } }) end), 15)
    eq("toxin kill of an Elite" .. label, counted(function () report("buff", ELITE) end), 0)
    eq("explosion kill of an Elite" .. label, counted(function () report("explosion", ELITE) end), 0)
    eq("counts as ranged" .. label, counted(function () report("explosion", { tags = { elite = true }, profile = COUNTS_AS_RANGED }) end), 15)
    eq("melee kill of an Elite" .. label, counted(function () report("melee", ELITE) end), 5)
    eq("a teammate's kill" .. label, counted(function () report("ranged", { tags = { elite = true }, attacker = P.ally1 }) end), 0)
    eq("place unknown" .. label, counted(function () report("ranged", { tags = { elite = true } }) end), 15)
    P.buff.sb.toughness_replenish_modifier = 1.2
    eq("with stat buffs" .. label, counted(function () report("ranged", ELITE) end), 18)
end

local THREE_MARKS = { tiers = { [MARK_TALENT] = 1 }, setup = function (player) player.buff.stacks[MARK] = 3 end }

check_restore("Vulture's Mark", THREE_MARKS, 15, function () report("ranged", ELITE) end)
check_refused("Vulture's Mark", THREE_MARKS, 15, function () report("ranged", ELITE) end)

--- Plays minutes of random Elite kills with the game's rules and returns its restores, those the mod counted
-- too much and those it missed, by the kill.
local function play_marks(host, seconds)
    local marks, marks_t = 0, 0
    local queued = 0
    local server_restores = 0
    local burst_left = 0

    build(host, MARKS)
    reset_net(0.05, 0.03)

    local before = Stats.overflowed

    simulate(seconds, function (t)
        -- Buff step: ended marks go, then every kill of the last step adds one, then those kills restore.
        if marks > 0 and t > marks_t + 8 then
            marks = 0
            send(t, marked, 0)
        end

        if queued > 0 then
            local existed = marks > 0

            for _ = 1, queued do
                marks = marks + 1
                send(t, marked, marks)
            end

            marks_t = t

            if existed and marks >= 3 then
                server_restores = server_restores + queued
            end

            queued = 0
        end

        -- Weapon step: kills come in groups, some of them in the same step.
        if burst_left == 0 and math.random() < DT / 4 then
            burst_left = math.random(1, 4)
        end

        while burst_left > 0 and math.random() < 0.3 do
            burst_left = burst_left - 1
            queued = queued + 1
            send(t, function () report("ranged", ELITE) end)
        end
    end)
    run(0.5)

    return server_restores, (Stats.overflowed - before) / 15
end

for i = 1, 2 do
    local server_restores, restores = play_marks(HOSTS[i], 1500)

    check("10 minutes and more of random kills (" .. MACHINES[HOSTS[i]] .. ")", server_restores > 300 and math.abs(restores - server_restores) <= server_restores * 0.01, string.format("counted %.1f, game %d", restores, server_restores))
end

--- Plays minutes of melee with damage in between by the game's rule and returns what overflowed in the game and
-- in the mod, and what the restores asked for in the game and in the mod.
-- `rtt` is the time from the own hit to the server's report. `odds.lost` is the chance that the server does not
-- see a hit, `odds.extra` that it sees one the own game does not, and `odds.other` that it sees another hit zone.
local function play_hits(host, seconds, rtt, odds)
    local lead = host and 0 or math.max(math.floor(rtt / 2 / DT + 0.5), 1)
    local damage, granted, last_index = 0, 0, math.huge
    local overflowed, wanted, counted_wanted = 0, 0, 0
    local queued, num_queued = {}, 0
    local swings = {}
    local swing_step, next_swing_step, next_damage_step = 0, 0, 0
    local take = mod._headroom.take

    build(host, HITS)
    reset_net(rtt / 2, host and 0 or 0.01)
    mod._headroom.take = function (points, ...)
        counted_wanted = counted_wanted + points

        return take(points, ...)
    end

    local before = Stats.overflowed
    -- The last report has to arrive before the end.
    local last_swing_step = math.floor((W.t + seconds - 1) / DT)

    local function set_bar(value)
        P.toughness.damage = value
    end

    -- This machine swings: up to 4 enemies over a few steps. The server gets to the same step `lead` steps later.
    local function own_step(step)
        if step >= next_swing_step and step <= last_swing_step then
            next_swing_step = step + math.random(18, 32)
            swing_step = step

            local crit = math.random() < 0.25
            local own_index, server_index, offset = 0, 0, 0

            for _ = 1, math.random(1, 4) do
                local target, weakspot = F.enemy(), math.random() < 0.3
                local is_own, is_server = host or math.random() >= odds.extra, host or math.random() >= odds.lost
                local server_weakspot = weakspot ~= (not host and math.random() < odds.other)

                own_index, server_index = own_index + (is_own and 1 or 0), server_index + (is_server and 1 or 0)
                swings[#swings + 1] = {
                    step = swing_step + offset,
                    own = is_own and { index = own_index, weakspot = weakspot, crit = crit, target = target },
                    server = is_server and { index = server_index, weakspot = server_weakspot, crit = crit, target = target }
                }
                offset = offset + math.random(0, 2)
            end
        end

        for j = 1, #swings do
            local own = swings[j].own

            if own and swings[j].step == step then
                hit_event(own.index, own.weakspot, own.crit, { attacked_unit = own.target })
            end
        end
    end

    simulate(seconds, function (t)
        local step = math.floor(t / DT + 0.5)

        -- Buff step: the hits of the last step restore.
        for j = 1, num_queued do
            local queued_hit = queued[j]
            local percent = queued_hit.weakspot and queued_hit.crit and 12 or (queued_hit.weakspot or queued_hit.crit) and 8 or 4

            granted = queued_hit.index > last_index and granted or 0
            last_index = queued_hit.index

            if percent > granted then
                granted = percent
                wanted = wanted + percent
                overflowed = overflowed + math.max(percent - damage, 0)
                damage = math.max(damage - percent, 0)
            end
        end

        num_queued = 0

        if step >= next_damage_step then
            next_damage_step = step + math.random(15, 90)
            damage = math.min(damage + math.random(3, 25), 100)
        end

        -- Weapon step: hits are queued, and their reports leave with the bar.
        for j = #swings, 1, -1 do
            if swings[j].step + lead <= step then
                num_queued = num_queued + 1
                queued[num_queued] = swings[j]
                table.remove(swings, j)
            end
        end

        -- They were taken out from the end.
        for j = 1, math.floor(num_queued / 2) do
            queued[j], queued[num_queued + 1 - j] = queued[num_queued + 1 - j], queued[j]
        end

        local kept = 0

        for j = 1, num_queued do
            local server_hit = queued[j].server

            if server_hit then
                kept = kept + 1
                queued[kept] = server_hit
                send(t, function () hit_report(server_hit.target, server_hit.weakspot, server_hit.crit) end)
            end
        end

        num_queued = kept
        send(t, set_bar, damage)
    end, function (t)
        own_step(math.floor(t / DT + 0.5))
    end)
    run(0.5)
    mod._headroom.take = take

    return overflowed, Stats.overflowed - before, wanted, counted_wanted
end

local ALL_ALIKE = { lost = 0, extra = 0, other = 0 }
local SOME_DIFFER = { lost = 0.1, extra = 0.1, other = 0.1 }

for _, rtt in ipairs({ 0, 0.08, 0.19 }) do
    -- Damage in the same frame as a restore hides it from the bar, so a few percent too much is normal.
    for _, case in ipairs({ { "the same hits", ALL_ALIKE, 0 }, { "some hits differ", SOME_DIFFER, 0.01 } }) do
        local overflowed, counted_overflow, wanted, counted_wanted = play_hits(false, 900, rtt, case[2])
        local label = string.format("15 minutes of melee at %d ms, %s: ", rtt * 1000, case[1])

        check(label .. "restores", wanted > 5000 and math.abs(counted_wanted / wanted - 1) <= case[3] + 1e-9, string.format("counted %d, game %d", counted_wanted, wanted))
        check(label .. "overflow", overflowed > 2000 and math.abs(counted_overflow / overflowed - 1) <= 0.08, string.format("counted %.1f, game %.1f", counted_overflow, overflowed))
    end
end

-- ---------------------------------------------------------------------------- context and lifecycle
for i = 1, 2 do
    local label = " (" .. MACHINES[HOSTS[i]] .. ")"

    build(HOSTS[i], { tiers = ALL_TIERS, rules = ALL_RULES })
    check("supported and not sharing" .. label, hud._supported == true and hud._sharing == false and mod._active_pulses == Pulses)
    eq("no regeneration model" .. label, Pulses.active_continuous_fraction(), 0)
    eq("no burst" .. label, Pulses.consume_burst() + Pulses.consume_burst_overflow(), 0)
    eq("quiet at full" .. label, counted(function () run(5) end), 0)

    P.buff.stacks[FRENZY] = 1
    add(buff(REGAIN, { owner = P.unit }))
    add(buff(FIELD, { owner = P.unit, data = { talent_tiers = FULL_TIERS } }))
    run(0.1)
    Pulses.disable()
    check("disabled" .. label, Pulses.enabled == false and Pulses.unit == nil and Pulses.pending_excess == 0 and Pulses.frenzy_next_t == nil)
    Pulses.update()
    Pulses.on_proc_event(P.buff, "on_combat_ability", {})
    Pulses.on_proc_active(P.buff, 1)
    Pulses.on_buff_added(P.buff, buff(BARRAGE, { owner = P.unit }))
    Pulses.on_attack_result(PLAIN, nil, P.unit, nil, nil, false, 1, "died", "melee", 1, false)
    eq("nothing counts while disabled" .. label, Pulses.pending_excess, 0)
end

-- A new unit starts over: the old one's timers and entries are forgotten.
build(false, { rules = ALL_RULES })
add_barrage(P.unit)
hit(1)
run(0.5)
build(false, { tiers = ALL_TIERS })
eq("the new unit's first entry", counted(function () add_barrage(P.unit) end), 25)
eq("the new unit's first hit", counted(function () hit(5) end), 4)

-- ---------------------------------------------------------------------------- no garbage
do
    build(false, { tiers = ALL_TIERS, rules = ALL_RULES, setup = toxin_setup })
    P.buff.stacks[FRENZY] = 1
    add(buff(REGAIN, { owner = P.unit }))
    add(buff(SYRINGE))
    add(buff(FIELD, { owner = P.unit, data = { talent_tiers = FULL_TIERS } }))
    marked(3)
    run(1)

    local debug_truth = mod._debug_truth
    local params = { attack_type = "melee", target_index = 1 }
    local target = F.enemy({ elite = true })

    mod._debug_truth = nil
    collectgarbage()
    collectgarbage("stop")

    local before = collectgarbage("count")

    for i = 1, 2000 do
        W.t = W.t + 1 / 120
        P.buff.list[1]._next_interval_t = i
        Pulses.on_proc_event(P.buff, "on_hit", params)
        Pulses.on_proc_event(P.buff, "on_combat_ability", params)
        Pulses.on_attack_result(PLAIN, target, P.unit, nil, 0, false, 1, "died", "ranged", 1, false)
        Pulses.on_attack_result(PLAIN, target, P.unit, nil, 0, false, 1, "damaged", "melee", 1, false)
        Pulses.update()
    end

    local grown = collectgarbage("count") - before

    collectgarbage("restart")
    mod._debug_truth = debug_truth
    check("2000 frames with hits and kills allocate nothing", grown < 1, grown .. " KB")
end

check("no warnings at the end", #W.warnings == 0, table.concat(W.warnings, "; "))
print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
