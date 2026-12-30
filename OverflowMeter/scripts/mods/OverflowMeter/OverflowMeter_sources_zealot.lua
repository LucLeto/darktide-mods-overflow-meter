--- Zealot source model: restore fractions, talent names and blessing procs for the mission statistics.
-- The Zealot has no Toughness-sharing talent, so this model only feeds the generic mission
-- statistics (Generated, Replenished, Overflowed); the live meter stays hidden. Below full the HUD
-- element measures every replenish from the Toughness bar itself, so this module serves the part
-- the bar cannot show: what is clamped at the cap or lands at full. It exports the fractions,
-- buff names, reason strings and timings of every discrete and continuous source
-- `OverflowMeter_pulses_zealot.lua` reconstructs on the client.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._sources_zealot` (and as
-- `zealot` in `mod._sources_by_archetype`).
-- module: OverflowMeter_sources_zealot
-- author: LucLeto
local ArchetypeToughnessTemplates = require("scripts/settings/toughness/archetype_toughness_templates")
local SpecialRulesSettings = require("scripts/settings/ability/special_rules_settings")
local TalentSettings = require("scripts/settings/talent/talent_settings")

-- ----------------------------------------------------------------------------
-- Constants
-- ----------------------------------------------------------------------------

local zealot_settings = TalentSettings.zealot or {}
local zealot_3_settings = TalentSettings.zealot_3 or {}
local special_rules = SpecialRulesSettings.special_rules or {}

--- Talent tuning read from the game's talent and toughness settings.
-- The melee-kill base is the archetype toughness template's; the base talent's +75 %
-- (`zealot_more_toughness_on_melee`) is a melee replenish stat buff and is applied with the other
-- stat buffs. The elite-kill regeneration
-- is `zealot.zealot_elite_kills_empowers`. Chorus of Spiritual Fortitude is
-- `zealot_3.bolstering_prayer` and Fanatic Rage's burst `zealot_3.passive_1`. Every value falls back to
-- its 1.14 number when a settings path is missing.
local zealot_toughness_template = ArchetypeToughnessTemplates.zealot
local zealot_recovery_percentages = zealot_toughness_template and zealot_toughness_template.recovery_percentages
local melee_kill_base_fraction = zealot_recovery_percentages and zealot_recovery_percentages.melee_kill or 0.05

local elite_kills_settings = zealot_settings.zealot_elite_kills_empowers
local elite_kill_regen_total = elite_kills_settings and elite_kills_settings.toughness or 0.15
local elite_kill_regen_duration = elite_kills_settings and elite_kills_settings.duration or 5

local chorus_settings = zealot_3_settings.bolstering_prayer
local chorus_rate = chorus_settings and chorus_settings.team_toughness or 0.25
local chorus_tick_fraction = chorus_settings and chorus_settings.toughness_percentage or 0.2

local shooting_settings = zealot_settings.zealot_toughness_while_shooting
local shooting_regen_rate = shooting_settings and shooting_settings.toughness or 0.1

local fanatic_rage_settings = zealot_3_settings.passive_1
local fanatic_rage_burst_fraction = fanatic_rage_settings and fanatic_rage_settings.toughness_on_max_stacks or 0.5

local ally_target_settings = zealot_settings.zealot_melee_kills_restore_toughness_to_target
local ally_target_kill_fraction = ally_target_settings and ally_target_settings.self_toughness or 0.05

--- Talent buff templates; a buff template tier above 0 means the build has the talent.
local HEAVY_KILL_BUFF_NAME = "zealot_toughness_on_heavy_kills"
local SHOOTING_REGEN_BUFF_NAME = "zealot_toughness_while_shooting"
local ALLY_TARGET_KILL_BUFF_NAME = "zealot_melee_kills_restore_toughness_to_target"

--- Special rule of Stalwart, which has no buff of its own: it adds the restores to Fanatic Rage.
local FANATIC_RAGE_TOUGHNESS_RULE = special_rules.zealot_fanatic_rage_toughness or "zealot_fanatic_rage_toughness"

--- The buff Fanatic Rage gives at maximum stacks. The server adds it right after Stalwart's burst, and gives
-- the burst only while the buff is not up, so each new one stands for one burst.
local FANATIC_RAGE_BUFF_NAME = "zealot_fanatic_rage_buff"

--- The elite-kill regeneration's own buff, which an Elite kill adds or refreshes and the server
-- syncs to the client; its update function restores while it runs.
local ELITE_KILL_REGEN_BUFF_NAME = "zealot_elite_kills_empowers_effect"

--- Talent proc buffs whose activation the server reports to the client (they have a cooldown),
-- mapped to the replenish reason their restore uses. The restored fraction is the template's
-- `toughness_percentage`, scaled by the stat buffs.
local TALENT_TOUGHNESS_PROC_TEMPLATES = {
    zealot_toughness_on_dodge = "zealot_dodge"
}

--- Replenish reasons of the Zealot buffs whose `start_func` or `update_func` also runs on the
-- client: Shroudfield's restore (`zealot_stealth`), the in-melee regeneration
-- (`talent_toughness_3`), Momentum (`zealot_quickness_active`) and Fanatic Rage at maximum
-- stacks (`fanatic_rage`). When hosting, Fanatic Rage's burst makes its call here too. Calls without a
-- reason are never captured, because the weapon blessings, the elite-kill regeneration and The Voice of
-- Terra use none and are counted by other means. Nor are Chorus of Spiritual Fortitude (`zealot_channel`)
-- and Got Your Back (`zealot_melee_kills_restore_toughness_to_target`): a host also sees another Zealot's
-- calls under those reasons, so they are counted from the player's own channel and kills.
local REPLENISH_CAPTURE_REASONS = {
    zealot_stealth = true,
    talent_toughness_3 = true,
    zealot_quickness_active = true,
    fanatic_rage = true
}

local STEALTH_CAPTURE_REASON = "zealot_stealth"

--- Weapon blessing proc buffs that restore a fixed percentage of Toughness, grouped by trigger.
-- A deliberate superset: a template for a weapon the Zealot cannot equip simply never procs.
local WEAPON_TOUGHNESS_PROC_TEMPLATES = {
    -- Continuous fire
    weapon_trait_bespoke_arc_rifle_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autogun_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_dual_autopistols_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_bolter_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_flamer_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p4_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_continuous_fire = true,
    -- Elite / crit / close-range kills
    weapon_trait_bespoke_bolter_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_boltpistol_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_galvanic_rifle_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_phosphor_pistol_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_plasmagun_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_stubrevolver_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_shotpistol_shield_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_needlepistol_p1_toughness_on_elite_kills = true,
    weapon_trait_bespoke_laspistol_p1_toughness_on_crit_kills = true,
    weapon_trait_bespoke_needlepistol_p1_toughness_on_crit_kills = true,
    weapon_trait_bespoke_dual_stubpistols_p1_toughness_on_close_range_kills = true,
    weapon_trait_bespoke_shotgun_p4_toughness_on_close_range_kills = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_close_range_kills = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_elite_kills = true,
    -- Melee specials / chained hits
    weapon_trait_bespoke_chainsword_2h_p1_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_forcesword_2h_p1_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_thunderhammer_2h_p1_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_bespoke_powersword_p2_regain_toughness_on_multiple_hits_by_weapon_special = true,
    weapon_trait_bespoke_bespoke_powersword_2h_p1_regain_toughness_on_multiple_hits_by_weapon_special = true,
    weapon_trait_bespoke_powermaul_p2_toughness_recovery_on_chained_attacks = true,
    weapon_trait_bespoke_powermaul_p3_toughness_recovery_on_chained_attacks = true,
    weapon_trait_bespoke_powermaul_shield_p1_toughness_recovery_on_chained_attacks = true
}

--- Multi-hit blessings of the Heavy Eviscerator, the Thunder Hammer and the two-handed force
-- sword (`base_weapon_trait_buff_templates.toughness_recovery_on_multiple_hits`). Their restore is
-- the tier's `buff_data.replenish_percentage` and, unlike the other blessings, it is scaled by the
-- Toughness stat buffs. They are also listed in `WEAPON_TOUGHNESS_PROC_TEMPLATES`.
local MULTIPLE_HITS_TEMPLATES = {
    weapon_trait_bespoke_chainsword_2h_p1_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_forcesword_2h_p1_toughness_recovery_on_multiple_hits = true,
    weapon_trait_bespoke_thunderhammer_2h_p1_toughness_recovery_on_multiple_hits = true
}

--- Continuous-fire blessings, whose restore is multiplied by the current fire step (up to 5).
local CONTINUOUS_FIRE_TEMPLATES = {
    weapon_trait_bespoke_arc_rifle_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autogun_p2_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_dual_autopistols_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_bolter_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_flamer_p1_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p4_toughness_on_continuous_fire = true,
    weapon_trait_bespoke_shotgun_p3_toughness_on_continuous_fire = true
}

-- ----------------------------------------------------------------------------
-- Interface
-- ----------------------------------------------------------------------------

--- The Zealot source model.
-- `share_fraction` is 0 because the Zealot has no sharing talent; the estimator mode, the empty
-- adapter list and `available_max_fraction` only keep the interface uniform with the sharing
-- archetypes. The remaining fields are inputs for `OverflowMeter_pulses_zealot.lua`. The heavy-kill
-- restore, the factor on Chorus's first frame, how long The Voice of Terra goes on after the last shot
-- and the two de-duplication windows are hard-coded, the first three because the game hard-codes them as
-- well.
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
    talent_toughness_proc_templates = TALENT_TOUGHNESS_PROC_TEMPLATES,

    melee_kill_base_fraction = melee_kill_base_fraction,

    heavy_kill_fraction = 0.1,
    heavy_kill_talent_buff_name = HEAVY_KILL_BUFF_NAME,

    elite_kill_regen_buff_name = ELITE_KILL_REGEN_BUFF_NAME,
    elite_kill_regen_rate = elite_kill_regen_total / elite_kill_regen_duration,

    chorus_rate = chorus_rate,
    chorus_first_frame_factor = 1.75,
    chorus_tick_fraction = chorus_tick_fraction,

    shooting_regen_buff_name = SHOOTING_REGEN_BUFF_NAME,
    shooting_regen_rate = shooting_regen_rate,
    shooting_regen_linger = 0.5,

    fanatic_rage_toughness_rule = FANATIC_RAGE_TOUGHNESS_RULE,
    fanatic_rage_buff_name = FANATIC_RAGE_BUFF_NAME,
    fanatic_rage_burst_fraction = fanatic_rage_burst_fraction,

    ally_target_kill_buff_name = ALLY_TARGET_KILL_BUFF_NAME,
    ally_target_kill_fraction = ally_target_kill_fraction,

    replenish_capture_reasons = REPLENISH_CAPTURE_REASONS,
    stealth_capture_reason = STEALTH_CAPTURE_REASON,
    stealth_dedupe_window = 1,
    lunge_dedupe_window = 0.5
}
