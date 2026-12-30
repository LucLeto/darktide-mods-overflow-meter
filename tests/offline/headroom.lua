-- Checks OverflowMeter_headroom.lua against a small model of the game's own arithmetic: the overflow of a
-- group of restores is what they ask for together minus what was missing. Usage: luajit headroom.lua <root>
local root = arg[1]
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end

local function near(a, b, tolerance) return math.abs(a - b) <= (tolerance or 1e-6) end

local now = 100
local host = false
Managers = { time = { has_timer = function() return true end, time = function() return now end }, state = { game_session = { is_server = function() return host end } } }
local H = assert(loadfile(root .. "/OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_headroom.lua"))()

local MAX = 168
local bar = { damage = 0, max = MAX }
function bar:toughness_damage() return self.damage end
function bar:max_toughness() return self.max end

local FRAME = 1 / 60

local function frame(n, dt)
    for _ = 1, n or 1 do
        now = now + (dt or FRAME)
        H.track(bar.damage, bar.max)
    end
end

local function start(missing)
    bar.damage, bar.max = missing, MAX
    H.start(bar)
    frame(40)
end

local function fill(amount) bar.damage = math.max(0, bar.damage - amount) end
local function overflow(sum, missing) return math.max(0, sum - missing) end

local MELEE, WEAK, ELITE = 8.4, 8.4, 25.2
local SUM = MELEE + WEAK + ELITE

for _, missing in ipairs({ 0, 0.5, 4.2, 8.4, 12, 21, 37.8, 42, 60, 126 }) do
    -- Hosting: the melee restore is applied, then the kill reported, then the talents restore.
    host = true
    start(missing)
    fill(MELEE)
    local got = H.take(MELEE) + H.take(WEAK) + H.take(ELITE)
    fill(WEAK) fill(ELITE)
    frame(2)
    check("hosting, missing " .. missing, near(got, overflow(SUM, missing)), got)
    host = false

    -- A client whose bar moves after the report.
    start(missing)
    got = H.take(MELEE) + H.take(WEAK) + H.take(ELITE)
    frame(5)
    fill(SUM)
    frame(2)
    check("client, bar late, missing " .. missing, near(got, overflow(SUM, missing)), got)

    -- A client whose bar moved for everything a few frames before the report.
    start(missing)
    fill(SUM)
    frame(3)
    got = H.take(MELEE) + H.take(WEAK) + H.take(ELITE)
    -- Below half a percent of maximum the rise cannot be told from regeneration.
    check("client, bar early, missing " .. missing, near(got, overflow(SUM, missing), missing < 0.005 * MAX and 0.005 * MAX or 1e-6), got)

    -- The next kill right after finds the bar as the first one left it.
    start(missing)
    got = 0
    for _ = 1, 2 do
        fill(MELEE)
        got = got + H.take(MELEE) + H.take(ELITE)
        frame(1)
        fill(ELITE)
        frame(3)
    end
    check("two kills in a row, missing " .. missing, near(got, overflow(2 * (MELEE + ELITE), missing)), got)

    -- Two kills in one tick: both melee restores and reports come before any talent restores.
    start(missing)
    got = 0
    for _ = 1, 2 do
        fill(MELEE)
        got = got + H.take(MELEE) + H.take(ELITE)
    end
    fill(2 * ELITE)
    frame(2)
    check("two kills in one tick, missing " .. missing, near(got, overflow(2 * (MELEE + ELITE), missing)), got)

    -- A blessing activation: several restores were applied before the first is reported.
    start(missing)
    fill(3 * WEAK)
    got = H.take(WEAK) + H.take(WEAK) + H.take(WEAK)
    check("three blessing restores, missing " .. missing, near(got, overflow(3 * WEAK, missing)), got)

    -- A restore seen before the game applies it.
    start(missing)
    got = H.take(ELITE, true)
    fill(ELITE)
    frame(1)
    check("seen before, missing " .. missing, near(got, overflow(ELITE, missing)), got)
end

-- A 1 % restore the bar showed two frames before the report, and two rises before their two reports.
start(0.01 * MAX)
bar.damage = 0
frame(2)
check("a 1 % restore the bar already shows", near(H.take(0.01 * MAX), 0))
start(30)
bar.damage = 20
frame(1)
bar.damage = 0
frame(1)
check("two rises before their reports add up", near(H.take(10) + H.take(20), 0))

-- A bar that is late by up to a quarter second still belongs to the restore counted before.
for wait = 1, 14 do
    start(30)
    frame(wait) -- wherever the forgetting stands
    H.take(20)
    frame(14)
    local next_one = H.take(20)
    check("a bar 14 frames late, " .. wait, near(next_one, 10), next_one)
    start(30)
    frame(wait)
    H.take(20)
    frame(14)
    bar.damage = 10
    frame(8)
    next_one = H.take(10)
    check("a restore shown late is settled, " .. wait, near(next_one, 0), next_one)
end

-- A hitch: the next kill finds the restore the bar does not show yet.
start(30)
frame(1, 0.6)
H.take(20)
frame(2, 1 / 144)
check("a kill right after a long frame", near(H.take(20), 10))

-- A new unit takes nothing over.
start(30)
H.take(20)
H.start(bar)
check("a new unit starts without the old amounts", near(H.take(30), 0))

-- Damage taken just before is room for the restore.
start(0)
bar.damage = 30
check("damage just before a restore", near(H.take(WEAK), 0))

-- Damage while a counted restore is still on its way.
start(10)
local first = H.take(ELITE)
frame(1)
bar.damage = bar.damage + 20
frame(1)
local second = H.take(WEAK)
check("damage while a restore is on its way", near(first, 15.2) and near(second, 0), first .. " " .. second)

-- Regeneration between frames never passes for a restore.
start(60)
for _ = 1, 30 do
    bar.damage = bar.damage - 18 * FRAME
    frame(1)
end
local before = bar.damage
local got = H.take(before + 5)
check("regeneration is not credited", near(got, 5, 18 * FRAME + 1e-6), got)

-- A teammate's restore shortly before a kill at full is not the kill's own.
start(40)
bar.damage = 0
frame(1)
now = now + 0.15
check("an unexplained rise expires", near(H.take(MELEE), MELEE))

-- Regeneration counted tick by tick, as the Zealot's in-melee talent does, right before each tick is applied.
-- A restore the bar never showed (a hit in the same frame hid it) is forgotten all the same, so the next kill
-- finds the room there really is. In the game this left 1 to 2 points too much overflow for every kill.
-- What was seen before it was applied shares its amount with the ticks, so up to one memory time of ticks stays.
local TICK_AMOUNT = 0.09
for _, case in ipairs({ { true, false, 0 }, { true, true, 0.05 }, { false, false, 0 }, { false, true, 0.25 } }) do
    for _, hidden in ipairs({ 0.4, 4, 16 }) do
        host = case[1]
        start(60)
        H.take(hidden, case[2]) -- and a hit of the same size: the bar stays where it is
        for _ = 1, 40 do
            H.take(TICK_AMOUNT, true)
            fill(TICK_AMOUNT)
            frame()
        end
        local missing = bar.damage
        fill(MELEE)
        local got = H.take(MELEE) + H.take(60)
        local left = got - overflow(MELEE + 60, missing)
        check(string.format("hidden restore of %.1f, %s, %s", hidden, host and "hosting" or "client", case[2] and "seen before" or "seen after"),
            left > -1e-6 and left <= (case[3] / FRAME + 1) * TICK_AMOUNT + 1e-6 and (case[3] > 0 or near(left, 0)), left)
    end
end

-- The same as the in-game runner made it: the bar is held, so no tick shows, and a moment later a kill follows.
host = true
start(20)
for _ = 1, 60 do H.take(TICK_AMOUNT, true) frame() end
for _ = 1, 8 do H.take(TICK_AMOUNT, true) fill(TICK_AMOUNT) frame() end
do
    local missing = bar.damage
    fill(MELEE)
    local got = H.take(MELEE) + H.take(60)
    check("hosting, ticks hidden for a second", math.abs(got - overflow(MELEE + 60, missing)) < 0.4, got - overflow(MELEE + 60, missing))
end

-- A restore the bar never showed, then kills in quick succession with room for all: it is not handed on from one
-- kill to the next, so a restore that fits exactly does fit.
for _, case in ipairs({ { false, 12 }, { true, 3 } }) do
    host = case[1]
    start(160)
    H.take(30) -- and a hit of 30 in the same frame
    for _ = 1, 50 do
        H.take(2.5)
        fill(2.5)
        frame(case[2])
    end
    check("hidden restore before a row of kills, " .. (host and "hosting" or "client"), near(H.take(bar.damage), 0), H.take(0))
end

-- A client whose regeneration and kills all show late: only the regeneration on its way when a kill's rise
-- arrives may be lost, and no whole restore.
host = false
for _, late in ipairs({ 3, 9, 14 }) do
    start(40)
    local sum, queue = 0, {}
    for i = 1, 60 do
        queue[i] = TICK_AMOUNT
        sum = sum + H.take(TICK_AMOUNT, true)
        if i % 20 == 0 then
            queue[i] = queue[i] + 15
            sum = sum + H.take(15)
        end
        if i > late then fill(queue[i - late]) end
        frame()
    end
    for i = 61 - late, 60 do fill(queue[i]) frame() end
    local lost = overflow(60 * TICK_AMOUNT + 45, 40) - sum
    check("client, everything " .. late .. " frames late", lost > -1e-6 and lost <= 3 * late * TICK_AMOUNT + 1e-6, lost)
end

-- A restore the game never gave stops counting after half a second at most.
start(50)
H.take(ELITE)
frame(31)
check("a restore that never came is forgotten", near(H.take(50), 0), H.take(0))

-- A lower maximum starts over from the bar; a higher one keeps what the bar does not show yet.
bar.max = MAX + 75
bar.damage = 95
H.start(bar)
H.take(10)
bar.max, bar.damage = MAX, 20
check("a lowered maximum starts over", near(H.take(20), 0))
start(20)
H.take(10)
bar.max = MAX + 15
check("a raised maximum keeps the restore on its way", near(H.take(20), 10))

-- Continuous restores seen before the game applies them stay in step for a long time.
start(100)
local sum, asked = 0, 0
for _ = 1, 1200 do
    local tick = 12 * FRAME
    sum = sum + H.take(tick, true)
    asked = asked + tick
    fill(tick)
    frame(1)
end
check("continuous restores stay in step", near(sum, asked - 100, 1e-4), sum .. " vs " .. (asked - 100))

-- The same on a client whose bar follows 100 ms later.
start(100)
sum, asked = 0, 0
local late = {}
for i = 1, 1200 do
    local tick = 12 * FRAME
    sum = sum + H.take(tick, true)
    asked = asked + tick
    late[i] = tick
    if i > 6 then fill(late[i - 6]) end
    frame(1)
end
check("continuous restores on a client", near(sum, asked - 100, 1.5), sum .. " vs " .. (asked - 100))

H.stop()
check("stopped: nothing", H.take(10) == 0)

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
