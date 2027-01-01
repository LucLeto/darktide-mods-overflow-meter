--- Zealot pulse tracking: the replenishes the Toughness bar cannot show, for the mission statistics.
-- The HUD element measures what fills the replicated bar, which misses the part clamped at the
-- cap and everything that lands at full. This module infers that part from client-side events:
-- kills in local attack reports (melee kills, heavy-attack kills and Got Your Back), weapon blessing and
-- dodge procs, Confident Strike's chained hits, Chastise the Wicked's dash, the player's own Chorus of
-- Spiritual Fortitude, and the Zealot buffs whose replenish also runs on the client (Shroudfield, the
-- in-melee regeneration, Momentum and Fanatic Rage at maximum stacks). It also models the elite-kill
-- regeneration while its buff runs and The Voice of Terra while the player shoots, because their
-- replenishes carry no reason to capture. Restores the game refuses (knocked down, standing in fire or
-- gas) are not counted.
--
-- The talents are counted the same way when hosting and as a client, with one exception: Stalwart's burst on
-- reaching maximum Fanatic Rage. When hosting, the game's own call for it is seen. A client never makes that
-- call, so there the burst is counted when the server's buff arrives.
--
-- The HUD element drains `pending_excess`, the clamped excess of every restore in Toughness
-- points, each sample. The Zealot shares nothing, so the burst queues of the sharing archetypes
-- always read 0.
--
-- The clamped excess needs the missing Toughness from just before the game applied the restore, which
-- `OverflowMeter_headroom.lua` works out. What the weapon blessings restore comes from
-- `OverflowMeter_blessings.lua`.
--
-- After a misprediction the client re-simulates the local unit's last frames, running its buffs,
-- actions and character states again. Replenish requests, sweeps, lunges and Chorus's frames seen while the
-- unit re-simulates were already counted the first time, so they are ignored.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._pulses_zealot`.
-- `on_proc_active`, `on_proc_event`, `on_buff_added`, `on_attack_result` and `on_replenish_percentage` are
-- called from the shared hooks in `OverflowMeter.lua`; the hooks for the lunge and Chorus are registered
-- here, because no other module needs them (once another archetype needs one, it has to move to the shared
-- hooks, since DMF keeps only one hook per mod and method).
-- `set_context` enables it for the local player's unit, and it ignores every event while disabled.
-- module: OverflowMeter_pulses_zealot
-- alias: Pulses
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local AttackSettings = require("scripts/settings/damage/attack_settings")
local LungeTemplates = require("scripts/settings/lunge/lunge_templates")
local Sources = mod._sources_zealot
local Blocked = mod._blocked_replenish
local Headroom = mod._headroom
local Blessings = mod._blessings

local ScriptUnit = ScriptUnit
local Managers = Managers
local pcall = pcall
local type = type

local ATTACK_RESULT_DIED = AttackSettings.attack_results.died
local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local MELEE_ATTACK_STRENGTH_HEAVY = "heavy"
--- Field of an enemy's game object that holds the game object id of its target.
local TARGET_UNIT_FIELD = "target_unit_id"

--- Labels of the counted sources: the game's replenish reason where the source has one, which
-- lets the TEMPORARY solo-play comparison set each source against the game's own figure.
local SOURCE_MELEE_KILL = "melee_kill"
local SOURCE_HEAVY_KILL = "zealot_heavy_kill"
local SOURCE_ALLY_TARGET_KILL = "zealot_melee_kills_restore_toughness_to_target"
local SOURCE_CHASTISE = "lunging"
local SOURCE_CHORUS = "zealot_channel"
local SOURCE_FANATIC_RAGE = "fanatic_rage"
local SOURCE_BLESSING = "blessing"
--- Timer value for "never happened", so the first event is never de-duplicated.
local NEVER = -math.huge

--- Pulse state.
-- Besides the queue, the local Zealot's unit and extensions, whether this machine is the server, the
-- components that tell whether a replenish is refused and whether the player shoots, and the talent flags,
-- it holds when the last counted Shroudfield restore and Chastise dash happened.
local Pulses = {
    enabled = false,
    pending_excess = 0,
    unit = nil,
    is_host = false,
    buff_extension = nil,
    toughness_extension = nil,
    unit_data_extension = nil,
    character_state_component = nil,
    assisted_state_input_component = nil,
    inventory_component = nil,
    shooting_status_component = nil,
    has_heavy_kill_talent = false,
    has_ally_target_talent = false,
    has_shooting_talent = false,
    has_fanatic_rage_burst = false,
    last_stealth_t = NEVER,
    last_lunge_t = NEVER
}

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
    return talent_extension ~= nil and talent_extension.has_special_rule ~= nil and talent_extension:has_special_rule(rule_name) and true or false
end

--- Enables the module for the local player's unit and caches its extensions, components and
-- talent flags. The HUD element calls it again every second while supported, so the timers only
-- restart when the module was disabled or the unit changed.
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
    Pulses.shooting_status_component = can_read and unit_data_extension:read_component("shooting_status")
    Pulses.has_heavy_kill_talent = _has_talent_buff(talent_extension, Sources.heavy_kill_talent_buff_name)
    Pulses.has_ally_target_talent = _has_talent_buff(talent_extension, Sources.ally_target_kill_buff_name)
    Pulses.has_shooting_talent = _has_talent_buff(talent_extension, Sources.shooting_regen_buff_name)
    Pulses.has_fanatic_rage_burst = _has_special_rule(talent_extension, Sources.fanatic_rage_toughness_rule)

    if not same_unit then
        Blessings.reset()
        Headroom.start(toughness_extension)

        Pulses.last_stealth_t = NEVER
        Pulses.last_lunge_t = NEVER
    end

    Blessings.refresh(buff_extension, Sources, unit_data_extension)
end

--- Disables the module and clears the queue, every cached reference, the talent flags and the timers.
Pulses.disable = function()
    Blessings.reset()
    Headroom.stop()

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
    Pulses.shooting_status_component = nil
    Pulses.has_heavy_kill_talent = false
    Pulses.has_ally_target_talent = false
    Pulses.has_shooting_talent = false
    Pulses.has_fanatic_rage_burst = false
    Pulses.last_stealth_t = NEVER
    Pulses.last_lunge_t = NEVER
end

--- Returns and clears the clamped excess of the restores since the last sample.
-- The HUD element calls it once per sample.
-- treturn: number Toughness points
Pulses.consume = function()
    local pending_excess = Pulses.pending_excess

    Pulses.pending_excess = 0

    return pending_excess
end

--- The Zealot shares nothing with allies, so there is never a share burst.
-- treturn: number always 0
Pulses.consume_burst = function()
    return 0
end

--- The Zealot has no burst restore of its own; Chastise counts as an ordinary restore.
-- treturn: number always 0
Pulses.consume_burst_overflow = function()
    return 0
end

-- ----------------------------------------------------------------------------
-- Pulse recording
-- ----------------------------------------------------------------------------

--- Returns whether the game would refuse a replenish for the Zealot right now.
-- ?string: reason replenish reason; nil or a label of the mod's own for a restore without one
-- treturn: bool
local function _is_blocked(reason)
    return Blocked.is_blocked(Pulses.character_state_component, Pulses.assisted_state_input_component, Pulses.buff_extension, reason)
end

--- Adds a wanted restore's overflow to the excess queue, unless the game would refuse the restore.
-- ?number: wanted wanted restore in Toughness points; ignored unless positive
-- string: source label of the source, which is the game's replenish reason where there is one
-- ?bool: before_applied true when the restore is seen before the game applies it
local function _accumulate_wanted(wanted, source, before_applied)
    if not wanted or wanted <= 0 or not Pulses.toughness_extension or _is_blocked(source) then
        return
    end

    local excess = Headroom.take(wanted, before_applied)

    Pulses.pending_excess = Pulses.pending_excess + excess

    -- TEMPORARY: per-source figures for the solo-play comparison, and what the plain bar would have
    -- given for a restore the server applied.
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
-- string: source label of the source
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
-- The melee replenish bonus (the Zealot base talent's +75 %) adds to the replenish modifier, and
-- the replenish multiplier applies on top.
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

--- Returns whether the client is re-simulating the Zealot's last frames after a misprediction.
-- treturn: bool
local function _is_resimulating()
    local unit_data_extension = Pulses.unit_data_extension

    return unit_data_extension and unit_data_extension.is_resimulating or false
end

--- Returns whether The Voice of Terra restores: while the player shoots and shortly after.
-- The rule is the one of the talent's own update function. The weapon in hand does not matter: throwing
-- knives count as shots too, and a weapon swap does not end it early.
-- treturn: bool
local function _is_shooting()
    local shooting_status_component = Pulses.shooting_status_component

    return shooting_status_component and (shooting_status_component.shooting or _now() <= shooting_status_component.shooting_end_time + Sources.shooting_regen_linger) or false
end

--- Returns the rate of the continuous sources currently running.
-- Two are modelled, because the server restores them without a reason: the elite-kill regeneration
-- from its buff (an Elite kill adds or refreshes it, the server syncs it to the client, and its update
-- function restores while it runs), and The Voice of Terra from the shooting state, which the client
-- predicts itself. Neither counts while the game refuses the replenish. The HUD element uses the rate only
-- at full Toughness, where the bar cannot show it.
-- treturn: number fraction of maximum Toughness per second, before stat buffs
Pulses.active_continuous_fraction = function()
    local buff_extension = Pulses.buff_extension

    if not Pulses.enabled or not buff_extension or not buff_extension.current_stacks then
        return 0
    end

    local rate = 0

    if buff_extension:current_stacks(Sources.elite_kill_regen_buff_name) > 0 then
        rate = Sources.elite_kill_regen_rate
    end

    if Pulses.has_shooting_talent and _is_shooting() then
        rate = rate + Sources.shooting_regen_rate
    end

    return rate > 0 and not _is_blocked(nil) and rate or 0
end

-- ----------------------------------------------------------------------------
-- Events
-- ----------------------------------------------------------------------------

--- Records a weapon blessing or Zealot talent proc of the local player.
-- `OverflowMeter_blessings.lua` says what a blessing restores. A talent proc restores its template's
-- `toughness_percentage`, scaled by the stat buffs.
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

    local talent_reason = Sources.talent_toughness_proc_templates[template_name]

    if talent_reason then
        local template = buff_instance.template and buff_instance:template()

        _add_pulse(template and template.toughness_percentage, true, talent_reason)

        return
    end

    if not Sources.weapon_toughness_proc_templates[template_name] then
        return
    end

    local fraction, uses_stat_buffs = Blessings.on_proc_active(buff_instance, template_name, Sources)

    _add_pulse(fraction, uses_stat_buffs, SOURCE_BLESSING)
end

--- Records what a buff event queued for the local player restores.
-- A finished melee sweep may give Confident Strike's restore and spent ammunition Inspiring Barrage's.
-- Both events come before the game applies the restore; while the unit re-simulates they were counted
-- the first time.
-- tab: buff_extension buff extension the event was queued for
-- string: event proc event name
-- ?tab: params event parameters
Pulses.on_proc_event = function(buff_extension, event, params)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension or _is_resimulating() then
        return
    end

    local fraction, is_late = Blessings.on_event(buff_extension, event, params, Pulses.inventory_component)

    _add_pulse(fraction, false, SOURCE_BLESSING, not is_late)
end

--- Returns whether an enemy's target was somebody other than the Zealot when it died.
-- The server writes an enemy's target into the enemy's game object with every change, and its death does
-- not clear it. The kill is reported in the server frame in which it happens, before the enemy's game object
-- is taken away. A client finds the enemy of the report by that object, so while it has the enemy it can
-- read the target. When a full send queue delays the report the enemy may be gone; that kill is left out.
-- param: attacked_unit enemy unit, nil when the server no longer had it when it sent the report
-- treturn: bool
local function _targeted_someone_else(attacked_unit)
    local state_managers = Managers.state
    local unit_spawner = state_managers and state_managers.unit_spawner
    local game_session_manager = state_managers and state_managers.game_session
    local game_object_id = attacked_unit and unit_spawner and unit_spawner:game_object_id(attacked_unit)
    local game_session = game_object_id and game_session_manager and game_session_manager:game_session()

    if not game_session or not GameSession.has_game_object_field(game_session, game_object_id, TARGET_UNIT_FIELD) then
        return false
    end

    local target_unit = unit_spawner:unit(GameSession.game_object_field(game_session, game_object_id, TARGET_UNIT_FIELD))

    return target_unit ~= nil and target_unit ~= Pulses.unit
end

--- Records what one of the Zealot's own kills restores.
-- Melee kills add the base melee restore, and Got Your Back's own part when the enemy was after somebody
-- else. Heavy-attack kills add the heavy-kill talent's restore.
-- The arguments are those of `AttackReportManager.add_attack_result`.
-- ?tab: damage_profile damage profile of the attack
-- param: attacked_unit unit that was hit
-- param: attacking_unit unit that attacked; only the local player's kills count
-- string: attack_result `died` for a kill
-- string: attack_type such as `melee` or `ranged`
Pulses.on_attack_result = function(damage_profile, attacked_unit, attacking_unit, attack_direction, hit_world_position, hit_weakspot, damage, attack_result, attack_type, damage_efficiency, is_critical_strike)
    if not Pulses.enabled or attacking_unit ~= Pulses.unit or attack_result ~= ATTACK_RESULT_DIED then
        return
    end

    if attack_type == ATTACK_TYPE_MELEE and Blocked.is_enemy_kill(attacking_unit, attacked_unit) then
        _add_melee_kill_pulse()
    end

    _add_pulse(Blessings.on_kill(attacked_unit, attacking_unit, damage_profile, hit_world_position, attack_type, is_critical_strike), false, SOURCE_BLESSING)

    if Pulses.has_heavy_kill_talent and damage_profile and damage_profile.melee_attack_strength == MELEE_ATTACK_STRENGTH_HEAVY then
        _add_pulse(Sources.heavy_kill_fraction, true, SOURCE_HEAVY_KILL)
    end

    if Pulses.has_ally_target_talent and attack_type == ATTACK_TYPE_MELEE and _targeted_someone_else(attacked_unit) then
        _add_pulse(Sources.ally_target_kill_fraction, true, SOURCE_ALLY_TARGET_KILL)
    end
end

--- Records a replenish the game asked for on the local player's unit.
-- Only the whitelisted Zealot reasons count, and none while the unit re-simulates. Shroudfield's
-- restore runs in a predicted buff, so a second one shortly after the first is a server
-- correction re-adding the buff and is ignored.
-- param: unit unit being replenished
-- ?number: fixed_percentage restore as a fraction of maximum Toughness
-- ?bool: ignore_stat_buffs true when the restore ignores Toughness stat buffs
-- ?string: reason replenish reason
Pulses.on_replenish_percentage = function(unit, fixed_percentage, ignore_stat_buffs, reason)
    if not Pulses.enabled or unit ~= Pulses.unit or type(fixed_percentage) ~= "number" or not reason or not Sources.replenish_capture_reasons[reason] or _is_resimulating() then
        return
    end

    if reason == Sources.stealth_capture_reason then
        local now = _now()

        if now < Pulses.last_stealth_t + Sources.stealth_dedupe_window then
            return
        end

        Pulses.last_stealth_t = now
    end

    _add_pulse(fixed_percentage, not ignore_stat_buffs, reason, true)
end

--- Records Stalwart's burst on a client. Reaching maximum Fanatic Rage gives the burst and then the buff,
-- unless that was up already. Further kills only renew the buff and do not come here. When hosting, the
-- replenish hook has already seen the burst.
-- tab: buff_extension buff extension that got the buff
-- tab: buff_instance the new buff
Pulses.on_buff_added = function(buff_extension, buff_instance)
    if not Pulses.has_fanatic_rage_burst or Pulses.is_host or buff_extension ~= Pulses.buff_extension then
        return
    end

    if buff_instance:template_name() == Sources.fanatic_rage_buff_name then
        _add_pulse(Sources.fanatic_rage_burst_fraction, true, SOURCE_FANATIC_RAGE)
    end
end

-- ----------------------------------------------------------------------------
-- Hooks
-- ----------------------------------------------------------------------------

-- A lunge started. Chastise the Wicked's dash restores its lunge template's
-- `restore_toughness` (50 %, without stat buffs) on the server only, so it is recorded here from
-- the client's own lunging state. A start while the unit re-simulates, or within a short window of
-- the last one, is a re-run of the same dash. The hook names the class, so DMF applies it once the
-- class exists.
mod:hook_safe("PlayerCharacterStateLunging", "on_enter", function(self, unit, dt, t, previous_state, params)
    if not Pulses.enabled or unit ~= Pulses.unit or _is_resimulating() then
        return
    end

    local component = self._lunge_character_state_component
    local template_name = component and component.lunge_template
    local lunge_template = template_name and LungeTemplates[template_name]
    local restore_toughness = lunge_template and lunge_template.restore_toughness

    if not restore_toughness then
        return
    end

    local now = type(t) == "number" and t or _now()

    if now < Pulses.last_lunge_t + Sources.lunge_dedupe_window then
        return
    end

    Pulses.last_lunge_t = now

    _add_pulse(restore_toughness, false, SOURCE_CHASTISE)
end)

--- Records what one frame of the player's own Chorus of Spiritual Fortitude restores.
-- The action restores a little every frame, more in its first one, and a larger part with every tick. The
-- order is the game's. A tick also raises maximum Toughness, but only after its restore.
-- tab: action the `ActionZealotChannel` instance, before it runs the frame
-- number: dt fixed frame time
-- number: t fixed gameplay time
local function _add_chorus_frame(action, dt, t)
    _add_pulse(action._num_ticks == 0 and Sources.chorus_rate * Sources.chorus_first_frame_factor * dt or Sources.chorus_rate * dt, true, SOURCE_CHORUS, true)

    if t >= action._next_tick_t then
        _add_pulse(Sources.chorus_tick_fraction, true, SOURCE_CHORUS, true)
    end
end

-- A frame of Chorus of Spiritual Fortitude. Only the server restores, but the client runs the same action
-- with the same ticks, so both count from here and the replenish hook leaves the reason alone. That
-- way another Zealot's Chorus is never taken for the player's own, not even by a host while both sing. The
-- frame is counted before the original runs, because a host restores and raises maximum Toughness in it.
-- The counting is protected, so an error in it can never stop the ability.
mod:hook("ActionZealotChannel", "fixed_update", function(func, self, dt, t, time_in_action, frame)
    if Pulses.enabled and self._player_unit == Pulses.unit and not _is_resimulating() then
        pcall(_add_chorus_frame, self, dt, t)
    end

    return func(self, dt, t, time_in_action, frame)
end)

return Pulses
