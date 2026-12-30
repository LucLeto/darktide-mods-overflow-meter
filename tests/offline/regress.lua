-- Regression scenario: runs a scripted timeline for a Skitarius or Veteran and prints a per-frame
-- trace of every statistic, estimator field and displayed text.
-- Usage: luajit regress.lua <root> <cryptic|veteran> <talent 0|1>
local here = arg[0]:match("^(.*)[/\\]") or "."
local root, archetype, talent = arg[1], arg[2], arg[3] == "1"
local W = dofile(here .. "/env.lua")(root)
local F = dofile(here .. "/fakes.lua")
local mod = W.mod

local tiers, rules = {}, {}

if archetype == "cryptic" then
    tiers = {
        cryptic_shared_toughness = talent and 1 or nil,
        cryptic_weakspot_kills_restore_toughness = 1,
        cryptic_dissector = 1,
        cryptic_discharge_toughness = 1
    }
    rules = {
        cryptic_precision_stance_restores_toughness = true,
        cryptic_discharge_restores_toughness_on_use = true
    }
else
    tiers = {
        veteran_share_toughness_gained = talent and 1 or nil,
        veteran_all_kills_replenish_bonus_toughness = 1,
        veteran_toughness_on_elite_kill = 1,
        veteran_ranged_weakspot_toughness_recovery = 1,
        veteran_toughness_regen_out_of_melee = 1,
        veteran_combat_ability_increased_ranged_and_weakspot_damage_outlines = 1
    }
    rules = {
        veteran_weapon_switch_replenish_toughness = true
    }
end

local P = F.make_player(W, archetype, { max = 120, damage = 60, tiers = tiers, rules = rules })

P.components.inventory = { wielded_slot = "slot_primary" }

mod.on_game_state_changed("enter", "StateGameplay")

local settings = mod._settings
settings.show_summary = true
settings.meter_style = "both"
settings.show_tier_labels = true
mod._settings_version = mod._settings_version + 1

local hud = W.new_hud()
local dt = 0.05
local unit = P.unit
local toughness = P.toughness
local Stats = mod._stats

local function kill(attacked, attack_type, weakspot, profile)
    CLASS.AttackReportManager.add_attack_result({}, profile or { name = "x" }, attacked, unit, nil, nil, weakspot, 10, "died", attack_type, 1, false)
end

local function heal(amount)
    toughness.damage = math.max(0, toughness.damage - amount)
end

local cryptic_buffs = {}

local function cryptic_events(frame)
    if frame <= 60 then heal(1) end
    if frame == 70 then
        cryptic_buffs.per_charge = P.buff:add(F.buff_instance("cryptic_toughness_per_charge", { toughness_regen_per_second = 0.03, increased_toughness_regen_per_charge = 0.005 }))
    end
    if frame == 100 then kill(F.enemy({}), "melee", true) end
    if frame == 120 then kill(F.enemy({ elite = true }), "ranged", false) end
    if frame == 140 then
        CLASS.AttackReportManager.add_attack_result({}, { name = "cryptic_discharge_explosion" }, F.enemy({}), unit, nil, nil, false, 5, "damaged", "explosion", 1, false)
    end
    if frame == 160 then toughness.damage = 40 end
    if frame > 160 and frame <= 170 then heal(2) end
    if frame == 180 then
        local inst = F.buff_instance("weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire", { toughness_fixed_percentage = 0.01 }, { override = { toughness_fixed_percentage = 0.02 }, visual = 3 })
        P.buff:add(inst, 7)
        CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 7, W.t, false)
    end
    if frame == 200 then
        CLASS.ActionCrypticDischarge.start({ _player_unit = unit, _talent_extension = P.talent, _buff_extension = P.buff, _ability_cost_at_start = 2, _ability_extension = unit.ext.ability_system }, {}, W.t)
    end
    if frame == 220 then
        cryptic_buffs.stance = P.buff:add(F.buff_instance("cryptic_precision_stance_one_charge", { toughness_regen_per_second = 0.1 }))
    end
    if frame == 280 then P.buff:remove(cryptic_buffs.stance) end
    if frame == 300 then toughness.max = 150 end
    if frame == 301 then toughness.damage = 30 end
    if frame > 301 and frame <= 316 then heal(2) end
    if frame == 350 then
        cryptic_buffs.temp = P.buff:add(F.buff_instance("cryptic_elite_kills_toughness", { toughness_regen_per_second = 0.05 }, { proc_active = true }))
    end
    if frame == 390 then P.buff:remove(cryptic_buffs.temp) end
    if frame == 400 then
        toughness.damage = 3
        kill(F.enemy({}), "melee", true)
        heal(3)
    end
    if frame == 420 then P.coherency.units = { [unit] = true } end
    if frame == 430 then kill(F.enemy({ special = true }), "melee", false) end
    if frame == 450 then P.coherency.units = { [unit] = true, [P.ally1] = true, [P.ally2] = true } end
    if frame == 500 then P.buff.sb.toughness_replenish_modifier = 1.2 end
    if frame == 520 then kill(F.enemy({}), "melee", true) end
end

local function veteran_events(frame)
    if frame <= 60 then heal(1) end
    if frame == 70 then kill(F.enemy({}), "melee", false) end
    if frame == 80 then kill(F.enemy({ elite = true }), "ranged", true) end
    if frame == 100 then
        CLASS.ActionVeteranCombatAbility.start({ _player_unit = unit, _ability_template_tweak_data = { class_tag = "squad_leader" }, _inventory_component = { wielded_slot = "slot_primary" } }, {}, W.t)
    end
    if frame == 130 then
        CLASS.ActionVeteranCombatAbility.start({ _player_unit = unit, _ability_template_tweak_data = { class_tag = "ranger", wield_secondary_slot = true }, _inventory_component = { wielded_slot = "slot_secondary" } }, {}, W.t)
    end
    if frame == 150 then
        CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, unit, F.enemy({}), nil, nil, false, 5, "damaged", "melee", 1, false)
    end
    if frame == 200 then
        P.components.talent_resource.current_resource = 3
        kill(F.enemy({}), "melee", false)

        -- Older versions of the mod follow the unwield action, newer ones the event of the draw.
        if CLASS.ActionUnwield.start then
            CLASS.ActionUnwield.start({ _player_unit = unit, _action_unwield_component = { slot_to_wield = "slot_secondary" }, _visual_loadout_extension = { weapon_template_from_slot = function () return { keywords = { "ranged" } } end } }, {}, W.t)
        end

        CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, "on_wield", { previously_wielded_slot = "slot_primary", new_wielded_slot = "slot_secondary" })
        CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, "on_wield_ranged", { previously_wielded_slot = "slot_primary" })
        P.components.inventory.wielded_slot = "slot_secondary"
    end
    if frame == 250 then toughness.damage = 50 end
    if frame > 250 and frame <= 270 then heal(2) end
    if frame == 300 then toughness.max = 170 end
    if frame == 350 then
        local inst = F.buff_instance("weapon_trait_bespoke_bolter_p1_toughness_on_elite_kills", { toughness_fixed_percentage = 0.1 })
        P.buff:add(inst, 9)
        CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 9, W.t, false)
    end
    if frame == 400 then
        toughness.damage = 4
        kill(F.enemy({}), "melee", false)
        heal(4)
    end
    if frame == 450 then P.coherency.units = { [unit] = true } end
    if frame == 470 then kill(F.enemy({ elite = true }), "melee", false) end
    if frame == 500 then P.coherency.units = { [unit] = true, [P.ally1] = true, [P.ally2] = true } end
    if frame == 520 then P.buff.sb.toughness_replenish_modifier = 1.25 end
    if frame == 540 then kill(F.enemy({}), "ranged", true) end
end

local events = archetype == "cryptic" and cryptic_events or veteran_events
local fmt = string.format

for frame = 1, 600 do
    W.t = W.t + dt
    events(frame)
    hud:update(dt, W.t)

    local e = hud._estimator
    local meter = hud._widgets_by_name.meter
    local summary = hud._widgets_by_name.summary.content
    local entry = mod._snapshot.get("acc_local")

    print(fmt("%d g=%.6f r=%.6f o=%.6f s=%.6f st=%.6f sa=%.6f eff=%.6f | rate=%.6f fill=%.6f peak=%.6f state=%s tier=%s al=%s am=%s | vis=%s gv=%s st=%s ctx=%s | sum=%s/%s/%s/%s/%s | snap=%s",
        frame, Stats.generated, Stats.replenished, Stats.overflowed, Stats.shared, Stats.shared_total, Stats.shareable, Stats.efficiency(),
        e.display_rate or 0, e.fill_fraction or 0, e.peak_fraction or 0, tostring(e.state), tostring(e.tier), tostring(e.allies), tostring(e.allies_missing),
        tostring(meter.content.visible), tostring(meter.content.gauge_value), tostring(meter.content.state_text), tostring(meter.content.context_text),
        tostring(summary.sum_value_1), tostring(summary.sum_value_2), tostring(summary.sum_value_3), tostring(summary.sum_value_4), tostring(summary.sum_value_5),
        entry and fmt("%d/%d/%d/%d/%d/%d", entry.generated, entry.replenished, entry.overflowed, entry.shared, entry.shared_display, entry.efficiency) or "nil"))
end

mod._snapshot.flush()

io.stderr:write("warnings=" .. #W.warnings .. "\n")
for i = 1, #W.warnings do io.stderr:write("  " .. W.warnings[i] .. "\n") end
