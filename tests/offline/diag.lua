-- Checks the TEMPORARY at-full diagnostics: time per reason, sample buckets, outlier log.
-- Usage: luajit diag.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local P = F.make_player(W, "cryptic", {
    max = 100,
    damage = 0,
    tiers = { cryptic_shared_toughness = 1 }
})
local unit = P.unit
P.buff:add(F.buff_instance("cryptic_toughness_per_charge"))

mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

step(4)
check("supported", hud._supported == true)

local hook = W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler
local self_ext = { _unit = unit }
function self_ext:max_toughness() return 100 end

-- Twenty ticks 0.1 s apart at full (1.9 s covered), then a 3 s gap, then ten partial ticks
-- (0.9 s covered).
local t0 = W.t
for i = 0, 19 do
    W.t = t0 + i * 0.1
    hook(self_ext, 0.5, 0, "ability_stance")
end
W.t = W.t + 3
for i = 0, 9 do
    W.t = W.t + 0.1
    hook(self_ext, 0.5, 0.2, "ability_stance")
end

-- Bar states: four samples full (with the per-charge regeneration running), then 0.5 % missing,
-- then 3 %, then 10 %.
P.toughness.damage = 0
step(4)
P.toughness.damage = 0.5
step(2)
P.toughness.damage = 3
step(2)
P.toughness.damage = 10
step(2)
P.toughness.damage = 0

-- An outlier with its callers, and one restore from another unit that must be ignored.
hook(self_ext, 1000, 0, "melee_kill")
hook({ _unit = {}, max_toughness = function () return 100 end }, 5000, 0, "melee_kill")
-- A toughness extension without max_toughness must not break the hook.
hook({ _unit = unit }, 900, 0, "melee_kill")

mod.on_game_state_changed("exit", "StateGameplay")
local text = table.concat(W.infos, "\n")

check("time line full and partial", text:find("time reason=ability_stance game full=20 calls (1.9s) partial=10 calls (0.9s) running=2.8s", 1, true) ~= nil, text:match("time reason=ability_stance[^\n]*"))
check("time line mod samples", text:find("time reason=ability_stance game [^\n]*| mod samples=%d+ %(%d+%.%ds%)") ~= nil)
check("outlier logged with callers", text:find("truth outlier #1 reason=melee_kill amount=1000.0 recovered=0.0 max=100.0 (x10.0) callers: ", 1, true) ~= nil, text:match("truth outlier[^\n]*"))
check("outlier caller frames are file:line", (text:match("truth outlier #1[^\n]*callers: ([^\n]*)") or ""):find("%.lua:%d+") ~= nil, text:match("truth outlier #1[^\n]*"))
check("only one outlier counted", text:find("truth outliers=1 ", 1, true) ~= nil and text:find("truth outlier #2", 1, true) == nil)
check("samples all line", text:find("[OFM] samples all count=", 1, true) ~= nil, text:match("samples all[^\n]*"))

local all_line = text:match("samples all ([^\n]*)") or ""
local count, full, below1, below5, lower = all_line:match("count=(%d+) %([^)]*%) full=(%d+) %([^)]*%) below1%%=(%d+) %([^)]*%) below5%%=(%d+) %([^)]*%) lower=(%d+)")
check("buckets parse", count ~= nil, all_line)
check("buckets sum to the count", count and tonumber(full) + tonumber(below1) + tonumber(below5) + tonumber(lower) == tonumber(count), all_line)
check("below 1 % bucket", below1 == "2", all_line)
check("below 5 % bucket", below5 == "2", all_line)
check("lower bucket", lower == "2", all_line)
check("continuous samples line", text:find("[OFM] samples continuous count=", 1, true) ~= nil, text:match("samples continuous[^\n]*"))
check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

-- Reset for the next mission.
mod.on_game_state_changed("enter", "StateGameplay")
local n_infos = #W.infos
mod.on_game_state_changed("exit", "StateGameplay")
local text2 = table.concat(W.infos, "\n", n_infos + 1)
check("reset clears outliers", text2:find("truth outliers=", 1, true) == nil)

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
