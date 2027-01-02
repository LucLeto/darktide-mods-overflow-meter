--- Arbitrator pulse tracking: the replenishes the Toughness bar cannot show, for the mission statistics.
-- The HUD element measures what fills the replicated bar, which misses the part clamped at the cap and
-- everything at full. This module infers that part. Most of his restores run on the server only, so they are
-- counted from what a client sees of them, also when hosting:
--
-- * Buffs the server gives him. Castigator's Stance (the whole bar), Execution Order (each marked enemy
--   killed), Target Neutralised (each Elite or Specialist killed) and Terminal Decree (drawing a weapon with
--   Terminus Warrant stacks) each add one right before they restore. The game queues an event for every added
--   buff, on a client too. A marked kill while Execution Order's buff is still running only renews it: the host
--   gets another event for that, a client only the new start time.
-- * Attack reports: melee kills, Up Close (kills nearby) and Commendation from Condemnation (20 % for every
--   Elite, Specialist or Monstrosity hit by Break the Line or its closing shout). Kills of the Cyber-Mastiff
--   are reported as his own and count for his talents, but not as melee kills.
-- * His hits, for Force of Will. When hosting, the hit says whether it staggered; on a client the game's own
--   stagger calculation gives an estimate, see `_calculate_stagger`. A client's own game shows a hit a round trip
--   before the server restores, so there `OverflowMeter_predicted.lua` holds this restore and those of the
--   blessings that follow his swings and shots.
-- * The sound of a Perfect Block, for Shield Plates: the only sign of one that reaches a client.
-- * The game's own replenish calls, where they also run on a client and carry a reason of their own: his own
--   Nuncio-Aquila, Walk It Off and Canine Morale.
-- * `OverflowMeter_blessings.lua` for the weapon blessings.
--
-- At full Toughness it also models four regenerations: Will of the Lex from the Forceful stacks, Target
-- Neutralised from its buffs, Shield Plates after a block and Man and Cyber-Mastiff while the dog is near.
-- A client sees no call of the second and the last, and the calls of the other two carry no reason.
--
-- The clamped excess needs the missing Toughness from just before the game applied the restore, which
-- `OverflowMeter_headroom.lua` works out. Restores the game refuses (knocked down, standing in fire or gas)
-- are not counted; the stance, the charge and the drone are ones the game still gives in fire and gas. What
-- is seen while the client re-simulates the unit after a misprediction was counted the first time.
--
-- The HUD element drains `pending_excess` each sample, in Toughness points. The Arbitrator shares nothing, so
-- the burst queues of the sharing archetypes always read 0.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._pulses_adamant`.
-- `on_proc_active`, `on_proc_event`, `on_buff_renewed`, `on_attack_result` and `on_replenish_percentage` are
-- called from the shared hooks in `OverflowMeter.lua`, `update` every frame by the HUD element; the hook for the
-- Perfect Block sound is registered here. `set_context` enables it for the local player's unit, and it ignores
-- every event while disabled.
-- module: OverflowMeter_pulses_adamant
-- alias: Pulses
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local Armor = require("scripts/utilities/attack/armor")
local AttackSettings = require("scripts/settings/damage/attack_settings")
local BuffSettings = require("scripts/settings/buff/buff_settings")
local DamageProfile = require("scripts/utilities/attack/damage_profile")
local PowerLevelSettings = require("scripts/settings/damage/power_level_settings")
local StaggerCalculation = require("scripts/utilities/attack/stagger_calculation")
local Sources = mod._sources_adamant
local Blocked = mod._blocked_replenish
local Headroom = mod._headroom
local Predicted = mod._predicted
local Blessings = mod._blessings

local ScriptUnit = ScriptUnit
local Managers = Managers
local math_min = math.min
local pairs = pairs
local pcall = pcall
local rawget = rawget
local table_clear = table.clear
    or function (t)
        for k in pairs(t) do
            t[k] = nil
        end
    end
local tostring = tostring
local type = type

local ATTACK_RESULT_DIED = AttackSettings.attack_results.died
local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local STAGGER_RESULT_STAGGER = AttackSettings.stagger_results and AttackSettings.stagger_results.stagger or "stagger"
local proc_events = BuffSettings.proc_events or {}
local PROC_EVENT_BUFF_ADDED = proc_events.on_buff_added or "on_buff_added"
local PROC_EVENT_BUFF_RENEWED = proc_events.on_max_stack_refresh_buff or "on_max_stack_refresh_buff"
local PROC_EVENT_HIT = proc_events.on_hit or "on_hit"
local BREED_TYPE_MINION = "minion"
local WEAKSPOT_TYPE_SHIELD = "shield"
--- The slot an enemy carries a shield in, until the shield breaks.
local SHIELD_SLOT_NAME = "slot_shield"
local DEFAULT_POWER_LEVEL = PowerLevelSettings.default_power_level or 500
--- Mutator that makes enemies harder to stagger in some missions.
local STAGGER_MUTATOR_NAME = "mutator_higher_stagger_thresholds"
--- Mutator of the first story mission, where Captains appear without their void shield.
local NO_VOID_SHIELD_MUTATOR_NAME = "mutator_depleted_captain_shields"
local CHARGE_DAMAGE_PROFILE_NAME = Sources.charge_damage_profile_name
local PERFECT_BLOCK_SOUND_EVENT = Sources.perfect_block_sound_event
--- How long the enemies hit by Break the Line are remembered after the last one, in seconds. The charge
-- stops at the first Elite, Specialist or Monstrosity, so all hits of one fall together, and the next charge is
-- never that soon.
local CHARGE_MEMORY_TIME = 1
--- Charge restore fraction below which nothing of the limit is left (rounding).
local FRACTION_EPSILON = 1e-6
--- Timer value for "never happened".
local NEVER = -math.huge
--- The stat buffs of an enemy without a buff extension.
local NO_STAT_BUFFS = {}

--- The game's replenish reasons.
local REASON_STANCE = "ability_stance"
local REASON_CHARGE = "adamant_charge"
local REASON_DRONE = "adamant_buff_drone"
local REASON_EXECUTION_ORDER = "execution_order"
local REASON_STAMINA = "stamina_spent_replenish_toughness"
local REASON_COMPANION = "near_companion_toughness"
local REASON_CANINE_MORALE = "pinning_dog_kills_buff_allies"

--- Labels of the counted sources for the TEMPORARY solo-play comparison: the game's reason, or for a restore
-- without one the buff template that restored. His own drone and Canine Morale are kept apart from a
-- teammate's.
local SOURCE_MELEE_KILL = "melee_kill"
local SOURCE_TERMINAL_DECREE = "<nil>:" .. Sources.terminus_warrant_buff_name
local SOURCE_ELITE_KILL = "<nil>:" .. Sources.elite_kill_buff_name
local SOURCE_CLOSE_KILL = "<nil>:" .. Sources.close_kill_buff_name
local SOURCE_STAGGER = "<nil>:" .. Sources.stagger_buff_name
local SOURCE_PERFECT_BLOCK = "<nil>:" .. Sources.shield_plates_buff_name
local SOURCE_BLESSING = "blessing"

--- The replenish calls that are counted as they come, with their label. When hosting, the game also makes its
-- calls for Execution Order, the charge and Man and Cyber-Mastiff here; those are counted by other means on
-- every machine.
local CAPTURED_REASONS = {
    [REASON_DRONE] = REASON_DRONE .. "_own",
    [REASON_STAMINA] = REASON_STAMINA,
    [REASON_CANINE_MORALE] = REASON_CANINE_MORALE .. "_own"
}

--- The buffs that stand for one restore each, by template: what they restore, whether the Toughness stat buffs
-- scale it, the game's reason and the label. With a `stack_buff_name` it is the fraction per stack of that
-- buff: the server takes the stacks away only after the restore, and tells the client in that order. With
-- `is_renewable` the trigger can come again while the buff is running, which then starts over.
local RESTORE_BUFFS = {
    [Sources.stance_buff_name] = {
        fraction = Sources.stance_fraction,
        uses_stat_buffs = false,
        reason = REASON_STANCE,
        source = REASON_STANCE
    },
    [Sources.execution_order_kill_buff_name] = {
        fraction = Sources.execution_order_fraction,
        uses_stat_buffs = true,
        reason = REASON_EXECUTION_ORDER,
        source = REASON_EXECUTION_ORDER,
        is_renewable = true
    },
    [Sources.elite_kill_regen_buff_name] = {
        fraction = Sources.elite_kill_fraction,
        uses_stat_buffs = true,
        source = SOURCE_ELITE_KILL
    },
    [Sources.terminal_decree_melee_buff_name] = {
        fraction = Sources.terminal_decree_fraction_per_stack,
        uses_stat_buffs = true,
        source = SOURCE_TERMINAL_DECREE,
        stack_buff_name = Sources.terminal_decree_melee_stack_buff_name
    },
    [Sources.terminal_decree_ranged_buff_name] = {
        fraction = Sources.terminal_decree_fraction_per_stack,
        uses_stat_buffs = true,
        source = SOURCE_TERMINAL_DECREE,
        stack_buff_name = Sources.terminal_decree_ranged_stack_buff_name
    }
}

--- The modelled regeneration, one part per source, with the rate it last had.
local PART_FORCEFUL = {
    label = "<nil>:" .. Sources.forceful_stack_buff_name,
    rate = 0
}
local PART_ELITE_KILL = {
    label = "<nil>:" .. Sources.elite_kill_regen_buff_name,
    rate = 0
}
local PART_BLOCK = {
    label = "<nil>:" .. Sources.block_regen_buff_name,
    rate = 0
}
local PART_COMPANION = {
    label = REASON_COMPANION,
    rate = 0
}
local CONTINUOUS_PARTS = {
    PART_FORCEFUL,
    PART_ELITE_KILL,
    PART_BLOCK,
    PART_COMPANION
}

--- The enemies the last charge hit that count for Commendation from Condemnation.
local charge_targets = {}

--- Pulse state.
-- Besides the queue and the local Arbitrator's unit, extensions, components and talent flags, it holds the
-- buff of Man and Cyber-Mastiff, how much of its limit the last charge has restored and when it hit its last
-- counted enemy, and when Shield Plates can restore for a Perfect Block again.
local Pulses = {
    enabled = false,
    continuous_parts = CONTINUOUS_PARTS,
    pending_excess = 0,
    unit = nil,
    is_host = false,
    buff_extension = nil,
    toughness_extension = nil,
    unit_data_extension = nil,
    character_state_component = nil,
    assisted_state_input_component = nil,
    inventory_component = nil,
    has_charge = false,
    has_terminal_decree = false,
    has_forceful = false,
    has_elite_kill = false,
    has_close_kill = false,
    has_stagger = false,
    has_concussive = false,
    has_shield_plates = false,
    has_canine_morale = false,
    companion_instance = nil,
    charge_fraction = 0,
    charge_hit_t = NEVER,
    perfect_block_ready_t = NEVER
}

--- TEMPORARY: how the estimate for Force of Will compares with the game's result while hosting, since the last
-- log line: the hits, those the game and the estimate called staggering, those only the game did (`missed`)
-- or only the estimate (`wrong`) with the enemy and damage profile of the last one, and failed calculations.
local STAGGER_LOG_INTERVAL = 60
local stagger_log_t = 0
local stagger_log = {
    hits = 0,
    staggered = 0,
    estimated = 0,
    missed = 0,
    missed_breed = "-",
    missed_profile = "-",
    wrong = 0,
    wrong_breed = "-",
    wrong_profile = "-",
    errors = 0
}

--- TEMPORARY: whether a client's failed calculation was logged; one line is enough to see the cause.
local logged_stagger_error = false

-- ----------------------------------------------------------------------------
-- Context and queues
-- ----------------------------------------------------------------------------

--- Returns the current gameplay time, or 0 before the gameplay timer exists.
-- treturn: number
local function _now()
    local time_manager = Managers.time

    if time_manager and time_manager.has_timer and time_manager:has_timer("gameplay") then
        return time_manager:time("gameplay")
    end

    return 0
end

--- TEMPORARY: logs how the estimate for Force of Will did, at most once a minute, only while hosting and only
-- after new hits.
-- bool: new_unit whether a new unit was just set, whose mission may have started the clock again
local function _log_stagger_estimate(new_unit)
    local now = _now()

    if new_unit then
        stagger_log_t = now
    end

    if not Pulses.is_host or stagger_log.hits == 0 or now - stagger_log_t < STAGGER_LOG_INTERVAL then
        return
    end

    mod:info("[OFM] Force of Will: hits=%d staggered=%d estimated=%d missed=%d (last %s, %s) wrong=%d (last %s, %s) errors=%d", stagger_log.hits, stagger_log.staggered, stagger_log.estimated, stagger_log.missed, stagger_log.missed_breed, stagger_log.missed_profile, stagger_log.wrong, stagger_log.wrong_breed, stagger_log.wrong_profile, stagger_log.errors)

    stagger_log_t = now
    stagger_log.hits = 0
    stagger_log.staggered = 0
    stagger_log.estimated = 0
    stagger_log.missed = 0
    stagger_log.wrong = 0
    stagger_log.errors = 0
end

--- Returns whether the build has the talent that grants a buff template.
-- The passive buff itself on the unit counts as well, in case the game keeps no tier for it.
-- ?tab: talent_extension local player's talent extension
-- ?tab: buff_extension local player's buff extension
-- string: buff_template_name buff template the talent grants
-- treturn: bool
local function _has_talent_buff(talent_extension, buff_extension, buff_template_name)
    if talent_extension and talent_extension.buff_template_tier then
        local tier = talent_extension:buff_template_tier(buff_template_name)

        if tier ~= nil and tier ~= 0 then
            return true
        end
    end

    return buff_extension ~= nil and buff_extension.has_buff_using_buff_template ~= nil and buff_extension:has_buff_using_buff_template(buff_template_name)
end

--- Returns whether the build has a talent special rule.
-- ?tab: talent_extension local player's talent extension
-- string: rule_name special rule name
-- treturn: bool
local function _has_special_rule(talent_extension, rule_name)
    return talent_extension ~= nil and talent_extension.has_special_rule ~= nil and talent_extension:has_special_rule(rule_name) and true or false
end

--- Returns the unit's instance of a buff.
-- tab: buff_extension local player's buff extension
-- string: buff_template_name buff template name
-- treturn: ?tab buff instance
local function _find_buff(buff_extension, buff_template_name)
    local buffs = buff_extension.buffs and buff_extension:buffs()

    if not buffs then
        return nil
    end

    for i = 1, #buffs do
        local instance = buffs[i]

        if instance.template_name and instance:template_name() == buff_template_name then
            return instance
        end
    end

    return nil
end

--- Counts one restore: adds its overflow to the excess queue.
-- number: wanted what the restore asks for, in Toughness points
-- string: source TEMPORARY label of the source
-- ?bool: before_applied true when the restore is seen before the game applies it
local function _count_restore(wanted, source, before_applied)
    local excess = Headroom.take(wanted, before_applied)

    Pulses.pending_excess = Pulses.pending_excess + excess

    -- TEMPORARY: per-source figures for the solo-play comparison.
    local debug_truth = mod._debug_truth

    if debug_truth then
        debug_truth.record_mod(source, wanted, excess)

        if not before_applied then
            debug_truth.record_headroom(source, wanted, Pulses.toughness_extension:toughness_damage(), excess)
        end
    end
end

--- Forgets the last charge, the last Perfect Block and the restores that wait for the bar.
local function _reset_trackers()
    Predicted.reset()
    table_clear(charge_targets)

    Pulses.charge_fraction = 0
    Pulses.charge_hit_t = NEVER
    Pulses.perfect_block_ready_t = NEVER
end

--- Enables the module for the local player's unit and caches its extensions, components and talent flags.
-- The HUD element calls it again every second while supported, so the trackers only restart when the module
-- was disabled or the unit changed.
-- param: unit local player unit
-- tab: buff_extension its buff extension
-- tab: toughness_extension its toughness extension
-- ?tab: talent_extension its talent extension
Pulses.set_context = function(unit, buff_extension, toughness_extension, talent_extension)
    local same_unit = Pulses.enabled and Pulses.unit == unit

    Pulses.enabled = true
    Pulses.unit = unit
    Pulses.is_host = buff_extension._is_server and true or false
    Pulses.buff_extension = buff_extension
    Pulses.toughness_extension = toughness_extension

    local unit_data_extension = ScriptUnit.has_extension(unit, "unit_data_system")
    local can_read = unit_data_extension and unit_data_extension.read_component

    Pulses.unit_data_extension = unit_data_extension
    Pulses.character_state_component = can_read and unit_data_extension:read_component("character_state")
    Pulses.assisted_state_input_component = can_read and unit_data_extension:read_component("assisted_state_input")
    Pulses.inventory_component = can_read and unit_data_extension:read_component("inventory")
    Pulses.has_charge = _has_talent_buff(talent_extension, buff_extension, Sources.charge_buff_name)
    Pulses.has_terminal_decree = _has_special_rule(talent_extension, Sources.terminal_decree_rule)
    Pulses.has_forceful = _has_special_rule(talent_extension, Sources.forceful_rule)
    Pulses.has_elite_kill = _has_talent_buff(talent_extension, buff_extension, Sources.elite_kill_buff_name)
    Pulses.has_close_kill = _has_talent_buff(talent_extension, buff_extension, Sources.close_kill_buff_name)
    Pulses.has_stagger = _has_talent_buff(talent_extension, buff_extension, Sources.stagger_buff_name)
    Pulses.has_concussive = _has_special_rule(talent_extension, Sources.concussive_rule)
    Pulses.has_shield_plates = _has_talent_buff(talent_extension, buff_extension, Sources.shield_plates_buff_name)
    Pulses.has_canine_morale = _has_talent_buff(talent_extension, buff_extension, Sources.canine_morale_buff_name)
    Pulses.companion_instance = _find_buff(buff_extension, Sources.companion_buff_name)

    if not same_unit then
        Blessings.reset()
        Headroom.start(toughness_extension, Sources.max_regeneration_rate)
        _reset_trackers()
    end

    if not Pulses.is_host then
        Predicted.set_context(_count_restore, Pulses.character_state_component)
    end

    Blessings.refresh(buff_extension, Sources, unit_data_extension)

    -- TEMPORARY: the estimate for Force of Will against the game's result.
    _log_stagger_estimate(not same_unit)
end

--- Disables the module and clears the queue, every cached reference, talent flag and tracker.
Pulses.disable = function()
    Blessings.reset()
    Headroom.stop()
    _reset_trackers()

    PART_FORCEFUL.rate = 0
    PART_ELITE_KILL.rate = 0
    PART_BLOCK.rate = 0
    PART_COMPANION.rate = 0

    Pulses.enabled = false
    Pulses.pending_excess = 0
    Pulses.unit = nil
    Pulses.is_host = false
    Pulses.buff_extension = nil
    Pulses.toughness_extension = nil
    Pulses.unit_data_extension = nil
    Pulses.character_state_component = nil
    Pulses.assisted_state_input_component = nil
    Pulses.inventory_component = nil
    Pulses.has_charge = false
    Pulses.has_terminal_decree = false
    Pulses.has_forceful = false
    Pulses.has_elite_kill = false
    Pulses.has_close_kill = false
    Pulses.has_stagger = false
    Pulses.has_concussive = false
    Pulses.has_shield_plates = false
    Pulses.has_canine_morale = false
    Pulses.companion_instance = nil
end

--- Returns and clears the clamped excess of the restores since the last sample.
-- The HUD element calls it once per sample.
-- treturn: number Toughness points
Pulses.consume = function()
    local pending_excess = Pulses.pending_excess

    Pulses.pending_excess = 0

    return pending_excess
end

--- The Arbitrator shares nothing with allies, so there is never a share burst.
-- treturn: number always 0
Pulses.consume_burst = function()
    return 0
end

--- The Arbitrator shares nothing with allies; Castigator's Stance counts as an ordinary restore.
-- treturn: number always 0
Pulses.consume_burst_overflow = function()
    return 0
end

-- ----------------------------------------------------------------------------
-- Pulse recording
-- ----------------------------------------------------------------------------

--- Returns whether the game would refuse a replenish right now.
-- ?string: reason replenish reason; nil for a restore the game gives without one
-- treturn: bool
local function _is_blocked(reason)
    return Blocked.is_blocked(Pulses.character_state_component, Pulses.assisted_state_input_component, Pulses.buff_extension, reason)
end

--- Returns what a restore asks for right now, unless the game would refuse it.
-- ?number: fraction restore as a fraction of maximum Toughness; ignored unless positive
-- ?bool: apply_replenish_stat_buffs scale by `toughness_replenish_modifier` and
-- `toughness_replenish_multiplier`, as the game does for restores that use stat buffs
-- ?string: reason the game's replenish reason
-- treturn: ?number Toughness points, nil when there is nothing to count
local function _wanted_points(fraction, apply_replenish_stat_buffs, reason)
    local toughness_extension = Pulses.toughness_extension

    if not fraction or fraction <= 0 or not toughness_extension or _is_blocked(reason) then
        return nil
    end

    local wanted = fraction * toughness_extension:max_toughness()

    if apply_replenish_stat_buffs then
        local buff_extension = Pulses.buff_extension
        local stat_buffs = buff_extension.stat_buffs and buff_extension:stat_buffs()

        if stat_buffs then
            wanted = wanted * (stat_buffs.toughness_replenish_modifier or 1) * (stat_buffs.toughness_replenish_multiplier or 1)
        end
    end

    return wanted
end

--- Counts a restore now, unless the game would refuse it.
-- ?number: fraction see `_wanted_points`
-- ?bool: apply_replenish_stat_buffs see `_wanted_points`
-- ?string: reason the game's replenish reason
-- string: source TEMPORARY label of the source
-- ?bool: before_applied true when the restore is seen before the game applies it
local function _add_pulse(fraction, apply_replenish_stat_buffs, reason, source, before_applied)
    local wanted = _wanted_points(fraction, apply_replenish_stat_buffs, reason)

    if wanted then
        _count_restore(wanted, source, before_applied)
    end
end

--- Counts a restore that follows from what a client predicts: now when hosting, and on a client when the server's
-- restore is about to reach the bar.
-- ?number: fraction see `_wanted_points`
-- ?bool: apply_replenish_stat_buffs see `_wanted_points`
-- ?string: reason the game's replenish reason
-- string: source TEMPORARY label of the source
-- ?bool: before_applied when hosting: true when the restore is seen before the game applies it
local function _add_predicted_pulse(fraction, apply_replenish_stat_buffs, reason, source, before_applied)
    local wanted = _wanted_points(fraction, apply_replenish_stat_buffs, reason)

    if not wanted then
        return
    end

    if Pulses.is_host then
        _count_restore(wanted, source, before_applied)
    else
        Predicted.hold(wanted, source)
    end
end

--- Records the base melee-kill restore, scaled the way the game's toughness template does.
-- The melee replenish bonus adds to the replenish modifier, and the replenish multiplier applies on top.
local function _add_melee_kill_pulse()
    local fraction = Sources.melee_kill_base_fraction
    local buff_extension = Pulses.buff_extension
    local stat_buffs = buff_extension.stat_buffs and buff_extension:stat_buffs()

    if stat_buffs then
        fraction = fraction * ((stat_buffs.toughness_melee_replenish or 1) + (stat_buffs.toughness_replenish_modifier or 1) - 1) * (stat_buffs.toughness_replenish_multiplier or 1)
    end

    _add_pulse(fraction, false, nil, SOURCE_MELEE_KILL)
end

--- Returns whether the client is re-simulating the unit's last frames after a misprediction.
-- treturn: bool
local function _is_resimulating()
    local unit_data_extension = Pulses.unit_data_extension

    return unit_data_extension and unit_data_extension.is_resimulating or false
end

-- ----------------------------------------------------------------------------
-- Continuous source model
-- ----------------------------------------------------------------------------

--- Counts the running regenerations of Target Neutralised. Each kill adds a buff of its own that does not
-- stack, so `current_stacks` knows no count.
-- tab: buff_extension local player's buff extension
-- treturn: int
local function _count_elite_kill_regenerations(buff_extension)
    local buffs = buff_extension.buffs and buff_extension:buffs()
    local count = 0

    if buffs then
        local buff_name = Sources.elite_kill_regen_buff_name

        for i = 1, #buffs do
            if buffs[i]:template_name() == buff_name then
                count = count + 1
            end
        end
    end

    return count
end

--- Returns whether the Cyber-Mastiff is near, as the talent's own buff last found. Its check runs on the client
-- too; only the restore does not.
-- treturn: bool
local function _is_companion_near()
    local instance = Pulses.companion_instance

    -- The game may have deleted the buff since the last look, when a talent was changed.
    if not instance or rawget(instance, "__deleted") then
        return false
    end

    local template_data = instance.template_data and instance:template_data()

    return template_data and template_data.is_active or false
end

--- Returns the rate of the regeneration currently running, and stores it per source in `continuous_parts`.
-- None of the four has a reason the game lets through in fire or gas, so one check covers them all. The HUD
-- element uses the rate only at full Toughness, where the bar cannot show it.
-- treturn: number fraction of maximum Toughness per second, before stat buffs
Pulses.active_continuous_fraction = function()
    PART_FORCEFUL.rate = 0
    PART_ELITE_KILL.rate = 0
    PART_BLOCK.rate = 0
    PART_COMPANION.rate = 0

    local buff_extension = Pulses.buff_extension

    if not Pulses.enabled or not buff_extension.current_stacks or _is_blocked(nil) then
        return 0
    end

    local total = 0

    -- The game can hold more stacks than the limit for a tick.
    if Pulses.has_forceful then
        local rate = Sources.forceful_rate_per_stack * math_min(buff_extension:current_stacks(Sources.forceful_stack_buff_name), Sources.forceful_max_stacks)

        PART_FORCEFUL.rate = rate
        total = rate
    end

    if Pulses.has_elite_kill then
        local rate = Sources.elite_kill_rate * _count_elite_kill_regenerations(buff_extension)

        PART_ELITE_KILL.rate = rate
        total = total + rate
    end

    if Pulses.has_shield_plates and buff_extension:current_stacks(Sources.block_regen_buff_name) > 0 then
        PART_BLOCK.rate = Sources.block_rate
        total = total + Sources.block_rate
    end

    if _is_companion_near() then
        PART_COMPANION.rate = Sources.companion_rate
        total = total + Sources.companion_rate
    end

    return total
end

-- ----------------------------------------------------------------------------
-- Force of Will
-- ----------------------------------------------------------------------------

--- Returns the power level of the hit being dealt, as the game passes it to its stagger calculation.
-- ?tab: damage_profile damage profile of the hit
-- treturn: number
local function _power_level(damage_profile)
    if damage_profile.name == CHARGE_DAMAGE_PROFILE_NAME then
        return Sources.charge_power_level
    end

    local weapon_extension = ScriptUnit.has_extension(Pulses.unit, "weapon_system")
    local action_settings = weapon_extension and weapon_extension:running_action_settings()

    return action_settings and action_settings.power_level or DEFAULT_POWER_LEVEL
end

--- Returns whether an enemy's shield makes a stagger of a melee hit, however weak. The shield decides that itself
-- after the calculation: a Bulwark's for every hit on it while it is raised, a Vanguard's for every hit on the
-- Vanguard until it breaks. A client is told when it breaks, but not how whole it is before the first damage, so
-- the shield's health is not asked.
-- tab: attacked_unit enemy that was hit
-- tab: damage_profile damage profile of the hit
-- bool: hit_shield whether the hit landed on the shield
-- treturn: bool
local function _is_staggered_by_shield(attacked_unit, damage_profile, hit_shield)
    local shield_extension = ScriptUnit.has_extension(attacked_unit, "shield_system")

    if not shield_extension then
        return false
    end

    if shield_extension:template().always_override_stagger_type then
        local visual_loadout_extension = ScriptUnit.has_extension(attacked_unit, "visual_loadout_system")

        if visual_loadout_extension and visual_loadout_extension:can_drop_slot(SHIELD_SLOT_NAME) then
            return true
        end
    end

    return hit_shield and not damage_profile.ignore_shield and shield_extension:is_blocking()
end

--- Returns whether a hit staggers a fresh enemy, by the game's own calculation.
-- Only the server knows what earlier hits left in the enemy, whether it is staggered already, and whether what
-- it is doing makes a stagger easier or impossible. So this takes an enemy at rest. Most human-sized ones
-- stagger from one hit; Mutants and Monstrosities hardly ever do, except on the weak spots of a Beast of
-- Nurgle. The estimate is too low for those that may need several hits, such as Crushers, Reapers, Plasma
-- Gunners and the body of a Bulwark, and too high for Maulers and Ragers in the middle of an attack.
-- A Captain's void shield stops every stagger while it holds, and once it is broken hits stagger far more
-- easily. Enemies that start without theirs get no such bonus: the Twins before they first had it, which a
-- client cannot tell from a broken one, and the Captains of the first story mission. Theirs is left out.
-- tab: params hit event parameters
-- treturn: bool
local function _calculate_stagger(params)
    local attacked_unit = params.attacked_unit
    local damage_profile = params.damage_profile
    local unit_data_extension = attacked_unit and ScriptUnit.has_extension(attacked_unit, "unit_data_system")
    local breed = unit_data_extension and unit_data_extension:breed()

    if not damage_profile or not breed or breed.breed_type ~= BREED_TYPE_MINION then
        return false
    end

    local mutator_manager = Managers.state.mutator
    local toughness_template = breed.toughness_template
    local strength_multiplier

    if toughness_template and toughness_template.stagger_immune_while_active then
        local toughness_extension = ScriptUnit.has_extension(attacked_unit, "toughness_system")

        if toughness_extension then
            if toughness_extension:current_toughness_percent() > 0 then
                return false
            end

            local depleted_settings = toughness_template.depleted_settings

            if depleted_settings and not toughness_template.start_depleted and not (mutator_manager and mutator_manager:mutator(NO_VOID_SHIELD_MUTATOR_NAME)) then
                strength_multiplier = depleted_settings.stagger_strength_multiplier
            end
        end
    end

    local weakspot_types = breed.hit_zone_weakspot_types
    local hit_zone_name = params.hit_zone_name
    local hit_shield = weakspot_types ~= nil and hit_zone_name ~= nil and weakspot_types[hit_zone_name] == WEAKSPOT_TYPE_SHIELD

    if _is_staggered_by_shield(attacked_unit, damage_profile, hit_shield) then
        return true
    end

    local unit = Pulses.unit
    local target_index = params.target_index
    local target_buff_extension = ScriptUnit.has_extension(attacked_unit, "buff_system")
    local mutator = mutator_manager and mutator_manager:mutator(STAGGER_MUTATOR_NAME)

    local stagger_type = StaggerCalculation.calculate(
        damage_profile,
        DamageProfile.target_settings(damage_profile, target_index),
        DamageProfile.lerp_values(damage_profile, unit, target_index),
        _power_level(damage_profile),
        params.charge_level,
        breed,
        params.is_critical_strike,
        params.is_backstab,
        false, -- is_flanking
        params.hit_weakspot,
        nil, -- dropoff_scalar
        nil, -- stagger_reduction_override_or_nil
        0, -- stagger_count
        params.attack_type,
        Armor.armor_type(attacked_unit, breed),
        strength_multiplier,
        0, -- stagger_strength_pool
        target_buff_extension and target_buff_extension:stat_buffs() or NO_STAT_BUFFS,
        Pulses.buff_extension:stat_buffs(),
        hit_shield,
        false, -- is_burning
        mutator and mutator:stagger_overrides(),
        unit,
        attacked_unit
    )

    return stagger_type ~= nil
end

--- TEMPORARY: sets the estimate for one hit against the game's result.
-- tab: params hit event parameters
local function _compare_stagger_estimate(params)
    local staggered = params.stagger_result == STAGGER_RESULT_STAGGER
    local is_valid, estimated = pcall(_calculate_stagger, params)

    stagger_log.hits = stagger_log.hits + 1

    if staggered then
        stagger_log.staggered = stagger_log.staggered + 1
    end

    if not is_valid then
        stagger_log.errors = stagger_log.errors + 1

        return
    end

    if estimated then
        stagger_log.estimated = stagger_log.estimated + 1
    end

    if staggered == estimated then
        return
    end

    local damage_profile = params.damage_profile
    local breed_name = params.breed_name or "?"
    local profile_name = damage_profile and damage_profile.name or "?"

    if staggered then
        stagger_log.missed = stagger_log.missed + 1
        stagger_log.missed_breed = breed_name
        stagger_log.missed_profile = profile_name
    else
        stagger_log.wrong = stagger_log.wrong + 1
        stagger_log.wrong_breed = breed_name
        stagger_log.wrong_profile = profile_name
    end
end

--- Records Force of Will for one of his hits: 7.5 % when a melee hit staggers the first enemy of an attack.
-- Every enemy he runs into with Break the Line is an attack of its own. The saw ticks of a stuck chainsword
-- restore nothing: the game queues no hit event for them. With Concussive a melee weakspot hit counts whether it
-- staggers or not, which a client knows.
-- tab: params hit event parameters
local function _on_hit(params)
    if params.attack_type ~= ATTACK_TYPE_MELEE or (params.target_number or 0) > 1 then
        return
    end

    local restores = false

    if Pulses.is_host then
        restores = params.stagger_result == STAGGER_RESULT_STAGGER

        -- TEMPORARY: how good the clients' estimate is.
        if mod._debug_truth then
            _compare_stagger_estimate(params)
        end
    end

    if not restores and Pulses.has_concussive and params.hit_weakspot then
        restores = true
    elseif not Pulses.is_host then
        local is_valid, estimated = pcall(_calculate_stagger, params)

        restores = is_valid and estimated

        -- TEMPORARY: without the calculation nothing is counted, which would go unnoticed.
        if not is_valid and not logged_stagger_error then
            logged_stagger_error = true

            mod:info("[OFM] Force of Will: the estimate failed: %s", tostring(estimated))
        end
    end

    if restores then
        _add_predicted_pulse(Sources.stagger_fraction, true, nil, SOURCE_STAGGER, true)
    end
end

-- ----------------------------------------------------------------------------
-- Events
-- ----------------------------------------------------------------------------

--- Records a weapon blessing activating for the local player.
-- `OverflowMeter_blessings.lua` says what it restores.
-- tab: buff_extension buff extension whose proc became active
-- ?int: index index of the buff instance
Pulses.on_proc_active = function(buff_extension, index)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    local buff_instance = index and buff_extension._buffs_by_index[index]

    if not buff_instance or not buff_instance.template_name then
        return
    end

    local template_name = buff_instance:template_name()

    if not Sources.weapon_toughness_proc_templates[template_name] then
        return
    end

    local fraction, uses_stat_buffs = Blessings.on_proc_active(buff_instance, template_name, Sources)

    _add_pulse(fraction, uses_stat_buffs, nil, SOURCE_BLESSING)
end

--- Records the restore an added or renewed buff stands for. When hosting, the game adds or renews the buff
-- first and restores right after. A client hears of the buff when the bar may already show the restore.
-- tab: buff_extension local player's buff extension
-- tab: restore entry of `RESTORE_BUFFS`
local function _add_buff_restore(buff_extension, restore)
    local fraction = restore.fraction
    local stack_buff_name = restore.stack_buff_name

    if stack_buff_name then
        if not Pulses.has_terminal_decree then
            return
        end

        fraction = fraction * math_min(buff_extension:current_stacks(stack_buff_name), Sources.terminal_decree_max_stacks)
    end

    _add_pulse(fraction, restore.uses_stat_buffs, restore.reason, restore.source, Pulses.is_host)
end

--- Follows the buff events queued for the local player's unit: the buffs that stand for a restore, his hits for
-- Force of Will, and what the weapon blessings follow. While the unit re-simulates, all were seen before.
-- The buffs he puts on enemies come here too, with the enemy as the unit.
-- The game reuses the parameter tables, so nothing of them is kept. A hit the client only found while re-simulating
-- can have restored before the blessing tells, so that one does not wait for the bar.
-- tab: buff_extension buff extension the event was queued for
-- string: event proc event name
-- ?tab: params event parameters
Pulses.on_proc_event = function(buff_extension, event, params)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension or _is_resimulating() then
        return
    end

    if event == PROC_EVENT_BUFF_ADDED or event == PROC_EVENT_BUFF_RENEWED then
        local restore = params and params.unit == Pulses.unit and RESTORE_BUFFS[params.template_name]

        if restore then
            _add_buff_restore(buff_extension, restore)
        end

        return
    end

    local fraction, is_late = Blessings.on_event(buff_extension, event, params, Pulses.inventory_component)

    if is_late then
        _add_pulse(fraction, false, nil, SOURCE_BLESSING)
    else
        _add_predicted_pulse(fraction, false, nil, SOURCE_BLESSING, true)
    end

    if event == PROC_EVENT_HIT and Pulses.has_stagger and params then
        _on_hit(params)
    end
end

--- Records a marked kill on a client while Execution Order's buff is still running. Two such kills in the same
-- moment renew the buff once, so the second is missed.
-- tab: buff_extension buff extension whose buff the server renewed
-- ?int: index index of the buff instance
Pulses.on_buff_renewed = function(buff_extension, index)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    local buff_instance = index and buff_extension._buffs_by_index[index]
    local restore = buff_instance and buff_instance.template_name and RESTORE_BUFFS[buff_instance:template_name()]

    if restore and restore.is_renewable then
        _add_buff_restore(buff_extension, restore)
    end
end

--- Records Commendation from Condemnation for one enemy hit by Break the Line: 20 % per Elite, Specialist or
-- Monstrosity, at most 100 % per charge.
-- The game restores once, when the charge ends. The body hit and the shout at the end are reported alike, and
-- each enemy counts once.
-- param: attacked_unit enemy that was hit, nil when the server no longer had it when it sent the report
local function _add_charge_hit(attacked_unit)
    local unit_data_extension = attacked_unit and ScriptUnit.has_extension(attacked_unit, "unit_data_system")
    local breed = unit_data_extension and unit_data_extension.breed and unit_data_extension:breed()
    local tags = breed and breed.tags

    if not tags or not tags.elite and not tags.special and not tags.monster then
        return
    end

    local now = _now()

    if now - Pulses.charge_hit_t > CHARGE_MEMORY_TIME then
        table_clear(charge_targets)

        Pulses.charge_fraction = 0
    end

    if charge_targets[attacked_unit] then
        return
    end

    charge_targets[attacked_unit] = true
    Pulses.charge_hit_t = now

    local fraction = math_min(Sources.charge_hit_fraction, Sources.charge_max_fraction - Pulses.charge_fraction)

    if fraction > FRACTION_EPSILON then
        Pulses.charge_fraction = Pulses.charge_fraction + fraction

        _add_pulse(fraction, true, REASON_CHARGE, REASON_CHARGE, Pulses.is_host)
    end
end

--- Returns whether a kill was close enough for Up Close (12.5 m). Damage over time has no position and never
-- counts.
-- The unit's position is not read from `POSITION_LOOKUP`: a client handles the report before the game refills
-- that table, and last frame's vectors are no longer valid by then.
-- param: hit_world_position where the enemy was hit, nil when unknown
-- treturn: bool
local function _is_close(hit_world_position)
    return hit_world_position ~= nil and Vector3.distance_squared(hit_world_position, Unit.world_position(Pulses.unit, 1)) <= Sources.close_range_squared
end

--- Records what one of the local player's attack reports restores. The Cyber-Mastiff's attacks are reported
-- with him as the attacker.
-- The melee kill comes first, because the game applies it before it reports the kill, and every talent after.
-- The arguments are those of `AttackReportManager.add_attack_result`.
-- ?tab: damage_profile damage profile of the attack
-- param: attacked_unit unit that was hit
-- param: attacking_unit unit that attacked; only the local player's attacks count
-- param: hit_world_position where it was hit, nil when unknown
-- string: attack_result `died` for a kill
-- string: attack_type such as `melee` or `companion_dog`
-- bool: is_critical_strike whether the attack was a critical hit
Pulses.on_attack_result = function(damage_profile, attacked_unit, attacking_unit, attack_direction, hit_world_position, hit_weakspot, damage, attack_result, attack_type, damage_efficiency, is_critical_strike)
    if not Pulses.enabled or attacking_unit ~= Pulses.unit then
        return
    end

    if Pulses.has_charge and damage_profile and damage_profile.name == CHARGE_DAMAGE_PROFILE_NAME then
        _add_charge_hit(attacked_unit)
    end

    if attack_result ~= ATTACK_RESULT_DIED then
        return
    end

    if attack_type == ATTACK_TYPE_MELEE and Blocked.is_enemy_kill(attacking_unit, attacked_unit) then
        _add_melee_kill_pulse()
    end

    _add_pulse(Blessings.on_kill(attacked_unit, attacking_unit, damage_profile, hit_world_position, attack_type, is_critical_strike), false, nil, SOURCE_BLESSING)

    if Pulses.has_close_kill and _is_close(hit_world_position) then
        _add_pulse(Sources.close_kill_fraction, true, nil, SOURCE_CLOSE_KILL)
    end
end

--- Returns his own share of what the Nuncio-Aquilas around him restore, from 0 to 1.
-- A plain and an augmented drone give two buffs that restore every tick with the same reason, so a call does not
-- tell whose it is and counts for his share of both. Two drones of one version give one buff, which stays with
-- the Arbitrator whose drone came first.
-- treturn: number
Pulses.own_drone_share = function()
    local buff_extension = Pulses.buff_extension
    local buffs = buff_extension and buff_extension.buffs and buff_extension:buffs()

    if not buffs then
        return 0
    end

    local drone_buff_name = Sources.drone_buff_name
    local drone_improved_buff_name = Sources.drone_improved_buff_name
    local own, all = 0, 0

    for i = 1, #buffs do
        local instance = buffs[i]
        local template_name = instance:template_name()
        local rate = template_name == drone_improved_buff_name and Sources.drone_improved_rate or template_name == drone_buff_name and Sources.drone_rate or nil

        if rate then
            local context = instance:template_context()

            all = all + rate

            if context.owner_player ~= nil and context.owner_player == context.player then
                own = own + rate
            end
        end
    end

    return own > 0 and own / all or 0
end

--- Records a replenish the game asked for on the local player's unit, before it applies it.
-- Only the reasons in `CAPTURED_REASONS` count, and none while the unit re-simulates. The Nuncio-Aquila counts
-- for his own share; a teammate's is support received. Canine Morale's buff does not say whose it is, so it
-- counts as his own when he has the talent.
-- param: unit unit being replenished
-- ?number: fixed_percentage restore as a fraction of maximum Toughness
-- ?bool: ignore_stat_buffs true when the restore ignores Toughness stat buffs
-- ?string: reason replenish reason
Pulses.on_replenish_percentage = function(unit, fixed_percentage, ignore_stat_buffs, reason)
    local source = reason and CAPTURED_REASONS[reason]

    if not source or not Pulses.enabled or unit ~= Pulses.unit or type(fixed_percentage) ~= "number" or _is_resimulating() then
        return
    end

    if reason == REASON_DRONE then
        fixed_percentage = fixed_percentage * Pulses.own_drone_share()
    elseif reason == REASON_CANINE_MORALE and not Pulses.has_canine_morale then
        return
    end

    _add_pulse(fixed_percentage, not ignore_stat_buffs, reason, source, true)
end

--- Counts the restores whose server's counterpart is about to reach the bar; the HUD element calls it every frame,
-- after it followed the bar.
Pulses.update = function()
    Predicted.update()
end

-- Shield Plates: a Perfect Block restores 10 %, at most once a second. A client is told of blocks but not that one
-- was perfect; only the sound shows it, which the game plays for nothing else. The function runs for many sounds
-- of every player, so the name is compared first. When hosting, the sound comes before the restore.
mod:hook_safe(CLASS.PlayerUnitFxExtension, "trigger_exclusive_wwise_event", function (self, event_name)
    if event_name ~= PERFECT_BLOCK_SOUND_EVENT or not Pulses.has_shield_plates or self._unit ~= Pulses.unit or _is_resimulating() then
        return
    end

    local now = _now()

    if now <= Pulses.perfect_block_ready_t then
        return
    end

    Pulses.perfect_block_ready_t = now + Sources.perfect_block_cooldown

    _add_pulse(Sources.perfect_block_fraction, true, nil, SOURCE_PERFECT_BLOCK, Pulses.is_host)
end)

return Pulses
