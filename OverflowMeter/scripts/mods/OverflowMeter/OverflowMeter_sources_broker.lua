--- Hive Scum source model: restore amounts, talent names and blessings for the mission statistics.
-- The Hive Scum is `broker` internally and has no Toughness-sharing talent, so this model only feeds the
-- generic mission statistics (Generated, Replenished, Overflowed); the live meter stays hidden. Below full
-- the HUD element measures every replenish from the Toughness bar itself, so this module serves the part
-- the bar cannot show: what is clamped at the cap or lands at full.
--
-- Every restore of the Hive Scum's talents runs on the server only, and nearly all give no reason. This
-- module holds their amounts and names; `OverflowMeter_pulses_broker.lua` reconstructs them on the client.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._sources_broker` (and as `broker` in
-- `mod._sources_by_archetype`).
-- module: OverflowMeter_sources_broker
-- author: LucLeto
local DamageSettings = require("scripts/settings/damage/damage_settings")
local ArchetypeToughnessTemplates = require("scripts/settings/toughness/archetype_toughness_templates")
local SpecialRulesSettings = require("scripts/settings/ability/special_rules_settings")
local TalentSettings = require("scripts/settings/talent/talent_settings")

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

local special_rules = SpecialRulesSettings.special_rules or {}
local broker_settings = TalentSettings.broker or {}
--- The Cartel Special's own talent tree (the stimm lab).
local stimm_settings = TalentSettings.broker_stimm or {}

--- Returns one group of the game's talent settings, or an empty table when it is missing.
-- tab: settings settings table
-- string: name group name
-- treturn: tab
local function _group(settings, name)
    return settings[name] or {}
end

--- Buff templates of the talents: Voice of Tertium, Precision Violence, Toxic Renewal, Burst of Energy and
-- Vulture's Mark, whose marks are a buff of their own that also restores.
local CLOSE_KILL_BUFF_NAME = "broker_passive_restore_toughness_on_close_ranged_kill"
local MELEE_HIT_BUFF_NAME = "broker_passive_restore_toughness_on_weakspot_kill"
local TOXIN_BUFF_NAME = "broker_passive_replenish_toughness_while_toxined_enemies_in_proximity"
local BROKEN_BUFF_NAME = "broker_passive_stun_immunity_on_toughness_broken"
local MARK_TALENT_BUFF_NAME = "broker_keystone_vultures_mark_on_kill"
local MARK_BUFF_NAME = "vultures_mark"

--- Adrenaline Frenzy, which restores with Adrenaline Unbound, and Chemical Dependency, which restores with
-- Chem Fortified. Both talents only set a special rule.
local FRENZY_BUFF_NAME = "broker_keystone_adrenaline_junkie_proc"
local FRENZY_RULE = special_rules.broker_keystone_adrenaline_junkie_restore_toughness or "broker_keystone_adrenaline_junkie_restore_toughness"
local SYRINGE_BUFF_NAME = "broker_keystone_chemical_dependency"
local SYRINGE_RULE = special_rules.broker_keystone_chemical_dependency_sub_2_toughness or "broker_keystone_chemical_dependency_sub_2_toughness"

--- The Cartel Special injected and dispersed by Stimm Supply, and the buffs these two add for Barrage (one
-- for each tier) and Regain.
local INJECTION_BUFF_NAME = "syringe_broker_buff"
local FIELD_BUFF_NAME = "syringe_broker_buff_stimm_field"
local BARRAGE_BUFF_NAME = "broker_syringe_toughness_restore"
local REGAIN_BUFF_NAME = "broker_syringe_toughness_over_time"

--- Fast Acting Stimms, which shortens how long Stimm Supply lies on the ground.
local FIELD_LINGER_RULE = special_rules.broker_stimm_field_linger or "broker_stimm_field_linger"

--- Talent tuning read from the game's settings; every value falls back to its 1.14 number.
local toughness_template = ArchetypeToughnessTemplates.broker
local recovery_percentages = toughness_template and toughness_template.recovery_percentages
local melee_kill_base_fraction = recovery_percentages and recovery_percentages.melee_kill or 0.05

local close_kill_settings = _group(broker_settings, CLOSE_KILL_BUFF_NAME)
local melee_hit_settings = _group(broker_settings, MELEE_HIT_BUFF_NAME)
local toxin_settings = _group(broker_settings, TOXIN_BUFF_NAME)
local mark_settings = _group(broker_settings, MARK_TALENT_BUFF_NAME)
local field_settings = _group(_group(broker_settings, "combat_ability"), "stimm_field")

--- Returns the settings of one of the Cartel Special's talents.
-- string: talent_name talent name
-- treturn: tab what the talent adds to the Cartel Special
local function _stimm_talent(talent_name)
    return _group(_group(stimm_settings, talent_name), "buff_data")
end

--- Returns what a talent of the Cartel Special adds to the replenish modifier while the stimm acts.
-- string: talent_name talent name
-- number: default 1.14 value
-- treturn: number
local function _stimm_bonus(talent_name, default)
    return _group(_stimm_talent(talent_name), "stat_buffs").toughness_replenish_modifier or default
end

local BARRAGE_TALENT_NAME = "broker_stimm_durability_1"
local REGAIN_TALENT_NAME = "broker_stimm_durability_5b"
local barrage_fraction = _group(_stimm_talent(BARRAGE_TALENT_NAME), "buff_params").toughness_amount or 0.0625
local regain_fraction = _group(_stimm_talent(REGAIN_TALENT_NAME), "buff_params").toughness_amount or 0.05

--- The Cartel Special's talents that raise the replenish modifier: the four tiers of Barrage, and Tank.
local STIMM_BONUSES = {
    {
        talent_name = BARRAGE_TALENT_NAME,
        bonus = _stimm_bonus(BARRAGE_TALENT_NAME, 0.05)
    },
    {
        talent_name = "broker_stimm_durability_2",
        bonus = _stimm_bonus("broker_stimm_durability_2", 0.05)
    },
    {
        talent_name = "broker_stimm_durability_3",
        bonus = _stimm_bonus("broker_stimm_durability_3", 0.05)
    },
    {
        talent_name = "broker_stimm_durability_4",
        bonus = _stimm_bonus("broker_stimm_durability_4", 0.05)
    },
    {
        talent_name = "broker_stimm_durability_5a",
        bonus = _stimm_bonus("broker_stimm_durability_5a", 0.3)
    }
}

--- Weapon blessings that restore Toughness on the weapons a Hive Scum can equip, all of them ranged. The
-- Needle Pistol's Reassuringly Accurate is not among them: the game has no buff for it.
local WEAPON_TOUGHNESS_PROC_TEMPLATES = {
    -- Continuous fire
    weapon_trait_bespoke_autogun_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_dual_autopistols_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_continuous_fire = true,
    -- Elite / close-range kills
    weapon_trait_bespoke_boltpistol_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_needlepistol_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_elite_kills = true,
    weapon_trait_bespoke_stubrevolver_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_dual_stubpistols_p1_toughness_on_close_range_kills = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_close_range_kills = true
}

--- Continuous-fire blessings (Inspiring Barrage), whose restore grows with the fire step.
local CONTINUOUS_FIRE_TEMPLATES = {
    weapon_trait_bespoke_autogun_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_dual_autopistols_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_continuous_fire = true
}

--- The buff templates whose restores give no reason, for the TEMPORARY solo-play comparison.
local NIL_REASON_TEMPLATES = {
    [CLOSE_KILL_BUFF_NAME] = true,
    [MELEE_HIT_BUFF_NAME] = true,
    [TOXIN_BUFF_NAME] = true,
    [BROKEN_BUFF_NAME] = true,
    [MARK_BUFF_NAME] = true,
    [FRENZY_BUFF_NAME] = true,
    [SYRINGE_BUFF_NAME] = true
}

-- ----------------------------------------------------------------------------
-- Interface
-- ----------------------------------------------------------------------------

--- The Hive Scum source model.
-- `share_fraction` is 0 because the Hive Scum has no sharing talent; the estimator mode, the empty adapter
-- list and `available_max_fraction` only keep the interface uniform with the sharing archetypes. The
-- remaining fields are inputs for `OverflowMeter_pulses_broker.lua`. The second between two ticks of
-- Adrenaline Unbound is hard-coded, because the game hard-codes it as well.
return {
    continuous_when_full = false,
    has_inactive_state = false,

    share_fraction = 0,
    adapters = {},

    available_max_fraction = function (ctx)
        return 0
    end,

    weapon_toughness_proc_templates = WEAPON_TOUGHNESS_PROC_TEMPLATES,
    multiple_hits_templates = {},
    continuous_fire_templates = CONTINUOUS_FIRE_TEMPLATES,
    nil_reason_templates = NIL_REASON_TEMPLATES,

    melee_kill_base_fraction = melee_kill_base_fraction,

    close_kill_buff_name = CLOSE_KILL_BUFF_NAME,
    close_kill_fraction = close_kill_settings.toughness_percentage or 0.08,
    close_kill_elite_fraction = close_kill_settings.toughness_elites or 0.15,
    close_range_squared = DamageSettings.ranged_close_squared or 156.25,

    melee_hit_buff_name = MELEE_HIT_BUFF_NAME,
    melee_hit_fraction = melee_hit_settings.default or 0.04,
    melee_hit_weakspot_fraction = melee_hit_settings.weakspot or 0.08,
    melee_hit_critical_weakspot_fraction = melee_hit_settings.critical or 0.12,

    toxin_buff_name = TOXIN_BUFF_NAME,
    toxin_fraction_per_enemy = toxin_settings.toughness_amount or 0.01,
    toxin_max_enemies = toxin_settings.max_enemies or 10,

    broken_buff_name = BROKEN_BUFF_NAME,
    broken_fraction = _group(broker_settings, BROKEN_BUFF_NAME).toughness or 0.5,

    mark_talent_buff_name = MARK_TALENT_BUFF_NAME,
    mark_buff_name = MARK_BUFF_NAME,
    mark_kill_fraction = mark_settings.toughness_percent or 0.15,
    marks_needed = mark_settings.max_stacks or 3,

    frenzy_rule = FRENZY_RULE,
    frenzy_buff_name = FRENZY_BUFF_NAME,
    frenzy_tick_fraction = _group(broker_settings, "broker_keystone_adrenaline_junkie").sub_5_toughness_per_tick or 0.05,
    frenzy_tick_interval = 1,

    syringe_rule = SYRINGE_RULE,
    syringe_buff_name = SYRINGE_BUFF_NAME,
    syringe_fraction = _group(broker_settings, SYRINGE_BUFF_NAME).sub_2_toughness_grant or 0.5,

    injection_buff_name = INJECTION_BUFF_NAME,
    field_buff_name = FIELD_BUFF_NAME,
    field_life_time = field_settings.life_time or 20,
    field_linger_rule = FIELD_LINGER_RULE,
    field_linger_life_time = field_settings.sub_1_life_time or 5,

    barrage_buff_name = BARRAGE_BUFF_NAME,
    barrage_talent_name = BARRAGE_TALENT_NAME,
    barrage_fraction = barrage_fraction,
    regain_buff_name = REGAIN_BUFF_NAME,
    regain_fraction = regain_fraction,
    stimm_bonuses = STIMM_BONUSES
}
