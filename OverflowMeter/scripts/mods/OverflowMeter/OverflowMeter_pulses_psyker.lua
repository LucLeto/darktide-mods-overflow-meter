--- Psyker pulse tracking: the replenishes the Toughness bar cannot show, for the mission statistics.
-- The HUD element measures what fills the replicated bar, which misses the part clamped at the
-- cap and everything that lands at full. This module infers that part from client-side signals:
-- kills and hits in local attack reports (melee kills, Soulstealer's warp kills and Warp
-- Expenditure's per-hit restore), weapon blessing procs, Confident Strike's chained hits, the
-- Peril changes Quietude converts, the blitz uses Psychic Leeching restores for, and the Psyker
-- buffs whose replenish also runs on the client (Mettle, Souldrinker, Scrier's Gaze, Warp
-- Expenditure's weakspot-kill regeneration, and the Telekine Dome's for the Psyker's own dome). It
-- also models Disrupt Destiny's marked-kill restore and Essence Harvest's regeneration while their
-- buffs run: the first replenish carries no reason to capture, the second runs on the server only.
-- Restores the game refuses (knocked down, standing in fire or gas) are not counted.
--
-- Soulstealer, Warp Expenditure's per-hit restore, Quietude and Psychic Leeching are proc
-- functions of buffs the game does not predict, so only the server runs them. They are counted
-- from their triggers on every machine, also when hosting, so solo play checks the same path a
-- client uses. Quietude converts every Peril change the game reports to the buff system, and those
-- reports are queued on the client too, so the module follows them; Peril changes they did not
-- cover (a correction from the server, or a talent that changes Peril on the server only) are
-- taken from the Peril itself each frame. Psychic Leeching needs a charge of Empowered Psionics,
-- and only the server knows those. When hosting, the module reads the game's own count. A client
-- keeps its own: it plays its frames before the server does and hears of a new charge after it, so
-- a blitz use waits until the server has handled it.
--
-- The HUD element drains `pending_excess`, the clamped excess of every restore in Toughness
-- points, each sample. The Psyker shares nothing, so the burst queues of the sharing archetypes
-- always read 0.
--
-- The clamped excess needs the missing Toughness from just before the game applied the restore, which
-- `OverflowMeter_headroom.lua` works out. What the weapon blessings restore comes from
-- `OverflowMeter_blessings.lua`.
--
-- After a misprediction the client re-simulates the local unit's last frames, running its buffs
-- and Peril again. Replenish requests, sweeps, blitz uses and Peril reports seen while the unit
-- re-simulates were already counted the first time, so they are ignored.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._pulses_psyker`.
-- `on_proc_active`, `on_proc_event`, `on_attack_result` and `on_replenish_percentage` are called
-- from the shared hooks in `OverflowMeter.lua`, `update` every frame by the HUD element.
-- `set_context` enables it for the local player's unit, and it ignores every event while disabled.
-- module: OverflowMeter_pulses_psyker
-- alias: Pulses
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local AttackSettings = require("scripts/settings/damage/attack_settings")
local BuffSettings = require("scripts/settings/buff/buff_settings")
local Sources = mod._sources_psyker
local Blocked = mod._blocked_replenish
local Headroom = mod._headroom
local Blessings = mod._blessings

local ScriptUnit = ScriptUnit
local Managers = Managers
local type = type

local proc_events = BuffSettings.proc_events or {}

local ATTACK_RESULT_DIED = AttackSettings.attack_results.died
local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local PROC_EVENT_WARP_CHARGE_CHANGED = proc_events.on_warp_charge_changed or "on_warp_charge_changed"
local PROC_EVENT_HIT = proc_events.on_hit or "on_hit"
local PROC_EVENT_CHAIN_LIGHTNING_START = proc_events.on_chain_lightning_start or "on_chain_lightning_start"
local PROC_EVENT_CHAIN_LIGHTNING_FINISH = proc_events.on_chain_lightning_finish or "on_chain_lightning_finish"
local PROC_EVENT_ACTION_DAMAGE_TARGET = proc_events.on_action_damage_target or "on_action_damage_target"
local PROC_EVENT_SHOOT_PROJECTILE = proc_events.on_shoot_projectile or "on_shoot_projectile"
--- Damage type of the blitz Brain Burst, which Empowered Psionics tells it by.
local DAMAGE_TYPE_SMITE = "smite"
local WARP_CHARGE_EXPLODING = "exploding"
--- Peril change below which the Peril and the reports count as agreeing (rounding only).
local PERIL_EPSILON = 1e-6

--- Labels of the counted sources: the game's replenish reason where the source has one, which
-- lets the TEMPORARY solo-play comparison set each source against the game's own figure. Warp
-- Expenditure's per-hit restore has its own label, so the comparison can tell it from the
-- regeneration that shares its reason, and so do the Peril changes no report covered. The game
-- gives no reason for Psychic Leeching, so it is counted under the label of the weapon blessings.
local SOURCE_MELEE_KILL = "melee_kill"
local SOURCE_WARP_KILL = "talent_toughness_2"
local SOURCE_MELEE_HIT = "psyker_melee_hit"
local SOURCE_WARP_GENERATION = "toughness_on_warp_generation"
local SOURCE_VENT = "toughness_on_vent"
local SOURCE_WARP_GENERATION_RESIDUAL = "warp_generation_residual"
local SOURCE_VENT_RESIDUAL = "vent_residual"
local SOURCE_BLESSING = "blessing"
local SOURCE_ESSENCE_HARVEST = "talent_toughness_1"
local SOURCE_CONTINUOUS_MODEL = "continuous_model"
--- Timer value for "never happened", so the first hit always starts an attack.
local NEVER = -math.huge

--- Blitz uses of a client that wait for the server's state, oldest first: the event and the frame it
-- was made in. They wait a fraction of a second, so the most kept at once is never reached unless
-- the connection stalls.
local MAX_WAITING_USES = 16
local waiting_events = {}
local waiting_frames = {}
local num_waiting_uses = 0

for i = 1, MAX_WAITING_USES do
    waiting_events[i] = false
    waiting_frames[i] = 0
end

--- Pulse state.
-- Besides the queue and the local Psyker's unit, extensions, components and talent flags, it
-- holds the Peril seen last frame, whether it was exploding and how much the Peril reports since
-- then changed it, when the last swing's first hit landed, and for Psychic Leeching the buff that
-- shows the charges of Empowered Psionics, the most there can be, and a client's own count of them
-- with the new ones it has yet to add. `continuous_source` labels the modelled regeneration for the
-- TEMPORARY solo-play comparison.
local Pulses = {
    enabled = false,
    continuous_source = SOURCE_CONTINUOUS_MODEL,
    pending_excess = 0,
    unit = nil,
    buff_extension = nil,
    toughness_extension = nil,
    unit_data_extension = nil,
    warp_charge_component = nil,
    character_state_component = nil,
    assisted_state_input_component = nil,
    inventory_component = nil,
    has_warp_kill_talent = false,
    has_melee_hit_talent = false,
    has_warp_generation_talent = false,
    has_vent_talent = false,
    has_empowered_restore = false,
    empowered_buff_name = nil,
    empowered_max_charges = 0,
    empowered_charges = 0,
    new_charges = 0,
    last_warp_charge = 0,
    last_warp_charge_exploding = false,
    reported_warp_change = 0,
    last_melee_attack_t = NEVER
}

-- ----------------------------------------------------------------------------
-- Context and queues
-- ----------------------------------------------------------------------------

--- Returns whether the build has the talent that grants a buff template.
-- The game keeps a tier only for the first buff template of a talent that grants several
-- (`CharacterSheet._handle_buff_tier`), and Quietude grants two, so the passive buff itself on the
-- unit counts as well.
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

--- Returns the last frame a client has the server's state of.
-- treturn: ?int nil when hosting
local function _received_frame()
    local unit_data_extension = Pulses.unit_data_extension

    return unit_data_extension and unit_data_extension.last_received_fixed_frame and unit_data_extension:last_received_fixed_frame() or nil
end

--- Enables the module for the local player's unit and caches its extensions, components and
-- talent flags. The HUD element calls it again every second while supported, so the Peril, attack
-- and charge trackers only restart when the module was disabled or the unit changed.
-- param: unit local player unit
-- tab: buff_extension its buff extension
-- tab: toughness_extension its toughness extension
-- ?tab: talent_extension its talent extension
Pulses.set_context = function(unit, buff_extension, toughness_extension, talent_extension)
    local same_unit = Pulses.enabled and Pulses.unit == unit

    Pulses.enabled = true
    Pulses.unit = unit
    Pulses.buff_extension = buff_extension
    Pulses.toughness_extension = toughness_extension

    local unit_data_extension = ScriptUnit.has_extension(unit, "unit_data_system")
    local can_read = unit_data_extension and unit_data_extension.read_component
    local warp_charge_component = can_read and unit_data_extension:read_component("warp_charge")

    Pulses.unit_data_extension = unit_data_extension
    Pulses.warp_charge_component = warp_charge_component
    Pulses.character_state_component = can_read and unit_data_extension:read_component("character_state")
    Pulses.assisted_state_input_component = can_read and unit_data_extension:read_component("assisted_state_input")
    Pulses.inventory_component = can_read and unit_data_extension:read_component("inventory")
    Pulses.has_warp_kill_talent = _has_talent_buff(talent_extension, buff_extension, Sources.warp_kill_talent_buff_name)
    Pulses.has_melee_hit_talent = _has_talent_buff(talent_extension, buff_extension, Sources.melee_hit_talent_buff_name)
    Pulses.has_warp_generation_talent = _has_talent_buff(talent_extension, buff_extension, Sources.warp_generation_talent_buff_name)
    Pulses.has_vent_talent = _has_talent_buff(talent_extension, buff_extension, Sources.vent_talent_buff_name)

    local has_empowered_restore = buff_extension.current_stacks ~= nil and _has_special_rule(talent_extension, Sources.empowered_restore_rule)
    local has_increased_charges = _has_special_rule(talent_extension, Sources.empowered_increased_rule)
    local empowered_buff_name = has_increased_charges and Sources.empowered_increased_buff_name or Sources.empowered_buff_name

    if not same_unit or has_empowered_restore ~= Pulses.has_empowered_restore or empowered_buff_name ~= Pulses.empowered_buff_name then
        Pulses.has_empowered_restore = has_empowered_restore
        Pulses.empowered_buff_name = empowered_buff_name
        Pulses.empowered_max_charges = has_increased_charges and Sources.empowered_increased_max_charges or Sources.empowered_max_charges
        Pulses.empowered_charges = has_empowered_restore and buff_extension:current_stacks(empowered_buff_name) or 0
        Pulses.new_charges = 0
        num_waiting_uses = 0
    end

    if not same_unit then
        Blessings.reset()
        Headroom.start(toughness_extension)

        if Pulses.has_warp_kill_talent or Pulses.has_melee_hit_talent then
            Sources.prepare_profiles()
        end

        Pulses.last_warp_charge = warp_charge_component and warp_charge_component.current_percentage or 0
        Pulses.last_warp_charge_exploding = false
        Pulses.reported_warp_change = 0
        Pulses.last_melee_attack_t = NEVER
    end

    Blessings.refresh(buff_extension, Sources, unit_data_extension)
end

--- Disables the module and clears the queue, every cached reference, talent flag and tracker.
Pulses.disable = function()
    Blessings.reset()
    Headroom.stop()

    Pulses.enabled = false
    Pulses.continuous_source = SOURCE_CONTINUOUS_MODEL
    Pulses.pending_excess = 0
    Pulses.unit = nil
    Pulses.buff_extension = nil
    Pulses.toughness_extension = nil
    Pulses.unit_data_extension = nil
    Pulses.warp_charge_component = nil
    Pulses.character_state_component = nil
    Pulses.assisted_state_input_component = nil
    Pulses.inventory_component = nil
    Pulses.has_warp_kill_talent = false
    Pulses.has_melee_hit_talent = false
    Pulses.has_warp_generation_talent = false
    Pulses.has_vent_talent = false
    Pulses.has_empowered_restore = false
    Pulses.empowered_buff_name = nil
    Pulses.empowered_max_charges = 0
    Pulses.empowered_charges = 0
    Pulses.new_charges = 0
    Pulses.last_warp_charge = 0
    Pulses.last_warp_charge_exploding = false
    Pulses.reported_warp_change = 0
    Pulses.last_melee_attack_t = NEVER
    num_waiting_uses = 0
end

--- Returns and clears the clamped excess of the restores since the last sample.
-- The HUD element calls it once per sample.
-- treturn: number Toughness points
Pulses.consume = function()
    local pending_excess = Pulses.pending_excess

    Pulses.pending_excess = 0

    return pending_excess
end

--- The Psyker shares nothing with allies, so there is never a share burst.
-- treturn: number always 0
Pulses.consume_burst = function()
    return 0
end

--- The Psyker has no burst restore of its own.
-- treturn: number always 0
Pulses.consume_burst_overflow = function()
    return 0
end

-- ----------------------------------------------------------------------------
-- Pulse recording
-- ----------------------------------------------------------------------------

--- Returns whether the game would refuse a replenish for the Psyker right now.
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

-- ----------------------------------------------------------------------------
-- Continuous sources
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

--- Returns whether the client is re-simulating the Psyker's last frames after a misprediction.
-- treturn: bool
local function _is_resimulating()
    local unit_data_extension = Pulses.unit_data_extension

    return unit_data_extension and unit_data_extension.is_resimulating or false
end

--- Returns the rate of the continuous sources currently running.
-- Two are modelled from their buffs, which the server syncs to the client: Disrupt Destiny, whose
-- marked kill adds a bonus buff that restores its share every frame for 2.5 s, and Essence
-- Harvest, whose buff restores every frame for 5 s after a Warp Charge is gained. The two
-- keystones exclude each other. Neither restores while the game refuses the replenish. The HUD
-- element uses the rate only at full Toughness, where the bar cannot show it.
-- treturn: number fraction of maximum Toughness per second, before stat buffs
Pulses.active_continuous_fraction = function()
    local buff_extension = Pulses.buff_extension

    if not Pulses.enabled or not buff_extension or not buff_extension.current_stacks or _is_blocked(nil) then
        return 0
    end

    local fraction = 0

    if buff_extension:current_stacks(Sources.marked_kill_bonus_buff_name) > 0 then
        fraction = fraction + Sources.marked_kill_regen_rate
        Pulses.continuous_source = SOURCE_CONTINUOUS_MODEL
    end

    if buff_extension:current_stacks(Sources.essence_harvest_buff_name) > 0 then
        fraction = fraction + Sources.essence_harvest_regen_rate
        Pulses.continuous_source = SOURCE_ESSENCE_HARVEST
    end

    return fraction
end

--- Records a Peril change for Quietude, at the amount and sign the game converts.
-- ?number: change new Peril less the old, as a fraction
-- string: generation_source label when the Peril rose
-- string: vent_source label when it fell
-- ?bool: before_applied true when the change is seen before the game applies the restore
local function _add_quietude_pulse(change, generation_source, vent_source, before_applied)
    if change > 0 then
        if Pulses.has_warp_generation_talent then
            _add_pulse(change * Sources.quietude_multiplier, true, generation_source, before_applied)
        end
    elseif change < 0 and Pulses.has_vent_talent then
        _add_pulse(-change * Sources.quietude_multiplier, true, vent_source, before_applied)
    end
end

--- Returns how many charges of Empowered Psionics the game itself counts. Only the server knows them.
-- treturn: number
local function _host_charges()
    local buffs = Pulses.buff_extension:buffs()
    local passive_buff_names = Sources.empowered_passive_buff_names

    for i = 1, #buffs do
        local instance = buffs[i]

        if passive_buff_names[instance:template_name()] then
            return instance:template_data().charges or 0
        end
    end

    return 0
end

--- Adds the charges a client heard of to its count, up to the most there can be.
local function _take_new_charges()
    if Pulses.new_charges == 0 then
        return
    end

    local charges = Pulses.empowered_charges + Pulses.new_charges

    Pulses.empowered_charges = charges < Pulses.empowered_max_charges and charges or Pulses.empowered_max_charges
    Pulses.new_charges = 0
end

--- Counts what a use of the blitz restores with Psychic Leeching. The start of a Smite cast restores
-- and its end takes the charge; a Brain Burst hit and an Assail throw do both at once. The game
-- restores the same to everyone in Coherency, the Psyker included.
-- string: event proc event name
-- number: charges charges of Empowered Psionics the use finds
-- bool: before_applied true when hosting, where the game applies the restore after the event
local function _add_blitz_pulse(event, charges, before_applied)
    if charges >= 1 and event ~= PROC_EVENT_CHAIN_LIGHTNING_FINISH then
        _add_pulse(Sources.empowered_restore_fraction, true, SOURCE_BLESSING, before_applied)
    end
end

--- Counts the oldest waiting blitz use of a client and takes its charge.
-- The server handles a use together with the kills of the same tick, in the order they came. The last
-- hit of a Smite cast kills before the cast ends, so the end takes a charge that hit gave. Whatever
-- else kills in the tick of a use comes after it: a Brain Burst's own kill, a knife or a burn.
--
-- The stacks of the buff that shows the charges are no substitute for the module's count of them: a
-- stack gained during a cast that started without one stays when the cast ends, although the server
-- uses up its charge.
local function _apply_waiting_use()
    local event = waiting_events[1]

    num_waiting_uses = num_waiting_uses - 1

    for i = 1, num_waiting_uses do
        waiting_events[i] = waiting_events[i + 1]
        waiting_frames[i] = waiting_frames[i + 1]
    end

    if event == PROC_EVENT_CHAIN_LIGHTNING_FINISH then
        _take_new_charges()
    end

    local charges = Pulses.empowered_charges

    _add_blitz_pulse(event, charges, false)

    if charges >= 1 and event ~= PROC_EVENT_CHAIN_LIGHTNING_START then
        Pulses.empowered_charges = charges - 1
    end
end

--- Counts the blitz uses the server has handled, and follows the Psyker's Peril every frame for the
-- changes no Peril report covered.
-- The server handles a use one frame after the one it was made in, so its state must be past that. The
-- buff that shows the charges of Empowered Psionics never has fewer stacks than there are charges.
-- When it has, a use was missed, such as one only seen while the unit re-simulated. While a use waits
-- that says nothing: its stack can go before the server's state arrives.
--
-- The reports counted in `on_proc_event` are subtracted from the change since last frame. What
-- remains is a correction from the server or a change a talent made on the server only, and it
-- counts the same way, except that the bar may already show its restore. Peril cleared after Perils
-- of the Warp is skipped: the game clears it without a report. The Peril is followed without the
-- talent too, so a change of talents never counts the gap as one change.
Pulses.update = function()
    if not Pulses.enabled then
        return
    end

    if num_waiting_uses > 0 then
        local received_frame = _received_frame()

        while num_waiting_uses > 0 and (not received_frame or waiting_frames[1] < received_frame) do
            _apply_waiting_use()
        end
    end

    _take_new_charges()

    if Pulses.empowered_charges > 0 and num_waiting_uses == 0 then
        local stacks = Pulses.buff_extension:current_stacks(Pulses.empowered_buff_name)

        if Pulses.empowered_charges > stacks then
            Pulses.empowered_charges = stacks
        end
    end

    local component = Pulses.warp_charge_component

    if not component then
        return
    end

    local current = component.current_percentage or 0
    local was_exploding = Pulses.last_warp_charge_exploding
    local residual = current - Pulses.last_warp_charge - Pulses.reported_warp_change

    Pulses.last_warp_charge = current
    Pulses.last_warp_charge_exploding = component.state == WARP_CHARGE_EXPLODING
    Pulses.reported_warp_change = 0

    if residual > PERIL_EPSILON or (residual < -PERIL_EPSILON and not was_exploding) then
        _add_quietude_pulse(residual, SOURCE_WARP_GENERATION_RESIDUAL, SOURCE_VENT_RESIDUAL)
    end
end

-- ----------------------------------------------------------------------------
-- Events
-- ----------------------------------------------------------------------------

--- Records a weapon blessing proc of the local player.
-- `OverflowMeter_blessings.lua` says what each restores.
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

    _add_pulse(fraction, uses_stat_buffs, SOURCE_BLESSING)
end

--- Notes a use of the blitz for Psychic Leeching. When hosting it counts at once: the player's buffs
-- run before the actions of a tick, so the game's count of the charges is the one this use finds. A
-- client's use waits until the server has handled it. The Surge Staff's lightning sends no such events.
-- string: event proc event name
-- ?tab: params event parameters
local function _on_blitz_event(event, params)
    if event == PROC_EVENT_ACTION_DAMAGE_TARGET then
        if not params or params.damage_type ~= DAMAGE_TYPE_SMITE then
            return
        end
    elseif event == PROC_EVENT_SHOOT_PROJECTILE then
        if not params or not Sources.is_blitz_projectile(params.projectile_template_name) then
            return
        end
    elseif event ~= PROC_EVENT_CHAIN_LIGHTNING_START and event ~= PROC_EVENT_CHAIN_LIGHTNING_FINISH then
        return
    end

    if not _received_frame() then
        _add_blitz_pulse(event, _host_charges(), true)

        return
    end

    if num_waiting_uses == MAX_WAITING_USES then
        _apply_waiting_use()
    end

    -- the unit data counts a frame at its end, so this one is one more
    num_waiting_uses = num_waiting_uses + 1
    waiting_events[num_waiting_uses] = event
    waiting_frames[num_waiting_uses] = Pulses.unit_data_extension:last_fixed_frame() + 1
end

-- A player's unit got a buff or another stack of one; on a client this is also how the server's buffs
-- arrive. A new stack of the buff that shows the charges of Empowered Psionics is a new charge. It is
-- only noted here, because `_apply_waiting_use` and `update` add it in the server's order. Reading the
-- stacks each frame instead would miss one that comes in the frame another is removed.
mod:hook_safe(CLASS.PlayerUnitBuffExtension, "_add_buff", function(self, template)
    if not Pulses.has_empowered_restore or self ~= Pulses.buff_extension or template.name ~= Pulses.empowered_buff_name then
        return
    end

    Pulses.new_charges = Pulses.new_charges + 1
end)

--- Records what a buff event queued for the local player restores.
-- A Peril change feeds Quietude. The report's `percentage_change` is the old Peril less the new,
-- the amount Quietude converts, and it is noted for the frame's leftover in `update`. Reports while
-- the unit re-simulates are skipped altogether: the game sets the Peril back first, so they only
-- repeat changes that were counted the first time. A finished melee sweep may give Confident Strike's
-- restore, spent ammunition Inspiring Barrage's and a blitz Psychic Leeching's; these events come
-- before the game applies the restore, and while the unit re-simulates they were counted the first
-- time.
--
-- When the enemy a Brain Burst is locked on dies during the charge, the action queues a warp kill
-- itself, which gives Soulstealer's restore whoever killed it. No attack was made, so there is no
-- attack report, and the event is the only kill without a damage profile. The action queues it once
-- per lock and, on a client, possibly only while the unit re-simulates, so it counts then as well.
-- By then a client's bar may already show the restore.
-- tab: buff_extension buff extension the event was queued for
-- string: event proc event name
-- ?tab: params event parameters
Pulses.on_proc_event = function(buff_extension, event, params)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    if event ~= PROC_EVENT_WARP_CHARGE_CHANGED then
        if event == PROC_EVENT_HIT and Pulses.has_warp_kill_talent and params and not params.damage_profile and params.attack_result == ATTACK_RESULT_DIED and Sources.is_warp_damage_type(params.damage_type) then
            _add_pulse(Sources.warp_kill_fraction, true, SOURCE_WARP_KILL, _received_frame() == nil)
        end

        if not _is_resimulating() then
            if Pulses.has_empowered_restore then
                _on_blitz_event(event, params)
            end

            local fraction, is_late = Blessings.on_event(buff_extension, event, params, Pulses.inventory_component)

            _add_pulse(fraction, false, SOURCE_BLESSING, not is_late)
        end

        return
    end

    local percentage_change = params and params.percentage_change

    if type(percentage_change) ~= "number" or percentage_change == 0 then
        return
    end

    if _is_resimulating() then
        return
    end

    Pulses.reported_warp_change = Pulses.reported_warp_change - percentage_change

    _add_quietude_pulse(-percentage_change, SOURCE_WARP_GENERATION, SOURCE_VENT, true)
end

--- Records what one of the Psyker's own hits or kills restores.
-- Melee kills add the base melee restore and warp kills Soulstealer's. Warp Expenditure restores
-- on the first target of each melee attack, unless that hit is a weakspot kill, which starts the
-- regeneration instead. The reports carry no target index, so a hit starts a new swing when the
-- last one started at least `melee_attack_window` earlier. Each hit of a weapon stuck in an enemy is
-- an attack of its own, however fast they follow, and starts no swing. Profiles that never proc on
-- hit are skipped for both talents, as the game skips them. The arguments are those of
-- `AttackReportManager.add_attack_result`.
-- ?tab: damage_profile damage profile of the attack
-- param: attacked_unit unit that was hit
-- param: attacking_unit unit that attacked; only the local player's hits count
-- ?bool: hit_weakspot whether the hit landed on a weakspot
-- string: attack_result `died` for a kill
-- string: attack_type such as `melee` or `ranged`
Pulses.on_attack_result = function(damage_profile, attacked_unit, attacking_unit, attack_direction, hit_world_position, hit_weakspot, damage, attack_result, attack_type, damage_efficiency, is_critical_strike)
    if not Pulses.enabled or attacking_unit ~= Pulses.unit then
        return
    end

    local died = attack_result == ATTACK_RESULT_DIED
    local is_melee = attack_type == ATTACK_TYPE_MELEE

    if died then
        if is_melee and Blocked.is_enemy_kill(attacking_unit, attacked_unit) then
            _add_melee_kill_pulse()
        end

        _add_pulse(Blessings.on_kill(attacked_unit, attacking_unit, damage_profile, hit_world_position, attack_type, is_critical_strike), false, SOURCE_BLESSING)
    end

    if not damage_profile or damage_profile.skip_on_hit_proc then
        return
    end

    if died and Pulses.has_warp_kill_talent and Sources.is_warp_damage_profile(damage_profile) then
        _add_pulse(Sources.warp_kill_fraction, true, SOURCE_WARP_KILL)
    end

    if is_melee and Pulses.has_melee_hit_talent then
        local is_first_target = Sources.is_sticky_damage_profile(damage_profile)

        if not is_first_target then
            local now = _now()

            if now >= Pulses.last_melee_attack_t + Sources.melee_attack_window then
                Pulses.last_melee_attack_t = now
                is_first_target = true
            end
        end

        if is_first_target and not (died and hit_weakspot) then
            _add_pulse(Sources.melee_hit_fraction, true, SOURCE_MELEE_HIT)
        end
    end
end

--- Returns how much of the Telekine Domes the Psyker stands in is their own, from 0 to 1.
-- Each dome gives the unit a buff of its own, and each of these restores every tick. Its owner unit
-- is the dome; its owner player is the Psyker who cast it. The restores of two domes look alike, so
-- when they overlap, each counts for the own share.
-- treturn: number
Pulses.own_dome_share = function()
    local buff_extension = Pulses.buff_extension
    local buffs = buff_extension and buff_extension.buffs and buff_extension:buffs()

    if not buffs then
        return 0
    end

    local sphere_buff_name = Sources.sphere_buff_name
    local own, all = 0, 0

    for i = 1, #buffs do
        local instance = buffs[i]

        if instance:template_name() == sphere_buff_name then
            local context = instance:template_context()

            all = all + 1

            if context.owner_player ~= nil and context.owner_player == context.player then
                own = own + 1
            end
        end
    end

    return own > 0 and own / all or 0
end

--- Records a replenish the game asked for on the local player's unit.
-- Only the whitelisted Psyker reasons count, and none while the unit re-simulates. When hosting,
-- Warp Expenditure's per-hit restore also arrives here under the regeneration's reason; it is
-- told apart by its fraction and skipped, because the attack reports count it. The Telekine
-- Dome's regeneration counts only for the Psyker's own dome; a teammate's is support received.
-- param: unit unit being replenished
-- ?number: fixed_percentage restore as a fraction of maximum Toughness
-- ?bool: ignore_stat_buffs true when the restore ignores Toughness stat buffs
-- ?string: reason replenish reason
Pulses.on_replenish_percentage = function(unit, fixed_percentage, ignore_stat_buffs, reason)
    if not Pulses.enabled or unit ~= Pulses.unit or type(fixed_percentage) ~= "number" or not reason or not Sources.replenish_capture_reasons[reason] or _is_resimulating() then
        return
    end

    if reason == Sources.melee_hit_capture_reason and fixed_percentage == Sources.melee_hit_fraction then
        return
    end

    if reason == Sources.sphere_capture_reason then
        fixed_percentage = fixed_percentage * Pulses.own_dome_share()
    end

    _add_pulse(fixed_percentage, not ignore_stat_buffs, reason, true)
end

return Pulses
