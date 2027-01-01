--- Ogryn pulse tracking: the replenishes the Toughness bar cannot show, for the mission statistics.
-- The HUD element measures what fills the replicated bar, which misses the part clamped at the cap and
-- everything that lands at full. This module infers that part. Nearly all of his restores run on the server
-- only, so they are counted from what triggers them, on every machine, also when hosting:
--
-- * Attack reports: melee kills, those of a charge included.
-- * Events of his own unit: every finished sweep (Smash 'Em! for one enemy hit, The Best Defence for more),
--   every enemy a charge runs into (Stomping Boots), every shout of Loyal Protector (No Pain!), and every
--   shot and reload during Point-Blank Barrage (Bullet Bravado). Except for the shouts, a client queues them a
--   round trip before the server restores, so there `OverflowMeter_predicted.lua` holds those restores.
-- * New buffs of his own unit: the one Pained Outburst starts, and on a client the one that repeats Loyal
--   Protector's shout, because the event of the first shout stays on the server.
-- * The game's own calls for No Pain!'s regeneration, whose buff also runs on the client.
-- * `OverflowMeter_blessings.lua` for every weapon blessing.
--
-- At full Toughness it also models Steady Grip, which restores while he braces or shoots, because its
-- replenishes carry no reason to capture.
--
-- The clamped excess needs the missing Toughness from just before the game applied the restore, which
-- `OverflowMeter_headroom.lua` works out. Restores the game refuses (knocked down, standing in fire or gas)
-- are not counted; those of his abilities are ones the game still gives in fire and gas. Events seen while
-- the client re-simulates the unit after a misprediction were counted the first time.
--
-- The HUD element drains `pending_excess` each sample, in Toughness points. The Ogryn shares nothing, so the
-- burst queues of the sharing archetypes always read 0.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._pulses_ogryn`. `on_proc_active`,
-- `on_proc_event`, `on_buff_added`, `on_attack_result` and `on_replenish_percentage` are called from the
-- shared hooks in `OverflowMeter.lua`, `update` every frame by the HUD element. `set_context` enables it for
-- the local player's unit, and it ignores every event while disabled.
-- module: OverflowMeter_pulses_ogryn
-- alias: Pulses
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local AttackSettings = require("scripts/settings/damage/attack_settings")
local BuffSettings = require("scripts/settings/buff/buff_settings")
local Sources = mod._sources_ogryn
local Blocked = mod._blocked_replenish
local Headroom = mod._headroom
local Predicted = mod._predicted
local Blessings = mod._blessings
local Sweeps = mod._sweeps

local ScriptUnit = ScriptUnit
local Managers = Managers
local pairs = pairs
local table_clear = table.clear
    or function (t)
        for k in pairs(t) do
            t[k] = nil
        end
    end
local type = type

local ATTACK_RESULT_DIED = AttackSettings.attack_results.died
local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local proc_events = BuffSettings.proc_events or {}
local PROC_EVENT_HIT = proc_events.on_hit or "on_hit"
local PROC_EVENT_SWEEP_FINISH = proc_events.on_sweep_finish or "on_sweep_finish"
local PROC_EVENT_SHOOT = proc_events.on_shoot or "on_shoot"
local PROC_EVENT_SHOOT_PROJECTILE = proc_events.on_shoot_projectile or "on_shoot_projectile"
local PROC_EVENT_RELOAD = proc_events.on_reload or "on_reload"
local PROC_EVENT_LUNGE_START = proc_events.on_lunge_start or "on_lunge_start"
local PROC_EVENT_LUNGE_END = proc_events.on_lunge_end or "on_lunge_end"
local PROC_EVENT_SHOUT = proc_events.on_ogryn_shout or "on_ogryn_shout"
local KNOCKED_DOWN_STATE_NAME = "knocked_down"

--- The game's replenish reasons. Smash 'Em! and Pained Outburst share the first.
local REASON_TALENT_2 = "talent_toughness_2"
local REASON_TALENT_3 = "talent_toughness_3"
local REASON_CHARGE = "bull_rush_toughness_talent"
local REASON_SHOUT = "ogryn_taunt_restore_toughness"
local REASON_SHOUT_REGENERATION = "ogryn_taunt_restore_toughness_over_time"
local REASON_STANCE_SHOT = "ogryn_ranged_stance_shoot"
local REASON_STANCE_RELOAD = "ogryn_ranged_stance_reload"

--- Labels of the counted sources for the TEMPORARY solo-play comparison: the game's reason, with the
-- buff template that restored for the talents that share one or have none.
local SOURCE_MELEE_KILL = "melee_kill"
local SOURCE_SINGLE_HIT = REASON_TALENT_2 .. ":" .. Sources.single_hit_buff_name
local SOURCE_OUTBURST = REASON_TALENT_2 .. ":" .. Sources.outburst_buff_name
local SOURCE_BLESSING = "blessing"

--- The modelled regeneration for the TEMPORARY solo-play comparison, one part per source, with the rate it last
-- had.
local PART_BRACE = {
    label = "<nil>:" .. Sources.brace_buff_name,
    rate = 0
}
local CONTINUOUS_PARTS = {
    PART_BRACE
}

--- The enemies the running charge already hit, as keys, and those of them that are not counted yet: how many,
-- and the game's fixed time when it hit them.
local charge_targets = {}
local num_charge_hits = 0
local charge_hits_t = 0

--- Pulse state.
-- Besides the queue, whether this machine is the server, the local Ogryn's unit, extensions and components, and
-- the talent flags, it holds what a Pained Outburst restores that waits for the end of the frame, or 0.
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
    knocked_down_state_input_component = nil,
    inventory_component = nil,
    lunge_component = nil,
    alternate_fire_component = nil,
    shooting_status_component = nil,
    has_single_hit = false,
    has_multiple_hits = false,
    has_brace = false,
    has_charge = false,
    has_shout = false,
    has_stance = false,
    pending_outburst_fraction = 0
}

-- ----------------------------------------------------------------------------
-- Context and queues
-- ----------------------------------------------------------------------------

--- Returns whether the build has the talent that grants a buff template.
-- The game keeps a tier only for the first buff template of a talent that grants several
-- (`CharacterSheet._handle_buff_tier`), so the passive buff itself on the unit counts as well.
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

--- Forgets the running charge, a Pained Outburst not counted yet and the restores that wait for the bar.
local function _reset_trackers()
    Predicted.reset()
    table_clear(charge_targets)

    num_charge_hits = 0
    charge_hits_t = 0

    Pulses.pending_outburst_fraction = 0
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
    Pulses.knocked_down_state_input_component = can_read and unit_data_extension:read_component("knocked_down_state_input")
    Pulses.inventory_component = can_read and unit_data_extension:read_component("inventory")
    Pulses.lunge_component = can_read and unit_data_extension:read_component("lunge_character_state")
    Pulses.alternate_fire_component = can_read and unit_data_extension:read_component("alternate_fire")
    Pulses.shooting_status_component = can_read and unit_data_extension:read_component("shooting_status")
    Pulses.has_single_hit = _has_talent_buff(talent_extension, buff_extension, Sources.single_hit_buff_name)
    Pulses.has_multiple_hits = _has_talent_buff(talent_extension, buff_extension, Sources.multiple_hits_buff_name)
    Pulses.has_brace = _has_talent_buff(talent_extension, buff_extension, Sources.brace_buff_name)
    Pulses.has_charge = _has_talent_buff(talent_extension, buff_extension, Sources.charge_buff_name)
    Pulses.has_shout = _has_talent_buff(talent_extension, buff_extension, Sources.shout_buff_name)
    Pulses.has_stance = _has_special_rule(talent_extension, Sources.stance_rule)

    if not same_unit then
        Blessings.reset()
        Headroom.start(toughness_extension, Sources.max_regeneration_rate)
        _reset_trackers()
    end

    if not Pulses.is_host then
        Predicted.set_context(_count_restore, Pulses.character_state_component)
    end

    Blessings.refresh(buff_extension, Sources, unit_data_extension)
end

--- Disables the module and clears the queue, every cached reference, talent flag and tracker.
Pulses.disable = function()
    Blessings.reset()
    Headroom.stop()
    _reset_trackers()

    PART_BRACE.rate = 0

    Pulses.enabled = false
    Pulses.pending_excess = 0
    Pulses.unit = nil
    Pulses.is_host = false
    Pulses.buff_extension = nil
    Pulses.toughness_extension = nil
    Pulses.unit_data_extension = nil
    Pulses.character_state_component = nil
    Pulses.assisted_state_input_component = nil
    Pulses.knocked_down_state_input_component = nil
    Pulses.inventory_component = nil
    Pulses.lunge_component = nil
    Pulses.alternate_fire_component = nil
    Pulses.shooting_status_component = nil
    Pulses.has_single_hit = false
    Pulses.has_multiple_hits = false
    Pulses.has_brace = false
    Pulses.has_charge = false
    Pulses.has_shout = false
    Pulses.has_stance = false
end

--- Returns and clears the clamped excess of the restores since the last sample.
-- The HUD element calls it once per sample.
-- treturn: number Toughness points
Pulses.consume = function()
    local pending_excess = Pulses.pending_excess

    Pulses.pending_excess = 0

    return pending_excess
end

--- The Ogryn shares nothing with allies, so there is never a share burst.
-- treturn: number always 0
Pulses.consume_burst = function()
    return 0
end

--- The Ogryn has no restore that is shown as a flash.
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

--- Returns what the stat buffs multiply a restore by right now.
-- treturn: number
local function _replenish_multiplier()
    local buff_extension = Pulses.buff_extension
    local stat_buffs = buff_extension.stat_buffs and buff_extension:stat_buffs()

    if not stat_buffs then
        return 1
    end

    return (stat_buffs.toughness_replenish_modifier or 1) * (stat_buffs.toughness_replenish_multiplier or 1)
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
        wanted = wanted * _replenish_multiplier()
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
-- The melee replenish bonus (Unstoppable's per stack of Heavy Hitter) adds to the replenish modifier, and the
-- replenish multiplier applies on top.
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

--- Returns the current gameplay time, or 0 before the gameplay timer exists.
-- treturn: number
local function _now()
    local time_manager = Managers.time

    if time_manager and time_manager.has_timer and time_manager:has_timer("gameplay") then
        return time_manager:time("gameplay")
    end

    return 0
end

--- Returns whether Steady Grip restores: while he braces, while he shoots and shortly after.
-- The rule is the one of the talent's own update function. The weapon in hand does not matter.
-- treturn: bool
local function _is_bracing_or_shooting()
    local alternate_fire_component = Pulses.alternate_fire_component

    if alternate_fire_component and alternate_fire_component.is_active then
        return true
    end

    local shooting_status_component = Pulses.shooting_status_component

    return shooting_status_component and (shooting_status_component.shooting or _now() <= shooting_status_component.shooting_end_time + Sources.brace_linger) or false
end

--- Returns the rate of the running regeneration, and stores it in `continuous_parts`. Only Steady Grip is
-- modelled; No Pain!'s regeneration is captured call by call. The HUD element uses the rate only at full
-- Toughness, where the bar cannot show it.
-- treturn: number fraction of maximum Toughness per second, before stat buffs
Pulses.active_continuous_fraction = function()
    local rate = 0

    if Pulses.has_brace and _is_bracing_or_shooting() and not _is_blocked(nil) then
        rate = Sources.brace_rate
    end

    PART_BRACE.rate = rate

    return rate
end

-- ----------------------------------------------------------------------------
-- Stomping Boots
-- ----------------------------------------------------------------------------

--- Returns the game's current fixed time, or 0 without it.
-- treturn: number
local function _fixed_t()
    local extension_manager = Managers.state and Managers.state.extension

    return extension_manager and extension_manager.latest_fixed_t and extension_manager:latest_fixed_t() or 0
end

--- Records the noted hits of the charge, one restore each.
local function _count_charge_hits()
    local num_hits = num_charge_hits

    num_charge_hits = 0

    for _ = 1, num_hits do
        _add_predicted_pulse(Sources.charge_hit_fraction, true, REASON_CHARGE, REASON_CHARGE)
    end
end

--- Notes an enemy the charge hit, once per charge.
-- The game restores for a hit one fixed step later, and only if the charge still goes on. So the hits are kept
-- until their step is over, and those of the step that ends the charge (at a Monstrosity, for example) restore
-- nothing. The explosion at the end has the same damage type, but comes after the charge.
-- param: attacked_unit enemy unit
local function _note_charge_hit(attacked_unit)
    local lunge_component = Pulses.lunge_component

    if not attacked_unit or charge_targets[attacked_unit] or not lunge_component or not lunge_component.is_lunging then
        return
    end

    local fixed_t = _fixed_t()

    if num_charge_hits > 0 and fixed_t ~= charge_hits_t then
        _count_charge_hits()
    end

    charge_targets[attacked_unit] = true
    charge_hits_t = fixed_t
    num_charge_hits = num_charge_hits + 1
end

--- Ends the charge: the hits of the same fixed step restore nothing, those from before do.
local function _finish_charge()
    if num_charge_hits > 0 and _fixed_t() ~= charge_hits_t then
        _count_charge_hits()
    end

    num_charge_hits = 0
end

-- ----------------------------------------------------------------------------
-- Pained Outburst
-- ----------------------------------------------------------------------------

--- Records Pained Outburst's restore, unless he is down or about to go down.
-- Going down takes all stacks of Feel No Pain, which starts the buff as well, but the game does not restore
-- then. Unlike for other restores, being revived by an ability makes no difference.
-- number: fraction restore as a fraction of maximum Toughness, stat buffs included
local function _add_outburst_pulse(fraction)
    local character_state_component = Pulses.character_state_component
    local knocked_down_state_input_component = Pulses.knocked_down_state_input_component

    if character_state_component and character_state_component.state_name == KNOCKED_DOWN_STATE_NAME or knocked_down_state_input_component and knocked_down_state_input_component.knock_down then
        return
    end

    _add_pulse(fraction, false, REASON_TALENT_2, SOURCE_OUTBURST)
end

--- Counts what waited for the end of the frame or for the bar; the HUD element calls it every frame.
-- The last fixed step is over and did not end the charge, so the hits still noted restore. A knock-down that set
-- off Pained Outburst has reached the client by now as well.
Pulses.update = function()
    Predicted.update()

    if num_charge_hits > 0 then
        _count_charge_hits()
    end

    local outburst_fraction = Pulses.pending_outburst_fraction

    if outburst_fraction > 0 then
        Pulses.pending_outburst_fraction = 0

        _add_outburst_pulse(outburst_fraction)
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

--- Records what a finished sweep restores: Smash 'Em! when it hit one enemy, The Best Defence when it hit more.
-- Both give 15 % for a heavy attack and 5 % for a light one, once per sweep. The special melee attacks of his
-- guns are sweeps too.
-- tab: params sweep-finish event parameters
local function _add_sweep_pulse(params)
    local num_hits = Sweeps.hit_count(params)

    if num_hits > 1 then
        if Pulses.has_multiple_hits then
            _add_predicted_pulse(params.is_heavy and Sources.multiple_hits_heavy_fraction or Sources.multiple_hits_light_fraction, true, REASON_TALENT_3, REASON_TALENT_3, true)
        end
    elseif num_hits == 1 and Pulses.has_single_hit then
        _add_predicted_pulse(params.is_heavy and Sources.single_hit_heavy_fraction or Sources.single_hit_light_fraction, true, REASON_TALENT_2, SOURCE_SINGLE_HIT, true)
    end
end

--- Records what a shot or reload during Point-Blank Barrage restores.
-- The stance itself is looked up, because the buff that restores reaches a client late. The stance reloads the
-- gun when it starts, and that reload restores as well.
-- number: fraction restore as a fraction of maximum Toughness
-- string: reason the game's replenish reason
local function _add_stance_pulse(fraction, reason)
    if Pulses.buff_extension:has_buff_using_buff_template(Sources.stance_buff_name) then
        _add_predicted_pulse(fraction, true, reason, reason, true)
    end
end

--- Follows the buff events queued for the local player's unit.
-- They come before the game applies the restore, unless a blessing says otherwise: a hit the client only found
-- while re-simulating can have restored already, so it does not wait for the bar. On a client Loyal Protector's
-- two repeated shouts come with the server's own. While the unit re-simulates, all were seen before.
-- tab: buff_extension buff extension the event was queued for
-- string: event proc event name
-- ?tab: params event parameters
Pulses.on_proc_event = function(buff_extension, event, params)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension or _is_resimulating() then
        return
    end

    local fraction, is_late = Blessings.on_event(buff_extension, event, params, Pulses.inventory_component)

    if is_late then
        _add_pulse(fraction, false, nil, SOURCE_BLESSING)
    else
        _add_predicted_pulse(fraction, false, nil, SOURCE_BLESSING, true)
    end

    if event == PROC_EVENT_HIT then
        if Pulses.has_charge and params and params.damage_type == Sources.charge_damage_type then
            _note_charge_hit(params.attacked_unit)
        end
    elseif event == PROC_EVENT_SHOOT or event == PROC_EVENT_SHOOT_PROJECTILE then
        if Pulses.has_stance then
            _add_stance_pulse(Sources.stance_shot_fraction, REASON_STANCE_SHOT)
        end
    elseif event == PROC_EVENT_SWEEP_FINISH then
        if params and (Pulses.has_single_hit or Pulses.has_multiple_hits) then
            _add_sweep_pulse(params)
        end
    elseif event == PROC_EVENT_RELOAD then
        if Pulses.has_stance then
            _add_stance_pulse(Sources.stance_reload_fraction, REASON_STANCE_RELOAD)
        end
    elseif event == PROC_EVENT_SHOUT then
        if Pulses.has_shout then
            _add_pulse(Sources.shout_fraction, true, REASON_SHOUT, REASON_SHOUT, Pulses.is_host)
        end
    elseif event == PROC_EVENT_LUNGE_START then
        table_clear(charge_targets)
    elseif event == PROC_EVENT_LUNGE_END then
        _finish_charge()
    end
end

--- Records what a new buff of the local player stands for.
-- Pained Outburst's buff restores when it starts, just before it is announced here. The stat buffs are taken now:
-- the game still restores with the stack of Feel No Pain that was just lost, and the next fixed step takes it off.
-- A client counts it at the end of the frame, when it knows whether he is going down. The buff that repeats
-- Loyal Protector's shout stands for the first shout on a client.
-- tab: buff_extension buff extension that got the buff
-- tab: buff_instance the new buff
Pulses.on_buff_added = function(buff_extension, buff_instance)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    local template_name = buff_instance:template_name()

    if template_name == Sources.outburst_buff_name then
        local fraction = Sources.outburst_fraction * _replenish_multiplier()

        if Pulses.is_host then
            _add_outburst_pulse(fraction)
        else
            Pulses.pending_outburst_fraction = fraction
        end
    elseif template_name == Sources.repeat_shout_buff_name and Pulses.has_shout and not Pulses.is_host then
        _add_pulse(Sources.shout_fraction, true, REASON_SHOUT, REASON_SHOUT)
    end
end

--- Records what one of the Ogryn's own kills restores.
-- The arguments are those of `AttackReportManager.add_attack_result`.
-- ?tab: damage_profile damage profile of the attack
-- param: attacked_unit unit that was hit
-- param: attacking_unit unit that attacked; only the local player's kills count
-- param: hit_world_position where it was hit, nil when unknown
-- string: attack_result `died` for a kill
-- string: attack_type such as `melee` or `ranged`
-- bool: is_critical_strike whether the attack was a critical hit
Pulses.on_attack_result = function(damage_profile, attacked_unit, attacking_unit, attack_direction, hit_world_position, hit_weakspot, damage, attack_result, attack_type, damage_efficiency, is_critical_strike)
    if not Pulses.enabled or attacking_unit ~= Pulses.unit or attack_result ~= ATTACK_RESULT_DIED then
        return
    end

    if attack_type == ATTACK_TYPE_MELEE and Blocked.is_enemy_kill(attacking_unit, attacked_unit) then
        _add_melee_kill_pulse()
    end

    _add_pulse(Blessings.on_kill(attacked_unit, attacking_unit, damage_profile, hit_world_position, attack_type, is_critical_strike), false, nil, SOURCE_BLESSING)
end

--- Records one tick of No Pain!'s regeneration, whose buff makes the call on every machine, before the game
-- applies it. The other calls come only when hosting, and what triggers them is counted instead. While the unit
-- re-simulates, the ticks were counted the first time.
-- param: unit unit being replenished
-- ?number: fixed_percentage restore as a fraction of maximum Toughness
-- ?bool: ignore_stat_buffs true when the restore ignores Toughness stat buffs
-- ?string: reason replenish reason
Pulses.on_replenish_percentage = function(unit, fixed_percentage, ignore_stat_buffs, reason)
    if reason ~= REASON_SHOUT_REGENERATION or not Pulses.enabled or unit ~= Pulses.unit or type(fixed_percentage) ~= "number" or _is_resimulating() then
        return
    end

    _add_pulse(fixed_percentage, not ignore_stat_buffs, reason, reason, true)
end

return Pulses
