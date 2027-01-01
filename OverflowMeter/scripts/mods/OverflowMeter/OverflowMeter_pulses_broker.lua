--- Hive Scum pulse tracking: the replenishes the Toughness bar cannot show, for the mission statistics.
-- The HUD element measures what fills the replicated bar, which misses the part clamped at the cap and
-- everything that lands at full. This module infers that part. Every restore of the Hive Scum runs on the
-- server only, so all are counted from what triggers them, on every machine, also when hosting:
--
-- * Attack reports: melee kills, Voice of Tertium (ranged kills nearby) and Vulture's Mark (ranged kills of
--   Elites and Specialists at 3 or more marks).
-- * Events of the own unit: the combat abilities Rampage!, Desperado and Enhanced Desperado, which fill the
--   bar, and Chem Fortified (any stimm used). A client queues them, and the shots and swings the blessings follow,
--   a round trip before the server restores, so there `OverflowMeter_predicted.lua` holds those restores.
-- * Precision Violence (melee hits) from the hit event when hosting. A client queues that event when its own
--   game predicts the hit, a round trip before the restore, so there the server's report of the hit counts;
--   the event only tells which attack the hit belongs to.
-- * Buffs the server syncs: Barrage from the buffs it adds, one for each tier; Toxic Renewal and Regain from
--   their timers, which run in the client's copy too; Adrenaline Unbound while Adrenaline Frenzy is up; and
--   Burst of Energy when its proc activates.
-- * `OverflowMeter_blessings.lua` for the weapon blessings. All of them are followed from events and kills,
--   so their activations are not needed.
--
-- Two things look different to a client than to the server. It is not told whether an entry into Stimm Supply
-- is the first one, which alone gives Barrage, nor that a Stimm Supply placed while the Cartel Special
-- recharges carries none of the Cartel Special's talents. Both are worked out here.
--
-- The clamped excess needs the missing Toughness from just before the game applied the restore, which
-- `OverflowMeter_headroom.lua` works out. Restores the game refuses (knocked down, standing in fire or gas)
-- are not counted, but their timers go on, as in the game. Events seen while the client re-simulates the
-- unit after a misprediction were counted the first time.
--
-- Not counted: Tis but a Scratch. It works like the regeneration in Coherency, which stops at full Toughness.
-- Nor what the Vulture's Mark, Barrage or Regain of another Hive Scum gives: that is support from teammates.
--
-- The HUD element drains `pending_excess` each sample, in Toughness points. The Hive Scum shares nothing, so
-- the burst queues always read 0, and has no regeneration that is not followed tick by tick.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._pulses_broker`. `on_proc_active`,
-- `on_proc_event`, `on_buff_added` and `on_attack_result` are called from the shared hooks in
-- `OverflowMeter.lua`, and `update` by the HUD element every frame. `set_context` enables the module for the
-- local player's unit, and it ignores everything while disabled.
-- module: OverflowMeter_pulses_broker
-- alias: Pulses
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local AttackSettings = require("scripts/settings/damage/attack_settings")
local BuffSettings = require("scripts/settings/buff/buff_settings")
local Sources = mod._sources_broker
local Blocked = mod._blocked_replenish
local Headroom = mod._headroom
local Predicted = mod._predicted
local Blessings = mod._blessings

local ScriptUnit = ScriptUnit
local Managers = Managers
local math_abs = math.abs
local math_max = math.max
local math_min = math.min
local rawget = rawget

local ATTACK_RESULT_DIED = AttackSettings.attack_results.died
local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local ATTACK_TYPE_RANGED = AttackSettings.attack_types.ranged
local proc_events = BuffSettings.proc_events or {}
local PROC_EVENT_HIT = proc_events.on_hit or "on_hit"
local PROC_EVENT_COMBAT_ABILITY = proc_events.on_combat_ability or "on_combat_ability"
local PROC_EVENT_SYRINGE_USED = proc_events.on_syringe_used or "on_syringe_used"
--- Timer value for "never happened".
local NEVER = -math.huge

--- How long a kill waits for its mark, in seconds. The server adds the mark one fixed step after it reports the
-- kill.
local MARK_DELAY = 0.25
--- How long after the end of Adrenaline Frenzy its last tick may have been due, in seconds. The server
-- restores and removes the buff in the same step, so a client can see it gone just before the tick is due.
local LAST_TICK_DELAY = 0.15
--- How long after injecting the Cartel Special its Barrage can reach a client, in seconds: the round trip to
-- the server.
local INJECTION_DELAY = 1
--- How long after the first buff of an entry into Stimm Supply the other tiers of Barrage can arrive on a
-- client, in seconds.
local ENTRY_DELAY = 0.5
--- How far apart the buff of a Stimm Supply and the corrected time of Chem Fortified's restore can arrive on
-- a client, in seconds.
local FIELD_SYRINGE_DELAY = 1
--- Two uses of a stimm are further apart than this, in seconds; less is a correction of the same use.
local SYRINGE_INTERVAL = 0.5

--- How many own melee hits can wait for the server's report at once.
local MAX_WAITING_HITS = 32
--- How long a hit waits for its report, in seconds. One the server did not see gets none.
local REPORT_DELAY = 1
--- Reports of one melee attack are at most this far apart, in seconds. Only needed where no own hit tells.
local ATTACK_GAP = 0.2
--- Two times of the fixed clock closer than this, in seconds, are the same step.
local SAME_STEP = 0.001

--- Damage profiles of a second attack that finishes the enemy a melee hit left alive: Hyper-Critical's, and
-- the one of the blessing that lets heavy hits of the Shivs and the Combat Knife kill outright. Only the server
-- deals it, and it does not count as a hit for Precision Violence.
local FINISHING_PROFILES = {
    default = true,
    killing_blow = true
}

--- The game's replenish reasons; the other restores give none.
local REASON_STANCE = "ability_stance"
local REASON_SYRINGE = "broker_syringe"

--- Labels of the counted sources for the TEMPORARY solo-play comparison: the game's reason, with the buff
-- template that restored where the reason is shared or missing.
local SOURCE_MELEE_KILL = "melee_kill"
local SOURCE_CLOSE_KILL = "<nil>:" .. Sources.close_kill_buff_name
local SOURCE_MELEE_HIT = "<nil>:" .. Sources.melee_hit_buff_name
local SOURCE_TOXIN = "<nil>:" .. Sources.toxin_buff_name
local SOURCE_BROKEN = "<nil>:" .. Sources.broken_buff_name
local SOURCE_MARK_KILL = "<nil>:" .. Sources.mark_buff_name
local SOURCE_FRENZY = "<nil>:" .. Sources.frenzy_buff_name
local SOURCE_SYRINGE = "<nil>:" .. Sources.syringe_buff_name
local SOURCE_STANCE = REASON_STANCE
local SOURCE_BARRAGE = REASON_SYRINGE .. ":" .. Sources.barrage_buff_name
local SOURCE_REGAIN = REASON_SYRINGE .. ":" .. Sources.regain_buff_name
local SOURCE_BLESSING = "blessing"

--- The own Regain buffs that run, each with the time of its next tick: the injection and Stimm Supply give one
-- each. Slots are reused.
local regains = {}
local num_regains = 0

--- On a client, the Cartel Special buffs on the unit, anyone's: each with its owner, whether it comes from
-- Stimm Supply, and whether that one carries no talents. Slots are reused.
local stimms = {}
local num_stimms = 0

--- On a client, the own melee hits that wait for the server's report: each with the enemy, the number of the
-- attack it belongs to and its time. The hits are numbered, and the slots are used in turn. Those after
-- `settled_hit` up to `last_hit` still wait.
local waiting_hits = {}
local last_hit = 0
local settled_hit = 0

for i = 1, MAX_WAITING_HITS do
    waiting_hits[i] = {
        unit = nil,
        attack = 0,
        t = 0
    }
end

local stimm_bonuses = Sources.stimm_bonuses
local NUM_STIMM_BONUSES = #stimm_bonuses

--- Pulse state.
-- Besides the queue, the local Hive Scum's unit, extensions, components and talent flags, it holds:
--
-- * the best restore of the running melee attack and the number of the enemy it hit last; on a client also the
--   number of the attack the own game is at, and the time of the server's last report with the number of its
--   attack, nil when unknown;
-- * Vulture's Mark: the marks at the last look, the kills of earlier steps whose mark is still on its way,
--   the kills of the running step, those of them that restored nothing so far, the step's time and the time
--   of the last kill;
-- * Toxic Renewal's buff with the time of its next tick, and the time of Adrenaline Unbound's next tick while
--   Frenzy is up;
-- * on a client, Chemical Dependency's buff with the time of the last use counted, the last injection of the
--   Cartel Special and the last entry into a Stimm Supply, each with the replenish multiplier from just
--   before, and the last entry that gave Barrage.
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
    has_close_kill = false,
    has_melee_hit = false,
    has_marks = false,
    has_frenzy = false,
    has_syringe = false,
    field_life_time = 0,
    hit_fraction = 0,
    hit_index = math.huge,
    hit_attack = 0,
    reported_attack = nil,
    report_t = NEVER,
    mark_stacks = 0,
    mark_kills_waiting = 0,
    mark_step_kills = 0,
    mark_step_undecided = 0,
    mark_step_t = NEVER,
    mark_kill_t = NEVER,
    toxin_instance = nil,
    toxin_next_t = 0,
    frenzy_next_t = nil,
    syringe_instance = nil,
    syringe_t = NEVER,
    injection_t = NEVER,
    injection_multiplier = 1,
    field_t = NEVER,
    field_multiplier = 1,
    barrage_entry_t = NEVER
}

-- ----------------------------------------------------------------------------
-- Clocks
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

--- Returns the game's current fixed time, or 0 without it.
-- treturn: number
local function _fixed_t()
    local extension_manager = Managers.state and Managers.state.extension

    return extension_manager and extension_manager.latest_fixed_t and extension_manager:latest_fixed_t() or 0
end

--- Returns whether the game has deleted a buff. Reading anything else from it would raise an error.
-- tab: instance buff instance
-- treturn: bool
local function _is_gone(instance)
    return rawget(instance, "__deleted") and true or false
end

-- ----------------------------------------------------------------------------
-- Replenish multiplier
-- ----------------------------------------------------------------------------

--- Notes which Cartel Special buffs on the unit come from a Stimm Supply without talents.
-- A client's copy of such a buff reads the owner's talents all the same. What tells it apart is that the
-- server adds no Barrage buffs with it. When the owner has Barrage, every other Stimm Supply brings them,
-- and they arrive before the Cartel Special buff itself.
-- tab: buff_extension local player's buff extension
-- treturn: bool whether there is one
local function _find_empty_stimms(buff_extension)
    local is_any_empty = false

    for i = 1, num_stimms do
        local stimm = stimms[i]
        local is_empty = false

        if stimm.is_field and not _is_gone(stimm.instance) then
            local tiers = stimm.instance:template_data().talent_tiers

            is_empty = tiers ~= nil and (tiers[Sources.barrage_talent_name] or 0) > 0 and not buff_extension:has_buff_using_buff_template_with_owner(Sources.barrage_buff_name, stimm.owner)
        end

        stimm.is_empty = is_empty
        is_any_empty = is_any_empty or is_empty
    end

    return is_any_empty
end

--- Returns the replenish bonus the client gives itself for a Stimm Supply without talents and the server does
-- not: up to 50 points with all of Barrage and Tank. When several Cartel Special buffs run, the game uses the
-- highest tier of each talent among them, so only what no other buff gives is too much.
-- tab: buff_extension local player's buff extension
-- treturn: number part of the `toughness_replenish_modifier`
local function _false_bonus(buff_extension)
    if num_stimms == 0 or not _find_empty_stimms(buff_extension) then
        return 0
    end

    local bonus = 0

    for i = 1, NUM_STIMM_BONUSES do
        local stimm_bonus = stimm_bonuses[i]
        local talent_name = stimm_bonus.talent_name
        local client_tier, server_tier = 0, 0

        for j = 1, num_stimms do
            local stimm = stimms[j]
            local tiers = not _is_gone(stimm.instance) and stimm.instance:template_data().talent_tiers
            local tier = tiers and tiers[talent_name] or 0

            client_tier = math_max(client_tier, tier)

            if not stimm.is_empty then
                server_tier = math_max(server_tier, tier)
            end
        end

        bonus = bonus + (client_tier - server_tier) * stimm_bonus.bonus
    end

    return bonus
end

--- Returns what the stat buffs multiply a restore by, as the server sees them.
-- ?bool: is_melee_kill true for the base melee-kill restore, to which the melee replenish bonus adds
-- treturn: number
local function _replenish_multiplier(is_melee_kill)
    local buff_extension = Pulses.buff_extension
    local stat_buffs = buff_extension:stat_buffs()
    local modifier = (stat_buffs.toughness_replenish_modifier or 1) - _false_bonus(buff_extension)

    if is_melee_kill then
        modifier = modifier + (stat_buffs.toughness_melee_replenish or 1) - 1
    end

    return modifier * (stat_buffs.toughness_replenish_multiplier or 1)
end

-- ----------------------------------------------------------------------------
-- Context and queues
-- ----------------------------------------------------------------------------

--- Returns whether the build has the talent that grants a buff template.
-- The game keeps a tier only for the first buff template of a talent that grants several
-- (`CharacterSheet._handle_buff_tier`), so the passive buff itself on the unit counts as well.
-- ?tab: talent_extension local player's talent extension
-- tab: buff_extension local player's buff extension
-- string: buff_template_name buff template the talent grants
-- treturn: bool
local function _has_talent_buff(talent_extension, buff_extension, buff_template_name)
    if talent_extension and talent_extension.buff_template_tier then
        local tier = talent_extension:buff_template_tier(buff_template_name)

        if tier ~= nil and tier ~= 0 then
            return true
        end
    end

    return buff_extension:has_buff_using_buff_template(buff_template_name)
end

--- Returns whether the build has a talent special rule.
-- ?tab: talent_extension local player's talent extension
-- string: rule_name special rule name
-- treturn: bool
local function _has_special_rule(talent_extension, rule_name)
    return talent_extension ~= nil and talent_extension.has_special_rule ~= nil and talent_extension:has_special_rule(rule_name) and true or false
end

--- Starts following a buff that is read later, if it is one of those. A tick is counted when the time of the
-- next one changes, so a timer starts with the time it has now.
-- tab: instance buff instance on the unit
-- string: template_name its template name
local function _follow_buff(instance, template_name)
    if template_name == Sources.toxin_buff_name then
        Pulses.toxin_instance = instance
        Pulses.toxin_next_t = instance._next_interval_t
    elseif template_name == Sources.regain_buff_name then
        if instance:owner_unit() == Pulses.unit then
            num_regains = num_regains + 1

            local regain = regains[num_regains]

            if not regain then
                regain = {
                    instance = nil,
                    next_t = 0
                }
                regains[num_regains] = regain
            end

            regain.instance = instance
            regain.next_t = instance._next_interval_t
        end
    elseif Pulses.is_host then
        return
    elseif template_name == Sources.syringe_buff_name then
        Pulses.syringe_instance = instance

        -- The buff starts with a time as well, which stands for no use.
        if Pulses.syringe_t == NEVER then
            Pulses.syringe_t = instance:active_start_time()
        end
    elseif template_name == Sources.field_buff_name or template_name == Sources.injection_buff_name then
        num_stimms = num_stimms + 1

        local stimm = stimms[num_stimms]

        if not stimm then
            stimm = {
                instance = nil,
                owner = nil,
                is_field = false,
                is_empty = false
            }
            stimms[num_stimms] = stimm
        end

        stimm.instance = instance
        stimm.owner = instance:owner_unit()
        stimm.is_field = template_name == Sources.field_buff_name
    end
end

--- Counts one restore: adds its overflow to the excess queue.
-- number: wanted what the restore asks for, in Toughness points
-- string: source TEMPORARY label of the source
-- ?bool: before_applied true when the restore is seen before the game applies it
-- ?bool: lands_on_empty true when the game gives the restore only on an empty bar
local function _count_restore(wanted, source, before_applied, lands_on_empty)
    local excess = Headroom.take(wanted, before_applied)

    if lands_on_empty then
        excess = math_min(excess, math_max(wanted - Pulses.toughness_extension:max_toughness(), 0))
    end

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

--- Forgets the running attack, the marks on their way, every timer, every followed buff and the restores that wait
-- for the bar.
local function _reset_trackers()
    Predicted.reset()

    Pulses.hit_fraction = 0
    Pulses.hit_index = math.huge
    Pulses.hit_attack = 0
    Pulses.reported_attack = nil
    Pulses.report_t = NEVER
    Pulses.mark_stacks = 0
    Pulses.mark_kills_waiting = 0
    Pulses.mark_step_kills = 0
    Pulses.mark_step_undecided = 0
    Pulses.mark_step_t = NEVER
    Pulses.mark_kill_t = NEVER
    Pulses.toxin_instance = nil
    Pulses.toxin_next_t = 0
    Pulses.frenzy_next_t = nil
    Pulses.syringe_instance = nil
    Pulses.syringe_t = NEVER
    Pulses.injection_t = NEVER
    Pulses.injection_multiplier = 1
    Pulses.field_t = NEVER
    Pulses.field_multiplier = 1
    Pulses.barrage_entry_t = NEVER

    settled_hit = last_hit

    for i = 1, MAX_WAITING_HITS do
        waiting_hits[i].unit = nil
    end

    for i = 1, num_regains do
        regains[i].instance = nil
    end

    for i = 1, num_stimms do
        stimms[i].instance = nil
        stimms[i].owner = nil
    end

    num_regains = 0
    num_stimms = 0
end

--- Enables the module for the local player's unit and caches its extensions, components and talent flags.
-- The HUD element calls it again every second while supported, so the trackers only restart when the module
-- was disabled or the unit changed. Then the buffs the unit already has are looked up; `on_buff_added` sees
-- the later ones.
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
    Pulses.has_close_kill = _has_talent_buff(talent_extension, buff_extension, Sources.close_kill_buff_name)
    Pulses.has_melee_hit = _has_talent_buff(talent_extension, buff_extension, Sources.melee_hit_buff_name)
    Pulses.has_marks = _has_talent_buff(talent_extension, buff_extension, Sources.mark_talent_buff_name)
    Pulses.has_frenzy = _has_special_rule(talent_extension, Sources.frenzy_rule)
    Pulses.has_syringe = _has_special_rule(talent_extension, Sources.syringe_rule)
    Pulses.field_life_time = _has_special_rule(talent_extension, Sources.field_linger_rule) and Sources.field_linger_life_time or Sources.field_life_time

    -- In the Psykhanium talents change on the living unit. Without Adrenaline Unbound nothing moves its timer
    -- on, and an old time would count every second since then once the talent is back.
    if not Pulses.has_frenzy then
        Pulses.frenzy_next_t = nil
    end

    if not same_unit then
        Blessings.reset()
        Headroom.start(toughness_extension)
        _reset_trackers()

        local buffs = buff_extension:buffs()

        for i = 1, #buffs do
            _follow_buff(buffs[i], buffs[i]:template_name())
        end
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
    Pulses.has_close_kill = false
    Pulses.has_melee_hit = false
    Pulses.has_marks = false
    Pulses.has_frenzy = false
    Pulses.has_syringe = false
    Pulses.field_life_time = 0
end

--- Returns and clears the clamped excess of the restores since the last sample.
-- The HUD element calls it once per sample.
-- treturn: number Toughness points
Pulses.consume = function()
    local pending_excess = Pulses.pending_excess

    Pulses.pending_excess = 0

    return pending_excess
end

--- The Hive Scum shares nothing with allies, so there is never a share burst.
-- treturn: number always 0
Pulses.consume_burst = function()
    return 0
end

--- No restore of the Hive Scum is shown as a flash.
-- treturn: number always 0
Pulses.consume_burst_overflow = function()
    return 0
end

--- Every regeneration of the Hive Scum is followed tick by tick, so none is left to model at full Toughness.
-- treturn: number always 0
Pulses.active_continuous_fraction = function()
    return 0
end

-- ----------------------------------------------------------------------------
-- Pulse recording
-- ----------------------------------------------------------------------------

--- Returns whether the client is re-simulating the unit's last frames after a misprediction.
-- treturn: bool
local function _is_resimulating()
    local unit_data_extension = Pulses.unit_data_extension

    return unit_data_extension and unit_data_extension.is_resimulating or false
end

--- Returns what a restore asks for right now, unless the game would refuse it.
-- ?number: fraction restore as a fraction of maximum Toughness; ignored unless positive
-- ?bool: apply_replenish_stat_buffs scale by the replenish stat buffs, as they are now
-- ?string: reason the game's replenish reason
-- treturn: ?number Toughness points, nil when there is nothing to count
local function _wanted_points(fraction, apply_replenish_stat_buffs, reason)
    if not fraction or fraction <= 0 or Blocked.is_blocked(Pulses.character_state_component, Pulses.assisted_state_input_component, Pulses.buff_extension, reason) then
        return nil
    end

    local wanted = fraction * Pulses.toughness_extension:max_toughness()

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
-- ?bool: lands_on_empty true when the game gives the restore only on an empty bar
local function _add_pulse(fraction, apply_replenish_stat_buffs, reason, source, before_applied, lands_on_empty)
    local wanted = _wanted_points(fraction, apply_replenish_stat_buffs, reason)

    if wanted then
        _count_restore(wanted, source, before_applied, lands_on_empty)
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

-- ----------------------------------------------------------------------------
-- Vulture's Mark
-- ----------------------------------------------------------------------------

--- Ends the running step: its kills now only wait for their marks.
local function _end_mark_step()
    Pulses.mark_kills_waiting = Pulses.mark_kills_waiting + Pulses.mark_step_kills
    Pulses.mark_step_kills = 0
    Pulses.mark_step_undecided = 0
end

--- Reads the marks and takes those that arrived off the waiting kills. A mark that does not come in time never
-- comes.
-- number: now gameplay time
-- treturn: number marks
local function _follow_marks(now)
    local stacks = Pulses.buff_extension:current_stacks(Sources.mark_buff_name)
    local arrived = stacks - Pulses.mark_stacks

    Pulses.mark_stacks = stacks

    if arrived > 0 then
        _end_mark_step()

        Pulses.mark_kills_waiting = math_max(Pulses.mark_kills_waiting - arrived, 0)
    elseif now - Pulses.mark_kill_t > MARK_DELAY then
        _end_mark_step()

        Pulses.mark_kills_waiting = 0
    end

    return stacks
end

--- Records Vulture's Mark for the ranged kill of an Elite or a Specialist.
-- In the step after the kills the game first adds a mark for each of them. Then every one of these kills
-- restores if there are now 3 marks, but only when there was a mark before that step. The marks reach this
-- machine after the kill's report, so those on their way are added here. A kill that is one mark short
-- restores after all when another kill of the same step brings the missing one.
local function _add_mark_kill()
    local now = _now()
    local stacks = _follow_marks(now)
    local fixed_t = _fixed_t()

    if fixed_t ~= Pulses.mark_step_t then
        _end_mark_step()

        Pulses.mark_step_t = fixed_t
    end

    local marks_before = stacks + Pulses.mark_kills_waiting
    local step_kills = Pulses.mark_step_kills + 1
    local undecided = Pulses.mark_step_undecided + 1

    Pulses.mark_kill_t = now
    Pulses.mark_step_kills = step_kills

    if marks_before > 0 and marks_before + step_kills >= Sources.marks_needed then
        for _ = 1, undecided do
            _add_pulse(Sources.mark_kill_fraction, true, nil, SOURCE_MARK_KILL)
        end

        undecided = 0
    end

    Pulses.mark_step_undecided = undecided
end

-- ----------------------------------------------------------------------------
-- Precision Violence
-- ----------------------------------------------------------------------------

--- Records Precision Violence for one melee hit, with the game's own rule.
-- A hit restores when it is better than every hit before it in the attack (4 %, 8 % for a weakspot or a
-- critical hit, 12 % for both), and then all of its own percentage.
-- bool: starts_attack true for the first hit of an attack
-- bool: hit_weakspot
-- bool: is_critical_strike
-- ?bool: before_applied true when the hit is seen before the game applies the restore
local function _add_melee_hit_pulse(starts_attack, hit_weakspot, is_critical_strike, before_applied)
    local hit_fraction = starts_attack and 0 or Pulses.hit_fraction
    local fraction = Sources.melee_hit_fraction

    if hit_weakspot and is_critical_strike then
        fraction = Sources.melee_hit_critical_weakspot_fraction
    elseif hit_weakspot or is_critical_strike then
        fraction = Sources.melee_hit_weakspot_fraction
    end

    Pulses.hit_fraction = math_max(hit_fraction, fraction)

    if fraction > hit_fraction then
        _add_pulse(fraction, true, nil, SOURCE_MELEE_HIT, before_applied)
    end
end

--- Handles the event of one own melee hit: counts it when hosting, and lets it wait for its report on a client.
-- The enemies of an attack are numbered, and a number that does not go up starts a new attack. So does the
-- tick of a Crowbar stuck in an enemy; the Saw's tick sends no event. A second attack that finishes an enemy
-- does not count.
-- tab: params hit event parameters
local function _on_melee_hit(params)
    if params.is_instakill then
        return
    end

    local target_index = params.target_index or 0
    local starts_attack = target_index <= Pulses.hit_index

    Pulses.hit_index = target_index

    if Pulses.is_host then
        _add_melee_hit_pulse(starts_attack, params.hit_weakspot, params.is_critical_strike, true)

        return
    end

    if starts_attack then
        Pulses.hit_attack = Pulses.hit_attack + 1
    end

    last_hit = last_hit + 1

    if last_hit - settled_hit > MAX_WAITING_HITS then
        settled_hit = settled_hit + 1
    end

    local hit = waiting_hits[last_hit % MAX_WAITING_HITS + 1]

    hit.unit = params.attacked_unit
    hit.attack = Pulses.hit_attack
    hit.t = _now()
end

--- Takes the own hit a report belongs to off the waiting ones.
-- Reports come in the order of the hits, so the waiting hits before the one on the same enemy never get
-- theirs: the server's sweep missed, or the enemy was dead there already. A report about an enemy the own game
-- did not touch, or one it no longer names, takes the oldest waiting hit.
-- param: attacked_unit enemy unit, nil when the server no longer had it when it sent the report
-- number: now gameplay time
-- treturn: ?number number of the hit's attack, nil when no hit waits
local function _take_waiting_hit(attacked_unit, now)
    while settled_hit < last_hit and now - waiting_hits[(settled_hit + 1) % MAX_WAITING_HITS + 1].t > REPORT_DELAY do
        settled_hit = settled_hit + 1
    end

    if settled_hit == last_hit then
        return nil
    end

    local reported_hit = settled_hit + 1

    if attacked_unit then
        for i = reported_hit, last_hit do
            if waiting_hits[i % MAX_WAITING_HITS + 1].unit == attacked_unit then
                reported_hit = i

                break
            end
        end
    end

    settled_hit = reported_hit

    return waiting_hits[reported_hit % MAX_WAITING_HITS + 1].attack
end

--- Records Precision Violence for the server's report of one own melee hit, on a client.
-- The game sends one report for every hit event, with the same weakspot and critical hit, and restores one step
-- later. The report does not number the enemies, so the own hits tell which attack it belongs to; without one,
-- a pause since the last report starts a new attack. Two kinds of report have no counting hit: the second
-- attack that finishes an enemy, and damage that sends no hit event, such as the Saw's tick. Only the hit that
-- kills a boss with a scripted death gets no report, so its restore is missed. The bar can already show the
-- restore when the report arrives, so it is not counted as seen before the game applied it.
-- ?tab: damage_profile damage profile of the attack
-- param: attacked_unit enemy unit, nil when unknown
-- bool: hit_weakspot
-- bool: is_critical_strike
local function _on_melee_report(damage_profile, attacked_unit, hit_weakspot, is_critical_strike)
    if damage_profile and (damage_profile.skip_on_hit_proc or FINISHING_PROFILES[damage_profile.name]) then
        return
    end

    local now = _now()
    local attack = _take_waiting_hit(attacked_unit, now)
    local reported_attack = Pulses.reported_attack
    local starts_attack

    if attack and reported_attack then
        starts_attack = attack ~= reported_attack
    else
        starts_attack = now - Pulses.report_t > ATTACK_GAP
    end

    if attack or starts_attack then
        Pulses.reported_attack = attack
    end

    Pulses.report_t = now

    _add_melee_hit_pulse(starts_attack, hit_weakspot, is_critical_strike)
end

-- ----------------------------------------------------------------------------
-- Attack reports
-- ----------------------------------------------------------------------------

--- Returns whether an enemy is an Elite or a Specialist.
-- param: attacked_unit enemy unit, nil when the server no longer had it when it sent the report
-- treturn: bool
local function _is_elite_or_special(attacked_unit)
    local unit_data_extension = attacked_unit and ScriptUnit.has_extension(attacked_unit, "unit_data_system")
    local breed = unit_data_extension and unit_data_extension:breed()
    local tags = breed and breed.tags

    return tags and (tags.elite or tags.special) and true or false
end

--- Returns whether a kill was close enough for Voice of Tertium. The position is read from the unit, not from
-- `POSITION_LOOKUP`: a client handles the report before the game refills that table for the frame.
-- param: hit_world_position where the enemy was hit, nil when unknown
-- treturn: bool
local function _is_close(hit_world_position)
    return hit_world_position ~= nil and Vector3.distance_squared(hit_world_position, Unit.world_position(Pulses.unit, 1)) <= Sources.close_range_squared
end

--- Records what one of the local player's hits or kills restores.
-- The melee kill comes first, because the game applies it before it reports the kill, and every talent after.
-- Kills by toxin and by explosions are neither melee nor ranged and restore nothing. The arguments are those
-- of `AttackReportManager.add_attack_result`.
-- ?tab: damage_profile damage profile of the attack
-- param: attacked_unit unit that was hit
-- param: attacking_unit unit that attacked; only the local player's attacks count
-- param: hit_world_position where it was hit, nil when unknown
-- string: attack_result `died` for a kill
-- string: attack_type such as `melee` or `ranged`
-- bool: hit_weakspot whether it hit a weakspot
-- bool: is_critical_strike whether the attack was a critical hit
Pulses.on_attack_result = function(damage_profile, attacked_unit, attacking_unit, attack_direction, hit_world_position, hit_weakspot, damage, attack_result, attack_type, damage_efficiency, is_critical_strike)
    if not Pulses.enabled or attacking_unit ~= Pulses.unit then
        return
    end

    local is_kill = attack_result == ATTACK_RESULT_DIED

    if attack_type == ATTACK_TYPE_MELEE then
        if is_kill and Blocked.is_enemy_kill(attacking_unit, attacked_unit) then
            _add_pulse(Sources.melee_kill_base_fraction * _replenish_multiplier(true), false, nil, SOURCE_MELEE_KILL)
        end

        if Pulses.has_melee_hit and not Pulses.is_host then
            _on_melee_report(damage_profile, attacked_unit, hit_weakspot, is_critical_strike)
        end
    end

    if not is_kill then
        return
    end

    _add_pulse(Blessings.on_kill(attacked_unit, attacking_unit, damage_profile, hit_world_position, attack_type, is_critical_strike), false, nil, SOURCE_BLESSING)

    if attack_type ~= ATTACK_TYPE_RANGED and not (damage_profile and damage_profile.count_as_ranged_attack) then
        return
    end

    if not Pulses.has_close_kill and not Pulses.has_marks then
        return
    end

    local is_elite_or_special = _is_elite_or_special(attacked_unit)

    if Pulses.has_close_kill and _is_close(hit_world_position) then
        _add_pulse(is_elite_or_special and Sources.close_kill_elite_fraction or Sources.close_kill_fraction, true, nil, SOURCE_CLOSE_KILL)
    end

    if is_elite_or_special and Pulses.has_marks then
        _add_mark_kill()
    end
end

-- ----------------------------------------------------------------------------
-- Events
-- ----------------------------------------------------------------------------

--- Follows the buff events queued for the local player's unit.
-- Every combat ability that sends the event fills the bar; placing Stimm Supply sends none. Chem Fortified
-- restores for every stimm used, on the own unit or an ally, with the stat buffs from before the stimm. Those
-- are still the current ones at this moment. But the own injection's buff comes just before the event, and on a
-- client it changes what `_false_bonus` takes off for a Stimm Supply without talents, so the multiplier noted
-- with that buff is used. When hosting, the first entry into a Stimm Supply that carries a stimm sends that
-- event too; `Pulses.update` finds those entries on a client. While the unit re-simulates, all events were
-- seen before. A hit the client only found then can have restored already, so it does not wait for the bar.
-- tab: buff_extension buff extension the event was queued for
-- string: event proc event name
-- ?tab: params event parameters
Pulses.on_proc_event = function(buff_extension, event, params)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension or _is_resimulating() then
        return
    end

    if event == PROC_EVENT_HIT then
        if Pulses.has_melee_hit and params.attack_type == ATTACK_TYPE_MELEE then
            _on_melee_hit(params)
        end
    elseif event == PROC_EVENT_COMBAT_ABILITY then
        _add_predicted_pulse(1, false, REASON_STANCE, SOURCE_STANCE)
    elseif event == PROC_EVENT_SYRINGE_USED then
        if Pulses.has_syringe then
            local fixed_t = _fixed_t()
            local is_injection = math_abs(fixed_t - Pulses.injection_t) < SAME_STEP

            Pulses.syringe_t = fixed_t

            _add_predicted_pulse(Sources.syringe_fraction * (is_injection and Pulses.injection_multiplier or _replenish_multiplier()), false, nil, SOURCE_SYRINGE, true)
        end
    end

    local fraction, is_late = Blessings.on_event(buff_extension, event, params, Pulses.inventory_component)

    if is_late then
        _add_pulse(fraction, false, nil, SOURCE_BLESSING)
    else
        _add_predicted_pulse(fraction, false, nil, SOURCE_BLESSING, true)
    end
end

--- Records Burst of Energy, which gives half the bar back when it breaks. It lands on the empty bar, so only a
-- replenish multiplier above 2 makes it overflow, even if a client's bar does not show the break yet.
-- tab: buff_extension buff extension whose proc became active
-- ?int: index index of the buff instance
Pulses.on_proc_active = function(buff_extension, index)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    local buff_instance = index and buff_extension._buffs_by_index[index]

    if buff_instance and buff_instance:template_name() == Sources.broken_buff_name then
        _add_pulse(Sources.broken_fraction, true, nil, SOURCE_BROKEN, false, true)
    end
end

-- ----------------------------------------------------------------------------
-- Cartel Special
-- ----------------------------------------------------------------------------

--- Notes an injection of the own Cartel Special on a client, with the replenish multiplier from before it.
-- The client predicts the injection, so the stimm's own bonus has raised the stat buffs by the time the
-- server's Barrage arrives, while the server restores without it. A correction can add the buff again, with
-- the start time it had: that is the same injection.
-- tab: buff_instance the injection's buff
local function _note_injection(buff_instance)
    local start_t = buff_instance:start_time()

    if start_t - Pulses.injection_t > INJECTION_DELAY then
        Pulses.injection_multiplier = _replenish_multiplier()
    end

    Pulses.injection_t = start_t
end

--- Records one tier of Barrage of the own Cartel Special.
-- The game adds one buff for each tier, before the Cartel Special's own buff, and each restores in the next
-- step, with the stat buffs from before the stimm. An injection always restores. Of the entries into a Stimm
-- Supply only the first does, but the buffs come with every one. When hosting, the buff tells. A client
-- ignores further entries for as long as the Stimm Supply can lie there.
-- tab: buff_instance the tier's buff
local function _add_barrage(buff_instance)
    if buff_instance:owner_unit() ~= Pulses.unit then
        return
    end

    local multiplier

    if Pulses.is_host then
        if buff_instance:template_context().first_time_affected == false then
            return
        end
    else
        local now = _now()

        if now - Pulses.injection_t <= INJECTION_DELAY then
            multiplier = Pulses.injection_multiplier
        elseif now - Pulses.barrage_entry_t > ENTRY_DELAY then
            if now - Pulses.barrage_entry_t < Pulses.field_life_time then
                return
            end

            Pulses.barrage_entry_t = now
        end
    end

    _add_pulse(Sources.barrage_fraction * (multiplier or _replenish_multiplier()), false, REASON_SYRINGE, SOURCE_BARRAGE, true)
end

--- Follows the buffs the unit gets. When hosting, this is called for every player and bot.
-- tab: buff_extension buff extension that got the buff
-- tab: buff_instance the new buff
Pulses.on_buff_added = function(buff_extension, buff_instance)
    if not Pulses.enabled or buff_extension ~= Pulses.buff_extension then
        return
    end

    local template_name = buff_instance:template_name()

    if template_name == Sources.barrage_buff_name then
        _add_barrage(buff_instance)

        return
    end

    if not Pulses.is_host then
        if template_name == Sources.field_buff_name then
            Pulses.field_t = _now()
            Pulses.field_multiplier = _replenish_multiplier()
        elseif template_name == Sources.injection_buff_name and buff_instance:owner_unit() == Pulses.unit then
            _note_injection(buff_instance)
        end
    end

    _follow_buff(buff_instance, template_name)
end

--- Records Chem Fortified for a Stimm Supply on a client: own or a teammate's, on the first entry.
-- Only the server gets the event, but Chemical Dependency's buff is predicted, so the time of its last use is
-- corrected to the server's. The entry has also brought the Stimm Supply's own buff, before or after, with
-- which the multiplier from before the stimm is kept. A changed time without that buff is no use.
-- number: now gameplay time
local function _follow_syringe(now)
    local instance = Pulses.syringe_instance

    if not instance then
        return
    end

    if _is_gone(instance) then
        Pulses.syringe_instance = nil

        return
    end

    local used_t = instance:active_start_time()

    if used_t <= Pulses.syringe_t + SYRINGE_INTERVAL then
        return
    end

    if now - Pulses.field_t <= FIELD_SYRINGE_DELAY then
        Pulses.syringe_t = used_t

        if Pulses.has_syringe then
            _add_pulse(Sources.syringe_fraction * Pulses.field_multiplier, false, nil, SOURCE_SYRINGE)
        end
    elseif now - used_t > FIELD_SYRINGE_DELAY then
        Pulses.syringe_t = used_t
    end
end

--- Forgets the Cartel Special buffs that ended.
local function _drop_ended_stimms()
    local kept = 0

    for i = 1, num_stimms do
        local stimm = stimms[i]

        if _is_gone(stimm.instance) then
            stimm.instance = nil
            stimm.owner = nil
        else
            kept = kept + 1
            stimms[i], stimms[kept] = stimms[kept], stimm
        end
    end

    num_stimms = kept
end

-- ----------------------------------------------------------------------------
-- Ticks
-- ----------------------------------------------------------------------------

--- Records a tick of Toxic Renewal: 1 % for every poisoned enemy within 15 m, at most 10. The buff counts them
-- itself, on every machine.
local function _follow_toxin()
    local instance = Pulses.toxin_instance

    if _is_gone(instance) then
        Pulses.toxin_instance = nil

        return
    end

    local next_t = instance._next_interval_t

    if next_t == Pulses.toxin_next_t then
        return
    end

    Pulses.toxin_next_t = next_t

    local enemies = instance:template_data().num_toxined_in_range or 0

    _add_pulse(Sources.toxin_fraction_per_enemy * math_min(enemies, Sources.toxin_max_enemies), true, nil, SOURCE_TOXIN)
end

--- Records the ticks of Regain and forgets the buffs that ended.
local function _follow_regains()
    local kept = 0

    for i = 1, num_regains do
        local regain = regains[i]
        local instance = regain.instance

        if _is_gone(instance) then
            regain.instance = nil
        else
            local next_t = instance._next_interval_t

            if next_t ~= regain.next_t then
                regain.next_t = next_t

                _add_pulse(Sources.regain_fraction, true, REASON_SYRINGE, SOURCE_REGAIN)
            end

            kept = kept + 1
            regains[i], regains[kept] = regains[kept], regain
        end
    end

    num_regains = kept
end

--- Records the ticks of Adrenaline Unbound while Adrenaline Frenzy is up.
-- The first tick comes with the buff and the next ones a second apart, even when the buff is renewed in
-- between. The last one is due just as Frenzy ends, so 10 s of it have 11 ticks and 20 s have 21.
-- number: now gameplay time
local function _follow_frenzy(now)
    local next_t = Pulses.frenzy_next_t

    if Pulses.buff_extension:current_stacks(Sources.frenzy_buff_name) > 0 then
        next_t = next_t or now

        while next_t <= now do
            next_t = next_t + Sources.frenzy_tick_interval

            _add_pulse(Sources.frenzy_tick_fraction, true, nil, SOURCE_FRENZY)
        end

        Pulses.frenzy_next_t = next_t
    elseif next_t then
        Pulses.frenzy_next_t = nil

        if next_t <= now + LAST_TICK_DELAY then
            _add_pulse(Sources.frenzy_tick_fraction, true, nil, SOURCE_FRENZY)
        end
    end
end

--- Counts the predicted restores that are due and the ticks of every timer, and looks for the marks that are on
-- their way. The HUD element calls it every frame, after it read the bar.
Pulses.update = function()
    if not Pulses.enabled then
        return
    end

    Predicted.update()

    if Pulses.toxin_instance then
        _follow_toxin()
    end

    if num_regains > 0 then
        _follow_regains()
    end

    local now = _now()

    if Pulses.has_frenzy then
        _follow_frenzy(now)
    end

    -- The kills of one step all come in one frame.
    if Pulses.mark_kills_waiting > 0 or Pulses.mark_step_kills > 0 then
        _follow_marks(now)
        _end_mark_step()
    end

    if Pulses.is_host then
        return
    end

    _follow_syringe(now)

    if num_stimms > 0 then
        _drop_ended_stimms()
    end
end

return Pulses
