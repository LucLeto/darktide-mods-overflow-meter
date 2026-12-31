--- TEMPORARY: compares the mission statistics with the game's own Toughness accounting in solo play.
-- When this machine runs the game session (solo play, the Psykhanium, hosting), every Toughness
-- restore of the local player passes through `PlayerUnitToughnessExtension._handle_procs(amount,
-- recovered_amount, reason)` with the exact amount it asked for and the amount that restored the
-- bar. This module sums both per reason and logs them next to the mod's own totals: one line a
-- minute, and a per-reason breakdown plus a chat line when the mission ends. On a client the local
-- player has no such extension, so the hook never fires there.
--
-- The game's totals use the mod's definitions: Replenished is everything that restored the bar,
-- Overflowed is what was asked for but clamped, without the support teammates give you
-- (`ALLY_REASONS`), and Generated is their sum.
--
-- The pulse modules label what they count with the game's replenish reason (`record_mod`), so the
-- breakdown sets each source's requested and overflowed amounts against the game's. Sources the
-- game restores without a reason (`<nil>`) are labelled by the mod and summed onto `<nil>`
-- (`MOD_TAG_REASONS`), as are labels the mod splits off a reason. Every tracked archetype's
-- modules label their sources. Most Skitarii talents restore under the one reason
-- `cryptic_talent` and all of the Sister Novitiate's under `dauntless_talent`, Veteran talents
-- share `talent_toughness_1` and `talent_toughness_3`, two Ogryn talents `talent_toughness_2` and two of
-- the Hive Scum's stimm talents `broker_syringe`, so the game's side splits those reasons by the buff
-- template that restored, found on the call stack (`SPLIT_REASONS`).
--
-- Most talents of the Arbitrator and the Hive Scum and one of the Ogryn restore without any reason. Their
-- source modules list those buff templates (`nil_reason_templates`), and the game's side splits these
-- restores off `<nil>` as `<nil>:template`; the blessings stay under `<nil>`. When such a restore, or one of a
-- stimm, comes from another player's buff, it is ally support. The same place on the stack tells whose
-- Nuncio-Aquila restored (`OWN_DRONE_REASON`).
--
-- It also sums, for every restore the server applied before the mod saw it (kills, procs, the lunge),
-- the overflow the plain bar would have given next to the one counted (`record_headroom`). That part
-- works on a client too, so multiplayer missions show how much the headroom's bookkeeping changes. A
-- client also logs every source the mod counted (`[OFM] client source=…`).
--
-- Three diagnostics follow the at-full gaps. Per reason, the game's calls are counted as full
-- (nothing restored) or partial (clamped in part), with the time each kind covered: the gap to
-- the reason's previous call, when that was at most `MAX_TICK_GAP` ago. The breakdown sets that
-- time next to the mod's samples for the label (each covers `SAMPLE_INTERVAL`), which compares
-- the time at full of the continuous sources. The HUD element reports every sample's missing
-- Toughness (`record_sample`), bucketed by how far below full the bar was, overall and while a
-- modelled continuous source ran. And a restore larger than `OUTLIER_FACTOR` times maximum
-- Toughness is logged at once with its callers, to find where such restores come from.
--
-- Loaded by `OverflowMeter.lua` while `DEBUG_TRUTH` is on and stored as `mod._debug_truth`.
-- Remove before release, together with its load line, its three calls there, the `record_sample`
-- calls in the HUD element, the `record_mod` and `record_headroom` calls in the pulse modules and the
-- HUD element, the source labels and `continuous_parts` in the pulse modules of the Sister Novitiate, the
-- Arbitrator, the Hive Scum and the Ogryn, the source labels passed in `OverflowMeter_pulses.lua` and
-- `OverflowMeter_pulses_veteran.lua` (with the latter's `continuous_parts`), `nil_reason_templates` in the
-- source modules, the `source` and the measured wait in `OverflowMeter_predicted.lua`, and the warp profile line
-- in `OverflowMeter_sources_psyker.lua`.
-- module: OverflowMeter_debug_truth
-- alias: Truth
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local Stats = mod._stats

local Managers = Managers
local ScriptUnit = ScriptUnit
local debug_getinfo = debug and debug.getinfo
local debug_getlocal = debug and debug.getlocal
local math_floor = math.floor
local next = next
local pairs = pairs
local string_find = string.find
local string_format = string.format
local table_concat = table.concat
local table_sort = table.sort
local tostring = tostring
local type = type

--- Seconds between the running total lines.
local INTERVAL = 60

--- The key of the restores without a reason, the part before the template of those that are split, and the
-- key of those that another player's buff gave.
local NO_REASON = "<nil>"
local NO_REASON_PREFIX = NO_REASON .. ":"
local ALLY_NO_REASON = NO_REASON_PREFIX .. "ally_support"

--- Replenish reasons of support teammates give you, kept out of Overflowed like the mod does.
local ALLY_REASONS = {
    [ALLY_NO_REASON] = true,
    broker_syringe_ally = true,
    shared = true,
    adamant_buff_drone = true,
    psyker_sphere = true,
    pinning_dog_kills_buff_allies = true,
    dauntless_banner = true
}

--- Mod labels for sources the game restores without a reason, or under a reason it shares with
-- another source, and the game reason they sum onto. `continuous_model` is the modelled at-full
-- regeneration: the Zealot's elite-kill window, the Psyker's Disrupt Destiny. `psyker_melee_hit`
-- is Warp Expenditure's per-hit restore, which shares its reason with the talent's regeneration.
-- The two residual labels are Quietude's Peril changes no report covered. `psyker_sphere` is the
-- Psyker's own dome, which the game's side keeps apart from a teammate's (`OWN_DOME_REASON`).
local MOD_TAG_REASONS = {
    blessing = "<nil>",
    continuous_model = "<nil>",
    psyker_melee_hit = "psyker_melee_toughness",
    warp_generation_residual = "toughness_on_warp_generation",
    vent_residual = "toughness_on_vent",
    psyker_sphere = "psyker_sphere_own",
    discharge_use = "ability_shout",
    discharge_hit = "ability_shout"
}

--- Reasons the game shares between several talents of a class, split by the buff template that
-- restored: the key becomes `reason:template`. Per archetype, because other classes reuse the
-- names (`talent_toughness_3` is also the Zealot's in-melee regeneration).
local SPLIT_REASONS = {
    cryptic = {
        cryptic_talent = true
    },
    veteran = {
        talent_toughness_1 = true,
        talent_toughness_3 = true
    },
    dauntless = {
        dauntless_talent = true
    },
    broker = {
        broker_syringe = true
    },
    ogryn = {
        talent_toughness_2 = true
    }
}

--- Buff templates the mod models together, summed under one key: the Skitarii adapter that
-- covers every temporary regeneration talent.
local TEMPLATE_GROUPS = {
    cryptic_multi_hits_restore_toughness = "temporary_regeneration",
    cryptic_crits_grant_tdr = "temporary_regeneration",
    cryptic_elite_kills_toughness = "temporary_regeneration",
    cryptic_electrocution_toughness = "temporary_regeneration",
    cryptic_toughness_on_damage_taken = "temporary_regeneration",
    cryptic_redline_toughness = "temporary_regeneration"
}

--- The Skitarii HUD adapters' labels, matching the game's keys above.
local ADAPTER_LABELS = {
    precision_stance = "ability_stance",
    toughness_per_charge = "cryptic_talent:cryptic_toughness_per_charge",
    ranged_kill_regeneration = "cryptic_talent:cryptic_ranged_stacking_toughness_stack",
    temporary_regeneration = "cryptic_talent:temporary_regeneration"
}

--- How far up the call stack the restoring buff function is searched for.
local MAX_STACK_DEPTH = 18

--- Longest gap between two calls of one reason that still counts as one running source, in
-- seconds; longer gaps are a new start and cover no time.
local MAX_TICK_GAP = 1.1
--- The HUD element's sample interval, the time each of the mod's at-full samples covers.
local SAMPLE_INTERVAL = 0.25
--- A restore asking for more than this many times maximum Toughness is logged as an outlier.
local OUTLIER_FACTOR = 1.5
--- At most this many outliers are logged per mission; the rest are only counted.
local MAX_OUTLIER_LOGS = 20
--- Caller frames logged per outlier, from the hooked function's caller on.
local OUTLIER_STACK_FIRST = 3
local OUTLIER_STACK_LAST = 14
--- Upper bounds of the sample buckets, as fractions of maximum Toughness missing: full (as the
-- HUD element counts it), below 1 %, below 5 %; anything more is `lower`.
local BUCKET_FULL = 0.001
local BUCKET_1 = 0.01
local BUCKET_5 = 0.05

--- The Telekine Dome's reason, the buff it gives everyone inside, and the key the game's restores
-- inside the local Psyker's own dome are summed under (not ally support).
local DOME_REASON = "psyker_sphere"
local OWN_DOME_REASON = "psyker_sphere_own"

--- The same for the Nuncio-Aquila and for Canine Morale. The drone's buff knows its owner. Canine Morale's does
-- not, so it counts as the Arbitrator's own when they have the talent, which gives them the buff named here.
local DRONE_REASON = "adamant_buff_drone"
local OWN_DRONE_REASON = "adamant_buff_drone_own"
local CANINE_MORALE_REASON = "pinning_dog_kills_buff_allies"
local OWN_CANINE_MORALE_REASON = "pinning_dog_kills_buff_allies_own"
local CANINE_MORALE_TALENT_BUFF_NAME = "adamant_pinning_dog_kills_buff_allies"

--- The reason of a Cartel Special's restores, and the key of those from another player's stimm.
local STIMM_REASON = "broker_syringe"
local ALLY_STIMM_REASON = "broker_syringe_ally"

local Truth = {}

--- The game's sums per reason (`calls`, `wanted`, `recovered`), the mod's per label (`events`,
-- `wanted`, `overflowed`), the time to the next total line, and whether this mission was reported
-- already.
local reasons = {}
local mod_sources = {}
local headroom = {}
local timer = 0
local reported = false

--- Restores above the outlier size this mission.
local outliers = 0

--- Sample buckets (`full`, `below_1`, `below_5`, `lower`) over every sample, and over the
-- samples while a modelled continuous source ran.
local samples_all = {
    count = 0,
    full = 0,
    below_1 = 0,
    below_5 = 0,
    lower = 0
}
local samples_continuous = {
    count = 0,
    full = 0,
    below_1 = 0,
    below_5 = 0,
    lower = 0
}
local SAMPLE_BUCKETS = {
    samples_all,
    samples_continuous
}
local SAMPLE_BUCKET_LABELS = {
    "all",
    "continuous"
}

--- Below this many Toughness points the bar counts as full, and a change as none.
local EPSILON = 0.5
--- Below this many Toughness points a call restored nothing. Power Overflow asks for exactly 0,
-- and per-frame ticks restore far less than `EPSILON`, so this has to be tiny.
local NOTHING_RESTORED = 1e-4

--- Returns the local player, if any.
-- treturn: ?tab player
local function _local_player()
    local player_manager = Managers.player

    return player_manager and player_manager.local_player_safe and player_manager:local_player_safe(1)
end

--- Returns the local player's unit, if any.
-- treturn: ?param unit
local function _local_unit()
    local player = _local_player()

    return player and player.player_unit
end

--- Returns the local player's archetype name, if any.
-- treturn: ?string
local function _local_archetype()
    local player = _local_player()

    return player and player.archetype_name and player:archetype_name()
end

--- Returns the context of the buff whose function asked for the restore, from the call stack: the nearest
-- buff file frame with a `template_context` among its first parameters.
-- treturn: ?tab template context, nil when no buff restored or the debug library is missing
local function _restoring_context()
    if not debug_getinfo or not debug_getlocal then
        return nil
    end

    for level = 3, MAX_STACK_DEPTH do
        local info = debug_getinfo(level, "S")

        if not info then
            return nil
        end

        local source = info.source

        if type(source) == "string" and string_find(source, "buff", 1, true) then
            for index = 1, 4 do
                local name, value = debug_getlocal(level, index)

                if not name then
                    break
                end

                if name == "template_context" and type(value) == "table" then
                    return value
                end
            end
        end
    end

    return nil
end

--- Returns the name of the template a buff context belongs to.
-- ?tab: context template context
-- treturn: ?string
local function _template_name(context)
    local template = context and context.template

    return type(template) == "table" and template.name or nil
end

--- Returns the key of a restore the game gave without a reason.
-- param: unit local player unit
-- treturn: string
local function _key_without_reason(unit)
    local archetype = _local_archetype()
    local sources = archetype and mod._sources_by_archetype and mod._sources_by_archetype[archetype]
    local templates = sources and sources.nil_reason_templates

    if not templates then
        return NO_REASON
    end

    local context = _restoring_context()

    if context and context.unit and context.unit ~= unit then
        return ALLY_NO_REASON
    end

    local template_name = _template_name(context)

    return template_name and templates[template_name] and NO_REASON_PREFIX .. template_name or NO_REASON
end

--- Returns whether the local player has the talent Canine Morale.
-- param: unit local player unit
-- treturn: bool
local function _has_canine_morale(unit)
    local buff_extension = ScriptUnit.has_extension(unit, "buff_system")

    return buff_extension ~= nil and buff_extension.has_buff_using_buff_template ~= nil and buff_extension:has_buff_using_buff_template(CANINE_MORALE_TALENT_BUFF_NAME)
end

--- Returns the key a restore is summed under: its reason, which support from teammates keeps and own restores of
-- the same kind do not, or its reason with the buff template that restored where several talents share one.
-- param: unit local player unit
-- ?string: reason replenish reason
-- treturn: string
local function _game_key(unit, reason)
    if not reason then
        return _key_without_reason(unit)
    end

    if reason == DOME_REASON then
        return mod._pulses_psyker.own_dome_share() > 0 and OWN_DOME_REASON or reason
    elseif reason == DRONE_REASON then
        local context = _restoring_context()

        return context and context.owner_player ~= nil and context.owner_player == _local_player() and OWN_DRONE_REASON or reason
    elseif reason == CANINE_MORALE_REASON then
        return _has_canine_morale(unit) and OWN_CANINE_MORALE_REASON or reason
    elseif reason == STIMM_REASON then
        local context = _restoring_context()

        if context and context.owner_unit and context.owner_unit ~= unit then
            return ALLY_STIMM_REASON
        end
    end

    local split_reasons = SPLIT_REASONS[_local_archetype()]

    if not split_reasons or not split_reasons[reason] then
        return reason
    end

    local template_name = _template_name(_restoring_context())

    return reason .. ":" .. (template_name and (TEMPLATE_GROUPS[template_name] or template_name) or "?")
end

--- Returns the current gameplay time, or nil before the gameplay timer exists.
-- treturn: ?number
local function _now()
    local time_manager = Managers.time

    if time_manager and time_manager.has_timer and time_manager:has_timer("gameplay") then
        return time_manager:time("gameplay")
    end

    return nil
end

--- Returns the callers of the hooked function as `file:line` frames.
-- treturn: string
local function _caller_frames()
    if not debug_getinfo then
        return "?"
    end

    local frames = {}

    for level = OUTLIER_STACK_FIRST, OUTLIER_STACK_LAST do
        local info = debug_getinfo(level, "Sl")

        if not info then
            break
        end

        frames[#frames + 1] = string_format("%s:%s", tostring(info.short_src), tostring(info.currentline))
    end

    return table_concat(frames, " < ")
end

--- Logs a restore larger than the outlier size, with its callers, up to the per-mission limit.
-- tab: toughness_extension the local player's toughness extension
-- number: amount wanted restore
-- ?number: recovered_amount what restored the bar
-- ?string: reason replenish reason
local function _check_outlier(toughness_extension, amount, recovered_amount, reason)
    local max_toughness = toughness_extension.max_toughness and toughness_extension:max_toughness()

    if type(max_toughness) ~= "number" or max_toughness <= 0 or amount <= OUTLIER_FACTOR * max_toughness then
        return
    end

    outliers = outliers + 1

    if outliers <= MAX_OUTLIER_LOGS then
        mod:info("[OFM] truth outlier #%d reason=%s amount=%.1f recovered=%.1f max=%.1f (x%.1f) callers: %s", outliers, tostring(reason), amount, type(recovered_amount) == "number" and recovered_amount or 0, max_toughness, amount / max_toughness, _caller_frames())
    end
end

-- The game restored, or tried to restore, Toughness on a player unit; sums the local player's.
mod:hook_safe("PlayerUnitToughnessExtension", "_handle_procs", function (self, amount, recovered_amount, reason)
    if type(amount) ~= "number" or amount <= 0 or self._unit ~= _local_unit() then
        return
    end

    _check_outlier(self, amount, recovered_amount, reason)

    local key = _game_key(self._unit, reason)
    local entry = reasons[key]

    if not entry then
        entry = {
            calls = 0,
            wanted = 0,
            recovered = 0,
            full_calls = 0,
            partial_calls = 0,
            full_time = 0,
            partial_time = 0,
            active_time = 0,
            last_t = nil
        }
        reasons[key] = entry
    end

    local recovered = type(recovered_amount) == "number" and recovered_amount or 0

    entry.calls = entry.calls + 1
    entry.wanted = entry.wanted + amount
    entry.recovered = entry.recovered + recovered

    -- Time the reason covered since its previous call, split by how this call was clamped.
    local now = _now()
    local last_t = entry.last_t
    local gap = now and last_t and now - last_t
    local covered = gap and gap >= 0 and gap <= MAX_TICK_GAP and gap or 0

    entry.last_t = now
    entry.active_time = entry.active_time + covered

    if recovered < NOTHING_RESTORED then
        entry.full_calls = entry.full_calls + 1
        entry.full_time = entry.full_time + covered
    elseif recovered < amount - NOTHING_RESTORED then
        entry.partial_calls = entry.partial_calls + 1
        entry.partial_time = entry.partial_time + covered
    end
end)

--- Returns the game's totals in the mod's definitions.
-- treturn: number generated
-- treturn: number replenished
-- treturn: number overflowed, without ally support
-- treturn: number ally support that overflowed
local function _totals()
    local replenished = 0
    local overflowed = 0
    local ally_overflowed = 0

    for key, entry in pairs(reasons) do
        local excess = entry.wanted - entry.recovered

        replenished = replenished + entry.recovered

        if excess > 0 then
            if ALLY_REASONS[key] then
                ally_overflowed = ally_overflowed + excess
            else
                overflowed = overflowed + excess
            end
        end
    end

    return replenished + overflowed, replenished, overflowed, ally_overflowed
end

--- Returns the game's and the mod's totals as one log line.
-- string: label line label
-- treturn: string
local function _totals_line(label)
    local generated, replenished, overflowed, ally_overflowed = _totals()

    return string_format(
        "[OFM] truth %s: game generated=%.0f replenished=%.0f overflowed=%.0f (ally support overflowed=%.0f) | mod generated=%.0f replenished=%.0f overflowed=%.0f",
        label,
        generated,
        replenished,
        overflowed,
        ally_overflowed,
        Stats.generated,
        Stats.replenished,
        Stats.overflowed
    )
end

--- Returns the comparison label of a Skitarii HUD adapter, matching the game's split keys.
-- string: name adapter name
-- treturn: string
Truth.adapter_label = function (name)
    return ADAPTER_LABELS[name] or name
end

--- Adds one restore the mod counted.
-- ?string: source label of the source, the game's replenish reason where there is one
-- number: wanted wanted restore in Toughness points
-- number: overflowed part of it counted as overflowed
Truth.record_mod = function (source, wanted, overflowed)
    local key = source or "<untagged>"
    local entry = mod_sources[key]

    if not entry then
        entry = {
            events = 0,
            wanted = 0,
            overflowed = 0
        }
        mod_sources[key] = entry
    end

    entry.events = entry.events + 1
    entry.wanted = entry.wanted + wanted
    entry.overflowed = entry.overflowed + overflowed
end

--- Adds one sample's bar state to its bucket, overall and while a continuous source ran.
-- number: damage missing Toughness at the sample
-- number: max_toughness maximum Toughness
-- ?bool: continuous_active whether a modelled continuous source ran
Truth.record_sample = function (damage, max_toughness, continuous_active)
    if type(damage) ~= "number" or type(max_toughness) ~= "number" or max_toughness <= 0 then
        return
    end

    local fraction = damage / max_toughness
    local bucket

    if fraction <= BUCKET_FULL then
        bucket = "full"
    elseif fraction < BUCKET_1 then
        bucket = "below_1"
    elseif fraction < BUCKET_5 then
        bucket = "below_5"
    else
        bucket = "lower"
    end

    samples_all.count = samples_all.count + 1
    samples_all[bucket] = samples_all[bucket] + 1

    if continuous_active then
        samples_continuous.count = samples_continuous.count + 1
        samples_continuous[bucket] = samples_continuous[bucket] + 1
    end
end

--- Adds one restore the server applied before the mod saw it: its overflow by the plain bar and as
-- counted, and whether the bar was full when it arrived.
-- ?string: source label of the source
-- number: wanted wanted restore in Toughness points
-- number: damage missing Toughness when the restore arrived
-- number: excess the overflow counted
Truth.record_headroom = function (source, wanted, damage, excess)
    local key = source or "<untagged>"
    local entry = headroom[key]

    if not entry then
        entry = {
            events = 0,
            full = 0,
            bar_overflowed = 0,
            overflowed = 0
        }
        headroom[key] = entry
    end

    entry.events = entry.events + 1
    entry.full = entry.full + (damage < EPSILON and 1 or 0)
    entry.bar_overflowed = entry.bar_overflowed + (wanted > damage and wanted - damage or 0)
    entry.overflowed = entry.overflowed + excess
end

--- Returns the mod's sums for a game reason, over every label that maps onto it.
-- string: reason game reason
-- treturn: ?number events, nil when no label maps onto the reason
-- treturn: number wanted
-- treturn: number overflowed
local function _mod_for_reason(reason)
    local events, wanted, overflowed = nil, 0, 0

    for key, entry in pairs(mod_sources) do
        if (MOD_TAG_REASONS[key] or key) == reason then
            events = (events or 0) + entry.events
            wanted = wanted + entry.wanted
            overflowed = overflowed + entry.overflowed
        end
    end

    return events, wanted, overflowed
end

--- Forgets every sum, when a mission starts.
Truth.reset = function ()
    for key in pairs(reasons) do
        reasons[key] = nil
    end

    for key in pairs(mod_sources) do
        mod_sources[key] = nil
    end

    for key in pairs(headroom) do
        headroom[key] = nil
    end

    timer = 0
    reported = false
    outliers = 0

    for key in pairs(samples_all) do
        samples_all[key] = 0
        samples_continuous[key] = 0
    end
end

--- Logs the running totals once a minute while anything was recorded.
-- number: dt frame delta time
Truth.update = function (dt)
    if next(reasons) == nil then
        return
    end

    timer = timer + dt

    if timer < INTERVAL then
        return
    end

    timer = 0

    mod:info("%s", _totals_line("running"))
end

--- Logs both overflow figures per source for the restores the server applied before the mod saw them,
-- and their sum.
local function _report_headroom()
    local events, bar_overflowed, overflowed = 0, 0, 0

    for key, entry in pairs(headroom) do
        mod:info("[OFM] headroom source=%s events=%d full=%d overflowed bar=%.1f counted=%.1f", key, entry.events, entry.full, entry.bar_overflowed, entry.overflowed)

        events = events + entry.events
        bar_overflowed = bar_overflowed + entry.bar_overflowed
        overflowed = overflowed + entry.overflowed
    end

    mod:info("[OFM] headroom all events=%d overflowed bar=%.1f counted=%.1f", events, bar_overflowed, overflowed)
end

--- Logs the sample buckets, each with its share of the samples.
local function _report_samples()
    for i = 1, 2 do
        local bucket = SAMPLE_BUCKETS[i]
        local count = bucket.count

        if count > 0 then
            mod:info("[OFM] samples %s count=%d (%.1fs) full=%d (%.1f%%) below1%%=%d (%.1f%%) below5%%=%d (%.1f%%) lower=%d (%.1f%%)", SAMPLE_BUCKET_LABELS[i], count, count * SAMPLE_INTERVAL, bucket.full, 100 * bucket.full / count, bucket.below_1, 100 * bucket.below_1 / count, bucket.below_5, 100 * bucket.below_5 / count, bucket.lower, 100 * bucket.lower / count)
        end
    end
end

--- Logs the bar states, and when hosting the per-reason breakdown and the totals with a comparison
-- line in the local chat; once per mission and only if anything was recorded.
Truth.report = function ()
    local has_game = next(reasons) ~= nil

    if reported or (not has_game and next(headroom) == nil and samples_all.count == 0) then
        return
    end

    reported = true

    _report_headroom()
    _report_samples()

    if outliers > 0 then
        mod:info("[OFM] truth outliers=%d (above %.1fx maximum Toughness; first %d logged)", outliers, OUTLIER_FACTOR, MAX_OUTLIER_LOGS)
    end

    -- A client has no figures of the game to compare with, so it lists what the mod counted.
    if not has_game then
        for key, entry in pairs(mod_sources) do
            mod:info("[OFM] client source=%s events=%d wanted=%.1f overflowed=%.1f", key, entry.events, entry.wanted, entry.overflowed)
        end

        return
    end

    local keys = {}

    for key in pairs(reasons) do
        keys[#keys + 1] = key
    end

    table_sort(keys, function (a, b)
        return reasons[a].wanted > reasons[b].wanted
    end)

    for i = 1, #keys do
        local key = keys[i]
        local entry = reasons[key]
        local mod_events, mod_wanted, mod_overflowed = _mod_for_reason(key)
        local mod_part = mod_events and string_format("mod events=%d wanted=%.1f overflowed=%.1f", mod_events, mod_wanted, mod_overflowed) or "mod -"

        mod:info("[OFM] truth reason=%s calls=%d wanted=%.1f recovered=%.1f overflowed=%.1f%s | %s", key, entry.calls, entry.wanted, entry.recovered, entry.wanted - entry.recovered, ALLY_REASONS[key] and " (ally)" or "", mod_part)

        if entry.full_calls > 0 or entry.partial_calls > 0 then
            mod:info("[OFM] truth   time reason=%s game full=%d calls (%.1fs) partial=%d calls (%.1fs) running=%.1fs | mod samples=%d (%.1fs)", key, entry.full_calls, entry.full_time, entry.partial_calls, entry.partial_time, entry.active_time, mod_events or 0, (mod_events or 0) * SAMPLE_INTERVAL)
        end
    end

    local tagged_overflowed = 0

    for key, entry in pairs(mod_sources) do
        local reason = MOD_TAG_REASONS[key]

        tagged_overflowed = tagged_overflowed + entry.overflowed

        if reason then
            mod:info("[OFM] truth   %s part: mod source=%s events=%d wanted=%.1f overflowed=%.1f", reason, key, entry.events, entry.wanted, entry.overflowed)
        elseif not reasons[key] then
            mod:info("[OFM] truth mod-only source=%s events=%d wanted=%.1f overflowed=%.1f", key, entry.events, entry.wanted, entry.overflowed)
        end
    end

    mod:info("[OFM] truth mod overflowed by label=%.1f, unlabelled=%.1f", tagged_overflowed, Stats.overflowed - tagged_overflowed)
    mod:info("%s", _totals_line("mission"))

    local generated, replenished, overflowed = _totals()

    mod:echo("%s", string_format(
        "Overflow Meter check (solo)  |  game: Generated %d  Replenished %d  Overflowed %d  |  mod: Generated ~%d  Replenished %d  Overflowed ~%d",
        math_floor(generated + 0.5),
        math_floor(replenished + 0.5),
        math_floor(overflowed + 0.5),
        math_floor(Stats.generated + 0.5),
        math_floor(Stats.replenished + 0.5),
        math_floor(Stats.overflowed + 0.5)
    ))
end

return Truth
