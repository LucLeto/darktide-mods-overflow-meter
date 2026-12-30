--- Sister Novitiate source model: Shared Boon's settings, restore amounts, talent names and blessings.
-- The Sister Novitiate is `dauntless` internally. Shared Boon
-- (`dauntless_passive_toughness_sharing`) gives every ally in Coherency 25 % of what each of her
-- replenishes asks for, at any Toughness, like the Veteran's Born Leader. So this model selects the
-- same estimator mode: below full the bar's gain is what is shared, at full the modelled regeneration
-- takes over, and single restores add what the bar could not take. The +15 % Toughness Replenishment
-- of the same talent is an ordinary stat buff and arrives with the others.
--
-- Nearly every restore of her talents runs on the server only. This module holds their amounts and
-- names; `OverflowMeter_pulses_dauntless.lua` reconstructs them on the client.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._sources_dauntless` (and as
-- `dauntless` in `mod._sources_by_archetype`).
-- module: OverflowMeter_sources_dauntless
-- author: LucLeto
local ArchetypeToughnessTemplates = require("scripts/settings/toughness/archetype_toughness_templates")
local SpecialRulesSettings = require("scripts/settings/ability/special_rules_settings")
local TalentSettings = require("scripts/settings/talent/talent_settings")

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

local special_rules = SpecialRulesSettings.special_rules or {}
local dauntless_settings = TalentSettings.dauntless or {}
local ability_settings = dauntless_settings.abilities or {}
local keystone_settings = dauntless_settings.keystones or {}

--- Returns one group of the game's talent settings, or an empty table when it is missing.
-- tab: settings settings table
-- string: name group name
-- treturn: tab
local function _group(settings, name)
    return settings[name] or {}
end

--- Talent tuning read from the game's settings; every value falls back to its 1.14 number.
local share_fraction = _group(dauntless_settings, "dauntless_passive_toughness_sharing").shared_percent or 0.25

local toughness_template = ArchetypeToughnessTemplates.dauntless
local recovery_percentages = toughness_template and toughness_template.recovery_percentages
local melee_kill_base_fraction = recovery_percentages and recovery_percentages.melee_kill or 0.05

local weakspot_kill_fraction = _group(dauntless_settings, "dauntless_passive_weakspot_toughness").toughness_replenish_percent or 0.05
local block_fraction = _group(dauntless_settings, "dauntless_passive_stacking_block_cost_reduction").toughness_replenish_percent_on_block or 0.05

local hit_settings = _group(dauntless_settings, "dauntless_passive_toughness_on_hit")
local hit_first_fraction = hit_settings.toughness_percent_to_restore or 0.04
local hit_fraction_lost = hit_settings.toughness_percent_lost_per_extra_target or 0.01

local burning_kill_fraction = _group(_group(keystone_settings, "radiance"), "stamina_toughness_on_kill").toughness_regen_owner or 0.05

local chastise_settings = _group(_group(keystone_settings, "auto_chastise"), "toughness")
local chastise_kill_fraction = chastise_settings.toughness_percent_per_kill or 0.05
local chastise_needed_stacks = chastise_settings.target_stack_count or 8

local whip_settings = _group(ability_settings, "whip_replenish_toughness")
local whip_hit_fraction = whip_settings.toughness_percent_per_hit or 0.05
local whip_max_fraction = whip_settings.max_toughness_percent or 0.25

local ranged_kill_settings = _group(dauntless_settings, "dauntless_passive_ranged_kills_restore_toughness_over_time")
local ranged_kill_rate = (ranged_kill_settings.percent_toughness_regen_over_time or 0.15) / (ranged_kill_settings.active_duration or 3)

local dodge_settings = _group(dauntless_settings, "dauntless_passive_dodge_toughness")
local dodge_rate = (dodge_settings.percent_toughness_regen_over_time or 0.1) / (dodge_settings.active_duration or 3)

local damage_taken_settings = _group(dauntless_settings, "dauntless_passive_sanctification_toughness_damage_taken")
local damage_taken_rate = (damage_taken_settings.percent_toughness_regen_over_time or 0.15) / (damage_taken_settings.duration or 5)

local faith_spent_settings = _group(dauntless_settings, "dauntless_passive_toughness_and_tdr")
local faith_spent_rate = (faith_spent_settings.toughness_regen_on_proc or 0.15) / (faith_spent_settings.toughness_regen_duration or 5)

local stamina_settings = _group(dauntless_settings, "dauntless_passive_spent_stamina_replenish_toughness")
local stamina_rate = (stamina_settings.toughness or 0.1) / (stamina_settings.duration or 3)

local coherency_settings = _group(dauntless_settings, "dauntless_passive_toughness_share")
local coherency_rate_per_ally = (coherency_settings.toughness or 0.01) / (coherency_settings.interval or 1)

local sanctified_settings = _group(dauntless_settings, "dauntless_passive_sanctification_toughness")
local sanctified_rate_per_enemy = sanctified_settings.toughness_per_enemy or 0.015
local sanctified_max_rate = sanctified_settings.max_toughness or 0.075
local sanctified_range = sanctified_settings.range or 12.5

--- Allies a full team can bring into Coherency, for the gauge's ceiling.
local MAX_ALLIES = 3

--- Buff templates of the talents; the build has the talent when its buff has a tier or is on the unit.
local WEAKSPOT_KILL_BUFF_NAME = "dauntless_passive_weakspot_toughness"
local HIT_BUFF_NAME = "dauntless_passive_toughness_on_hit"
local BURNING_KILL_BUFF_NAME = "dauntless_keystone_radiance_stamina_toughness_on_kill"
local BLOCK_BUFF_NAME = "dauntless_passive_stacking_block_cost_reduction"
local STAMINA_BUFF_NAME = "dauntless_passive_spent_stamina_replenish_toughness"
local STAMINA_REGEN_BUFF_NAME = "dauntless_passive_spent_stamina_replenish_toughness_buff"
local COHERENCY_BUFF_NAME = "dauntless_passive_toughness_share"
local SANCTIFIED_BUFF_NAME = "dauntless_passive_sanctification_toughness"

--- Talents that regenerate Toughness while their proc is active, which the server reports to the
-- client: Emboldened by Persecution (ranged kill), Unburdened (successful dodge), Sanctified
-- Retribution (damage taken) and Hardened Warrior (10 or more Faith spent at once).
local PROC_REGENERATIONS = {
    {
        buff_name = "dauntless_passive_ranged_kills_restore_toughness_over_time",
        rate = ranged_kill_rate
    },
    {
        buff_name = "dauntless_passive_dodge_toughness",
        rate = dodge_rate
    },
    {
        buff_name = "dauntless_passive_sanctification_toughness_damage_taken",
        rate = damage_taken_rate
    },
    {
        buff_name = "dauntless_passive_toughness_and_tdr",
        rate = faith_spent_rate
    }
}

--- Special rules of the keystone and ability talents without a buff of their own.
local CHASTISE_RULE = special_rules.dauntless_keystone_auto_chastise_restores_toughness_on_kill or "dauntless_keystone_auto_chastise_restores_toughness_on_kill"
local WHIP_RULE = special_rules.dauntless_ability_whip_replenish_toughness or "dauntless_ability_whip_replenish_toughness"

--- Weapon blessings that restore Toughness on the weapons she can equip, grouped by trigger. Slow and
-- Steady (`CHARGE_TIME_TEMPLATE`) is not among them: its buff activates on much more than the hit that
-- restores, so the pulse module follows it from the wind-ups and sweeps.
local WEAPON_TOUGHNESS_PROC_TEMPLATES = {
    -- Continuous fire
    weapon_trait_bespoke_autogun_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_flamer_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_flamer_pistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_continuous_fire = true,
    -- Elite / close-range kills
    weapon_trait_bespoke_crossbow_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_meltagun_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_elite_kills = true,
    weapon_trait_bespoke_stubrevolver_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_crossbow_p1_toughness_on_close_range_kills = true,
    weapon_trait_bespoke_meltagun_p1_toughness_on_close_range_kills = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_close_range_kills = true,
    -- Multiple hits / chained hits
    weapon_trait_bespoke_chainsword_2h_p1_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_chainsword_2h_p2_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_maul_2h_p1_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_combatsword_shield_p1_toughness_recovery_on_chained_attacks = true
}

--- Multi-hit blessings (Momentum), whose restore the Toughness stat buffs scale.
local MULTIPLE_HITS_TEMPLATES = {
    weapon_trait_bespoke_chainsword_2h_p1_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_chainsword_2h_p2_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_maul_2h_p1_toughness_recovery_on_multiple_hits = true
}

--- Continuous-fire blessings (Inspiring Barrage), whose restore grows with the fire step.
local CONTINUOUS_FIRE_TEMPLATES = {
    weapon_trait_bespoke_autogun_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_flamer_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_flamer_pistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_continuous_fire = true
}

--- Slow and Steady: the first enemy a wound-up melee attack hits restores the tier's percentage times
-- the wind-up steps, at most 3.
local CHARGE_TIME_TEMPLATE = "weapon_trait_bespoke_maul_2h_p1_toughness_on_hit_based_on_charge_time"

-- ----------------------------------------------------------------------------
-- Ceiling
-- ----------------------------------------------------------------------------

--- Every regeneration source with the buff of its talent and its highest rate, for the ceiling.
local REGENERATIONS = {
    {
        buff_name = STAMINA_BUFF_NAME,
        rate = stamina_rate
    },
    {
        buff_name = COHERENCY_BUFF_NAME,
        rate = coherency_rate_per_ally * MAX_ALLIES
    },
    {
        buff_name = SANCTIFIED_BUFF_NAME,
        rate = sanctified_max_rate
    }
}

for i = 1, #PROC_REGENERATIONS do
    REGENERATIONS[#REGENERATIONS + 1] = PROC_REGENERATIONS[i]
end

--- Sums the highest rates of the regeneration talents the build has.
-- tab: ctx sample context with the `talent_extension`
-- treturn: number fraction of maximum Toughness per second
local function _available_max_fraction(ctx)
    local talent_extension = ctx.talent_extension

    if not talent_extension or not talent_extension.buff_template_tier then
        return 0
    end

    local total = 0

    for i = 1, #REGENERATIONS do
        local regeneration = REGENERATIONS[i]
        local tier = talent_extension:buff_template_tier(regeneration.buff_name)

        if tier ~= nil and tier ~= 0 then
            total = total + regeneration.rate
        end
    end

    return total
end

-- ----------------------------------------------------------------------------
-- Interface
-- ----------------------------------------------------------------------------

--- The Sister Novitiate source model.
-- `continuous_when_full` and `has_inactive_state` select Born Leader's estimator mode,
-- `share_fraction` is the 25 % Shared Boon offers each ally and `available_max_fraction(ctx)` returns
-- the nominal ceiling. The remaining fields are inputs for `OverflowMeter_pulses_dauntless.lua`.
return {
    continuous_when_full = false,
    has_inactive_state = false,

    share_fraction = share_fraction,
    adapters = {},

    available_max_fraction = _available_max_fraction,

    weapon_toughness_proc_templates = WEAPON_TOUGHNESS_PROC_TEMPLATES,
    multiple_hits_templates = MULTIPLE_HITS_TEMPLATES,
    continuous_fire_templates = CONTINUOUS_FIRE_TEMPLATES,
    charge_time_template = CHARGE_TIME_TEMPLATE,
    max_charge_steps = 3,

    melee_kill_base_fraction = melee_kill_base_fraction,

    weakspot_kill_buff_name = WEAKSPOT_KILL_BUFF_NAME,
    weakspot_kill_fraction = weakspot_kill_fraction,

    hit_buff_name = HIT_BUFF_NAME,
    hit_first_fraction = hit_first_fraction,
    hit_fraction_lost = hit_fraction_lost,

    burning_kill_buff_name = BURNING_KILL_BUFF_NAME,
    burning_kill_fraction = burning_kill_fraction,
    burning_buff_names = {
        "holy",
        "flamer_assault"
    },

    chastise_rule = CHASTISE_RULE,
    chastise_stack_buff_name = "dauntless_keystone_auto_chastise_stack",
    chastise_kill_fraction = chastise_kill_fraction,
    chastise_needed_stacks = chastise_needed_stacks,

    block_buff_name = BLOCK_BUFF_NAME,
    block_fraction = block_fraction,

    whip_rule = WHIP_RULE,
    whip_damage_profile_names = {
        dauntless_whip = true,
        dauntless_whip_flay = true
    },
    whip_hit_fraction = whip_hit_fraction,
    whip_max_fraction = whip_max_fraction,

    proc_regenerations = PROC_REGENERATIONS,

    stamina_regen_buff_name = STAMINA_REGEN_BUFF_NAME,
    stamina_rate = stamina_rate,

    coherency_buff_name = COHERENCY_BUFF_NAME,
    coherency_rate_per_ally = coherency_rate_per_ally,

    sanctified_buff_name = SANCTIFIED_BUFF_NAME,
    sanctified_rate_per_enemy = sanctified_rate_per_enemy,
    sanctified_max_rate = sanctified_max_rate,
    sanctified_range = sanctified_range
}
