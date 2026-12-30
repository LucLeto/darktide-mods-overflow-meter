-- Overflow Meter bar probe: why the meter's Replenished is lower than the game's.
-- Development only; never shipped. Read-only: it changes nothing in the game or in the mod's figures.
-- A client only sees the Toughness bar, so a restore and a hit in the same frame show up as their net
-- change. As the host, this probe sees both: for every frame it takes what the game restored and what
-- was lost, and compares the bar's gain the meter counted.
--
-- Send it once per game session, in the Psykhanium or in solo play, with `dt-cli exec --stdin`. Then:
-- OFM_BAR.report(), OFM_BAR.reset().
local OM = get_mod("OverflowMeter")
local Truth, Stats = OM and OM._debug_truth, OM and OM._stats
assert(Truth and Stats and Truth.record_sample, "Overflow Meter's debug build is not loaded")

local P = rawget(_G, "OFM_BAR") or {}
rawset(_G, "OFM_BAR", P)

local EPSILON = 0.001

local function private(wanted)
    for i = 1, 60 do
        local name, value = debug.getupvalue(Truth.reset, i)
        if not name then break end
        if name == wanted then return value end
    end
    error("the truth module has no private " .. wanted, 0)
end

local function get_extension()
    local pulses = OM._active_pulses
    local unit = pulses and pulses.enabled and pulses.unit
    return unit and HEALTH_ALIVE[unit] and ScriptUnit.has_extension(unit, "toughness_system") or nil
end

local function restored()
    local sum = 0
    for _, e in pairs(private("reasons")) do sum = sum + e.recovered end
    return sum
end

local function counted()
    local element = OM._hud_element
    return Stats.replenished + (element and element._pending_bar_gain or 0)
end

function P.reset()
    P.frames, P.hit_frames, P.masked_frames, P.lost_frames = 0, 0, 0, 0
    P.restored, P.counted, P.masked, P.max_changed, P.other = 0, 0, 0, 0, 0
    P.lost, P.lost_total, P.ext, P.examples = 0, 0, nil, {}
    return "reset"
end

--- One frame, from one mod.update to the next: the game's restores and hits, then the HUD's read of the bar.
function P.tick()
    local ext = get_extension()
    local now_restored, now_counted, lost = restored(), counted(), P.lost
    P.lost = 0
    local max = ext and ext:max_toughness()
    -- The first frame of a context, and one in which the totals were reset, has nothing to compare with.
    if not ext or ext ~= P.ext or now_restored < P.last_restored - EPSILON or now_counted < P.last_counted - EPSILON then
        P.ext, P.last_restored, P.last_counted, P.last_max = ext, now_restored, now_counted, max
        return
    end
    local r, c = now_restored - P.last_restored, now_counted - P.last_counted
    local same_max = max == P.last_max
    P.last_restored, P.last_counted, P.last_max = now_restored, now_counted, max
    P.frames, P.restored, P.counted, P.lost_total = P.frames + 1, P.restored + r, P.counted + c, P.lost_total + lost
    if lost > EPSILON then P.hit_frames = P.hit_frames + 1 end
    local missing = r - c
    if math.abs(missing) < EPSILON then return end
    local masked = math.min(r, lost)
    if not same_max then
        P.max_changed = P.max_changed + missing
        return
    end
    if masked > EPSILON then P.masked, P.masked_frames = P.masked + masked, P.masked_frames + 1 end
    local other = missing - masked
    P.other = P.other + other
    if math.abs(other) > 0.5 and #P.examples < 8 then
        P.examples[#P.examples + 1] = string.format("restored %.1f lost %.1f counted %.1f", r, lost, c)
    end
end

function P.report()
    return string.format("frames=%d with_hits=%d | restored=%.1f counted=%.1f missing=%.1f | hit in the same frame=%.1f (%d frames) maximum changed=%.1f other=%.1f | lost=%.1f | %s",
        P.frames, P.hit_frames, P.restored, P.counted, P.restored - P.counted, P.masked, P.masked_frames, P.max_changed, P.other, P.lost_total,
        table.concat(P.examples, "; ")) .. (P.error and (" | ERROR " .. tostring(P.error)) or "")
end

P.reset()
P.last_restored, P.last_counted = 0, 0

if not rawget(Truth, "_ofm_bar_probe") then
    Truth._ofm_bar_probe = true
    local update = Truth.update
    Truth.update = function(dt)
        local probe = rawget(_G, "OFM_BAR")
        if probe then
            local ok, err = pcall(probe.tick)
            if not ok then probe.error, probe.tick = err, function() end end
        end
        return update(dt)
    end
end

if not rawget(OM, "_ofm_bar_hook") then
    OM._ofm_bar_hook = true
    OM:hook(CLASS.PlayerUnitToughnessExtension, "add_damage", function(func, self, ...)
        local before = self._toughness_damage
        local dealt = func(self, ...)
        local probe = rawget(_G, "OFM_BAR")
        if probe and self == probe.ext then probe.lost = probe.lost + self._toughness_damage - before end
        return dealt
    end)
end

return "bar probe ready"
