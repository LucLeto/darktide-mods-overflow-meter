--- Arbitrator source model: restore amounts, talent and buff names, and blessings for the mission
-- statistics.
-- The Arbitrator is `adamant` internally. No talent in the live tree shares Toughness, so this model only
-- feeds the generic mission statistics (Generated, Replenished, Overflowed) and the live meter stays
-- hidden. The node that would share (`adamant_terminus_warrant_melee`) exists in the game's code but not in
-- the tree. It carries the same display name as Terminal Decree, so talents are told apart by their special
-- rules and buffs, never by name.
--
-- Below full the HUD element measures every replenish from the Toughness bar itself. This module holds what
-- `OverflowMeter_pulses_adamant.lua` needs to reconstruct the rest: the amounts, the buffs and special rules
-- behind them, and the game's replenish reasons.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._sources_adamant` (and as `adamant` in
-- `mod._sources_by_archetype`).
-- module: OverflowMeter_sources_adamant
-- author: LucLeto
local ArchetypeToughnessTemplates = require("scripts/settings/toughness/archetype_toughness_templates")
local DamageSettings = require("scripts/settings/damage/damage_settings")
local SpecialRulesSettings = require("scripts/settings/ability/special_rules_settings")
local TalentSettings = require("scripts/settings/talent/talent_settings")

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

local special_rules = SpecialRulesSettings.special_rules or {}
local adamant_settings = TalentSettings.adamant or {}

--- Returns one group of the game's talent settings, or an empty table when it is missing.
-- tab: settings settings table
-- string: name group name
-- treturn: tab
local function _group(settings, name)
    return settings[name] or {}
end

--- Talent tuning read from the game's settings; every value falls back to its 1.14 number.
local toughness_template = ArchetypeToughnessTemplates.adamant
local recovery_percentages = toughness_template and toughness_template.recovery_percentages
local melee_kill_base_fraction = recovery_percentages and recovery_percentages.melee_kill or 0.05

local charge_settings = _group(_group(adamant_settings, "combat_ability"), "charge")
local charge_hit_fraction = charge_settings.toughness or 0.2
local charge_max_fraction = charge_settings.toughness_max or 1

local drone_settings = _group(_group(adamant_settings, "blitz_ability"), "drone")
local drone_rate = drone_settings.toughness or 0.05
local drone_improved_rate = drone_settings.toughness_improved or 0.075

local execution_order_fraction = _group(adamant_settings, "execution_order").toughness or 0.15

local terminus_settings = _group(adamant_settings, "terminus_warrant")
local terminal_decree_fraction_per_stack = terminus_settings.toughness_replenish or 0.01
local terminal_decree_max_stacks = terminus_settings.max_stacks or 20

local forceful_settings = _group(adamant_settings, "forceful")
local forceful_rate_per_stack = forceful_settings.toughness or 0.005
local forceful_max_stacks = forceful_settings.stacks or 10

local elite_kill_settings = _group(adamant_settings, "elite_special_kills_replenish_toughness")
local elite_kill_fraction = elite_kill_settings.instant_toughness or 0.1
local elite_kill_rate = elite_kill_settings.toughness or 0.025

local close_kill_fraction = _group(adamant_settings, "close_kills_restore_toughness").toughness or 0.05
local stagger_fraction = _group(adamant_settings, "staggers_replenish_toughness").toughness or 0.075

local shield_plates_settings = _group(adamant_settings, "shield_plates")
local block_rate = (shield_plates_settings.toughness or 0.15) / (shield_plates_settings.duration or 3)
local perfect_block_fraction = shield_plates_settings.perfect_toughness or 0.1
local perfect_block_cooldown = shield_plates_settings.icd or 1

local stamina_settings = _group(adamant_settings, "stamina_spent_replenish_toughness")
local stamina_rate = (stamina_settings.toughness or 0.1) / (stamina_settings.duration or 3)

local companion_rate = _group(adamant_settings, "toughness_regen_near_companion").toughness_percentage_per_second or 0.05

local canine_morale_settings = _group(adamant_settings, "pinning_dog_kills_buff_allies")
local canine_morale_rate = (canine_morale_settings.toughness or 0.1) / (canine_morale_settings.duration or 5)

--- Kills of Target Neutralised that can restore over time at once in the busiest fights, for the highest
-- regeneration rate. The game has no limit.
local MAX_PARALLEL_ELITE_KILLS = 3

--- A regeneration rate no build sustains: both kinds of drone and every regeneration talent at once. The
-- headroom module tells a restore from regeneration by it.
local MAX_REGENERATION_RATE = drone_rate + drone_improved_rate + forceful_rate_per_stack * forceful_max_stacks + elite_kill_rate * MAX_PARALLEL_ELITE_KILLS + block_rate + stamina_rate + companion_rate + canine_morale_rate

--- Buff templates of the talents; the build has the talent when its buff has a tier or is on the unit.
local CHARGE_BUFF_NAME = "adamant_charge_toughness_buff"
local ELITE_KILL_BUFF_NAME = "adamant_elite_special_kills_replenish_toughness"
local CLOSE_KILL_BUFF_NAME = "adamant_close_kills_restore_toughness"
local STAGGER_BUFF_NAME = "adamant_staggers_replenish_toughness"
local SHIELD_PLATES_BUFF_NAME = "adamant_shield_plates"
local COMPANION_BUFF_NAME = "adamant_toughness_regen_near_companion"
local CANINE_MORALE_BUFF_NAME = "adamant_pinning_dog_kills_buff_allies"
local TERMINUS_WARRANT_BUFF_NAME = "adamant_terminus_warrant"

--- Buffs that restore while they run.
local FORCEFUL_STACK_BUFF_NAME = "adamant_forceful_stacks"
local ELITE_KILL_REGEN_BUFF_NAME = "adamant_toughness_on_elite_kill_effect"
local BLOCK_REGEN_BUFF_NAME = "adamant_shield_plates_buff"

--- Special rules of the talents without a buff of their own: Will of the Lex, Terminal Decree and
-- Concussive, with which a melee weakspot hit counts as a stagger.
local FORCEFUL_RULE = special_rules.adamant_forceful_toughness_regen or "adamant_forceful_toughness_regen"
local TERMINAL_DECREE_RULE = special_rules.adamant_terminus_warrant_support_talent or "adamant_terminus_warrant_support_talent"
local CONCUSSIVE_RULE = special_rules.adamant_melee_weakspots_count_as_staggered or "adamant_melee_weakspots_count_as_staggered"

--- Buff templates that restore without a replenish reason, for the TEMPORARY solo-play comparison, which
-- tells them apart by name.
local NIL_REASON_TEMPLATES = {
    [CLOSE_KILL_BUFF_NAME] = true,
    [ELITE_KILL_BUFF_NAME] = true,
    [ELITE_KILL_REGEN_BUFF_NAME] = true,
    [FORCEFUL_STACK_BUFF_NAME] = true,
    [SHIELD_PLATES_BUFF_NAME] = true,
    [BLOCK_REGEN_BUFF_NAME] = true,
    [STAGGER_BUFF_NAME] = true,
    [TERMINUS_WARRANT_BUFF_NAME] = true
}

--- Weapon blessings that restore Toughness on the weapons he can equip, grouped by trigger.
local WEAPON_TOUGHNESS_PROC_TEMPLATES = {
    -- Continuous fire
    weapon_trait_bespoke_autogun_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_bolter_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p4_toughness_on_continuous_fire = true,
    -- Elite / close-range kills
    weapon_trait_bespoke_bolter_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_boltpistol_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_stubrevolver_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_shotpistol_shield_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_shotgun_p4_toughness_on_close_range_kills = true,
    -- Chained hits
    weapon_trait_bespoke_powermaul_p2_toughness_recovery_on_chained_attacks = true,
    weapon_trait_bespoke_powermaul_shield_p1_toughness_recovery_on_chained_attacks = true
}

--- None of his weapons has a multi-hit blessing.
local MULTIPLE_HITS_TEMPLATES = {}

--- Continuous-fire blessings (Inspiring Barrage), whose restore grows with the fire step.
local CONTINUOUS_FIRE_TEMPLATES = {
    weapon_trait_bespoke_autogun_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_bolter_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p4_toughness_on_continuous_fire = true
}

-- ----------------------------------------------------------------------------
-- Interface
-- ----------------------------------------------------------------------------

--- The Arbitrator source model.
-- `share_fraction` is 0 because the class shares nothing; the estimator mode, the empty adapter list and
-- `available_max_fraction` only keep the interface uniform with the sharing archetypes. The remaining
-- fields are inputs for `OverflowMeter_pulses_adamant.lua`. Castigator's Stance asks for the whole bar.
-- The charge's power level is hard-coded, as in the game's lunging state.
return {
    continuous_when_full = false,
    has_inactive_state = false,

    share_fraction = 0,
    adapters = {},

    available_max_fraction = function (ctx)
        return 0
    end,

    weapon_toughness_proc_templates = WEAPON_TOUGHNESS_PROC_TEMPLATES,
    multiple_hits_templates = MULTIPLE_HITS_TEMPLATES,
    continuous_fire_templates = CONTINUOUS_FIRE_TEMPLATES,
    nil_reason_templates = NIL_REASON_TEMPLATES,

    max_regeneration_rate = MAX_REGENERATION_RATE,

    melee_kill_base_fraction = melee_kill_base_fraction,

    stance_buff_name = "adamant_hunt_stance",
    stance_fraction = 1,

    charge_buff_name = CHARGE_BUFF_NAME,
    charge_damage_profile_name = "adamant_charge_impact",
    charge_power_level = 1000,
    charge_hit_fraction = charge_hit_fraction,
    charge_max_fraction = charge_max_fraction,

    drone_buff_name = "adamant_drone_base_buff",
    drone_rate = drone_rate,
    drone_improved_buff_name = "adamant_drone_improved_buff",
    drone_improved_rate = drone_improved_rate,

    execution_order_kill_buff_name = "adamant_execution_order_buff",
    execution_order_fraction = execution_order_fraction,

    terminus_warrant_buff_name = TERMINUS_WARRANT_BUFF_NAME,
    terminal_decree_rule = TERMINAL_DECREE_RULE,
    terminal_decree_melee_buff_name = "adamant_terminus_warrant_melee_stat_buff",
    terminal_decree_melee_stack_buff_name = "adamant_terminus_warrant_melee",
    terminal_decree_ranged_buff_name = "adamant_terminus_warrant_ranged_stat_buff",
    terminal_decree_ranged_stack_buff_name = "adamant_terminus_warrant_ranged",
    terminal_decree_fraction_per_stack = terminal_decree_fraction_per_stack,
    terminal_decree_max_stacks = terminal_decree_max_stacks,

    forceful_rule = FORCEFUL_RULE,
    forceful_stack_buff_name = FORCEFUL_STACK_BUFF_NAME,
    forceful_rate_per_stack = forceful_rate_per_stack,
    forceful_max_stacks = forceful_max_stacks,

    elite_kill_buff_name = ELITE_KILL_BUFF_NAME,
    elite_kill_fraction = elite_kill_fraction,
    elite_kill_regen_buff_name = ELITE_KILL_REGEN_BUFF_NAME,
    elite_kill_rate = elite_kill_rate,

    close_kill_buff_name = CLOSE_KILL_BUFF_NAME,
    close_kill_fraction = close_kill_fraction,
    close_range_squared = DamageSettings.ranged_close_squared or 156.25,

    stagger_buff_name = STAGGER_BUFF_NAME,
    stagger_fraction = stagger_fraction,
    concussive_rule = CONCUSSIVE_RULE,

    shield_plates_buff_name = SHIELD_PLATES_BUFF_NAME,
    block_regen_buff_name = BLOCK_REGEN_BUFF_NAME,
    block_rate = block_rate,
    perfect_block_sound_event = "wwise/events/weapon/play_indicator_perfect_block",
    perfect_block_fraction = perfect_block_fraction,
    perfect_block_cooldown = perfect_block_cooldown,

    companion_buff_name = COMPANION_BUFF_NAME,
    companion_rate = companion_rate,

    canine_morale_buff_name = CANINE_MORALE_BUFF_NAME
}
