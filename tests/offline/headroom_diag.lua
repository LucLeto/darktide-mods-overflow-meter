-- Checks the headroom read for restores the server applied before the mod saw them, and the
-- bar-state debug lines. Usage: luajit headroom.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local Stats = mod._stats
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail and (" :: " .. tostring(detail)) or ""))
    end
end

local function near(a, b)
    return math.abs(a - b) < 1e-6
end

local P = F.make_player(W, "zealot", { max = 125, damage = 50 })
mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()
local unit = P.unit
local toughness = P.toughness

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

local function chastise()
    W.deferred["PlayerCharacterStateLunging.on_enter"].handler({ _lunge_character_state_component = { lunge_template = "zealot_dash" } }, unit, 0.016, W.t, nil, nil)
end

local dodge = P.buff:add(F.buff_instance("zealot_toughness_on_dodge", { toughness_percentage = 0.15 }), 31)

local function dodge_proc()
    CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 31, W.t, false)
end

step(2) -- sample with 50 missing

-- 1. hosting: the bar already shows Chastise (62.5 into 50 missing) when the lunge is seen
local o = Stats.overflowed
toughness.damage = 0
chastise()
check("applied restore: overflow from the sample headroom", near(Stats.overflowed + mod._pulses_zealot.pending_excess - o, 12.5), Stats.overflowed + mod._pulses_zealot.pending_excess - o)

-- 2. same window: the next restore finds the headroom used up
o = Stats.overflowed + mod._pulses_zealot.pending_excess
dodge_proc()
check("second restore in the window overflows fully", near(Stats.overflowed + mod._pulses_zealot.pending_excess - o, 18.75), Stats.overflowed + mod._pulses_zealot.pending_excess - o)
step(1)

-- 3. a client that has not received the bar update yet: the kill before took its part
toughness.damage = 40
step(1) -- sample with 40 missing
o = Stats.overflowed
CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy({}), unit, nil, nil, false, 10, "died", "melee", 1, false)
W.t = W.t + 1
chastise()
step(1)
check("pending restores: overflow of both together", near(Stats.overflowed - o, 62.5 + 6.25 - 40), Stats.overflowed - o)

-- 4. damage taken after a full sample is headroom
toughness.damage = 0
step(1) -- full sample
toughness.damage = 30
o = Stats.overflowed
dodge_proc()
step(1)
check("damage after the sample counts as headroom", near(Stats.overflowed - o, 0), Stats.overflowed - o)

-- 5. a hook tick after an applied restore and new damage reads the current bar
toughness.damage = 50
step(1) -- sample with 50 missing
toughness.damage = 0
W.t = W.t + 1
chastise() -- applied, uses the 50
toughness.damage = 30
o = Stats.overflowed + mod._pulses_zealot.pending_excess
W.Toughness.replenish_percentage(unit, 0.01, false, "talent_toughness_3")
check("hook tick uses the current bar", near(Stats.overflowed + mod._pulses_zealot.pending_excess - o, 0), Stats.overflowed + mod._pulses_zealot.pending_excess - o)
step(1)

-- 6. a client sweep: three kills arrive before the bar shows the first
toughness.damage = 10
step(1) -- sample with 10 missing
W.t = W.t + 0.2 -- the bar was moved here by hand; nothing may be credited for it
o = Stats.overflowed + mod._pulses_zealot.pending_excess
for _ = 1, 3 do
    CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy({}), unit, nil, nil, false, 10, "died", "melee", 1, false)
end
check("stacked kills: overflow of all three together", near(Stats.overflowed + mod._pulses_zealot.pending_excess - o, 18.75 - 10), Stats.overflowed + mod._pulses_zealot.pending_excess - o)
step(1)

-- 6b. hosting: the bar shows each kill before its report, so nothing stacks
toughness.damage = 10
step(1) -- sample with 10 missing
for _, after in ipairs({ 3.75, 0, 0 }) do
    toughness.damage = after
    CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy({}), unit, nil, nil, false, 10, "died", "melee", 1, false)
end
step(1)

-- debug lines at mission end (no game data: a client)
mod.on_game_state_changed("exit", "StateGameplay")
local text = table.concat(W.infos, "\n")
print(text)
check("lunging lines", text:find("[OFM] headroom source=lunging events=3 full=2 overflowed bar=147.5 counted=53.8", 1, true) ~= nil)
check("dodge lines", text:find("[OFM] headroom source=zealot_dodge events=2 full=1 overflowed bar=18.8 counted=18.8", 1, true) ~= nil)
check("melee kill lines", text:find("[OFM] headroom source=melee_kill events=7 full=2 overflowed bar=15.0 counted=17.5", 1, true) ~= nil)
check("headroom sum", text:find("[OFM] headroom all events=12 overflowed bar=181.3 counted=90.0", 1, true) ~= nil)
check("no truth lines without game data", text:find("truth reason=", 1, true) == nil)
check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

-- 7. the next mission starts without an earlier restore to stack on
mod.on_game_state_changed("enter", "StateGameplay")
W.infos = {}
toughness.damage = 10
step(1)
CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy({}), unit, nil, nil, false, 10, "died", "melee", 1, false)
mod.on_game_state_changed("exit", "StateGameplay")
text = table.concat(W.infos, "\n")
check("reset between missions", text:find("[OFM] headroom source=melee_kill events=1 full=0 overflowed bar=0.0 counted=0.0", 1, true) ~= nil, text)

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
