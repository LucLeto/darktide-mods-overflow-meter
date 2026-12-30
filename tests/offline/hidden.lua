-- Checks tracking while the HUD hides the element, the per-frame bar gain and the sample timer.
-- Usage: luajit hidden.lua <root> [hud_first|mod_first]
-- The order says which of the two per-frame updates the game runs first; both must work.
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local order = arg[2] or "hud_first"
local mod = W.mod
local Stats = mod._stats
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL [" .. order .. "] " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local function near(a, b, tolerance)
    return math.abs(a - b) <= (tolerance or 1e-6)
end

-- A Skitarius with Power Overflow and Auto-Repair Doctrines, at full: the per-charge regeneration
-- (3 % + 0.5 % per held charge, 2 charges = 4 %/s of 100) overflows 4 points a second.
local P = F.make_player(W, "cryptic", { max = 100, damage = 0, tiers = { cryptic_shared_toughness = 1 } })
local unit = P.unit
local toughness = P.toughness
P.buff:add(F.buff_instance("cryptic_toughness_per_charge"))

mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()

check("element registered", mod._hud_element == hud)

local visible = true

--- One game frame: the HUD updates the element only while visible, `mod.update` always runs.
-- `game` stands for the game's own update, which changes Toughness before the HUD draws; the mod
-- loader runs `mod.update` before it.
local function frame(dt, game)
    W.t = W.t + dt

    if order == "hud_first" then
        if game then
            game()
        end

        if visible then
            hud:update(dt, W.t)
        end

        mod.update(dt)
    else
        mod.update(dt)

        if game then
            game()
        end

        if visible then
            hud:update(dt, W.t)
        end
    end
end

local function set_damage(value)
    return function ()
        toughness.damage = value
    end
end

local function run(seconds, dt)
    local n = math.floor(seconds / dt + 0.5)

    for _ = 1, n do
        frame(dt)
    end
end

run(1.5, 1 / 60)
check("supported", hud._supported == true)

-- ------------------------------------------------------------ rate while visible and hidden
local RATE = 4
local before = Stats.overflowed
run(10, 1 / 60)
local visible_gain = Stats.overflowed - before
check("visible: 4 per second over 10 s", near(visible_gain, 10 * RATE, RATE * 0.25 + 1e-6), visible_gain)

visible = false
before = Stats.overflowed
run(10, 1 / 60)
local hidden_gain = Stats.overflowed - before
check("hidden: sampling goes on", near(hidden_gain, 10 * RATE, RATE * 0.25 + 1e-6), hidden_gain)
visible = true
run(1, 1 / 60)

-- ------------------------------------------------------------ the sample timer keeps the overshoot
-- At 79 fps a frame is 12.66 ms; 0.25 s is 19.75 frames. Dropping the overshoot made every sample
-- 20 frames (0.2532 s) long, 1.3 % short of the time it credits.
before = Stats.overflowed
local dt79 = 1 / 79
for _ = 1, 79 * 20 do
    frame(dt79)
end
local fps79_gain = Stats.overflowed - before
check("79 fps: 20 s credit 80", near(fps79_gain, 20 * RATE, RATE * 0.25 + 1e-6), fps79_gain)

-- A long frame catches up at most three samples.
before = Stats.overflowed
frame(2)
for _ = 1, 10 do
    frame(1 / 60)
end
local hitch_gain = Stats.overflowed - before
check("a 2 s hitch catches up at most 1 s", hitch_gain <= RATE * (1 + 0.25 + 10 / 60) + 1e-6 and hitch_gain >= RATE * 1 - 1e-6, hitch_gain)

-- ------------------------------------------------------------ per-frame bar gain (Replenished)
P.buff:remove(P.buff.list[1])
toughness.damage = 50
run(0.5, 1 / 60)
local r_before = Stats.replenished

-- Within one quarter second: three restores of 5, each undone by a hit of 5 a frame later.
for _ = 1, 3 do
    frame(1 / 60, set_damage(45))
    frame(1 / 60, set_damage(50))
end
run(0.5, 1 / 60)
check("restores undone within a sample still count", near(Stats.replenished - r_before, 15), Stats.replenished - r_before)

-- Hidden, the bar is followed as well.
visible = false
r_before = Stats.replenished
frame(1 / 60, set_damage(40))
frame(1 / 60, set_damage(45))
frame(1 / 60, set_damage(30))
run(0.5, 1 / 60)
visible = true
run(0.5, 1 / 60)
check("hidden bar gains counted", near(Stats.replenished - r_before, 25), Stats.replenished - r_before)

-- A frame in which maximum Toughness rose counts, one in which it fell is skipped.
r_before = Stats.replenished
frame(1 / 60, function ()
    toughness.max = 175
    toughness.damage = 10
end)
frame(1 / 60, set_damage(5))
run(0.5, 1 / 60)
check("gains under a raised cap counted", near(Stats.replenished - r_before, 25), Stats.replenished - r_before)
toughness.damage = 40
run(0.5, 1 / 60)
r_before = Stats.replenished
toughness.max = 100
toughness.damage = 0
run(0.5, 1 / 60)
check("a lowered cap is skipped", near(Stats.replenished - r_before, 0), Stats.replenished - r_before)

-- ------------------------------------------------------------ when nothing may run hidden
P.buff:add(F.buff_instance("cryptic_toughness_per_charge"))
run(1, 1 / 60)

visible = false
mod._reset_requested = true
before = Stats.overflowed
run(1, 1 / 60)
check("nothing while a reset is pending", near(Stats.overflowed - before, 0), Stats.overflowed - before)
visible = true
run(1.5, 1 / 60)
check("the element's own update took the reset", mod._reset_requested == false)

visible = false
local real_is_enabled = mod.is_enabled
mod.is_enabled = function () return false end
before = Stats.overflowed
run(1, 1 / 60)
check("nothing while the mod is disabled", near(Stats.overflowed - before, 0), Stats.overflowed - before)
mod.is_enabled = real_is_enabled

-- In an Expedition's danger zone the game keeps updating the element for a dead player while the body is there.
check("registered for the danger zone and for a living player", table.concat(W.hud_def.visibility_groups, ",") == "player_in_danger_zone,alive")
visible = true
run(1.5, 1 / 60)
check("a living player sees the meter", mod._hud_element._widgets_by_name.meter.content.visible == true)
HEALTH_ALIVE[unit] = false
before = Stats.overflowed
run(0.5, 1 / 60)
check("a dead player does not, while the body is there", mod._hud_element._widgets_by_name.meter.content.visible == false)
check("nothing is tracked for a body", near(Stats.overflowed - before, 0), Stats.overflowed - before)
HEALTH_ALIVE[unit] = nil
run(1.5, 1 / 60)
check("a new life shows it again", mod._hud_element._widgets_by_name.meter.content.visible == true)
visible = false
run(0.5, 1 / 60)

ALIVE[unit] = nil
before = Stats.overflowed
run(1, 1 / 60)
check("nothing once the unit is gone", near(Stats.overflowed - before, 0), Stats.overflowed - before)
ALIVE[unit] = true
visible = true
run(1.5, 1 / 60)

check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

-- ------------------------------------------------------------ the HUD destroys the element
local replacement = W.new_hud()
check("a new element takes over", mod._hud_element == replacement)
hud:destroy()
check("destroying the old one keeps the new one", mod._hud_element == replacement)
replacement:destroy()
check("destroying the current one unregisters it", mod._hud_element == nil)
mod.update(1 / 60)
check("mod.update without an element", true)

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
