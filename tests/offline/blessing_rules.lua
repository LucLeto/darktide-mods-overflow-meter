-- Checks the rules the other suites leave out, through every class's real pulse module: bursts across the
-- once-a-second refresh, exchanged and deleted blessings, the power swords' special attack, what ignores
-- stat buffs, and that nothing is left over for the next mission. Usage: luajit blessing_rules.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local F = dofile(here .. "/fakes.lua")
local root = arg[1]
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end
local function near(a, b) return math.abs(a - b) < 1e-6 end

local FIRE = "weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire"
local ELITES = "weapon_trait_bespoke_stubrevolver_p1_toughness_on_elite_kills"
local SWORD = "weapon_trait_bespoke_bespoke_powersword_p2_regain_toughness_on_multiple_hits_by_weapon_special"
local CLOSE = "weapon_trait_bespoke_shotgun_p3_toughness_on_close_range_kills" -- not for the Skitarius

--- What the game's class system does to a deleted object: any access but the raw flag raises an error.
local function delete(instance)
    for key in pairs(instance) do instance[key] = nil end
    instance.__deleted = true
    setmetatable(instance, { __index = function(_, key) error("Cannot access property " .. tostring(key) .. " on destroyed object") end })
end

local function world(class, tiers, rules, damage)
    local W = dofile(here .. "/env.lua")(root)
    local P = F.make_player(W, class, { max = 100, damage = damage or 0, tiers = tiers, rules = rules })
    P.components.inventory = { wielded_slot = "slot_secondary" }
    W.positions[P.unit] = 0
    local A = { W = W, P = P, mod = W.mod, status = { num_shots = 0 }, per_step = 3 }
    function A.new_fire()
        local instance = F.buff_instance(FIRE, { toughness_fixed_percentage = 0.02, continuous_fire_step_func = function() return A.per_step end }, { data = { shooting_status_component = A.status } })
        return P.buff:add(instance, 1)
    end
    A.fire = A.new_fire()
    A.elites = P.buff:add(F.buff_instance(ELITES, { toughness_fixed_percentage = 0.1 }), 2)
    P.buff:add(F.buff_instance(CLOSE, { toughness_fixed_percentage = 0.05 }), 3)
    W.mod.on_game_state_changed("enter", "StateGameplay")
    A.hud = W.new_hud()
    function A.frame(n, dt) for _ = 1, n or 1 do W.t = W.t + (dt or 0.25) A.hud:update(dt or 0.25, W.t) end end
    A.frame(5)
    function A.total() local p = W.mod._active_pulses return W.mod._stats.overflowed + (p.pending_excess or 0) + (p.pending_overflow or 0) + (p.pending_burst_overflow or 0) end
    function A.counted(fn) local before = A.total() fn() return A.total() - before end
    function A.event(name, params) CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, name, params or {}) end
    function A.shot() A.status.num_shots = A.status.num_shots + 1 A.event("on_ammo_consumed") end
    function A.active(i) CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, i, W.t, false) end
    function A.kill(tags, k)
        k = k or {}
        CLASS.AttackReportManager.add_attack_result({}, k.profile or { name = "x" }, F.enemy(tags or {}), k.by or P.unit, nil, k.at, false, 10, k.result or "died", k.type or "ranged", 1, k.crit or false)
    end
    return A
end

for _, class in ipairs({ "cryptic", "veteran", "zealot", "psyker", "dauntless" }) do
    local A = world(class)
    local W, P = A.W, A.P
    local name = class .. ": "
    local function eq(what, want, fn)
        local got = A.counted(fn)
        check(name .. what, near(got, want), got .. ", expected " .. want)
    end

    -- Fixed percentages ignore the stat buffs.
    P.buff.sb.toughness_replenish_modifier = 1.5
    eq("Gloryhunter ignores stat buffs", 10, function() A.kill({ elite = true }) end)
    eq("Inspiring Barrage ignores stat buffs", 2, function() for _ = 1, 3 do A.shot() end end)
    P.buff.sb.toughness_replenish_modifier = 1

    -- A burst longer than the once-a-second refresh: steps 1 to 5, then 5 each.
    A.status.num_shots = 0 A.shot() A.status.num_shots = 0
    eq("a burst across refreshes", 2 * (1 + 2 + 3 + 4 + 5 + 5 + 5 + 5), function() for _ = 1, 24 do A.shot() A.frame(1, 0.1) end end)

    -- One shot per step: the next burst starts at a lower step, which restores nothing.
    A.per_step = 1 A.status.num_shots = 0
    A.counted(function() for _ = 1, 4 do A.shot() end end)
    A.status.num_shots = 0
    eq("the next burst's first shot, one shot per step", 0, A.shot)
    A.per_step = 3

    -- A shot's restore is still to come, so a rise just before it is something else's.
    P.toughness.damage = 10 A.frame(4)
    P.toughness.damage = 0
    A.status.num_shots = 0 A.shot() A.status.num_shots = 2
    eq("a rise just before a shot is not the shot's", 2, A.shot)
    P.toughness.damage = 0 A.frame(8)

    -- The blessing leaves with its weapon, a new weapon starts at step one, also without a refresh between.
    A.status.num_shots = 11 A.shot()
    P.buff:remove(A.fire) A.status.num_shots = 14 A.frame(5)
    eq("the blessing left with its weapon", 0, A.shot)
    A.fire = A.new_fire() A.frame(5) A.status.num_shots = 2
    eq("a new weapon starts at step one", 2, A.shot)
    A.status.num_shots = 11 A.shot()
    P.buff:remove(A.fire) A.fire = A.new_fire() A.frame(5) A.status.num_shots = 2
    eq("an exchanged weapon starts at step one", 2, A.shot)

    -- The game deletes the buffs of an exchanged weapon at once; until the next refresh nothing may read them.
    P.buff:remove(A.fire) delete(A.fire) A.fire = A.new_fire()
    P.buff:remove(A.elites) delete(A.elites)
    A.elites = P.buff:add(F.buff_instance(ELITES, { toughness_fixed_percentage = 0.1 }), 2)
    A.status.num_shots = 0
    A.counted(function() for _ = 1, 6 do A.shot() end A.kill({ elite = true }) end)
    check(name .. "deleted blessings raise no error", #W.warnings == 0, W.warnings[1])
    A.frame(5) A.status.num_shots = 2
    eq("the new blessings count after the refresh", 12, function() A.shot() A.kill({ elite = true }) end)

    -- A restore that never came is forgotten by every class.
    P.toughness.damage = 12 A.frame(8)
    A.kill({ elite = true })
    A.frame(3)
    eq("a restore that never came is forgotten", 0, function() A.kill({ elite = true }) end)
    P.toughness.damage = 0 A.frame(8)

    -- Born in Blood needs a ranged kill nearby. A melee kill restores its own 5 %.
    local close = class == "cryptic" and 0 or 5
    eq("a close shot, and a close melee kill", close + 5, function() A.kill({}, { at = 5 }) A.kill({}, { at = 5, type = "melee" }) end)
    eq("a close kill that counts as ranged", close, function() A.kill({}, { at = 5, type = "explosion", profile = { name = "x", count_as_ranged_attack = true } }) end)

    -- Nothing is left over for the next mission, whose clock starts again at 0.
    A.kill({ elite = true })
    W.mod.on_game_state_changed("exit", "StateGameplay")
    W.t = 0
    W.mod.on_game_state_changed("enter", "StateGameplay")
    A.frame(8)
    eq("the next mission's first kill", 10, function() A.kill({ elite = true }) end)
    check(name .. "no warnings", #W.warnings == 0, W.warnings[1])
end

-- ------------------------------------------------- the power swords' special attack, as a client: no activation
for _, class in ipairs({ "cryptic", "veteran", "zealot", "psyker" }) do
    local A = world(class)
    local W, P = A.W, A.P
    P.components.inventory.wielded_slot = "slot_primary"
    local sword = F.buff_instance(SWORD, { toughness_fixed_percentage = 0.15, buff_data = { required_num_hits = 3 } }, { override = { toughness_fixed_percentage = 0.08 } })
    sword._ctx.item_slot_name = "slot_primary"
    sword._ctx.item = { name = "power_sword" }
    P.buff:add(sword, 7)
    A.frame(5)
    P.buff.sb.toughness_replenish_modifier = 1.5
    local function hit(number, options)
        options = options or {}
        A.event("on_hit", { attack_type = options.type or "melee", target_number = number, attacking_item = options.item or { name = "power_sword" } })
    end
    local function sweep(powered, hits, options)
        A.event("on_sweep_start", { is_weapon_special_active = powered })
        for i = 1, hits do hit(i, options) end
        A.event("on_sweep_finish", { num_hit_units = hits, combo_count = 0 })
    end
    local function eq(what, want, fn)
        local got = A.counted(fn)
        check(class .. ", power sword: " .. what, near(got, want), got .. ", expected " .. want)
    end
    eq("three enemies", 8, function() sweep(true, 3) end)
    eq("five enemies restore once", 8, function() sweep(true, 5) end)
    eq("two enemies", 0, function() sweep(true, 2) end)
    eq("without power", 0, function() sweep(false, 5) end)
    eq("two powered sweeps", 16, function() sweep(true, 4) sweep(true, 3) end)
    eq("hits after the sweep", 0, function() sweep(true, 2) hit(3) hit(4) end)
    eq("another weapon's hits", 0, function() sweep(true, 4, { item = { name = "grenade" } }) end)
    eq("no melee hits", 0, function() sweep(true, 4, { type = "explosion" }) end)
    eq("its activation when hosting adds nothing", 8, function() sweep(true, 3) A.active(7) end)
    P.unit.ext.unit_data_system.is_resimulating = true
    eq("while re-simulating", 0, function() sweep(true, 3) end)
    P.unit.ext.unit_data_system.is_resimulating = false
    P.components.inventory.wielded_slot = "slot_secondary"
    eq("with the gun in hand", 0, function() sweep(true, 3) end)
    P.components.inventory.wielded_slot = "slot_primary"
    P.buff:remove(sword) delete(sword)
    eq("after the sword was exchanged", 0, function() sweep(true, 3) end)
    check(class .. ", power sword: no warnings", #W.warnings == 0, W.warnings[1])
end

-- ------------------------------------------------- the bar is followed every frame, not only at the samples
do
    local A = world("zealot", nil, nil, 30)
    local worst = 5
    for offset = 1, 16 do
        A.P.toughness.damage = 10
        A.frame(40 + offset, 1 / 60)
        A.P.toughness.damage = 0 -- a teammate's restore
        A.frame(8, 1 / 60)
        local got = A.counted(function() A.kill({}, { type = "melee" }) end)
        if math.abs(got - 5) > math.abs(worst - 5) then worst = got end
    end
    check("an unexplained rise 130 ms before a kill at full", near(worst, 5), worst)
end

-- ------------------------------------------------- single rules of single classes
do
    local A = world("cryptic", { cryptic_discharge_toughness = 1 })
    A.P.buff.keywords.prevent_toughness_replenish_except_abilities = true
    local got = A.counted(function() A.kill({}, { result = "damaged", profile = { name = A.mod._sources.discharge_damage_profile_name } }) end)
    check("a Voltaic Overcharge hit in gas restores", near(got, 1), got)
end

do
    local Names = world("veteran").mod._sources_veteran
    local A = world("veteran", { [Names.confirmed_kill_talent_buff_name] = 1 }, { [Names.target_down_talent_rule] = true })
    local Pulses, Sources = A.mod._pulses_veteran, A.mod._sources_veteran
    local got = A.counted(function() A.kill({ special = true }) end)
    check("Confirmed Kill: a Specialist kill restores 10 %", near(got, 10), got)
    check("Confirmed Kill: a Specialist kill regenerates", near(Pulses.active_continuous_fraction(), Sources.confirmed_kill_regen_rate))
    A.mod.on_game_state_changed("exit", "StateGameplay")
    A.W.t = 0
    A.mod.on_game_state_changed("enter", "StateGameplay")
    A.frame(8)
    check("Confirmed Kill: no regeneration left over in the next mission", near(Pulses.active_continuous_fraction(), 0))
    A.P.buff.sb.toughness_replenish_modifier = 1.5
    A.P.components.talent_resource.current_resource = 4
    local enemy = F.enemy({})
    CLASS.SmartTagSystem._create_tag_locally({}, 1, Sources.target_down_tag_name, A.P.unit, enemy)
    got = A.counted(function() CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, enemy, { name = "mate" }, nil, nil, false, 10, "died", "ranged", 1, false) end)
    check("Target Down! ignores stat buffs", near(got, 20), got)
    A.P.buff.keywords.prevent_toughness_replenish = true
    CLASS.ActionVeteranCombatAbility.start({ _player_unit = A.P.unit, _ability_template_tweak_data = { class_tag = "squad_leader" } }, {}, A.W.t)
    check("a refused shout shares nothing", Pulses.pending_burst_share == 0, Pulses.pending_burst_share)
end

do
    local A = world("psyker")
    local Sources, reason = A.mod._sources_psyker, nil
    for candidate in pairs(Sources.replenish_capture_reasons) do
        if candidate ~= Sources.sphere_capture_reason and candidate ~= Sources.melee_hit_capture_reason then reason = candidate end
    end
    A.P.toughness.damage = 10 A.frame(4)
    A.P.toughness.damage = 0
    local got = A.counted(function() A.W.Toughness.replenish_percentage(A.P.unit, 0.05, true, reason) end)
    check("Psyker: a rise just before a request is not the request's", near(got, 5), got)
end

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
