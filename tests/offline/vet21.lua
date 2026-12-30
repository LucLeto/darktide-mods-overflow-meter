-- Checks issue #21: the Veteran module's timers survive the HUD's once-a-second set_context call
-- and still reset when the context really ends. Usage: luajit vet21.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local Pulses = mod._pulses_veteran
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
    return math.abs(a - b) < 1e-6
end

local SHARE = "veteran_share_toughness_gained"
local STANCE = "veteran_combat_ability_increased_ranged_and_weakspot_damage_outlines"
local CATCH = "veteran_toughness_regen_out_of_melee"
local CONFIRMED = "veteran_toughness_on_elite_kill"

local P = F.make_player(W, "veteran", { max = 100, damage = 0, tiers = { [SHARE] = 1 } })
local unit = P.unit
P.components.inventory = { wielded_slot = "slot_primary" }
mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

--- Sets the build and waits for the next guard tick to read it.
local function build(tiers, rules)
    P.talent.tiers = tiers
    P.talent.rules = rules or {}
    step(4)
end

--- Samples the modelled rate every 0.25 s and returns the samples.
local function samples(n)
    local out = {}

    for i = 1, n do
        step(1)
        out[i] = Pulses.active_continuous_fraction()
    end

    return out
end

local function count_at(list, value)
    local c = 0

    for i = 1, #list do
        if near(list[i], value) then
            c = c + 1
        end
    end

    return c
end

local function stance()
    CLASS.ActionVeteranCombatAbility.start({ _player_unit = unit, _ability_template_tweak_data = { class_tag = "ranger" }, _inventory_component = { wielded_slot = "slot_secondary" } }, {}, W.t)
end

local function report(attacked, attacking, result, attack_type)
    CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, attacked, attacking, nil, nil, false, 10, result, attack_type, 1, false)
end

step(4)
check("veteran supported", hud._supported == true)

-- Catch a Breath: a melee hit on the Veteran suppresses it for 5 s, across five guard ticks
build({ [SHARE] = 1, [CATCH] = 1 })
step(24)
check("Catch a Breath runs after 5 s without a hit", near(Pulses.active_continuous_fraction(), 0.05), Pulses.active_continuous_fraction())
report(unit, F.enemy({}), "damaged", "melee")
local s = samples(24)
check("Catch a Breath suppressed for 5 s after a melee hit", count_at(s, 0) == 20 and count_at(s, 0.05) == 4, table.concat(s, " "))

-- Executioner's Stance: the window lasts 6 s, 9 s with The Bigger they Are ...
build({ [SHARE] = 1, [STANCE] = 1 })
stance()
s = samples(28)
check("stance window lasts 6 s", count_at(s, 0.1) == 23 and count_at(s, 0) == 5, table.concat(s, " "))

build({ [SHARE] = 1, [STANCE] = 1 }, { veteran_combat_ability_ogryn_outlines = true })
stance()
s = samples(40)
check("stance window lasts 9 s with the longer duration", count_at(s, 0.1) == 35, table.concat(s, " "))

-- a highlighted (Elite) kill during the stance restarts the window
build({ [SHARE] = 1, [STANCE] = 1 }, { veteran_combat_ability_outlined_kills_extends_duration = true })
stance()
step(12)
report(F.enemy({ elite = true }), unit, "died", "ranged")
s = samples(28)
check("highlighted kill refreshes the stance", count_at(s, 0.1) == 23, table.concat(s, " "))

-- Confirmed Kill: an Elite kill opens 10 s of regeneration
build({ [SHARE] = 1, [CONFIRMED] = 1 })
report(F.enemy({ elite = true }), unit, "died", "ranged")
s = samples(44)
check("Confirmed Kill regeneration lasts 10 s", count_at(s, 0.02) == 39 and count_at(s, 0) == 5, table.concat(s, " "))

-- On Your Toes: one restore per side per 3 s, also across a guard tick. A kill with the melee weapon charges the
-- gun, and the game queues the event when it draws it (all ways to draw a weapon: gaps_veteran.lua).
build({ [SHARE] = 1 }, { veteran_weapon_switch_replenish_toughness = true })
P.components.talent_resource.current_resource = 2

local function swap_to_ranged()
    P.components.inventory.wielded_slot = "slot_primary"
    report(F.enemy({}), unit, "died", "ranged")
    P.components.inventory.wielded_slot = "slot_secondary"
    CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, "on_wield_ranged", { previously_wielded_slot = "slot_primary" })
end

local excess_before = Pulses.pending_excess
swap_to_ranged()
local first = Pulses.pending_excess - excess_before
step(5)
excess_before = Pulses.pending_excess
swap_to_ranged()
local second = Pulses.pending_excess - excess_before
step(8)
excess_before = Pulses.pending_excess
swap_to_ranged()
local third = Pulses.pending_excess - excess_before
check("On Your Toes counts the first draw", near(first, 20), first)
check("On Your Toes cooldown holds across a guard tick", near(second, 0), second)
check("On Your Toes counts again after 3 s", near(third, 20), third)
step(1)

-- Target Down!: the remembered Focus Target survives for its 25 s
build({ [SHARE] = 1 }, { veteran_improved_tag_dead_bonus = true })
P.components.talent_resource.current_resource = 3
local target = F.enemy({})
CLASS.SmartTagSystem._create_tag_locally({}, 1, "enemy_over_here_veteran", unit, target)
step(40)
excess_before = Pulses.pending_excess
report(target, unit, "died", "ranged")
local target_down = Pulses.pending_excess - excess_before
check("Focus Target remembered 10 s later", near(target_down, 15), target_down)
step(1)

-- the timers still reset when the context ends
build({ [SHARE] = 1, [STANCE] = 1, [CONFIRMED] = 1 })
stance()
report(F.enemy({ elite = true }), unit, "died", "ranged")
step(1)
check("stance window open before the reset", Pulses.stance_active_until > W.t)
mod.on_game_state_changed("exit", "StateGameplay")
check("mission change clears the timers", Pulses.stance_active_until == 0 and Pulses.active_continuous_fraction() == 0 and Pulses.focus_target_unit == nil)
mod.on_game_state_changed("enter", "StateGameplay")
step(8)
stance()
step(1)
mod.on_disabled()
check("mod toggle clears the timers", Pulses.stance_active_until == 0)
mod.on_enabled()
step(8)
stance()
step(1)
W.player.archetype_name = function () return "cryptic" end
step(8)
check("archetype switch clears the timers", Pulses.stance_active_until == 0 and Pulses.enabled == false)
check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
