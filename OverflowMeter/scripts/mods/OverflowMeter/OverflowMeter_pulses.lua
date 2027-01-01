--- Skitarii (Power Overflow) pulse tracking: discrete restores the bar cannot show while full.
-- Power Overflow only shares replenishes that land at full Toughness, where the replicated bar
-- cannot move, so discrete restores are inferred from client-side events: local attack reports
-- (melee kills, Servo-Core Recharge Engine weakspot kills, Flensing Protocols Elite and
-- Specialist kills, Voltaic Overcharge hits), weapon blessing procs, the Voltaic Emitter ability,
-- Voltaic Restoration's restore on every combat ability use, Data Sensor Protocol's restore when its
-- buff activates for a hit on the Skitarius, and Invigorating Overload's restore when the overload
-- keystone triggers. Each restore becomes a fraction of maximum Toughness and is queued for the
-- HUD element, which drains the queues every sample. `pending_fraction` holds restores that
-- landed at full and is shared as a one-sample pulse; `pending_burst_fraction` holds Voltaic
-- Overcharge's on-use restore at full and is shown as a flash; `pending_overflow` holds the
-- Toughness lost against the cap, at full or not, in Toughness points.
--
-- What the weapon blessings restore comes from `OverflowMeter_blessings.lua`, and Confident Strike's
-- chain from `OverflowMeter_chained_hits.lua`.
--
-- The overflow needs the missing Toughness from just before the game applied the restore, which
-- `OverflowMeter_headroom.lua` works out. It also decides what Power Overflow shares: like the game, only a
-- restore that filled nothing. A full bar at the event does not tell that, because the restore itself may
-- have filled it, and neither does a bar that is not full yet, because the first of a kill's restores may
-- fill it before the next one lands. The game also needs the bar to be full still one tick later, so a hit
-- right after a restore cancels the sharing there and not here. Restores the game refuses (knocked down,
-- standing in fire or gas) count for neither.
--
-- Data Sensor Protocol is one buff with one cooldown for everyone in Coherency, and it restores whoever
-- was hit. When it activates for a teammate, the Skitarius gets nothing, and nothing is counted. When
-- hosting, the game's own replenish call says who was restored, and how much was missing. A client sees
-- only the activation, so there it counts when the own health drops around the same time.
--
-- The server leaves the enemy out of most kill reports of the Servo-Skull. A client was told of that death
-- before, so for Flensing Protocols it matches every kill report, also a teammate's, with the closest death.
--
-- Three errors remain on a client. When a teammate's hit activates Data Sensor Protocol and the Skitarius
-- loses health at nearly the same moment, the restore is counted as the own one. When the own hit is healed
-- before the health is read, its restore is missed. And when the Skitarius and a teammate kill with the same
-- damage profile in nearly the same direction at the same moment, as burning does, and both reports come
-- without the enemy, one's Elite can pass for the other's.
--
-- After a misprediction the client re-simulates the local unit's last frames and queues its
-- ability and sweep events again; those are ignored, as they were counted the first time.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._pulses`. `on_proc_active`,
-- `on_proc_event`, `on_attack_result`, `on_minion_set_dead` and `on_replenish_percentage` are called from the
-- shared hooks in `OverflowMeter.lua`; the hook on the Voltaic Emitter is registered here.
-- `set_context` enables it for the local player's unit, and it ignores every event while disabled.
-- module: OverflowMeter_pulses
-- alias: Pulses
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local AttackSettings = require("scripts/settings/damage/attack_settings")
local BuffSettings = require("scripts/settings/buff/buff_settings")
local Sources = mod._sources
local Headroom = mod._headroom
local Blessings = mod._blessings
local Blocked = mod._blocked_replenish

local ScriptUnit = ScriptUnit
local Managers = Managers
local math_min = math.min
local pairs = pairs
local table_clear = table.clear
    or function (t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

local ATTACK_RESULT_DIED = AttackSettings.attack_results.died
local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local proc_events = BuffSettings.proc_events or {}
local PROC_EVENT_COMBAT_ABILITY = proc_events.on_combat_ability or "on_combat_ability"
local DEAD_STATE_NAME = "dead"
--- Replenish reason of Voltaic Overcharge, the one restore here that the "except abilities" keywords let
-- through.
local REASON_ABILITY_SHOUT = "ability_shout"
--- Replenish reason most Skitarii talents share.
local REASON_TALENT = "cryptic_talent"
--- How much a restore may fill and still count as landing at full, as a fraction of maximum Toughness. The
-- HUD element calls a bar full within the same margin.
local FULL_TOLERANCE = 0.001
local COMBAT_ABILITY_TYPE = "combat_ability"
--- Health damage below which a change counts as none.
local HEALTH_DAMAGE_EPSILON = 0.01
--- Longest time between Data Sensor Protocol's activation and the health drop that caused it, in seconds.
-- The server sends them in different messages, up to a frame apart, so either can reach a client first.
local DATA_SENSOR_WINDOW = 0.25
--- Longest time between an enemy's death and the kill report that comes without the enemy, in seconds.
-- Usually it is one server frame; a busy connection holds reports back longer.
local LOST_VICTIM_TIME = 0.5
--- How far apart the attack directions of a death and its kill report may be, squared: rounding on the way.
local DIRECTION_TOLERANCE_SQUARED = 0.05 * 0.05
--- How many deaths are kept for such reports: more than a crowd that dies while reports are held back.
local NUM_RECENT_DEATHS = 64
--- Timer value for "never happened".
local NEVER = -math.huge

--- TEMPORARY: labels of the counted sources for the solo-play comparison, matching the game's
-- reason, or the reason and the buff template that restored where several talents share one.
local SOURCE_MELEE_KILL = "melee_kill"
local SOURCE_WEAKSPOT_KILL = "cryptic_talent:cryptic_weakspot_kills_restore_toughness"
local SOURCE_DISSECTOR = "cryptic_talent:cryptic_dissector"
local SOURCE_DISCHARGE_HIT = "discharge_hit"
local SOURCE_DISCHARGE_USE = "discharge_use"
local SOURCE_BLESSING = "blessing"
local SOURCE_VOLTAIC_RESTORATION = "cryptic_talent:cryptic_coherency_toughness_on_ability"
local SOURCE_DATA_SENSOR = "cryptic_talent:cryptic_ally_coherency_defenses_toughness"
local SOURCE_OVERLOAD = "cryptic_talent:cryptic_overload_keystone"

--- Pulse state: the pending queues, the local Skitarius' unit, extensions and components,
-- whether the build has the talent behind each pulse, and the triggers followed every frame: the
-- health damage and overload stacks last seen. For Data Sensor Protocol on a client also when the health
-- last dropped, and when the buff activated without a drop so far.
local Pulses = {
    enabled = false,
    is_host = false,
    pending_fraction = 0,
    pending_burst_fraction = 0,
    pending_overflow = 0,
    unit = nil,
    buff_extension = nil,
    toughness_extension = nil,
    unit_data_extension = nil,
    health_extension = nil,
    inventory_component = nil,
    character_state_component = nil,
    assisted_state_input_component = nil,
    has_weakspot_talent = false,
    has_dissector_talent = false,
    has_discharge_toughness_talent = false,
    has_voltaic_restoration = false,
    has_data_sensor = false,
    has_overload_restore = false,
    last_health_damage = 0,
    last_overload_stacks = 0,
    health_drop_t = NEVER,
    data_sensor_t = NEVER
}

--- The game's last call for Data Sensor Protocol on the Skitarius' own unit, seen only when hosting: when
-- it came, the scaled fraction, the Toughness it asked for, its overflow, and whether it landed at full.
-- The activation right after it tells whether the own buff made the call.
local data_sensor_call = {
    t = NEVER,
    fraction = 0,
    wanted = 0,
    excess = 0,
    landed_at_full = false
}

--- The last enemy deaths on a client that no kill report named, a ring: when, the damage profile that killed,
-- the attack direction, and whether the enemy was an Elite or a Specialist. Lesser enemies are kept as well, so
-- their reports find their own death and not an Elite's nearby. `next_death` is the oldest entry, which the next
-- death overwrites.
local recent_deaths = {}
local next_death = 1

for i = 1, NUM_RECENT_DEATHS do
    recent_deaths[i] = {
        t = NEVER,
        damage_profile_name = "",
        x = 0,
        y = 0,
        z = 0,
        is_elite_or_special = false
    }
end

--- Enemies on a client whose kill report named them. They become ragdolls later, and by then their kill is
-- settled, so that death must not stand in for another report.
local reported_victims = {}

-- ----------------------------------------------------------------------------
-- Context and queues
-- ----------------------------------------------------------------------------

--- Returns whether the build has the talent that grants a buff template.
-- The game keeps a tier only for the first buff template of a talent that grants several
-- (`CharacterSheet._handle_buff_tier`), as Data Sensor Protocol does, so the passive buff itself
-- on the unit counts as well.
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

--- Returns the current gameplay time, or 0 before the gameplay timer exists.
-- treturn: number
local function _now()
    local time_manager = Managers.time

    if time_manager and time_manager.has_timer and time_manager:has_timer("gameplay") then
        return time_manager:time("gameplay")
    end

    return 0
end

--- Returns the overload keystone's current stacks, including its permanent base stack.
-- treturn: number
local function _overload_stacks()
    local buff_extension = Pulses.buff_extension

    return buff_extension and buff_extension.current_stacks and buff_extension:current_stacks(Sources.overload_stack_buff_name) or 0
end

--- Returns the health damage the Skitarius has taken, or 0 without a health extension.
-- treturn: number
local function _health_damage()
    local health_extension = Pulses.health_extension

    return health_extension and health_extension.damage_taken and health_extension:damage_taken() or 0
end

--- Keeps the game's call for Data Sensor Protocol; defined with the other events.
local _on_replenish_percentage

--- Forgets what only makes sense for the current unit and mission: Data Sensor Protocol's activation, call
-- and health drop, the recent deaths and the reported victims.
local function _forget_events()
    Pulses.health_drop_t = NEVER
    Pulses.data_sensor_t = NEVER
    data_sensor_call.t = NEVER

    for i = 1, NUM_RECENT_DEATHS do
        recent_deaths[i].t = NEVER
    end

    table_clear(reported_victims)
end

--- Enables the module for the local player's unit and caches its extensions, components and
-- talent flags. The HUD element calls it again every second while supported, so the blessings, the
-- headroom and the triggers only restart when the module was disabled or the unit changed.
-- param: unit local player unit
-- tab: buff_extension its buff extension
-- tab: toughness_extension its toughness extension
-- ?tab: talent_extension its talent extension
Pulses.set_context = function(unit, buff_extension, toughness_extension, talent_extension)
    local same_unit = Pulses.enabled and Pulses.unit == unit

    Pulses.enabled = true
    Pulses.is_host = buff_extension._is_server and true or false
    -- Only a host's replenish calls tell anything here, so a client does not follow them.
    Pulses.on_replenish_percentage = Pulses.is_host and _on_replenish_percentage or nil
    Pulses.unit = unit
    Pulses.buff_extension = buff_extension
    Pulses.toughness_extension = toughness_extension

    local unit_data_extension = ScriptUnit.has_extension(unit, "unit_data_system")
    local can_read = unit_data_extension and unit_data_extension.read_component

    Pulses.unit_data_extension = unit_data_extension
    Pulses.health_extension = ScriptUnit.has_extension(unit, "health_system")
    Pulses.inventory_component = can_read and unit_data_extension:read_component("inventory")
    Pulses.character_state_component = can_read and unit_data_extension:read_component("character_state")
    Pulses.assisted_state_input_component = can_read and unit_data_extension:read_component("assisted_state_input")
    Pulses.has_weakspot_talent = _has_talent_buff(talent_extension, buff_extension, Sources.weakspot_talent_buff_name)
    Pulses.has_dissector_talent = _has_talent_buff(talent_extension, buff_extension, Sources.dissector_talent_buff_name)
    Pulses.has_discharge_toughness_talent = _has_talent_buff(talent_extension, buff_extension, Sources.discharge_toughness_talent_buff_name)
    Pulses.has_voltaic_restoration = _has_talent_buff(talent_extension, buff_extension, Sources.voltaic_restoration_talent_buff_name)
    Pulses.has_data_sensor = _has_talent_buff(talent_extension, buff_extension, Sources.data_sensor_talent_buff_name)
    Pulses.has_overload_restore = talent_extension ~= nil and talent_extension.has_special_rule ~= nil and talent_extension:has_special_rule(Sources.overload_restore_special_rule) and true or false

    if not same_unit then
        Blessings.reset()
        Headroom.start(toughness_extension)

        Pulses.last_health_damage = _health_damage()
        Pulses.last_overload_stacks = _overload_stacks()

        _forget_events()
    end

    Blessings.refresh(buff_extension, Sources, unit_data_extension)
end

--- Disables the module and clears every queue, cached reference, talent flag and trigger.
Pulses.disable = function()
    Blessings.reset()
    Headroom.stop()

    Pulses.enabled = false
    Pulses.is_host = false
    Pulses.on_replenish_percentage = nil
    Pulses.pending_fraction = 0
    Pulses.pending_burst_fraction = 0
    Pulses.pending_overflow = 0
    Pulses.unit = nil
    Pulses.buff_extension = nil
    Pulses.toughness_extension = nil
    Pulses.unit_data_extension = nil
    Pulses.health_extension = nil
    Pulses.inventory_component = nil
    Pulses.character_state_component = nil
    Pulses.assisted_state_input_component = nil
    Pulses.has_weakspot_talent = false
    Pulses.has_dissector_talent = false
    Pulses.has_discharge_toughness_talent = false
    Pulses.has_voltaic_restoration = false
    Pulses.has_data_sensor = false
    Pulses.has_overload_restore = false
    Pulses.last_health_damage = 0
    Pulses.last_overload_stacks = 0

    _forget_events()
end

-- ----------------------------------------------------------------------------
-- Pulse recording
-- ----------------------------------------------------------------------------

--- Returns whether a restore landed at full Toughness, so that Power Overflow shares it: the game shares only
-- a restore that filled nothing.
-- number: wanted what the restore asked for, in Toughness points
-- number: excess its overflow in Toughness points
-- number: max_toughness maximum Toughness
-- treturn: bool
local function _landed_at_full(wanted, excess, max_toughness)
    return excess > 0 and wanted - excess <= FULL_TOLERANCE * max_toughness
end

--- Returns whether the game would refuse a replenish right now.
-- ?string: reason replenish reason; nil for every restore the refusing keywords do not let through
-- treturn: bool
Pulses.is_refused = function(reason)
    return Blocked.is_blocked(Pulses.character_state_component, Pulses.assisted_state_input_component, Pulses.buff_extension, reason)
end

--- Adds one counted restore's overflow to the statistics.
-- string: source TEMPORARY label of the source
-- number: wanted what the restore asked for, in Toughness points
-- number: excess its overflow in Toughness points
local function _record_overflow(source, wanted, excess)
    Pulses.pending_overflow = Pulses.pending_overflow + excess

    -- TEMPORARY: per-source figures for the solo-play comparison.
    if mod._debug_truth then
        mod._debug_truth.record_mod(source, wanted, excess)
    end
end

--- Works out a restore's overflow and adds it to the statistics.
-- number: fraction restore as a fraction of maximum Toughness
-- string: source TEMPORARY label of the source
-- ?bool: before_applied true when the restore is seen before the game applies it
-- treturn: bool whether it landed at full
local function _accumulate_overflow(fraction, source, before_applied)
    local toughness_extension = Pulses.toughness_extension

    if not toughness_extension then
        return false
    end

    local max_toughness = toughness_extension:max_toughness()
    local wanted = fraction * max_toughness
    local excess = Headroom.take(wanted, before_applied)

    _record_overflow(source, wanted, excess)

    -- TEMPORARY: per-source figures for the solo-play comparison.
    if mod._debug_truth and not before_applied then
        mod._debug_truth.record_headroom(source, wanted, toughness_extension:toughness_damage(), excess)
    end

    return _landed_at_full(wanted, excess, max_toughness)
end

--- Scales a restore by the replenish stat buffs, as the game does for restores that use stat buffs.
-- number: fraction restore as a fraction of maximum Toughness
-- treturn: number
local function _with_stat_buffs(fraction)
    local buff_extension = Pulses.buff_extension
    local stat_buffs = buff_extension and buff_extension.stat_buffs and buff_extension:stat_buffs()

    if not stat_buffs then
        return fraction
    end

    return fraction * (stat_buffs.toughness_replenish_modifier or 1) * (stat_buffs.toughness_replenish_multiplier or 1)
end

--- Records a restore the game does not refuse: its overflow always, and the restore itself when it
-- lands at full.
-- ?number: fraction restore as a fraction of maximum Toughness; ignored unless positive
-- ?bool: apply_replenish_stat_buffs scale by `toughness_replenish_modifier` and
-- `toughness_replenish_multiplier`, as the game does for restores that use stat buffs
-- ?bool: as_burst queue a restore at full as a burst instead of a pulse
-- string: source TEMPORARY label of the source
-- ?bool: before_applied true when the restore is seen before the game applies it
local function _add_pulse(fraction, apply_replenish_stat_buffs, as_burst, source, before_applied)
    if not fraction or fraction <= 0 then
        return
    end

    if Pulses.is_refused((source == SOURCE_DISCHARGE_HIT or source == SOURCE_DISCHARGE_USE) and REASON_ABILITY_SHOUT or nil) then
        return
    end

    if apply_replenish_stat_buffs then
        fraction = _with_stat_buffs(fraction)
    end

    if _accumulate_overflow(fraction, source, before_applied) then
        if as_burst then
            Pulses.pending_burst_fraction = Pulses.pending_burst_fraction + fraction
        else
            Pulses.pending_fraction = Pulses.pending_fraction + fraction
        end
    end
end

--- Records the base melee-kill restore, scaled the way the game's toughness template does.
-- The melee replenish bonus (Slaughter Protocol) adds to the replenish modifier, and the
-- replenish multiplier applies on top.
local function _add_melee_kill_pulse()
    if Pulses.is_refused(nil) then
        return
    end

    local fraction = Sources.melee_kill_base_fraction
    local buff_extension = Pulses.buff_extension
    local stat_buffs = buff_extension and buff_extension.stat_buffs and buff_extension:stat_buffs()

    if stat_buffs then
        fraction = fraction * ((stat_buffs.toughness_melee_replenish or 1) + (stat_buffs.toughness_replenish_modifier or 1) - 1) * (stat_buffs.toughness_replenish_multiplier or 1)
    end

    if fraction > 0 and _accumulate_overflow(fraction, SOURCE_MELEE_KILL) then
        Pulses.pending_fraction = Pulses.pending_fraction + fraction
    end
end

--- Returns whether the last health damage left the Skitarius standing. A hit that kills or knocks down
-- never activates Data Sensor Protocol, and the health shows that before the character state.
-- treturn: bool
local function _survived_damage()
    local component = Pulses.character_state_component

    if component and component.state_name == DEAD_STATE_NAME then
        return false
    end

    local health_extension = Pulses.health_extension

    return not health_extension.current_health or health_extension:current_health() > 0
end

--- Records Data Sensor Protocol's activation. When hosting, the game's call right before it tells whether
-- the Skitarius was restored. On a client the health decides: it dropped shortly before, or `update` waits
-- for the drop. A teammate's hit has neither, and restores the teammate.
local function _on_data_sensor_active()
    local now = _now()

    if Pulses.is_host then
        if data_sensor_call.t == now then
            data_sensor_call.t = NEVER

            _record_overflow(SOURCE_DATA_SENSOR, data_sensor_call.wanted, data_sensor_call.excess)

            if data_sensor_call.landed_at_full then
                Pulses.pending_fraction = Pulses.pending_fraction + data_sensor_call.fraction
            end
        end
    elseif now - Pulses.health_drop_t <= DATA_SENSOR_WINDOW then
        _add_pulse(Sources.data_sensor_fraction, true, false, SOURCE_DATA_SENSOR)
    else
        Pulses.data_sensor_t = now
    end
end

--- Follows the health for Data Sensor Protocol on a client: when it last dropped in a hit the Skitarius
-- survived, and whether an activation was waiting for that drop.
local function _follow_health()
    local health_damage = _health_damage()

    if health_damage > Pulses.last_health_damage + HEALTH_DAMAGE_EPSILON and _survived_damage() then
        local now = _now()

        if now - Pulses.data_sensor_t <= DATA_SENSOR_WINDOW then
            Pulses.data_sensor_t = NEVER

            _add_pulse(Sources.data_sensor_fraction, true, false, SOURCE_DATA_SENSOR)
        else
            Pulses.health_drop_t = now
        end
    end

    Pulses.last_health_damage = health_damage
end

--- Follows what no event tells; the HUD element calls it every frame, after it read the bar, so a restore is
-- seen while the bar's rise can still be told apart.
-- On a client that is the health, for Data Sensor Protocol. On every machine it is Invigorating Overload,
-- which restores 20 % when the overload keystone triggers. The trigger is the only thing that removes the
-- stacks the keystone built, all at once, and leaves its base stack, so any drop with the base stack
-- still there is one; kills later in the same sweep can already have added new stacks. The game
-- refuses both restores while knocked down or under a refusing keyword.
Pulses.update = function()
    if not Pulses.enabled then
        return
    end

    if Pulses.has_data_sensor and not Pulses.is_host then
        _follow_health()
    end

    if Pulses.has_overload_restore then
        local stacks = _overload_stacks()

        if stacks >= 1 and stacks < Pulses.last_overload_stacks then
            _add_pulse(Sources.overload_restore_fraction, true, false, SOURCE_OVERLOAD)
        end

        Pulses.last_overload_stacks = stacks
    end
end

--- Returns and clears the restores that landed at full Toughness.
-- treturn: number fraction of maximum Toughness
Pulses.consume = function()
    local pending_fraction = Pulses.pending_fraction

    Pulses.pending_fraction = 0

    return pending_fraction
end

--- Returns and clears Voltaic Overcharge's on-use restores that landed at full Toughness.
-- treturn: number fraction of maximum Toughness
Pulses.consume_burst_fraction = function()
    local pending_burst_fraction = Pulses.pending_burst_fraction

    Pulses.pending_burst_fraction = 0

    return pending_burst_fraction
end

--- Returns and clears the Toughness lost against the cap.
-- treturn: number Toughness points
Pulses.consume_overflow = function()
    local pending_overflow = Pulses.pending_overflow

    Pulses.pending_overflow = 0

    return pending_overflow
end

-- ----------------------------------------------------------------------------
-- Events
-- ----------------------------------------------------------------------------

--- Returns whether the client is re-simulating the Skitarius' last frames after a misprediction.
-- treturn: bool
local function _is_resimulating()
    local unit_data_extension = Pulses.unit_data_extension

    return unit_data_extension and unit_data_extension.is_resimulating or false
end

--- Keeps the game's call for Data Sensor Protocol on the Skitarius' own unit; `set_context` installs it as
-- `on_replenish_percentage` when hosting. The call comes just before the game applies the restore, so the
-- bar shows the hit and not yet the restore. It is no proof alone, because another Skitarius' talent makes
-- the same one: the activation that follows counts it.
-- param: unit local player unit
-- ?number: fixed_percentage requested fraction of maximum Toughness
-- ?bool: ignore_stat_buffs whether the request ignores stat buffs
-- ?string: reason replenish reason
_on_replenish_percentage = function(unit, fixed_percentage, ignore_stat_buffs, reason)
    if reason ~= REASON_TALENT or fixed_percentage ~= Sources.data_sensor_fraction or Pulses.is_refused(reason) then
        return
    end

    local fraction = _with_stat_buffs(fixed_percentage)
    local max_toughness = Pulses.toughness_extension:max_toughness()
    local wanted = fraction * max_toughness
    local excess = Headroom.take(wanted, true)

    data_sensor_call.t = _now()
    data_sensor_call.fraction = fraction
    data_sensor_call.wanted = wanted
    data_sensor_call.excess = excess
    data_sensor_call.landed_at_full = _landed_at_full(wanted, excess, max_toughness)
end

--- Records a weapon blessing proc of the local player, or Data Sensor Protocol's activation.
-- tab: buff_extension buff extension whose proc became active
-- ?int: index index of the buff instance
Pulses.on_proc_active = function(buff_extension, index)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    local buff_instance = index and buff_extension._buffs_by_index[index]
    local template_name = buff_instance and buff_instance.template_name and buff_instance:template_name()

    if template_name == Sources.data_sensor_talent_buff_name then
        return _on_data_sensor_active()
    end

    if not template_name or not Sources.weapon_toughness_proc_templates[template_name] then
        return
    end

    local fraction, uses_stat_buffs = Blessings.on_proc_active(buff_instance, template_name, Sources)

    _add_pulse(fraction, uses_stat_buffs, false, SOURCE_BLESSING)
end

--- Records what a buff event queued for the local player restores.
-- A finished melee sweep may give Confident Strike's restore, spent ammunition Inspiring Barrage's,
-- and every combat ability use gives Voltaic Restoration's. The events come before the game applies the
-- restore, and none counts while the unit re-simulates.
-- tab: buff_extension buff extension the event was queued for
-- string: event proc event name
-- ?tab: params event parameters
Pulses.on_proc_event = function(buff_extension, event, params)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    if _is_resimulating() then
        return
    end

    if event == PROC_EVENT_COMBAT_ABILITY then
        if Pulses.has_voltaic_restoration then
            _add_pulse(Sources.voltaic_restoration_fraction, true, false, SOURCE_VOLTAIC_RESTORATION, true)
        end
    else
        local fraction, is_late = Blessings.on_event(buff_extension, event, params, Pulses.inventory_component)

        _add_pulse(fraction, false, false, SOURCE_BLESSING, not is_late)
    end
end

--- Returns whether a unit is an Elite or a Specialist.
-- param: unit enemy unit
-- treturn: bool
local function _is_elite_or_special(unit)
    local unit_data_extension = ScriptUnit.has_extension(unit, "unit_data_system")
    local breed = unit_data_extension and unit_data_extension.breed and unit_data_extension:breed()
    local tags = breed and breed.tags

    return tags and (tags.elite or tags.special) and true or false
end

--- Returns whether a kill reported without its victim was an Elite or a Specialist, and forgets that death.
-- The server leaves the victim out when the enemy already became a ragdoll, as for most kills of the
-- Servo-Skull. A client was told of that death first, with the same damage profile and attack direction. It
-- takes the closest direction, and among equal ones the oldest death.
-- ?tab: damage_profile damage profile of the attack
-- ?param: attack_direction direction of the attack
-- treturn: bool
local function _take_lost_victim(damage_profile, attack_direction)
    if not damage_profile or not attack_direction then
        return false
    end

    local damage_profile_name = damage_profile.name
    local earliest_t = _now() - LOST_VICTIM_TIME
    local x, y, z = attack_direction.x, attack_direction.y, attack_direction.z
    local closest_death
    local closest_distance_squared = DIRECTION_TOLERANCE_SQUARED
    local index = next_death

    for _ = 1, NUM_RECENT_DEATHS do
        local death = recent_deaths[index]

        if death.t >= earliest_t and death.damage_profile_name == damage_profile_name then
            local dx, dy, dz = death.x - x, death.y - y, death.z - z
            local distance_squared = dx * dx + dy * dy + dz * dz

            if distance_squared < closest_distance_squared then
                closest_death = death
                closest_distance_squared = distance_squared
            end
        end

        index = index % NUM_RECENT_DEATHS + 1
    end

    if not closest_death then
        return false
    end

    closest_death.t = NEVER

    return closest_death.is_elite_or_special
end

--- Returns whether a kill report is about an Elite or a Specialist. On a client it also settles that death, so
-- it cannot stand in for another report.
-- ?param: attacked_unit unit that was killed; nil when the report came without it
-- ?tab: damage_profile damage profile of the attack
-- ?param: attack_direction direction of the attack
-- treturn: bool
local function _settle_kill(attacked_unit, damage_profile, attack_direction)
    if not attacked_unit then
        return _take_lost_victim(damage_profile, attack_direction)
    end

    if not Pulses.is_host then
        reported_victims[attacked_unit] = true
    end

    return _is_elite_or_special(attacked_unit)
end

--- Records the restores triggered by one of the local player's attack reports.
-- Any Voltaic Overcharge explosion hit restores 1 %. A kill adds the base melee restore for melee
-- kills, Servo-Core Recharge Engine for weakspot kills and Flensing Protocols for Elite and
-- Specialist kills, the Servo-Skull's included. The arguments are those of
-- `AttackReportManager.add_attack_result`.
-- ?tab: damage_profile damage profile of the attack
-- ?param: attacked_unit unit that was hit; nil on a client when the enemy already became a ragdoll
-- ?param: attacking_unit unit that attacked; only the local player's attacks count
-- bool: hit_weakspot whether a weakspot was hit
-- string: attack_result `died` for a kill
-- string: attack_type such as `melee` or `ranged`
Pulses.on_attack_result = function(damage_profile, attacked_unit, attacking_unit, attack_direction, hit_world_position, hit_weakspot, damage, attack_result, attack_type, damage_efficiency, is_critical_strike)
    if not Pulses.enabled then
        return
    end

    if attacking_unit ~= Pulses.unit then
        -- Someone else's kill restores nothing, but its death must not stand in for an own report.
        if attack_result == ATTACK_RESULT_DIED and Pulses.has_dissector_talent and not Pulses.is_host then
            _settle_kill(attacked_unit, damage_profile, attack_direction)
        end

        return
    end

    if Pulses.has_discharge_toughness_talent and damage_profile and damage_profile.name == Sources.discharge_damage_profile_name then
        _add_pulse(Sources.discharge_hit_fraction, true, false, SOURCE_DISCHARGE_HIT)
    end

    if attack_result ~= ATTACK_RESULT_DIED then
        return
    end

    if attack_type == ATTACK_TYPE_MELEE and Blocked.is_enemy_kill(attacking_unit, attacked_unit) then
        _add_melee_kill_pulse()
    end

    _add_pulse(Blessings.on_kill(attacked_unit, attacking_unit, damage_profile, hit_world_position, attack_type, is_critical_strike), false, false, SOURCE_BLESSING)

    if hit_weakspot and Pulses.has_weakspot_talent then
        _add_pulse(Sources.weakspot_kill_fraction, true, false, SOURCE_WEAKSPOT_KILL)
    end

    if Pulses.has_dissector_talent and _settle_kill(attacked_unit, damage_profile, attack_direction) then
        _add_pulse(Sources.dissector_kill_fraction, true, false, SOURCE_DISSECTOR)
    end
end

--- Returns how many combat ability charges a Voltaic Emitter use counts as, the way the game does.
-- The Mortis Trials full-charge keyword makes every use count as the maximum. Otherwise it is the
-- cost `ActionAbilityBase.start` consumed, falling back to the ability extension's last count and
-- then 1, capped at the maximum.
-- tab: action the `ActionCrypticDischarge` instance
-- treturn: number charges, 1 to the maximum
local function _discharge_charges(action)
    local max_charges = Sources.discharge_max_charges
    local buff_extension = action._buff_extension

    if buff_extension and buff_extension.has_keyword and buff_extension:has_keyword(Sources.discharge_full_charges_keyword) then
        return max_charges
    end

    local charges = action._ability_cost_at_start

    if type(charges) ~= "number" or charges < 1 then
        local ability_extension = action._ability_extension

        charges = ability_extension and ability_extension.ability_charges_used_on_activation and ability_extension:ability_charges_used_on_activation(COMBAT_ABILITY_TYPE)
    end

    if type(charges) ~= "number" or charges < 1 then
        return 1
    end

    return math_min(charges, max_charges)
end

-- Voltaic Emitter use. With Voltaic Overcharge it restores 25 % per charge spent, queued as a
-- burst. The hook runs after `ActionAbilityBase.start` has consumed the charges. A start while the unit
-- re-simulates is a re-run of the same use.
mod:hook_safe(CLASS.ActionCrypticDischarge, "start", function(self, action_settings, t, time_scale, action_start_params)
    if not Pulses.enabled or self._player_unit ~= Pulses.unit or _is_resimulating() then
        return
    end

    local talent_extension = self._talent_extension

    if talent_extension and talent_extension.has_special_rule and talent_extension:has_special_rule(Sources.discharge_restore_special_rule) then
        _add_pulse(Sources.discharge_use_fraction * _discharge_charges(self), true, true, SOURCE_DISCHARGE_USE)
    end
end)

--- Takes in an enemy that died and becomes a ragdoll.
-- A client keeps every death no report named for a moment, whoever killed the enemy, for Flensing Protocols:
-- the Servo-Skull's kill report follows without its victim. When hosting, reports are seen as the game queues
-- them, always with the victim.
-- param: unit the enemy
-- ?param: attack_direction direction of the attack that killed it
-- ?string: damage_profile_name damage profile of that attack
Pulses.on_minion_set_dead = function(unit, attack_direction, damage_profile_name)
    if Pulses.is_host or not Pulses.has_dissector_talent or not attack_direction then
        return
    end

    if reported_victims[unit] then
        reported_victims[unit] = nil

        return
    end

    local death = recent_deaths[next_death]

    next_death = next_death % NUM_RECENT_DEATHS + 1

    death.t = _now()
    death.damage_profile_name = damage_profile_name
    death.x = attack_direction.x
    death.y = attack_direction.y
    death.z = attack_direction.z
    death.is_elite_or_special = _is_elite_or_special(unit)
end

return Pulses
