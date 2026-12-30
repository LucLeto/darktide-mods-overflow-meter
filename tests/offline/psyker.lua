-- Checks the Psyker source and pulse modules. Usage: luajit psyker.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local Stats = mod._stats
local Toughness = W.Toughness
local Sources = mod._sources_psyker
local Pulses = mod._pulses_psyker
local Pr = W.profiles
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

check("no warnings at load", #W.warnings == 0, table.concat(W.warnings, "; "))
check("psyker registered", mod._sources_by_archetype.psyker == Sources and mod._pulses_by_archetype.psyker == Pulses)

-- ---------------------------------------------------------------------------- warp profiles
local warp = Sources.is_warp_damage_profile
check("staff projectile is warp", warp(Pr.force_staff_ball))
check("staff bash is not warp", not warp(Pr.force_staff_bash))
check("special-active profile is warp", warp(Pr.sword_special))
check("base sword profile is not warp", not warp(Pr.sword_light))
check("explosion close and far are warp", warp(Pr.close_explosion) and warp(Pr.far_explosion))
check("mixed pairing is not warp", not warp(Pr.mixed))
check("own warpfire type is warp", warp(Pr.warpfire))
check("own warp type is warp", warp(Pr.psyker_throwing_knives))
check("own physical type is not warp", not warp(Pr.own_physical))
check("nil and unknown profiles are not warp", not warp(nil) and not warp({}))

-- ---------------------------------------------------------------------------- setup
local tiers = {
    psyker_toughness_on_warp_kill = 1,
    psyker_toughness_on_melee = 1,
    psyker_toughness_on_warp_generation = 1,
    psyker_toughness_on_vent = 1
}
local P = F.make_player(W, "psyker", { max = 100, damage = 0, tiers = tiers })
local warp_charge = { current_percentage = 0, state = "idle" }
P.components.warp_charge = warp_charge
local bonus_stacks = 0
essence_stacks = 0

function P.buff:current_stacks(name)
    if name == "psyker_marked_enemies_passive_bonus" then
        return bonus_stacks
    elseif name == "psyker_souls_replenish_toughness_stacking_buff" then
        return essence_stacks
    end

    return 0
end

mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()
local unit = P.unit
local toughness = P.toughness

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

local function report(profile, result, attack_type, weakspot, attacker)
    CLASS.AttackReportManager.add_attack_result({}, profile, F.enemy({}), attacker or unit, nil, nil, weakspot or false, 10, result, attack_type, 1, false)
end

local function counted()
    return Stats.overflowed + Pulses.pending_excess
end

step(1)
check("psyker supported", hud._supported == true)
check("psyker not sharing", hud._sharing == false)
check("active pulses", mod._active_pulses == Pulses)
check("no share metrics", Stats.has_share_metrics == false)
check("talent flags", Pulses.has_warp_kill_talent and Pulses.has_melee_hit_talent and Pulses.has_warp_generation_talent and Pulses.has_vent_talent)
check("meter hidden", hud._widgets_by_name.meter.content.visible ~= true)

-- ---------------------------------------------------------------------------- Soulstealer
local o = counted()
report(Pr.force_staff_ball, "died", "ranged")
check("warp kill at full: 7.5", near(counted() - o, 7.5), counted() - o)

o = counted()
report(Pr.force_staff_ball, "damaged", "ranged")
report(Pr.own_physical, "died", "ranged")
report(Pr.skip_warp, "died", "ranged")
report(Pr.force_staff_ball, "died", "ranged", false, P.ally1)
check("no restore for hits, non-warp kills, no-proc profiles or other players", near(counted() - o, 0), counted() - o)

P.buff.sb.toughness_replenish_multiplier = 0.7
o = counted()
report(Pr.warpfire, "died", "buff")
check("Soulblaze kill scaled by stat buffs: 5.25", near(counted() - o, 5.25), counted() - o)
P.buff.sb.toughness_replenish_multiplier = 1
step(1)

-- ---------------------------------------------------------------------------- melee and Warp Expenditure
W.t = W.t + 1
o = counted()
report(Pr.sword_light, "damaged", "melee")
report(Pr.sword_light, "damaged", "melee")
check("first melee hit 2.5, second target of the attack nothing", near(counted() - o, 2.5), counted() - o)

W.t = W.t + 0.5
o = counted()
report(Pr.sword_light, "died", "melee")
check("melee kill opening an attack: 5 + 2.5", near(counted() - o, 7.5), counted() - o)

W.t = W.t + 0.5
o = counted()
report(Pr.sword_light, "died", "melee", true)
report(Pr.sword_light, "damaged", "melee")
check("weakspot kill first: the melee kill only", near(counted() - o, 5), counted() - o)

W.t = W.t + 0.5
o = counted()
report(Pr.sword_special, "died", "melee")
check("warp melee kill: 5 + 7.5 + 2.5", near(counted() - o, 15), counted() - o)
step(1)

-- ---------------------------------------------------------------------------- replenish hook
o = counted()
Toughness.replenish_percentage(unit, 0.025, false, "psyker_melee_toughness")
Toughness.replenish_percentage(unit, 0.075, false, "talent_toughness_2")
Toughness.replenish_percentage(unit, 0.04, false, "toughness_on_warp_generation")
Toughness.replenish_percentage(unit, 0.5, false, nil)
Toughness.replenish_percentage(P.ally1, 0.5, false, "overcharge_stance")
check("hook skips modelled, reasonless and foreign calls", near(counted() - o, 0), counted() - o)

o = counted()
Toughness.replenish_percentage(unit, 0.001, false, "psyker_melee_toughness")
Toughness.replenish_percentage(unit, 0.002, false, "overcharge_stance")
Toughness.replenish_percentage(unit, 0.003, false, "psyker_crits_regen_toughness_movement_speed")
check("hook captures the regeneration ticks", near(counted() - o, 0.6), counted() - o)

P.unit.ext.unit_data_system.is_resimulating = true
o = counted()
Toughness.replenish_percentage(unit, 0.003, false, "overcharge_stance")
check("re-simulated ticks skipped", near(counted() - o, 0), counted() - o)
P.unit.ext.unit_data_system.is_resimulating = false
step(1)

-- ---------------------------------------------------------------------------- Quietude
o = Stats.overflowed
warp_charge.current_percentage = 0.3
step(1)
check("Peril generated at full: 12", near(Stats.overflowed - o, 12), Stats.overflowed - o)

o = Stats.overflowed
warp_charge.current_percentage = 0.1
step(1)
check("Peril quelled at full: 8", near(Stats.overflowed - o, 8), Stats.overflowed - o)

o = Stats.overflowed
warp_charge.current_percentage = 1
warp_charge.state = "exploding"
step(1)
warp_charge.current_percentage = 0
warp_charge.state = "idle"
step(1)
check("Perils of the Warp: generation counted, the clear skipped", near(Stats.overflowed - o, 36), Stats.overflowed - o)

toughness.damage = 50
step(1)
o = Stats.overflowed
warp_charge.current_percentage = 0.3
toughness.damage = 50 - 12
step(1)
check("Peril generated below full: no overflow", near(Stats.overflowed - o, 0), Stats.overflowed - o)
toughness.damage = 0
step(1)

P.talent.tiers = {}
step(4)
o = Stats.overflowed
warp_charge.current_percentage = 0.8
step(1)
check("without Quietude: nothing", near(Stats.overflowed - o, 0), Stats.overflowed - o)

-- the game keeps a tier for one of Quietude's two buffs only; the passive buff counts as well
P.talent.tiers = { psyker_toughness_on_vent = 1 }
P.buff:add(F.buff_instance("psyker_toughness_on_vent"))
P.buff:add(F.buff_instance("psyker_toughness_on_warp_generation"))
step(4)
check("Quietude recognised from its passive buffs", Pulses.has_warp_generation_talent and Pulses.has_vent_talent)
o = Stats.overflowed
warp_charge.current_percentage = 0.9
step(1)
check("Peril generated with one tier: 4", near(Stats.overflowed - o, 4), Stats.overflowed - o)
P.talent.tiers = tiers
step(4)

-- Quietude from the game's Peril reports, which carry every change, also those that cancel out
local function peril_report(change)
    warp_charge.current_percentage = warp_charge.current_percentage + change
    CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, "on_warp_charge_changed", { percentage_change = -change })
end

o = Stats.overflowed
peril_report(-0.2)
peril_report(0.2)
step(1)
check("reports that cancel within a frame both count: 8 + 8", near(Stats.overflowed - o, 16), Stats.overflowed - o)

o = Stats.overflowed
-- the game sets the Peril back before it runs the frames again
warp_charge.current_percentage = warp_charge.current_percentage + 0.1
P.unit.ext.unit_data_system.is_resimulating = true
peril_report(-0.1)
P.unit.ext.unit_data_system.is_resimulating = false
step(1)
check("a re-simulated report and its Peril change: nothing", near(Stats.overflowed - o, 0), Stats.overflowed - o)

o = Stats.overflowed
peril_report(-0.1)
warp_charge.current_percentage = warp_charge.current_percentage - 0.05
step(1)
check("a report plus an unreported change: 4 + 2", near(Stats.overflowed - o, 6), Stats.overflowed - o)

o = Stats.overflowed
CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, "on_hit", { percentage_change = 0.5 })
CLASS.PlayerUnitBuffExtension.add_proc_event(F.buff_ext(), "on_warp_charge_changed", { percentage_change = 0.5 })
step(1)
check("other events and other players' reports ignored", near(Stats.overflowed - o, 0), Stats.overflowed - o)

-- ---------------------------------------------------------------------------- Disrupt Destiny
o = Stats.overflowed
bonus_stacks = 1
step(4)
check("marked-kill bonus at full: 10 per second", near(Stats.overflowed - o, 10), Stats.overflowed - o)

toughness.damage = 30
step(1)
o = Stats.overflowed
step(2)
check("marked-kill bonus below full: left to the bar", near(Stats.overflowed - o, 0), Stats.overflowed - o)
bonus_stacks = 0
toughness.damage = 0
step(1)

-- ---------------------------------------------------------------------------- Essence Harvest
o = Stats.overflowed
essence_stacks = 1
step(4)
check("Essence Harvest at full: 6 per second", near(Stats.overflowed - o, 6), Stats.overflowed - o)
essence_stacks = 0
o = Stats.overflowed
step(2)
check("Essence Harvest ended: nothing", near(Stats.overflowed - o, 0), Stats.overflowed - o)

-- ---------------------------------------------------------------------------- refused restores
P.components.character_state.state_name = "knocked_down"
o = Stats.overflowed
report(Pr.force_staff_ball, "died", "ranged")
essence_stacks = 1
step(2)
check("knocked down: warp kill and Essence Harvest refused", near(Stats.overflowed - o, 0), Stats.overflowed - o)
P.components.character_state.state_name = "walking"
P.buff.keywords.prevent_toughness_replenish_except_abilities = true
o = Stats.overflowed
Toughness.replenish_percentage(unit, 0.01, false, "overcharge_stance")
Toughness.replenish_percentage(unit, 0.01, false, "psyker_crits_regen_toughness_movement_speed")
step(1)
check("in fire: Scrier's Gaze counted, Souldrinker and Essence Harvest refused", near(Stats.overflowed - o, 1), Stats.overflowed - o)
P.buff.keywords.prevent_toughness_replenish_except_abilities = nil
essence_stacks = 0
step(1)

-- ---------------------------------------------------------------------------- Telekine Dome
-- the buff's owner unit is the dome, as in the game; its owner player is the Psyker who cast it
local function dome_buff(caster)
    local instance = F.buff_instance("psyker_boost_allies_in_sphere_buff", nil, { owner = { name = "force_field" } })
    local context = instance:template_context()

    context.player, context.owner_player = W.player, caster

    return instance
end

local own_dome = dome_buff(W.player)
P.buff:add(own_dome)
o = counted()
Toughness.replenish_percentage(unit, 0.01, false, "psyker_sphere")
check("a tick in the Psyker's own dome counts", near(counted() - o, 1), counted() - o)
local truth_hook = W.deferred["PlayerUnitToughnessExtension._handle_procs"]
truth_hook.handler({ _unit = unit, _buff_extension = P.buff }, 1, 0, "psyker_sphere")
P.buff:remove(own_dome)
P.buff:add(dome_buff({}))
o = counted()
Toughness.replenish_percentage(unit, 0.01, false, "psyker_sphere")
check("a teammate's dome is support received", near(counted() - o, 0), counted() - o)
step(1)

-- ---------------------------------------------------------------------------- blessing
local index = 41
P.buff:add(F.buff_instance("weapon_trait_bespoke_forcesword_2h_p1_toughness_recovery_on_multiple_hits", { buff_data = { replenish_percentage = 0.15 } }), index)
o = counted()
CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, index, W.t, false)
check("multi-hit blessing: 15", near(counted() - o, 15), counted() - o)
step(1)

-- ---------------------------------------------------------------------------- solo comparison labels
truth_hook.handler({ _unit = unit }, 2.5, 0, "psyker_melee_toughness")
truth_hook.handler({ _unit = unit }, 7.5, 0, "talent_toughness_2")
truth_hook.handler({ _unit = unit }, 6, 0, "talent_toughness_1")
truth_hook.handler({ _unit = unit, _buff_extension = P.buff }, 1, 0, "psyker_sphere")
mod.on_game_state_changed("exit", "StateGameplay")
local text = table.concat(W.infos, "\n")
check("Soulstealer compared under its reason", text:find("truth reason=talent_toughness_2 calls=1 wanted=7.5 recovered=0.0 overflowed=7.5 | mod events=3", 1, true) ~= nil, text)
check("per-hit restore shown as a part of its reason", text:find("psyker_melee_toughness part: mod source=psyker_melee_hit events=3 wanted=7.5", 1, true) ~= nil)
check("Essence Harvest compared under its reason", text:find("truth reason=talent_toughness_1 calls=1 wanted=6.0 recovered=0.0 overflowed=6.0 | mod events=4 wanted=6.0 overflowed=6.0", 1, true) ~= nil)
check("Disrupt Destiny still under <nil>", text:find("<nil> part: mod source=continuous_model events=4 wanted=10.0", 1, true) ~= nil)
check("Quietude reports labelled", text:find("mod-only source=toughness_on_warp_generation", 1, true) ~= nil and text:find("mod-only source=toughness_on_vent", 1, true) ~= nil)
check("unreported Peril changes shown as parts", text:find("toughness_on_warp_generation part: mod source=warp_generation_residual", 1, true) ~= nil and text:find("toughness_on_vent part: mod source=vent_residual", 1, true) ~= nil)
check("own dome compared under its own key", text:find("truth reason=psyker_sphere_own calls=1 wanted=1.0 recovered=0.0 overflowed=1.0 | mod events=1 wanted=1.0 overflowed=1.0", 1, true) ~= nil, text)
check("a teammate's dome is ally support", text:find("truth reason=psyker_sphere calls=1 wanted=1.0 recovered=0.0 overflowed=1.0 (ally) | mod -", 1, true) ~= nil, text)
check("warp profile list logged once", text:find("[OFM] warp profiles: ok=true count=7 close_explosion,far_explosion,force_staff_ball,psyker_throwing_knives,skip_warp,sword_special,warpfire", 1, true) ~= nil and select(2, text:gsub("warp profiles:", "")) == 1)
check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
