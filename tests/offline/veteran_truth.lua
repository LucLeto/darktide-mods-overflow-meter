-- Checks the Veteran source labels and the game-side split of the Veteran's shared reasons in the
-- solo-play comparison. Usage: luajit veteran_truth.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local P = F.make_player(W, "veteran", {
    max = 100,
    damage = 0,
    tiers = {
        veteran_share_toughness_gained = 1,
        veteran_combat_ability_increased_ranged_and_weakspot_damage_outlines = 1,
        veteran_toughness_regen_out_of_melee = 1,
        veteran_toughness_on_elite_kill = 1,
        veteran_all_kills_replenish_bonus_toughness = 1,
        veteran_ranged_weakspot_toughness_recovery = 1
    },
    rules = {
        veteran_weapon_switch_replenish_toughness = true,
        veteran_improved_tag_dead_bonus = true
    }
})
local unit = P.unit
P.components.talent_resource.current_resource = 2
P.buff:add(F.buff_instance("weapon_trait_bespoke_stubrevolver_p1_toughness_on_elite_kills", { toughness_fixed_percentage = 0.05 }), 61)

mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

local function report(attacked, result, attack_type, weakspot)
    CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, attacked, unit, nil, nil, weakspot or false, 10, result, attack_type, 1, false)
end

step(29) -- Catch a Breath runs after 5 s; the next guard tick is three samples away

-- the stance, then at once a burst of discrete restores, all at full
CLASS.ActionVeteranCombatAbility.start({ _player_unit = unit, _ability_template_tweak_data = { class_tag = "ranger" }, _inventory_component = { wielded_slot = "slot_secondary" } }, {}, W.t)
report(F.enemy({}), "died", "melee")
report(F.enemy({}), "died", "ranged", true)
report(F.enemy({ elite = true }), "died", "ranged")
local target = F.enemy({})
CLASS.SmartTagSystem._create_tag_locally({}, 1, "enemy_over_here_veteran", unit, target)
report(target, "died", "ranged")
CLASS.ActionUnwield.start({
    _player_unit = unit,
    _action_unwield_component = { slot_to_wield = "slot_secondary" },
    _visual_loadout_extension = { weapon_template_from_slot = function () return { keywords = { "ranged" } } end }
}, {}, W.t)
CLASS.ActionVeteranCombatAbility.start({ _player_unit = unit, _ability_template_tweak_data = { class_tag = "squad_leader" }, _inventory_component = { wielded_slot = "slot_primary" } }, {}, W.t)
step(1)

-- the game's side: buff restores split by the template that restored, for the Veteran only
local hook = W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler
local buff_chunk = assert(load([[
    local hook, self = ...

    return function (template_data, template_context, amount, reason)
        hook(self, amount, 0, reason)
    end
]], "@scripts/settings/buff/archetype_buff_templates/fake_veteran_buff_templates.lua"))
local restore_from_buff = buff_chunk(hook, { _unit = unit })

restore_from_buff({}, { template = { name = "veteran_toughness_regen_out_of_melee" } }, 2, "talent_toughness_3")
restore_from_buff({}, { template = { name = "veteran_all_kills_replenish_bonus_toughness" } }, 5, "talent_toughness_3")
restore_from_buff({}, { template = { name = "veteran_toughness_on_elite_kill" } }, 10, "talent_toughness_1")
restore_from_buff({}, { template = { name = "veteran_toughness_on_elite_kill_effect" } }, 1, "talent_toughness_1")
restore_from_buff({}, { template = { name = "veteran_ranged_weakspot_toughness_recovery" } }, 15, "talent_toughness_2")

mod.on_game_state_changed("exit", "StateGameplay")
local text = table.concat(W.infos, "\n")

local function has(pattern)
    return text:find(pattern, 1, true) ~= nil
end

check("Catch a Breath split and labelled", has("truth reason=talent_toughness_3:veteran_toughness_regen_out_of_melee calls=1 wanted=2.0 recovered=0.0 overflowed=2.0 | mod events="), text)
check("Out for Blood split and labelled", has("truth reason=talent_toughness_3:veteran_all_kills_replenish_bonus_toughness calls=1 wanted=5.0 recovered=0.0 overflowed=5.0 | mod events=4 wanted=20.0 overflowed=20.0"))
check("Confirmed Kill instant split and labelled", has("truth reason=talent_toughness_1:veteran_toughness_on_elite_kill calls=1 wanted=10.0 recovered=0.0 overflowed=10.0 | mod events=1 wanted=10.0 overflowed=10.0"))
check("Confirmed Kill regeneration split and labelled", has("truth reason=talent_toughness_1:veteran_toughness_on_elite_kill_effect calls=1 wanted=1.0 recovered=0.0 overflowed=1.0 | mod events="))
check("Exhilarating Takedown unsplit", has("truth reason=talent_toughness_2 calls=1 wanted=15.0 recovered=0.0 overflowed=15.0 | mod events=1 wanted=15.0 overflowed=15.0"))
check("stance labelled", has("mod-only source=veteran_ranged_stance events="))
check("Target Down! labelled", has("mod-only source=veteran_tag events=1 wanted=10.0"))
check("On Your Toes labelled", has("mod-only source=veteran_weapon_switch events=1 wanted=20.0"))
check("shout labelled", has("mod-only source=ability_stance events=1 wanted=100.0 overflowed=100.0"))
check("melee kill and blessing labelled", has("mod-only source=melee_kill events=1 wanted=5.0") and has("<nil> part: mod source=blessing events=1 wanted=5.0"))
check("every counted amount labelled", has("unlabelled=0.0") or has("unlabelled=-0.0"))
check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
