--- Ogryn source model: restore fractions, talent names and blessings for the mission statistics.
-- The Ogryn has no Toughness-sharing talent, so this model only feeds the generic mission statistics
-- (Generated, Replenished, Overflowed); the live meter stays hidden. Below full the HUD element measures
-- every replenish from the Toughness bar itself, so this module serves the part the bar cannot show: what is
-- clamped at the cap or lands at full.
--
-- Nearly every restore of his talents runs on the server only. This module holds their amounts and names;
-- `OverflowMeter_pulses_ogryn.lua` reconstructs them on every machine.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._sources_ogryn` (and as
-- `ogryn` in `mod._sources_by_archetype`).
-- module: OverflowMeter_sources_ogryn
-- author: LucLeto
local ArchetypeToughnessTemplates = require("scripts/settings/toughness/archetype_toughness_templates")
local DamageSettings = require("scripts/settings/damage/damage_settings")
local SpecialRulesSettings = require("scripts/settings/ability/special_rules_settings")
local TalentSettings = require("scripts/settings/talent/talent_settings")

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

local special_rules = SpecialRulesSettings.special_rules or {}
local damage_types = DamageSettings.damage_types or {}
local shared_settings = TalentSettings.ogryn_shared or {}
local gunlugger_settings = TalentSettings.ogryn_1 or {}
local bonebreaker_settings = TalentSettings.ogryn_2 or {}

--- Returns one group of the game's talent settings, or an empty table when it is missing.
-- tab: settings settings table
-- string: name group name
-- treturn: tab
local function _group(settings, name)
    return settings[name] or {}
end

--- Talent tuning read from the game's settings; every value falls back to its 1.14 number.
local toughness_template = ArchetypeToughnessTemplates.ogryn
local recovery_percentages = toughness_template and toughness_template.recovery_percentages
local melee_kill_base_fraction = recovery_percentages and recovery_percentages.melee_kill or 0.05

local single_hit_settings = _group(bonebreaker_settings, "toughness_2")
local single_hit_heavy_fraction = single_hit_settings.toughness or 0.15
local single_hit_light_fraction = single_hit_settings.reduced_toughness or 0.05

local multiple_hits_settings = _group(bonebreaker_settings, "toughness_3")
local multiple_hits_heavy_fraction = multiple_hits_settings.heavy_toughness or 0.15
local multiple_hits_light_fraction = multiple_hits_settings.toughness or 0.05

local charge_hit_fraction = _group(bonebreaker_settings, "combat_ability_3").toughness or 0.1
local brace_rate = _group(gunlugger_settings, "defensive_3").braced_toughness_regen or 0.125
local shout_fraction = _group(shared_settings, "ogryn_taunt_restore_toughness").instant_toughness or 0.1
local outburst_fraction = _group(shared_settings, "ogryn_carapace_explosion").toughness or 0.5

--- Buff templates of the talents; the build has the talent when its buff has a tier or is on the unit.
local SINGLE_HIT_BUFF_NAME = "ogryn_heavy_hits_toughness"
local MULTIPLE_HITS_BUFF_NAME = "ogryn_multiple_enemy_heavy_hits_restore_toughness"
local BRACE_BUFF_NAME = "ogryn_regen_toughness_on_braced"
local CHARGE_BUFF_NAME = "ogryn_bull_rush_hits_replenish_toughness"
local SHOUT_BUFF_NAME = "ogryn_taunt_restore_toughness"

--- Special rule of Bullet Bravado, which has no buff of its own: it adds the restores to the stance.
local STANCE_RULE = special_rules.ogryn_ranged_stance_toughness_regen or "ogryn_ranged_stance_toughness_regen"

--- The buff of Point-Blank Barrage. The client predicts it, so it is there from the first moment on.
local STANCE_BUFF_NAME = "ogryn_ranged_stance"

--- The buff that repeats Loyal Protector's shout twice. The server adds it with every use of the ability.
local REPEAT_SHOUT_BUFF_NAME = "ogryn_repeat_taunt"

--- The buff Pained Outburst starts when Feel No Pain runs low, whose start restores. It lasts 30 s and no
-- second one starts while it runs, so each new one stands for one restore.
local OUTBURST_BUFF_NAME = "ogryn_carapace_armor_explosion_on_zero_stacks_effect"

--- Damage type of the hits a charge deals.
local CHARGE_DAMAGE_TYPE = damage_types.ogryn_lunge or "ogryn_lunge"

--- Weapon blessings that restore Toughness on the weapons he can equip, grouped by trigger. Two more are left
-- out. Slow and Steady (Cruncher, Delver's Pickaxe) activates on much more than the hit that restores, so
-- `OverflowMeter_blessings.lua` follows it by its own list. No Guts, No Glory (Bully Club) speeds up the
-- regeneration in Coherency, which stops at full Toughness.
local WEAPON_TOUGHNESS_PROC_TEMPLATES = {
    -- Inspiring Barrage (continuous fire): both Heavy Stubbers, Ripper Gun, Kickback, Thugshot
    weapon_trait_bespoke_ogryn_heavystubber_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_ogryn_heavystubber_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_ogryn_rippergun_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_ogryn_thumper_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_ogryn_thumper_p3_toughness_on_continuous_fire = true,
    -- Gloryhunter (Elite kills): Grenadier Gauntlet, Heavy Stubber, Rumbler
    weapon_trait_bespoke_ogryn_gauntlet_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_ogryn_heavystubber_p2_toughness_on_elite_kills = true,
    weapon_trait_bespoke_ogryn_thumper_p2_toughness_on_elite_kills = true,
    -- Reassuringly Accurate (critical kills): Grenadier Gauntlet
    weapon_trait_bespoke_ogryn_gauntlet_p1_toughness_on_crit_kills = true,
    -- Born in Blood (close-range kills): Ripper Gun
    weapon_trait_bespoke_ogryn_rippergun_p1_toughness_on_close_range_kills = true,
    -- Momentum (multiple hits): Bully Club, Cleaver
    weapon_trait_bespoke_ogryn_club_p2_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_ogryn_combatblade_p1_toughness_recovery_on_multiple_hits = true,
    -- Confident Strike (chained hits): Latrine Shovel, Bully Club, Cleaver, Delver's Pickaxe, Power Maul,
    -- Battle Maul & Slab Shield
    weapon_trait_bespoke_ogryn_club_p1_toughness_recovery_on_chained_attacks = true,
    weapon_trait_bespoke_ogryn_club_p2_toughness_recovery_on_chained_attacks = true,
    weapon_trait_bespoke_ogryn_combatblade_p1_toughness_recovery_on_chained_attacks = true,
    weapon_trait_bespoke_ogryn_pickaxe_2h_p1_toughness_recovery_on_chained_attacks = true,
    weapon_trait_bespoke_ogryn_powermaul_p1_toughness_recovery_on_chained_attacks = true,
    weapon_trait_bespoke_ogryn_powermaul_slabshield_p1_toughness_recovery_on_chained_attacks = true
}

--- Multi-hit blessings (Momentum), whose restore the Toughness stat buffs scale.
local MULTIPLE_HITS_TEMPLATES = {
    weapon_trait_bespoke_ogryn_club_p2_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_ogryn_combatblade_p1_toughness_recovery_on_multiple_hits = true
}

--- Continuous-fire blessings (Inspiring Barrage), whose restore grows with the fire step.
local CONTINUOUS_FIRE_TEMPLATES = {
    weapon_trait_bespoke_ogryn_heavystubber_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_ogryn_heavystubber_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_ogryn_rippergun_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_ogryn_thumper_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_ogryn_thumper_p3_toughness_on_continuous_fire = true
}

--- TEMPORARY: his buff templates that restore without a reason, for the solo-play comparison.
local NIL_REASON_TEMPLATES = {
    [BRACE_BUFF_NAME] = true
}

-- ----------------------------------------------------------------------------
-- Interface
-- ----------------------------------------------------------------------------

--- The Ogryn source model.
-- `share_fraction` is 0 because the Ogryn has no sharing talent; the estimator mode, the empty adapter list
-- and `available_max_fraction` only keep the interface uniform with the sharing archetypes. The remaining
-- fields are inputs for `OverflowMeter_pulses_ogryn.lua`. Bullet Bravado's two amounts and how long Steady
-- Grip goes on after the last shot are hard-coded, because the game hard-codes them as well.
-- `max_regeneration_rate` is what the bar can gain per second without a single restore. Steady Grip and the
-- regeneration in Coherency, both raised by his talents, can pass the general limit of
-- `OverflowMeter_headroom.lua` (25 %).
return {
    continuous_when_full = false,
    has_inactive_state = false,

    share_fraction = 0,
    adapters = {},

    available_max_fraction = function (ctx)
        return 0
    end,

    max_regeneration_rate = 0.5,

    weapon_toughness_proc_templates = WEAPON_TOUGHNESS_PROC_TEMPLATES,
    multiple_hits_templates = MULTIPLE_HITS_TEMPLATES,
    continuous_fire_templates = CONTINUOUS_FIRE_TEMPLATES,
    nil_reason_templates = NIL_REASON_TEMPLATES,

    melee_kill_base_fraction = melee_kill_base_fraction,

    single_hit_buff_name = SINGLE_HIT_BUFF_NAME,
    single_hit_heavy_fraction = single_hit_heavy_fraction,
    single_hit_light_fraction = single_hit_light_fraction,

    multiple_hits_buff_name = MULTIPLE_HITS_BUFF_NAME,
    multiple_hits_heavy_fraction = multiple_hits_heavy_fraction,
    multiple_hits_light_fraction = multiple_hits_light_fraction,

    brace_buff_name = BRACE_BUFF_NAME,
    brace_rate = brace_rate,
    brace_linger = 0.5,

    charge_buff_name = CHARGE_BUFF_NAME,
    charge_damage_type = CHARGE_DAMAGE_TYPE,
    charge_hit_fraction = charge_hit_fraction,

    shout_buff_name = SHOUT_BUFF_NAME,
    repeat_shout_buff_name = REPEAT_SHOUT_BUFF_NAME,
    shout_fraction = shout_fraction,

    stance_rule = STANCE_RULE,
    stance_buff_name = STANCE_BUFF_NAME,
    stance_shot_fraction = 0.025,
    stance_reload_fraction = 0.15,

    outburst_buff_name = OUTBURST_BUFF_NAME,
    outburst_fraction = outburst_fraction
}
