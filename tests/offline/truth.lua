-- Checks the solo-play comparison module. Usage: luajit truth.lua <root>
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
        print("FAIL " .. name .. (detail and (" :: " .. tostring(detail)) or ""))
    end
end

check("truth module loaded", mod._debug_truth ~= nil)
local hook = W.deferred["PlayerUnitToughnessExtension._handle_procs"]
check("handle_procs hook registered by name", hook ~= nil and hook.kind == "hook_safe")
check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

local P = F.make_player(W, "zealot", { max = 125, damage = 0 })
mod.on_game_state_changed("enter", "StateGameplay")

local function procs(unit, amount, recovered, reason)
    hook.handler({ _unit = unit }, amount, recovered, reason)
end

-- the game's accounting for one short mission
procs(P.unit, 10, 10, "melee_kill")         -- fully replenished
procs(P.unit, 62.5, 5, "lunging")           -- partial: 57.5 overflow
procs(P.unit, 1.5, 0, "talent_toughness_3") -- at full: 1.5 overflow
procs(P.unit, 3, 3, "coherency")            -- below full
procs(P.unit, 9, 0, "psyker_sphere")        -- ally support at full
procs(P.unit, 0, 0, "melee_kill")           -- ignored (no amount)
procs(P.ally1, 50, 0, "lunging")            -- other unit, ignored

-- the mod's own totals for comparison
mod._stats.set_context("zealot", 0)
mod._stats.add_event(18, 50, 0, 0)

mod.update(30)
check("no running line before a minute", #W.infos == 0, #W.infos)
mod.update(31)
check("running line after a minute", #W.infos == 1 and W.infos[1]:find("truth running", 1, true) ~= nil, W.infos[1])

mod.on_game_state_changed("exit", "StateGameplay")
local text = table.concat(W.infos, "\n")
print(text)
print(W.echoes[#W.echoes])

check("per-reason lines", text:find("reason=lunging calls=1 wanted=62.5 recovered=5.0 overflowed=57.5", 1, true) ~= nil)
check("ally marked", text:find("reason=psyker_sphere calls=1 wanted=9.0 recovered=0.0 overflowed=9.0 (ally)", 1, true) ~= nil)
check("other unit ignored", select(2, text:gsub("truth reason=lunging", "")) == 1)
check("game totals", text:find("truth mission: game generated=77 replenished=18 overflowed=59 (ally support overflowed=9) | mod generated=68 replenished=18 overflowed=50", 1, true) ~= nil)
check("chat comparison", (W.echoes[#W.echoes] or ""):find("game: Generated 77  Replenished 18  Overflowed 59  |  mod: Generated ~68  Replenished 18  Overflowed ~50", 1, true) ~= nil, W.echoes[#W.echoes])

local infos_before, echoes_before = #W.infos, #W.echoes
W.deferred["EndView.on_enter"].handler()
check("reported once per mission (log)", #W.infos == infos_before, #W.infos - infos_before)
check("reported once per mission (chat)", #W.echoes == echoes_before + 1, #W.echoes - echoes_before) -- only the mod's own summary line

mod.on_game_state_changed("enter", "StateGameplay")
infos_before = #W.infos
mod.on_game_state_changed("exit", "StateGameplay")
check("nothing reported without data", #W.infos == infos_before)

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
