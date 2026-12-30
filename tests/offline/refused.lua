-- Checks that restores the game refuses are not counted, for the Skitarius and the Veteran, and that
-- ability restores pass where the game lets them. Usage: luajit refused.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local F = dofile(here .. "/fakes.lua")
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end

local function near(a, b) return math.abs(a - b) < 1e-6 end

local function world(class, tiers, rules)
    local W = dofile(here .. "/env.lua")(arg[1])
    local P = F.make_player(W, class, { max = 100, damage = 0, tiers = tiers, rules = rules })
    local hud
    local function step(n) for _ = 1, n or 1 do W.t = W.t + 0.25 hud:update(0.25, W.t) end end
    W.mod.on_game_state_changed("enter", "StateGameplay")
    return W, P, function() hud = W.new_hud() step(5) return hud end, function(fn)
        local before = W.mod._stats.overflowed
        fn()
        step(1)
        return W.mod._stats.overflowed - before
    end
end

local states = {
    { "normal", function() end, 1, 1 },
    { "gas", function(P) P.buff.keywords.prevent_toughness_replenish_except_abilities = true end, 0, 1 },
    { "blocked", function(P) P.buff.keywords.prevent_toughness_replenish = true end, 0, 0 },
    { "knocked down", function(P) P.components.character_state.state_name = "knocked_down" end, 0, 0 }
}

for _, state in ipairs(states) do
    local name, enter, plain, ability = unpack(state)

    -- Skitarius: melee, Servo-Core and Flensing kill, a blessing, Voltaic Overcharge, two regenerations.
    local W, P, begin, counted = world("cryptic", {
        cryptic_shared_toughness = 1,
        cryptic_weakspot_kills_restore_toughness = 1,
        cryptic_dissector = 1,
        cryptic_discharge_toughness = 1
    }, { cryptic_discharge_restores_toughness_on_use = true, cryptic_precision_stance_restores_toughness = true })
    local bash = { name = "gun_bash" }
    W.profiles.gun_bash = bash
    W.modules["scripts/settings/equipment/weapon_templates/weapon_templates"].gun = { actions = { action_bash = { damage_profile = bash } } }
    local gloryhunter = P.buff:add(F.buff_instance("weapon_trait_bespoke_plasmagun_p1_toughness_on_elite_kills", { toughness_fixed_percentage = 0.1 }), 1)
    gloryhunter._ctx.item = { weapon_template = "gun" }
    begin()
    enter(P)
    local Pulses = W.mod._pulses
    local shared = 0
    local got = counted(function()
        CLASS.AttackReportManager.add_attack_result({}, bash, F.enemy({ elite = true }), P.unit, nil, nil, true, 10, "died", "melee", 1, false)
        shared = Pulses.pending_fraction
    end)
    check("Skitarius, " .. name .. ": kill and blessing", near(got, plain * (5 + 5 + 15 + 10)), got)
    check("Skitarius, " .. name .. ": nothing refused is shared", near(shared, plain * 0.35), shared)
    got = counted(function()
        CLASS.ActionCrypticDischarge.start({ _player_unit = P.unit, _talent_extension = P.talent, _ability_cost_at_start = 1, _buff_extension = P.buff }, {}, W.t)
    end)
    check("Skitarius, " .. name .. ": Voltaic Overcharge", near(got, ability * 25), got)

    P.buff:add(F.buff_instance("cryptic_toughness_per_charge"))
    got = counted(function() end)
    check("Skitarius, " .. name .. ": Auto-Repair Doctrines", (got > 0) == (plain == 1), got)
    P.buff:remove(P.buff.list[#P.buff.list])
    P.buff:add(F.buff_instance("cryptic_precision_stance_one_charge"))
    got = counted(function() end)
    check("Skitarius, " .. name .. ": Restoration Protocol", (got > 0) == (ability == 1), got)
    check("Skitarius, " .. name .. ": no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

    -- Veteran: a kill, Voice of Command, and the three regenerations.
    local Sources = W.mod._sources_veteran
    W, P, begin, counted = world("veteran", {
        veteran_share_toughness_gained = 1,
        [Sources.out_for_blood_talent_buff_name] = 1,
        [Sources.catch_a_breath_talent_buff_name] = 1,
        [Sources.stance_augment_buff_name] = 1
    }, {})
    begin()
    enter(P)
    got = counted(function()
        CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy({}), P.unit, nil, nil, false, 10, "died", "melee", 1, false)
    end)
    check("Veteran, " .. name .. ": kill", near(got - (got % 5), plain * 10), got)
    got = counted(function()
        CLASS.ActionVeteranCombatAbility.start({ _player_unit = P.unit, _ability_template_tweak_data = { class_tag = "squad_leader" } }, {}, W.t)
    end)
    check("Veteran, " .. name .. ": Voice of Command", (got >= 100) == (ability == 1), got)
    W.t = W.t + 10
    CLASS.ActionVeteranCombatAbility.start({ _player_unit = P.unit, _ability_template_tweak_data = { class_tag = "ranger" } }, {}, W.t)
    local rate = W.mod._pulses_veteran.active_continuous_fraction()
    check("Veteran, " .. name .. ": regeneration", near(rate, ability * Sources.stance_regen_rate + plain * Sources.catch_a_breath_rate), rate)
    check("Veteran, " .. name .. ": no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))
end

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
