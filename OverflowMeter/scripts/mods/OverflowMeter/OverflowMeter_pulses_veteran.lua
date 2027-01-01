--- Veteran (Born Leader) pulse tracking: discrete restores and the at-full regeneration model.
-- Born Leader shares 20 % of the wanted amount of every replenish. The HUD element measures what
-- fills the replicated bar, which misses the part clamped at the cap and everything at full.
-- This module infers that part from client-side events: kills in local attack reports (melee,
-- Out for Blood, Exhilarating Takedown and Confirmed Kill), the death of the Focus Target (Target
-- Down!), weapon blessing procs, Confident Strike's chained hits, Voice of Command and Infiltrate, and
-- weapon draws (On Your Toes).
-- It also models when the continuous at-full sources run (Executioner's Stance, Catch a Breath
-- and Confirmed Kill's regeneration), because their server-side buffs are not reliably visible to
-- the client.
--
-- Two sources depend on who runs the game session. When hosting, Target Down! follows the buff event the
-- talent itself listens to; a client never gets that event and takes the attack report, the enemy's
-- replicated death or the removal of its body, whichever comes first. Field Improvisation restores near a
-- Medi-Pack on the server only and nothing about it reaches a client, so at full Toughness it is counted
-- when hosting and missing otherwise.
--
-- The clamped excess needs the missing Toughness from just before the game applied the restore, which
-- `OverflowMeter_headroom.lua` works out. What the weapon blessings restore comes from
-- `OverflowMeter_blessings.lua`. Restores the game refuses (knocked down, standing in fire or gas) are
-- not counted.
--
-- The HUD element drains three queues every sample: `pending_excess`, the clamped excess of
-- discrete restores; `pending_burst_share`, the share each ally gets from a shout; and
-- `pending_burst_overflow`, the shout's clamped excess. All are in Toughness points.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._pulses_veteran`.
-- `on_proc_active`, `on_proc_event`, `on_attack_result`, `on_minion_set_dead` and `on_replenish_percentage`
-- are called from the shared hooks in `OverflowMeter.lua`, `update` by the HUD element every frame; the
-- combat ability and smart tag hooks are registered here.
-- `set_context` enables it for the local player's unit, and it ignores every event while
-- disabled.
-- module: OverflowMeter_pulses_veteran
-- alias: Pulses
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local AttackSettings = require("scripts/settings/damage/attack_settings")
local BuffSettings = require("scripts/settings/buff/buff_settings")
local Sources = mod._sources_veteran
local Headroom = mod._headroom
local Blessings = mod._blessings
local Blocked = mod._blocked_replenish

local ScriptUnit = ScriptUnit
local Managers = Managers

local ATTACK_RESULT_DIED = AttackSettings.attack_results.died
local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local ATTACK_TYPE_RANGED = AttackSettings.attack_types.ranged

local proc_events = BuffSettings.proc_events or {}
local PROC_EVENT_WIELD = proc_events.on_wield or "on_wield"
local PROC_EVENT_WIELD_RANGED = proc_events.on_wield_ranged or "on_wield_ranged"
local PROC_EVENT_WIELD_MELEE = proc_events.on_wield_melee or "on_wield_melee"
local PROC_EVENT_MINION_DEATH = proc_events.on_minion_death or "on_minion_death"

local SLOT_MELEE = "slot_primary"
local SLOT_RANGED = "slot_secondary"

--- How long after a draw a client still hears of kills made before it, in seconds: a slow round trip to the
-- server. A gun just drawn cannot strike a blow that soon.
local REPORT_DELAY = 0.3

--- TEMPORARY: labels of the counted sources for the solo-play comparison, matching the game's
-- reason, or the reason and the buff template that restored where several talents share one.
local SOURCE_MELEE_KILL = "melee_kill"
local SOURCE_OUT_FOR_BLOOD = "talent_toughness_3:veteran_all_kills_replenish_bonus_toughness"
local SOURCE_EXHILARATING = "talent_toughness_2"
local SOURCE_CONFIRMED_KILL = "talent_toughness_1:veteran_toughness_on_elite_kill"
local SOURCE_TARGET_DOWN = "veteran_tag"
local SOURCE_ON_YOUR_TOES = "veteran_weapon_switch"
local SOURCE_SHOUT = "ability_stance"
local SOURCE_BLESSING = "blessing"
--- Replenish reason of Executioner's Stance, which the "except abilities" keywords let through.
local REASON_RANGED_STANCE = "veteran_ranged_stance"
--- Replenish reason of a Medi-Pack that Field Improvisation improved.
local REASON_PROXIMITY_HEAL = "proximity_heal"

--- Pulse state.
-- Besides the queues and the local Veteran's unit, extensions, components and talent flags, it holds
-- whether this machine is the server, and what the models follow: when the stance ends, the last melee hit
-- taken (Catch a Breath), which sides of Weapons Specialist hold stacks, when anything was last drawn and the
-- last On Your Toes restore per side, and the enemy last tagged for Focus Target with the end of its 25 s
-- window and the stacks the tag used up.
local Pulses = {
    enabled = false,
    is_host = false,
    pending_excess = 0,
    pending_burst_share = 0,
    pending_burst_overflow = 0,
    unit = nil,
    buff_extension = nil,
    toughness_extension = nil,
    unit_data_extension = nil,
    disabled_component = nil,
    character_state_component = nil,
    assisted_state_input_component = nil,
    inventory_component = nil,
    has_out_for_blood = false,
    has_confirmed_kill = false,
    has_exhilarating = false,
    has_catch_a_breath = false,
    has_executioners_stance = false,
    has_increased_stance_duration = false,
    has_stance_refresh = false,
    has_ranged_roamer_outlines = false,
    has_on_your_toes = false,
    has_target_down = false,
    has_field_improvisation = false,
    stance_active_until = 0,
    catch_a_breath_last_hit_t = 0,
    has_ranged_stacks = false,
    has_melee_stacks = false,
    last_wield_t = 0,
    last_ranged_wield_t = 0,
    last_melee_wield_t = 0,
    focus_target_unit = nil,
    focus_target_until = 0,
    focus_target_stacks = 0
}

--- When each running Confirmed Kill regeneration ends, oldest first: every Elite or Specialist kill
-- starts one of its own. A queue, so nothing is allocated per kill once it has grown.
local confirmed_kill_ends = {}
local confirmed_kill_first, confirmed_kill_last = 1, 0

-- ----------------------------------------------------------------------------
-- Context and queues
-- ----------------------------------------------------------------------------

--- Returns whether the build has the talent that grants a buff template.
-- ?tab: talent_extension local player's talent extension
-- string: buff_template_name buff template the talent grants
-- treturn: bool
local function _has_talent_buff(talent_extension, buff_template_name)
    if not talent_extension or not talent_extension.buff_template_tier then
        return false
    end

    local tier = talent_extension:buff_template_tier(buff_template_name)

    return tier ~= nil and tier ~= 0
end

--- Returns whether the build has a talent special rule.
-- ?tab: talent_extension local player's talent extension
-- string: rule_name special rule name
-- treturn: bool
local function _has_special_rule(talent_extension, rule_name)
    if not talent_extension or not talent_extension.has_special_rule then
        return false
    end

    return talent_extension:has_special_rule(rule_name) and true or false
end

--- Enables the module for the local player's unit and caches its extensions and talent flags.
-- The HUD element calls it again every second while supported. The blessings, the headroom and the
-- weapons' stacks only restart when the module was disabled or the unit changed; the modelled timers
-- restart every time.
-- param: unit local player unit
-- tab: buff_extension its buff extension
-- tab: toughness_extension its toughness extension
-- ?tab: talent_extension its talent extension
Pulses.set_context = function(unit, buff_extension, toughness_extension, talent_extension)
    local same_unit = Pulses.enabled and Pulses.unit == unit

    Pulses.enabled = true
    Pulses.is_host = buff_extension._is_server and true or false
    Pulses.unit = unit
    Pulses.buff_extension = buff_extension
    Pulses.toughness_extension = toughness_extension

    local unit_data_extension = ScriptUnit.has_extension(unit, "unit_data_system")
    local can_read = unit_data_extension and unit_data_extension.read_component

    Pulses.unit_data_extension = unit_data_extension
    Pulses.disabled_component = can_read and unit_data_extension:read_component("disabled_character_state")
    Pulses.character_state_component = can_read and unit_data_extension:read_component("character_state")
    Pulses.assisted_state_input_component = can_read and unit_data_extension:read_component("assisted_state_input")
    Pulses.inventory_component = can_read and unit_data_extension:read_component("inventory")
    Pulses.has_out_for_blood = _has_talent_buff(talent_extension, Sources.out_for_blood_talent_buff_name)
    Pulses.has_confirmed_kill = _has_talent_buff(talent_extension, Sources.confirmed_kill_talent_buff_name)
    Pulses.has_exhilarating = _has_talent_buff(talent_extension, Sources.exhilarating_talent_buff_name)
    Pulses.has_catch_a_breath = _has_talent_buff(talent_extension, Sources.catch_a_breath_talent_buff_name)
    Pulses.has_executioners_stance = _has_talent_buff(talent_extension, Sources.stance_augment_buff_name)
    Pulses.has_increased_stance_duration = _has_special_rule(talent_extension, Sources.stance_increased_duration_rule)
    Pulses.has_stance_refresh = _has_special_rule(talent_extension, Sources.stance_refresh_rule)
    Pulses.has_ranged_roamer_outlines = _has_special_rule(talent_extension, Sources.ranged_roamer_outlines_rule)
    Pulses.has_on_your_toes = _has_special_rule(talent_extension, Sources.on_your_toes_talent_rule)
    Pulses.has_target_down = _has_special_rule(talent_extension, Sources.target_down_talent_rule)
    Pulses.has_field_improvisation = _has_talent_buff(talent_extension, Sources.field_improvisation_talent_buff_name)

    if not same_unit then
        Blessings.reset()
        Headroom.start(toughness_extension)

        Pulses.has_ranged_stacks = false
        Pulses.has_melee_stacks = false
        Pulses.last_wield_t = 0
    end

    confirmed_kill_first, confirmed_kill_last = 1, 0

    Pulses.stance_active_until = 0
    Pulses.catch_a_breath_last_hit_t = 0
    Pulses.last_ranged_wield_t = 0
    Pulses.last_melee_wield_t = 0
    Pulses.focus_target_unit = nil
    Pulses.focus_target_until = 0
    Pulses.focus_target_stacks = 0

    Blessings.refresh(buff_extension, Sources, unit_data_extension)
end

--- Disables the module and clears every queue, cached reference, talent flag and timer.
Pulses.disable = function()
    Blessings.reset()
    Headroom.stop()

    confirmed_kill_first, confirmed_kill_last = 1, 0

    Pulses.enabled = false
    Pulses.is_host = false
    Pulses.pending_excess = 0
    Pulses.pending_burst_share = 0
    Pulses.pending_burst_overflow = 0
    Pulses.unit = nil
    Pulses.buff_extension = nil
    Pulses.toughness_extension = nil
    Pulses.unit_data_extension = nil
    Pulses.disabled_component = nil
    Pulses.character_state_component = nil
    Pulses.assisted_state_input_component = nil
    Pulses.inventory_component = nil
    Pulses.has_out_for_blood = false
    Pulses.has_confirmed_kill = false
    Pulses.has_exhilarating = false
    Pulses.has_catch_a_breath = false
    Pulses.has_executioners_stance = false
    Pulses.has_increased_stance_duration = false
    Pulses.has_stance_refresh = false
    Pulses.has_ranged_roamer_outlines = false
    Pulses.has_on_your_toes = false
    Pulses.has_target_down = false
    Pulses.has_field_improvisation = false
    Pulses.stance_active_until = 0
    Pulses.catch_a_breath_last_hit_t = 0
    Pulses.has_ranged_stacks = false
    Pulses.has_melee_stacks = false
    Pulses.last_wield_t = 0
    Pulses.last_ranged_wield_t = 0
    Pulses.last_melee_wield_t = 0
    Pulses.focus_target_unit = nil
    Pulses.focus_target_until = 0
    Pulses.focus_target_stacks = 0
end

--- Returns whether the client is re-simulating the Veteran's last frames after a misprediction.
-- treturn: bool
local function _is_resimulating()
    local unit_data_extension = Pulses.unit_data_extension

    return unit_data_extension and unit_data_extension.is_resimulating or false
end

--- Returns whether the Veteran is disabled (for example netted or pounced).
-- treturn: bool
local function _is_disabled()
    local component = Pulses.disabled_component

    return component and component.is_disabled or false
end

--- Returns and clears the clamped excess of discrete restores.
-- The HUD element calls it once per sample, so it also ends the ranged stance when the Veteran was
-- disabled, as the game does; it does not resume afterwards.
-- treturn: number Toughness points
Pulses.consume = function()
    local pending_excess = Pulses.pending_excess

    Pulses.pending_excess = 0

    if _is_disabled() then
        Pulses.stance_active_until = 0
    end

    return pending_excess
end

--- Returns and clears the share each ally gets from the shouts since the last sample.
-- treturn: number Toughness points per ally
Pulses.consume_burst = function()
    local pending_burst_share = Pulses.pending_burst_share

    Pulses.pending_burst_share = 0

    return pending_burst_share
end

--- Returns and clears the clamped excess of the shouts since the last sample.
-- treturn: number Toughness points
Pulses.consume_burst_overflow = function()
    local pending_burst_overflow = Pulses.pending_burst_overflow

    Pulses.pending_burst_overflow = 0

    return pending_burst_overflow
end

-- ----------------------------------------------------------------------------
-- Pulse recording
-- ----------------------------------------------------------------------------

--- Returns whether the game would refuse a replenish for the Veteran right now.
-- ?string: reason replenish reason; nil or a label of the mod's own for a restore without one
-- treturn: bool
local function _is_blocked(reason)
    return Blocked.is_blocked(Pulses.character_state_component, Pulses.assisted_state_input_component, Pulses.buff_extension, reason)
end

--- Adds a wanted restore's overflow to the excess queue, unless the game would refuse the restore.
-- ?number: wanted wanted restore in Toughness points; ignored unless positive
-- string: source TEMPORARY label of the source
-- ?bool: before_applied true when the restore is seen before the game applies it
local function _accumulate_wanted(wanted, source, before_applied)
    if not wanted or wanted <= 0 or not Pulses.toughness_extension or _is_blocked(source) then
        return
    end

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

--- Records a restore given as a fraction of maximum Toughness.
-- ?number: fraction restore fraction; ignored unless positive
-- ?bool: apply_replenish_stat_buffs scale by `toughness_replenish_modifier` and
-- `toughness_replenish_multiplier`, as the game does for restores that use stat buffs
-- string: source TEMPORARY label of the source
-- ?bool: before_applied true when the restore is seen before the game applies it
local function _add_pulse(fraction, apply_replenish_stat_buffs, source, before_applied)
    if not fraction or fraction <= 0 then
        return
    end

    local toughness_extension = Pulses.toughness_extension

    if not toughness_extension then
        return
    end

    local wanted = fraction * toughness_extension:max_toughness()

    if apply_replenish_stat_buffs then
        local buff_extension = Pulses.buff_extension
        local stat_buffs = buff_extension and buff_extension.stat_buffs and buff_extension:stat_buffs()

        if stat_buffs then
            wanted = wanted * (stat_buffs.toughness_replenish_modifier or 1) * (stat_buffs.toughness_replenish_multiplier or 1)
        end
    end

    _accumulate_wanted(wanted, source, before_applied)
end

--- Records the base melee-kill restore, scaled the way the game's toughness template does.
-- The melee replenish bonus adds to the replenish modifier, and the replenish multiplier applies
-- on top.
local function _add_melee_kill_pulse()
    local toughness_extension = Pulses.toughness_extension

    if not toughness_extension then
        return
    end

    local fraction = Sources.melee_kill_base_fraction
    local buff_extension = Pulses.buff_extension
    local stat_buffs = buff_extension and buff_extension.stat_buffs and buff_extension:stat_buffs()

    if stat_buffs then
        fraction = fraction * ((stat_buffs.toughness_melee_replenish or 1) + (stat_buffs.toughness_replenish_modifier or 1) - 1) * (stat_buffs.toughness_replenish_multiplier or 1)
    end

    if fraction > 0 then
        _accumulate_wanted(fraction * toughness_extension:max_toughness(), SOURCE_MELEE_KILL)
    end
end

--- Records a Voice of Command or Infiltrate use.
-- Both restore the Veteran's whole maximum Toughness on the server, so Born Leader shares 20 % of
-- maximum Toughness with each ally even at full; whatever the bar could not take is overflow.
local function _add_burst()
    local toughness_extension = Pulses.toughness_extension

    if not toughness_extension or _is_blocked(SOURCE_SHOUT) then
        return
    end

    local max_toughness = toughness_extension:max_toughness()

    if max_toughness > 0 then
        local excess = Headroom.take(max_toughness)

        Pulses.pending_burst_share = Pulses.pending_burst_share + Sources.share_fraction * max_toughness
        Pulses.pending_burst_overflow = Pulses.pending_burst_overflow + excess

        -- TEMPORARY: the shout for the solo-play comparison.
        local debug_truth = mod._debug_truth

        if debug_truth then
            debug_truth.record_mod(SOURCE_SHOUT, max_toughness, excess)
            debug_truth.record_headroom(SOURCE_SHOUT, max_toughness, toughness_extension:toughness_damage(), excess)
        end
    end
end

-- ----------------------------------------------------------------------------
-- Continuous source model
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

--- Returns the stance duration in seconds, longer with the special rule that extends it.
-- treturn: number
local function _stance_duration()
    return Pulses.has_increased_stance_duration and Sources.stance_duration_increased or Sources.stance_duration
end

--- TEMPORARY: the modelled sources' current rates under their solo-play comparison labels, set by
-- `active_continuous_fraction` and read by the HUD element. Reused every sample.
local CONTINUOUS_PART_STANCE = { label = "veteran_ranged_stance", rate = 0 }
local CONTINUOUS_PART_CATCH_A_BREATH = { label = "talent_toughness_3:veteran_toughness_regen_out_of_melee", rate = 0 }
local CONTINUOUS_PART_CONFIRMED_KILL = { label = "talent_toughness_1:veteran_toughness_on_elite_kill_effect", rate = 0 }

Pulses.continuous_parts = {
    CONTINUOUS_PART_STANCE,
    CONTINUOUS_PART_CATCH_A_BREATH,
    CONTINUOUS_PART_CONFIRMED_KILL
}

--- Returns the summed rate of the continuous sources currently modelled as running.
-- Executioner's Stance runs until its window ends, Catch a Breath once no melee hit was taken for
-- its cooldown, and Confirmed Kill's regeneration once for every kill whose window is still open. None
-- counts while the game would refuse it. The HUD element uses it only at full Toughness, where the bar
-- cannot show these sources.
-- treturn: number fraction of maximum Toughness per second, before stat buffs
Pulses.active_continuous_fraction = function()
    CONTINUOUS_PART_STANCE.rate = 0
    CONTINUOUS_PART_CATCH_A_BREATH.rate = 0
    CONTINUOUS_PART_CONFIRMED_KILL.rate = 0

    if not Pulses.enabled then
        return 0
    end

    local now = _now()
    local total = 0

    if Pulses.has_executioners_stance and now < Pulses.stance_active_until and not _is_blocked(REASON_RANGED_STANCE) then
        total = total + Sources.stance_regen_rate
        CONTINUOUS_PART_STANCE.rate = Sources.stance_regen_rate
    end

    while confirmed_kill_first <= confirmed_kill_last and now >= confirmed_kill_ends[confirmed_kill_first] do
        confirmed_kill_first = confirmed_kill_first + 1
    end

    if _is_blocked(nil) then
        return total
    end

    if Pulses.has_catch_a_breath and now > Pulses.catch_a_breath_last_hit_t + Sources.catch_a_breath_cooldown then
        total = total + Sources.catch_a_breath_rate
        CONTINUOUS_PART_CATCH_A_BREATH.rate = Sources.catch_a_breath_rate
    end

    local running = confirmed_kill_last - confirmed_kill_first + 1

    if running > 0 then
        local rate = running * Sources.confirmed_kill_regen_rate

        total = total + rate
        CONTINUOUS_PART_CONFIRMED_KILL.rate = rate
    end

    return total
end

-- ----------------------------------------------------------------------------
-- Keystone helpers
-- ----------------------------------------------------------------------------

--- Returns the Weapons Specialist stacks from the replicated talent resource.
-- The game keeps the stacks of each side apart and shows both in this one counter. It can still hold stacks
-- that are spent, when the weapon was drawn after a grenade or an item.
-- treturn: number
local function _weapon_switch_stacks()
    local unit_data_extension = Pulses.unit_data_extension

    if not unit_data_extension or not unit_data_extension.read_component then
        return 0
    end

    local component = unit_data_extension:read_component("talent_resource")

    return component and component.current_resource or 0
end

--- Returns the Focus Target stacks from the replicated talent resource, capped at the talent maximum.
-- treturn: number
local function _focus_target_stacks()
    local unit_data_extension = Pulses.unit_data_extension

    if not unit_data_extension or not unit_data_extension.read_component then
        return 0
    end

    local component = unit_data_extension:read_component("talent_resource")
    local stacks = component and component.current_resource or 0

    if stacks > Sources.target_down_max_stacks then
        stacks = Sources.target_down_max_stacks
    end

    return stacks
end

--- Records On Your Toes for the weapon drawn last, at most once in 3 s per side.
-- bool: is_ranged whether that weapon is the ranged one
-- ?bool: before_applied true when the draw is seen before the game applies the restore
local function _add_on_your_toes_pulse(is_ranged, before_applied)
    local drawn_t = Pulses.last_wield_t

    if drawn_t <= (is_ranged and Pulses.last_ranged_wield_t or Pulses.last_melee_wield_t) + Sources.on_your_toes_cooldown then
        return
    end

    if is_ranged then
        Pulses.last_ranged_wield_t = drawn_t
    else
        Pulses.last_melee_wield_t = drawn_t
    end

    _add_pulse(Sources.on_your_toes_fraction, true, SOURCE_ON_YOUR_TOES, before_applied)
end

--- Takes in a drawn weapon, which spends its side's stacks and restores when there were any, as the game's
-- Weapons Specialist does.
-- The second event the ranged stance queues for its own draw finds none, nor does a draw that is run again,
-- nor does taking the same weapon back in hand after a ladder or an interaction. The counter must show stacks
-- as well, because a late report can note the wrong side (see `_charge_specialist`).
-- bool: is_ranged whether the drawn weapon is the ranged one
local function _on_your_toes(is_ranged)
    local had_stacks

    if is_ranged then
        had_stacks = Pulses.has_ranged_stacks
        Pulses.has_ranged_stacks = false
    else
        had_stacks = Pulses.has_melee_stacks
        Pulses.has_melee_stacks = false
    end

    if had_stacks and _weapon_switch_stacks() > 0 then
        _add_on_your_toes_pulse(is_ranged, true)
    end
end

--- Notes which side of Weapons Specialist an own kill charges: the one of the weapon not in hand.
-- Kills with anything else in hand charge none. A client may have drawn something else by the time it hears of
-- the kill. A shot or a blow still tells which weapon it was, and if that kill's side is in hand by now, its
-- draw has restored. Bleeding, fire and explosions tell nothing, so their side can be wrong then.
-- string: attack_type attack type of the kill
local function _charge_specialist(attack_type)
    local inventory_component = Pulses.inventory_component
    local wielded_slot = inventory_component and inventory_component.wielded_slot
    local slot = wielded_slot

    if not Pulses.is_host and _now() - Pulses.last_wield_t < REPORT_DELAY then
        if attack_type == ATTACK_TYPE_MELEE then
            slot = SLOT_MELEE
        elseif attack_type == ATTACK_TYPE_RANGED then
            slot = SLOT_RANGED
        end
    end

    if slot == SLOT_MELEE then
        if wielded_slot == SLOT_RANGED then
            _add_on_your_toes_pulse(true)
        else
            Pulses.has_ranged_stacks = true
        end
    elseif slot == SLOT_RANGED then
        if wielded_slot == SLOT_MELEE then
            _add_on_your_toes_pulse(false)
        else
            Pulses.has_melee_stacks = true
        end
    end
end

--- Records Target Down! when the Focus Target died, whoever or whatever killed it.
-- The enemy is forgotten, so a second sign of the same death counts nothing. Deaths are still reported after
-- the Veteran's own body was removed, when its extensions can no longer be read.
-- param: dead_unit enemy that died
-- ?bool: before_applied true when the death is seen before the game applies the restore
local function _add_target_down_pulse(dead_unit, before_applied)
    if not Pulses.has_target_down or not dead_unit or dead_unit ~= Pulses.focus_target_unit or not ALIVE[Pulses.unit] then
        return
    end

    Pulses.focus_target_unit = nil

    if _now() < Pulses.focus_target_until then
        _add_pulse(Sources.target_down_fraction_per_stack * Pulses.focus_target_stacks, false, SOURCE_TARGET_DOWN, before_applied)
    end
end

-- ----------------------------------------------------------------------------
-- Events
-- ----------------------------------------------------------------------------

--- Records a weapon blessing proc of the local player.
-- tab: buff_extension buff extension whose proc became active
-- ?int: index index of the buff instance
Pulses.on_proc_active = function(buff_extension, index)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    local buff_instance = index and buff_extension._buffs_by_index[index]
    local template_name = buff_instance and buff_instance.template_name and buff_instance:template_name()

    if not template_name or not Sources.weapon_toughness_proc_templates[template_name] then
        return
    end

    local fraction, uses_stat_buffs = Blessings.on_proc_active(buff_instance, template_name, Sources)

    _add_pulse(fraction, uses_stat_buffs, SOURCE_BLESSING)
end

--- Records what a buff event queued for the local player restores.
-- A finished melee sweep may give Confident Strike's restore and spent ammunition Inspiring Barrage's. A
-- drawn weapon may give On Your Toes', however it was drawn: by hand, by the ranged stance, during a stun or
-- because something carried was dropped. The death of the Focus Target gives Target Down!'s; the game queues
-- that event on the server only. All of them come before the game applies the restore.
-- While the unit re-simulates after a misprediction they were counted the first time. Only draws are taken in
-- again: a client hears of a stun late, so a draw out of it can happen in the re-run alone, and one that
-- happened before finds its stacks spent.
-- tab: buff_extension buff extension the event was queued for
-- string: event proc event name
-- ?tab: params event parameters
Pulses.on_proc_event = function(buff_extension, event, params)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    if event == PROC_EVENT_WIELD or event == PROC_EVENT_WIELD_RANGED or event == PROC_EVENT_WIELD_MELEE then
        if Pulses.has_on_your_toes then
            local now = _now()

            -- A draw that is run again keeps its time, from which the cooldown counts.
            if not _is_resimulating() or now - Pulses.last_wield_t >= REPORT_DELAY then
                Pulses.last_wield_t = now
            end

            if event ~= PROC_EVENT_WIELD then
                _on_your_toes(event == PROC_EVENT_WIELD_RANGED)
            end
        end

        return
    end

    if _is_resimulating() then
        return
    end

    if event == PROC_EVENT_MINION_DEATH then
        _add_target_down_pulse(params and params.dying_unit, true)

        return
    end

    local fraction, is_late = Blessings.on_event(buff_extension, event, params, Pulses.inventory_component)

    _add_pulse(fraction, false, SOURCE_BLESSING, not is_late)
end

--- Records a replenish the game asked for on the Veteran's unit: only Field Improvisation's.
-- Medi-Packs restore on the server, so this only comes when hosting. One player with the talent improves them
-- for the whole team; without the own talent the restore is a teammate's support, not the build's.
-- param: unit unit being replenished
-- ?number: fixed_percentage restore as a fraction of maximum Toughness
-- ?bool: ignore_stat_buffs true when the restore ignores Toughness stat buffs
-- ?string: reason replenish reason
Pulses.on_replenish_percentage = function(unit, fixed_percentage, ignore_stat_buffs, reason)
    if reason ~= REASON_PROXIMITY_HEAL or not Pulses.enabled or not Pulses.has_field_improvisation or unit ~= Pulses.unit then
        return
    end

    _add_pulse(fixed_percentage, not ignore_stat_buffs, REASON_PROXIMITY_HEAL, true)
end

--- Checks whether the Focus Target died without an attack report; the HUD element calls it every frame.
-- A boss with the Combustion mark can burn to death without an attack, and one with a scripted death is never
-- reported as `died`. A client sees both in the enemy's health extension, a scripted one seconds before the
-- body goes. A despawned enemy has none any more and restores nothing.
Pulses.update = function()
    local focus_target_unit = Pulses.focus_target_unit

    if not focus_target_unit or Pulses.is_host then
        return
    end

    local health_extension = ScriptUnit.has_extension(focus_target_unit, "health_system")

    if health_extension and not health_extension:is_alive() then
        _add_target_down_pulse(focus_target_unit)
    end
end

--- Takes in an enemy that died and becomes a ragdoll.
-- When a client receives the Focus Target's death and removal in one frame, its health extension is gone
-- before `update` can see it dead.
-- param: unit the enemy
Pulses.on_minion_set_dead = function(unit)
    if not Pulses.is_host then
        _add_target_down_pulse(unit)
    end
end

--- Returns whether the ranged stance highlights an enemy, so that killing it refreshes the stance.
-- Ogryns, Monstrosities and captains need the talent that also lengthens the stance; of the others,
-- Elites and Specialists always count and ordinary ranged enemies with their own talent.
-- tab: breed enemy breed
-- tab: tags its tags
-- treturn: bool
local function _is_highlighted(breed, tags)
    if tags.ogryn or tags.monster or tags.captain or tags.cultist_captain then
        return Pulses.has_increased_stance_duration
    end

    return tags.elite or tags.special or breed.volley_fire_target and Pulses.has_ranged_roamer_outlines or false
end

--- Records what one attack report means for the Veteran's restores and timers.
-- A melee attack on the Veteran restarts Catch a Breath's cooldown. On the Veteran's own kills it
-- records the base melee restore, Out for Blood (any kill), Exhilarating Takedown (ranged
-- weakspot kills), Confirmed Kill (Elite and Specialist kills, which also start a regeneration each),
-- and the stance refresh on highlighted kills, and notes the Weapons Specialist side it charges. Target
-- Down! restores whoever kills the Focus Target, 5 % per Focus Target stack the tag used up, without stat
-- buffs; when hosting it follows its own event instead (see `on_proc_event`). The arguments are those of
-- `AttackReportManager.add_attack_result`; every machine gets the reports of every player.
-- ?tab: damage_profile damage profile of the attack
-- param: attacked_unit unit that was hit
-- param: attacking_unit unit that attacked
-- bool: hit_weakspot whether a weakspot was hit
-- string: attack_result `died` for a kill
-- string: attack_type such as `melee` or `ranged`
Pulses.on_attack_result = function(damage_profile, attacked_unit, attacking_unit, attack_direction, hit_world_position, hit_weakspot, damage, attack_result, attack_type, damage_efficiency, is_critical_strike)
    if not Pulses.enabled then
        return
    end

    local unit = Pulses.unit

    if Pulses.has_catch_a_breath and attacked_unit == unit and attack_type == ATTACK_TYPE_MELEE then
        Pulses.catch_a_breath_last_hit_t = _now()
    end

    if attack_result ~= ATTACK_RESULT_DIED then
        return
    end

    if attacking_unit ~= unit then
        if not Pulses.is_host then
            _add_target_down_pulse(attacked_unit)
        end

        return
    end

    if attack_type == ATTACK_TYPE_MELEE and Blocked.is_enemy_kill(attacking_unit, attacked_unit) then
        _add_melee_kill_pulse()
    end

    _add_pulse(Blessings.on_kill(attacked_unit, attacking_unit, damage_profile, hit_world_position, attack_type, is_critical_strike), false, SOURCE_BLESSING)

    if Pulses.has_out_for_blood then
        _add_pulse(Sources.out_for_blood_fraction, true, SOURCE_OUT_FOR_BLOOD)
    end

    if Pulses.has_exhilarating and hit_weakspot and attack_type == ATTACK_TYPE_RANGED then
        _add_pulse(Sources.exhilarating_fraction, true, SOURCE_EXHILARATING)
    end

    local is_elite_or_special = false
    local refreshes_stance = false

    if attacked_unit then
        local unit_data_extension = ScriptUnit.has_extension(attacked_unit, "unit_data_system")
        local breed = unit_data_extension and unit_data_extension.breed and unit_data_extension:breed()
        local tags = breed and breed.tags

        if tags then
            is_elite_or_special = tags.elite or tags.special
            refreshes_stance = Pulses.has_executioners_stance and Pulses.has_stance_refresh and _is_highlighted(breed, tags)
        end
    end

    if Pulses.has_confirmed_kill and is_elite_or_special then
        _add_pulse(Sources.confirmed_kill_instant_fraction, true, SOURCE_CONFIRMED_KILL)

        if confirmed_kill_first > confirmed_kill_last then
            confirmed_kill_first, confirmed_kill_last = 1, 0
        end

        confirmed_kill_last = confirmed_kill_last + 1
        confirmed_kill_ends[confirmed_kill_last] = _now() + Sources.confirmed_kill_regen_duration
    end

    if refreshes_stance then
        local now = _now()

        if now < Pulses.stance_active_until then
            Pulses.stance_active_until = now + _stance_duration()
        end
    end

    if not Pulses.is_host then
        _add_target_down_pulse(attacked_unit)
    end

    -- Last, because a draw this report is late for came after the kill's own restores.
    if Pulses.has_on_your_toes then
        _charge_specialist(attack_type)
    end
end

-- ----------------------------------------------------------------------------
-- Hooks
-- ----------------------------------------------------------------------------

-- A smart tag was created on this machine (for clients, when the server's tag arrives). The
-- server's Focus Target follows the owner's own `enemy_over_here_veteran` tags for 25 s and
-- ignores later replacements by teammates, so the enemy is remembered the same way. A tag uses up the
-- stacks held at that moment, which is what Target Down! later pays for; the game only takes them off
-- the counter in its next buff update, so they can still be read here. Tagging the same enemy again only
-- counts when more stacks were held than the last tag used.
mod:hook_safe(CLASS.SmartTagSystem, "_create_tag_locally", function(self, tag_id, template_name, tagger_unit, target_unit)
    if not Pulses.enabled or not Pulses.has_target_down or tagger_unit ~= Pulses.unit or not target_unit or template_name ~= Sources.target_down_tag_name then
        return
    end

    local stacks = _focus_target_stacks()

    if target_unit ~= Pulses.focus_target_unit or stacks > Pulses.focus_target_stacks then
        Pulses.focus_target_stacks = stacks
    end

    Pulses.focus_target_unit = target_unit
    Pulses.focus_target_until = _now() + Sources.target_down_tag_duration
end)

-- The Veteran used a combat ability. Voice of Command and Infiltrate record a shout burst, and the ranged
-- stance opens the Executioner's Stance window. The stance draws the ranged weapon itself; On Your Toes
-- counts that draw from its buff event (see `on_proc_event`). A start while the unit re-simulates is a
-- re-run of the same use.
mod:hook_safe(CLASS.ActionVeteranCombatAbility, "start", function(self, action_settings, t, time_scale, action_start_params)
    if not Pulses.enabled or self._player_unit ~= Pulses.unit or _is_resimulating() then
        return
    end

    local tweak_data = self._ability_template_tweak_data
    local class_tag = tweak_data and tweak_data.class_tag

    if class_tag == "squad_leader" or class_tag == "shock_trooper" then
        _add_burst()
    elseif (class_tag == "ranger" or class_tag == "base") and Pulses.has_executioners_stance then
        Pulses.stance_active_until = t + _stance_duration()
    end
end)

return Pulses
