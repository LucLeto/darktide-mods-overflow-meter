--- Sister Novitiate (Shared Boon) pulse tracking: single restores and the at-full regeneration model.
-- Shared Boon shares 25 % of the wanted amount of every replenish, at any Toughness. The HUD element
-- measures what fills the replicated bar, which misses the part clamped at the cap and everything at
-- full. This module infers that part. Nearly all of her restores run on the server only, so they are
-- counted from what triggers them, on every machine, also when hosting:
--
-- * Attack reports: melee kills, Punishing Shot (weakspot kills), Revitalising Aura (kills of burning
--   or sanctified enemies), Catechism of Repulsion (kills at 8 or more keystone stacks), Invigorating
--   Lashes (enemies hit by the Neural Whip) and Restored by Violence (each new enemy an attack hits).
-- * Events of her own unit: every blocked attack (Expert Duellist), the start of every sweep and of every
--   pull of the trigger, which begins a new attack for Restored by Violence, and the wind-ups and sweeps
--   behind the blessing Slow and Steady.
-- * `OverflowMeter_blessings.lua` for every other weapon blessing.
--
-- At full Toughness it also models the regeneration talents: four that run while their proc is active,
-- Effort Brings Reward while its buff runs, Strength in Congregation from the allies in Coherency, and
-- Sanctified Restoration from the burning or sanctified enemies nearby, which it looks up at most once
-- a second.
--
-- The clamped excess needs the missing Toughness from just before the game applied the restore, which
-- `OverflowMeter_headroom.lua` works out. Restores the game refuses (knocked down, standing in fire or
-- gas) are not counted; the whip's restore is one the game still gives in fire and gas. Events seen
-- while the client re-simulates the unit after a misprediction were counted the first time.
--
-- Not counted: Icon of Purity. At full it raises maximum Toughness instead of restoring; below full the bar
-- shows what it restored, but not what of its last tick no longer fitted.
--
-- The HUD element drains `pending_excess` each sample, in Toughness points. She has no restore that is
-- shown as a flash, so the burst queues always read 0.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._pulses_dauntless`.
-- `on_proc_active`, `on_proc_event` and `on_attack_result` are called from the shared hooks in
-- `OverflowMeter.lua`; the whip hook is registered here. `set_context` enables it for the local
-- player's unit, and it ignores every event while disabled.
-- module: OverflowMeter_pulses_dauntless
-- alias: Pulses
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local AttackSettings = require("scripts/settings/damage/attack_settings")
local BuffSettings = require("scripts/settings/buff/buff_settings")
local Sources = mod._sources_dauntless
local Blocked = mod._blocked_replenish
local Headroom = mod._headroom
local Blessings = mod._blessings

local ScriptUnit = ScriptUnit
local Managers = Managers
local math_min = math.min
local pairs = pairs
local rawget = rawget
local table_clear = table.clear
    or function (t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

local ATTACK_RESULT_DIED = AttackSettings.attack_results.died
local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local ATTACK_TYPE_RANGED = AttackSettings.attack_types.ranged
local ATTACK_TYPE_SHOUT = AttackSettings.attack_types.shout or "shout"
local proc_events = BuffSettings.proc_events or {}
local PROC_EVENT_BLOCK = proc_events.on_block or "on_block"
local PROC_EVENT_SWEEP_START = proc_events.on_sweep_start or "on_sweep_start"
local PROC_EVENT_SWEEP_FINISH = proc_events.on_sweep_finish or "on_sweep_finish"
local PROC_EVENT_SHOOT_START = proc_events.on_shoot_start or "on_shoot_start"
local PROC_EVENT_WINDUP = proc_events.on_windup_trigger or "on_windup_trigger"
local PROC_EVENT_WIELD = proc_events.on_wield or "on_wield"
local BREED_TYPE_PLAYER = "player"
local BREED_TYPE_COMPANION = "companion"
--- Restore fraction below which Restored by Violence has nothing left for this attack (rounding).
local FRACTION_EPSILON = 1e-6
--- Seconds between two searches for burning or sanctified enemies, as often as the game restores.
local ENEMY_SEARCH_INTERVAL = 1
--- Timer value for "never happened", so the first search runs at once.
local NEVER = -math.huge

--- The game's replenish reasons: her talents share one, the whip has its own.
local REASON_TALENT = "dauntless_talent"
local REASON_WHIP = "dauntless_whip"

--- Labels of the counted sources for the TEMPORARY solo-play comparison: the game's reason, with the
-- buff template that restored for the talents that share one.
local SOURCE_MELEE_KILL = "melee_kill"
local SOURCE_WEAKSPOT_KILL = REASON_TALENT .. ":" .. Sources.weakspot_kill_buff_name
local SOURCE_HIT = REASON_TALENT .. ":" .. Sources.hit_buff_name
local SOURCE_BURNING_KILL = REASON_TALENT .. ":" .. Sources.burning_kill_buff_name
local SOURCE_CHASTISE_KILL = REASON_TALENT .. ":dauntless_keystone_auto_chastise"
local SOURCE_BLOCK = REASON_TALENT .. ":" .. Sources.block_buff_name
local SOURCE_WHIP = REASON_WHIP
local SOURCE_BLESSING = "blessing"

--- The modelled regeneration, one part per source, with the rate it last had. The first parts are the
-- proc regenerations, in the order of `Sources.proc_regenerations`.
local CONTINUOUS_PARTS = {}
local proc_regenerations = Sources.proc_regenerations
local NUM_PROC_REGENERATIONS = #proc_regenerations

for i = 1, NUM_PROC_REGENERATIONS do
    CONTINUOUS_PARTS[i] = {
        label = REASON_TALENT .. ":" .. proc_regenerations[i].buff_name,
        rate = 0
    }
end

local PART_STAMINA = {
    label = REASON_TALENT .. ":" .. Sources.stamina_regen_buff_name,
    rate = 0
}
local PART_COHERENCY = {
    label = REASON_TALENT .. ":" .. Sources.coherency_buff_name,
    rate = 0
}
local PART_SANCTIFIED = {
    label = REASON_TALENT .. ":" .. Sources.sanctified_buff_name,
    rate = 0
}

CONTINUOUS_PARTS[NUM_PROC_REGENERATIONS + 1] = PART_STAMINA
CONTINUOUS_PARTS[NUM_PROC_REGENERATIONS + 2] = PART_COHERENCY
CONTINUOUS_PARTS[NUM_PROC_REGENERATIONS + 3] = PART_SANCTIFIED

local NUM_CONTINUOUS_PARTS = NUM_PROC_REGENERATIONS + 3

--- The unit's proc regeneration buffs, by their index in `Sources.proc_regenerations`; the enemies the
-- running attack already hit; and the list the enemy search fills.
local regeneration_instances = {}
local hit_targets = {}
local search_results = {}

--- Kills of burning or sanctified enemies whose restore is not certain yet: the enemy, the game's fixed
-- time at the report, and whether a frame has passed since. Slots are reused.
local aura_kills = {}
local num_aura_kills = 0

--- The debuffs that count as burning or sanctified.
local burning_buff_names = Sources.burning_buff_names
local NUM_BURNING_BUFF_NAMES = #burning_buff_names

--- Pulse state.
-- Besides the queue and the local Sister Novitiate's unit, extensions, components and talent flags, it
-- holds what Restored by Violence gives for the next new enemy, how much of its limit the running
-- whip attack has used, the Slow and Steady blessing with the wind-up steps so far, the enemies found by
-- the last search with its time, and, when hosting, the melee kills of the game's current fixed step.
local Pulses = {
    enabled = false,
    continuous_parts = CONTINUOUS_PARTS,
    pending_excess = 0,
    unit = nil,
    is_host = false,
    buff_extension = nil,
    toughness_extension = nil,
    coherency_extension = nil,
    unit_data_extension = nil,
    character_state_component = nil,
    assisted_state_input_component = nil,
    inventory_component = nil,
    has_weakspot_kill = false,
    has_hit = false,
    has_burning_kill = false,
    has_block = false,
    has_chastise_kill = false,
    has_whip = false,
    has_coherency = false,
    has_sanctified = false,
    hit_fraction = 0,
    whip_fraction = 0,
    charge_instance = nil,
    charge_steps = 0,
    enemies_found = 0,
    enemies_t = NEVER,
    chastise_step_t = NEVER,
    chastise_step_kills = 0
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

--- Looks up the buffs that are read later: the proc regenerations and the Slow and Steady blessing.
-- tab: buff_extension local player's buff extension
local function _find_buffs(buff_extension)
    local charge_instance = nil

    for i = 1, NUM_PROC_REGENERATIONS do
        regeneration_instances[i] = nil
    end

    local buffs = buff_extension.buffs and buff_extension:buffs()

    if buffs then
        local charge_time_template = Sources.charge_time_template

        for i = 1, #buffs do
            local instance = buffs[i]
            local template_name = instance.template_name and instance:template_name()

            if template_name == charge_time_template then
                charge_instance = instance
            elseif template_name then
                for j = 1, NUM_PROC_REGENERATIONS do
                    if proc_regenerations[j].buff_name == template_name then
                        regeneration_instances[j] = instance
                    end
                end
            end
        end
    end

    if charge_instance ~= Pulses.charge_instance then
        Pulses.charge_instance = charge_instance
        Pulses.charge_steps = 0
    end
end

--- Forgets the running attack, whip use, wind-up, enemy search and uncertain kills.
local function _reset_trackers()
    table_clear(hit_targets)

    Pulses.hit_fraction = 0
    Pulses.whip_fraction = 0
    Pulses.charge_steps = 0
    Pulses.enemies_found = 0
    Pulses.enemies_t = NEVER
    Pulses.chastise_step_t = NEVER
    Pulses.chastise_step_kills = 0

    for i = 1, num_aura_kills do
        aura_kills[i].unit = nil
    end

    num_aura_kills = 0
end

--- Enables the module for the local player's unit and caches its extensions, components, buffs and
-- talent flags. The HUD element calls it again every second while supported, so the trackers only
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
    Pulses.coherency_extension = ScriptUnit.has_extension(unit, "coherency_system")

    local unit_data_extension = ScriptUnit.has_extension(unit, "unit_data_system")
    local can_read = unit_data_extension and unit_data_extension.read_component

    Pulses.unit_data_extension = unit_data_extension
    Pulses.character_state_component = can_read and unit_data_extension:read_component("character_state")
    Pulses.assisted_state_input_component = can_read and unit_data_extension:read_component("assisted_state_input")
    Pulses.inventory_component = can_read and unit_data_extension:read_component("inventory")
    Pulses.has_weakspot_kill = _has_talent_buff(talent_extension, buff_extension, Sources.weakspot_kill_buff_name)
    Pulses.has_hit = _has_talent_buff(talent_extension, buff_extension, Sources.hit_buff_name)
    Pulses.has_burning_kill = _has_talent_buff(talent_extension, buff_extension, Sources.burning_kill_buff_name)
    Pulses.has_block = _has_talent_buff(talent_extension, buff_extension, Sources.block_buff_name)
    Pulses.has_chastise_kill = _has_special_rule(talent_extension, Sources.chastise_rule)
    Pulses.has_whip = _has_special_rule(talent_extension, Sources.whip_rule)
    Pulses.has_coherency = _has_talent_buff(talent_extension, buff_extension, Sources.coherency_buff_name)
    Pulses.has_sanctified = _has_talent_buff(talent_extension, buff_extension, Sources.sanctified_buff_name)

    if not same_unit then
        Blessings.reset()
        Headroom.start(toughness_extension)
        _reset_trackers()
    end

    Blessings.refresh(buff_extension, Sources, unit_data_extension)
    _find_buffs(buff_extension)
end

--- Disables the module and clears the queue, every cached reference, talent flag and tracker.
Pulses.disable = function()
    Blessings.reset()
    Headroom.stop()
    _reset_trackers()

    for i = 1, NUM_PROC_REGENERATIONS do
        regeneration_instances[i] = nil
    end

    for i = 1, NUM_CONTINUOUS_PARTS do
        CONTINUOUS_PARTS[i].rate = 0
    end

    Pulses.enabled = false
    Pulses.pending_excess = 0
    Pulses.unit = nil
    Pulses.is_host = false
    Pulses.buff_extension = nil
    Pulses.toughness_extension = nil
    Pulses.coherency_extension = nil
    Pulses.unit_data_extension = nil
    Pulses.character_state_component = nil
    Pulses.assisted_state_input_component = nil
    Pulses.inventory_component = nil
    Pulses.has_weakspot_kill = false
    Pulses.has_hit = false
    Pulses.has_burning_kill = false
    Pulses.has_block = false
    Pulses.has_chastise_kill = false
    Pulses.has_whip = false
    Pulses.has_coherency = false
    Pulses.has_sanctified = false
    Pulses.charge_instance = nil
end

--- Returns and clears the clamped excess of the restores since the last sample.
-- The HUD element calls it once per sample.
-- treturn: number Toughness points
Pulses.consume = function()
    local pending_excess = Pulses.pending_excess

    Pulses.pending_excess = 0

    return pending_excess
end

--- She has no restore that is shown as a flash.
-- treturn: number always 0
Pulses.consume_burst = function()
    return 0
end

--- She has no restore that is shown as a flash.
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

--- Adds a restore's overflow to the excess queue, unless the game would refuse the restore.
-- ?number: fraction restore as a fraction of maximum Toughness; ignored unless positive
-- ?bool: apply_replenish_stat_buffs scale by `toughness_replenish_modifier` and
-- `toughness_replenish_multiplier`, as the game does for restores that use stat buffs
-- ?string: reason the game's replenish reason
-- string: source TEMPORARY label of the source
-- ?bool: before_applied true when the restore is seen before the game applies it
local function _add_pulse(fraction, apply_replenish_stat_buffs, reason, source, before_applied)
    local toughness_extension = Pulses.toughness_extension

    if not fraction or fraction <= 0 or not toughness_extension or _is_blocked(reason) then
        return
    end

    local wanted = fraction * toughness_extension:max_toughness()

    if apply_replenish_stat_buffs then
        local buff_extension = Pulses.buff_extension
        local stat_buffs = buff_extension.stat_buffs and buff_extension:stat_buffs()

        if stat_buffs then
            wanted = wanted * (stat_buffs.toughness_replenish_modifier or 1) * (stat_buffs.toughness_replenish_multiplier or 1)
        end
    end

    local excess = Headroom.take(wanted, before_applied)

    Pulses.pending_excess = Pulses.pending_excess + excess

    -- TEMPORARY: per-source figures for the solo-play comparison.
    local debug_truth = mod._debug_truth

    if debug_truth then
        debug_truth.record_mod(source, wanted, excess)

        if not before_applied then
            debug_truth.record_headroom(source, wanted, toughness_extension:toughness_damage(), excess)
        end
    end
end

--- Records the base melee-kill restore, scaled the way the game's toughness template does.
-- The melee replenish bonus adds to the replenish modifier, and the replenish multiplier applies
-- on top.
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

--- Returns whether an enemy burns or is sanctified, read from its own buffs, which the server syncs.
-- param: enemy_unit enemy unit
-- treturn: bool
local function _is_burning(enemy_unit)
    local buff_extension = enemy_unit and ScriptUnit.has_extension(enemy_unit, "buff_system")

    if not buff_extension or not buff_extension.current_stacks then
        return false
    end

    for i = 1, NUM_BURNING_BUFF_NAMES do
        if buff_extension:current_stacks(burning_buff_names[i]) > 0 then
            return true
        end
    end

    return false
end

--- Counts the allies in Coherency, as Strength in Congregation does.
-- treturn: int
local function _count_allies()
    local coherency_extension = Pulses.coherency_extension
    local units = coherency_extension and coherency_extension.in_coherence_units and coherency_extension:in_coherence_units()
    local allies = 0

    if units then
        local unit = Pulses.unit

        for coherency_unit in pairs(units) do
            if coherency_unit ~= unit then
                allies = allies + 1
            end
        end
    end

    return allies
end

--- Counts the living burning or sanctified enemies in Sanctified Restoration's range.
-- The position is read from the unit, not from `POSITION_LOOKUP`: this can run from `mod.update`,
-- before the game has refilled that table for the frame.
-- treturn: int
local function _search_burning_enemies()
    local extension_manager = Managers.state and Managers.state.extension
    local broadphase_system = extension_manager and extension_manager:system("broadphase_system")
    local side_system = extension_manager and extension_manager:system("side_system")
    local unit = Pulses.unit
    local side = side_system and side_system.side_by_unit[unit]

    if not broadphase_system or not side then
        return 0
    end

    local broadphase = broadphase_system.broadphase
    local num_results = broadphase.query(broadphase, Unit.world_position(unit, 1), Sources.sanctified_range, search_results, side:relation_side_names("enemy"))
    local health_alive = HEALTH_ALIVE
    local count = 0

    for i = 1, num_results do
        local enemy_unit = search_results[i]

        if health_alive[enemy_unit] and _is_burning(enemy_unit) then
            count = count + 1
        end

        search_results[i] = nil
    end

    return count
end

--- Returns the rate of the regeneration currently running, and stores it per source in
-- `continuous_parts`. The HUD element uses it only at full Toughness, where the bar cannot show it.
-- treturn: number fraction of maximum Toughness per second, before stat buffs
Pulses.active_continuous_fraction = function()
    for i = 1, NUM_CONTINUOUS_PARTS do
        CONTINUOUS_PARTS[i].rate = 0
    end

    if not Pulses.enabled or _is_blocked(REASON_TALENT) then
        return 0
    end

    local total = 0

    for i = 1, NUM_PROC_REGENERATIONS do
        local instance = regeneration_instances[i]

        -- The game may have deleted the buff since the last look, when a talent was changed.
        if instance and not rawget(instance, "__deleted") and instance.is_proc_active and instance:is_proc_active() then
            local rate = proc_regenerations[i].rate

            CONTINUOUS_PARTS[i].rate = rate
            total = total + rate
        end
    end

    local buff_extension = Pulses.buff_extension

    if buff_extension.current_stacks and buff_extension:current_stacks(Sources.stamina_regen_buff_name) > 0 then
        PART_STAMINA.rate = Sources.stamina_rate
        total = total + Sources.stamina_rate
    end

    if Pulses.has_coherency then
        local rate = Sources.coherency_rate_per_ally * _count_allies()

        PART_COHERENCY.rate = rate
        total = total + rate
    end

    if Pulses.has_sanctified then
        local now = _now()

        if now >= Pulses.enemies_t + ENEMY_SEARCH_INTERVAL then
            Pulses.enemies_t = now
            Pulses.enemies_found = _search_burning_enemies()
        end

        local rate = math_min(Pulses.enemies_found * Sources.sanctified_rate_per_enemy, Sources.sanctified_max_rate)

        PART_SANCTIFIED.rate = rate
        total = total + rate
    end

    return total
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

--- Starts a new attack for Restored by Violence.
local function _start_attack()
    if Pulses.has_hit then
        table_clear(hit_targets)

        Pulses.hit_fraction = Sources.hit_first_fraction
    end
end

--- Returns whether the weapon with the Slow and Steady blessing is in hand.
-- tab: instance the blessing's buff instance
-- treturn: bool
local function _is_charge_weapon_wielded(instance)
    local template_context = instance.template_context and instance:template_context()
    local item_slot_name = template_context and template_context.item_slot_name
    local inventory_component = Pulses.inventory_component

    return not item_slot_name or not inventory_component or inventory_component.wielded_slot == item_slot_name
end

--- Records Slow and Steady when a wound-up sweep hit something, and forgets the wind-up.
-- The game restores on the first enemy hit and forgets the wind-up at every hit and finished sweep, so
-- one finished sweep stands for at most one restore.
-- ?tab: params sweep-finish event parameters
local function _finish_charge(params)
    local instance = Pulses.charge_instance
    local steps = Pulses.charge_steps

    Pulses.charge_steps = 0

    if not instance or steps <= 0 or rawget(instance, "__deleted") or not params or (params.num_hit_units or 0) <= 0 or not _is_charge_weapon_wielded(instance) then
        return
    end

    local template_context = instance.template_context and instance:template_context()
    local override_data = template_context and template_context.template_override_data
    local template = instance.template and instance:template()
    local fixed_percentage = override_data and override_data.toughness_fixed_percentage or template and template.toughness_fixed_percentage

    if fixed_percentage then
        _add_pulse(fixed_percentage * math_min(steps, Sources.max_charge_steps), false, nil, SOURCE_BLESSING)
    end
end

--- Follows the buff events queued for the local player's unit.
-- Expert Duellist restores 5 % for every blocked attack; the server tells the client about each. A sweep or
-- a pull of the trigger starts a new attack for Restored by Violence. A finished sweep may give Slow and
-- Steady's restore, to which wind-up steps and weapon draws belong as well, and the other blessings follow
-- their own events. While the unit re-simulates, all were seen before.
-- tab: buff_extension buff extension the event was queued for
-- string: event proc event name
-- ?tab: params event parameters
Pulses.on_proc_event = function(buff_extension, event, params)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension or _is_resimulating() then
        return
    end

    if event == PROC_EVENT_BLOCK then
        if Pulses.has_block then
            _add_pulse(Sources.block_fraction, true, REASON_TALENT, SOURCE_BLOCK, true)
        end

        return
    end

    _add_pulse(Blessings.on_event(buff_extension, event, params, Pulses.inventory_component), false, nil, SOURCE_BLESSING, true)

    if event == PROC_EVENT_SWEEP_START or event == PROC_EVENT_SHOOT_START then
        _start_attack()
    elseif event == PROC_EVENT_SWEEP_FINISH then
        _finish_charge(params)
    elseif event == PROC_EVENT_WINDUP then
        local instance = Pulses.charge_instance

        if instance and not rawget(instance, "__deleted") and _is_charge_weapon_wielded(instance) then
            Pulses.charge_steps = Pulses.charge_steps + 1
        end
    elseif event == PROC_EVENT_WIELD then
        Pulses.charge_steps = 0
    end
end

--- Records Restored by Violence for one hit: each new enemy of an attack restores 1 % less than the
-- one before. Damage over time, explosions and profiles that never proc on hit do not count.
-- ?tab: damage_profile damage profile of the attack
-- param: attacked_unit unit that was hit
-- string: attack_type such as `melee` or `ranged`
local function _add_hit_pulse(damage_profile, attacked_unit, attack_type)
    local fraction = Pulses.hit_fraction

    if fraction <= FRACTION_EPSILON or not attacked_unit or hit_targets[attacked_unit] then
        return
    end

    if attack_type ~= ATTACK_TYPE_MELEE and attack_type ~= ATTACK_TYPE_RANGED and not (damage_profile and damage_profile.count_as_ranged_attack) then
        return
    end

    if damage_profile and damage_profile.skip_on_hit_proc then
        return
    end

    local unit_data_extension = ScriptUnit.has_extension(attacked_unit, "unit_data_system")
    local breed = unit_data_extension and unit_data_extension.breed and unit_data_extension:breed()

    if not breed or breed.breed_type == BREED_TYPE_PLAYER or breed.breed_type == BREED_TYPE_COMPANION then
        return
    end

    hit_targets[attacked_unit] = true
    Pulses.hit_fraction = fraction - Sources.hit_fraction_lost

    _add_pulse(fraction, true, REASON_TALENT, SOURCE_HIT)
end

--- Returns the game's current fixed time, or 0 without it.
-- treturn: number
local function _fixed_t()
    local extension_manager = Managers.state and Managers.state.extension

    return extension_manager and extension_manager.latest_fixed_t and extension_manager:latest_fixed_t() or 0
end

--- Notes or counts the kill of a burning or sanctified enemy for Revitalising Aura.
-- The game looks for the burning in its next fixed step, and by then the body of an enemy that collapses
-- without a death animation is gone, burning and all: such a kill restores nothing. So the kill is kept until
-- `Pulses.update` can tell. On a client only direct hits have that problem, the special attack of the Mace of
-- the Righteous (a shout) included; explosions, fire and burning are handled before the enemy dies.
-- param: attacked_unit enemy that died
-- string: attack_type attack type of the kill
local function _add_burning_kill(attacked_unit, attack_type)
    if not Pulses.is_host and attack_type ~= ATTACK_TYPE_MELEE and attack_type ~= ATTACK_TYPE_RANGED and attack_type ~= ATTACK_TYPE_SHOUT then
        _add_pulse(Sources.burning_kill_fraction, true, REASON_TALENT, SOURCE_BURNING_KILL)

        return
    end

    num_aura_kills = num_aura_kills + 1

    local kill = aura_kills[num_aura_kills]

    if not kill then
        kill = { unit = nil, fixed_t = 0, waited = false }
        aura_kills[num_aura_kills] = kill
    end

    kill.unit = attacked_unit
    kill.fixed_t = _fixed_t()
    kill.waited = false
end

--- Returns whether the game has cleared away a dead enemy, or handed its body to the ragdolls.
-- param: unit dead enemy unit
-- treturn: bool
local function _is_body_gone(unit)
    local unit_data_extension = ScriptUnit.has_extension(unit, "unit_data_system")

    return not unit_data_extension or unit_data_extension.is_owned_by_death_manager ~= nil and unit_data_extension:is_owned_by_death_manager() or false
end

--- Decides the uncertain kills; the HUD element calls it every frame.
-- When hosting, the restore came if the game's next fixed step began while the body was still there. A client
-- learns in one packet of the kill and of a body gone at once, so one frame later it can tell.
Pulses.update = function()
    local kept = 0

    for i = 1, num_aura_kills do
        local kill = aura_kills[i]
        local restored, decided

        if Pulses.is_host then
            restored = _fixed_t() > kill.fixed_t
            decided = restored or _is_body_gone(kill.unit)
        else
            decided = kill.waited
            restored = decided and not _is_body_gone(kill.unit)
            kill.waited = true
        end

        if decided then
            kill.unit = nil

            if restored then
                _add_pulse(Sources.burning_kill_fraction, true, REASON_TALENT, SOURCE_BURNING_KILL)
            end
        else
            kept = kept + 1
            aura_kills[i], aura_kills[kept] = aura_kills[kept], kill
        end
    end

    num_aura_kills = kept
end

--- Returns whether the keystone has the stacks Catechism of Repulsion needs.
-- A melee kill adds a stack before the game checks. When hosting, the kills are reported before that, so those
-- of the same fixed step are added here. A client predicts its kills and has the stacks already, those of the
-- kills after this one in the same sweep included.
-- string: attack_type attack type of the kill
-- treturn: bool
local function _has_chastise_stacks(attack_type)
    local buff_extension = Pulses.buff_extension
    local stacks = buff_extension.current_stacks and buff_extension:current_stacks(Sources.chastise_stack_buff_name) or 0

    if Pulses.is_host then
        local fixed_t = _fixed_t()

        if fixed_t ~= Pulses.chastise_step_t then
            Pulses.chastise_step_t = fixed_t
            Pulses.chastise_step_kills = 0
        end

        if attack_type == ATTACK_TYPE_MELEE then
            Pulses.chastise_step_kills = Pulses.chastise_step_kills + 1
        end

        stacks = stacks + Pulses.chastise_step_kills
    end

    return stacks >= Sources.chastise_needed_stacks
end

--- Records what one of the local player's attack reports restores.
-- The melee kill comes first, because the game applies it before it reports the kill, and every talent
-- after. The arguments are those of `AttackReportManager.add_attack_result`.
-- ?tab: damage_profile damage profile of the attack
-- param: attacked_unit unit that was hit
-- param: attacking_unit unit that attacked; only the local player's attacks count
-- param: hit_world_position where it was hit, nil when unknown
-- bool: hit_weakspot whether a weakspot was hit
-- string: attack_result `died` for a kill
-- string: attack_type such as `melee` or `ranged`
-- bool: is_critical_strike whether the attack was a critical hit
Pulses.on_attack_result = function(damage_profile, attacked_unit, attacking_unit, attack_direction, hit_world_position, hit_weakspot, damage, attack_result, attack_type, damage_efficiency, is_critical_strike)
    if not Pulses.enabled or attacking_unit ~= Pulses.unit then
        return
    end

    local died = attack_result == ATTACK_RESULT_DIED
    local is_melee = attack_type == ATTACK_TYPE_MELEE

    if died and is_melee then
        _add_melee_kill_pulse()
    end

    if Pulses.has_hit then
        _add_hit_pulse(damage_profile, attacked_unit, attack_type)
    end

    -- The game restores once when the whip attack ends, for all enemies it hit.
    if Pulses.has_whip and damage_profile and Sources.whip_damage_profile_names[damage_profile.name] then
        local fraction = math_min(Sources.whip_hit_fraction, Sources.whip_max_fraction - Pulses.whip_fraction)

        if fraction > FRACTION_EPSILON then
            Pulses.whip_fraction = Pulses.whip_fraction + fraction

            _add_pulse(fraction, true, REASON_WHIP, SOURCE_WHIP, true)
        end
    end

    if not died then
        return
    end

    _add_pulse(Blessings.on_kill(attacked_unit, attacking_unit, damage_profile, hit_world_position, attack_type, is_critical_strike), false, nil, SOURCE_BLESSING)

    if hit_weakspot and Pulses.has_weakspot_kill then
        _add_pulse(Sources.weakspot_kill_fraction, true, REASON_TALENT, SOURCE_WEAKSPOT_KILL)
    end

    if Pulses.has_burning_kill and _is_burning(attacked_unit) then
        _add_burning_kill(attacked_unit, attack_type)
    end

    if Pulses.has_chastise_kill and (is_melee or attack_type == ATTACK_TYPE_RANGED or damage_profile and damage_profile.count_as_ranged_attack) and _has_chastise_stacks(attack_type) then
        _add_pulse(Sources.chastise_kill_fraction, true, REASON_TALENT, SOURCE_CHASTISE_KILL)
    end
end

-- A use of the Neural Whip starts: Invigorating Lashes' limit of 25 % counts per use.
mod:hook_safe(CLASS.ActionDauntlessWhip, "start", function(self, action_settings, t, time_scale, action_start_params)
    if not Pulses.enabled or self._player_unit ~= Pulses.unit or _is_resimulating() then
        return
    end

    Pulses.whip_fraction = 0
end)

return Pulses
