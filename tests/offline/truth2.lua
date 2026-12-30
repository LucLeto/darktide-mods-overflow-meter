-- Checks the per-source side of the solo-play comparison. Usage: luajit truth2.lua <root>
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

local P = F.make_player(W, "zealot", { max = 125, damage = 0, tiers = { zealot_elite_kills_empowers = 1 } })
P.buff:add(F.buff_instance("weapon_trait_bespoke_dual_stubpistols_p1_toughness_on_close_range_kills", { toughness_fixed_percentage = 0.1 }), 21)
W.positions[P.unit] = 0
mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()
local unit = P.unit
local game = W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

local function procs(amount, recovered, reason)
    game({ _unit = unit }, amount, recovered, reason)
end

step(1)

-- melee kill at full: mod 6.25, game 6.25 overflowed
CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy({}), unit, nil, nil, false, 10, "died", "melee", 1, false)
procs(6.25, 0, "melee_kill")

-- in-melee regeneration through the capture hook, twice
W.Toughness.replenish_percentage(unit, 0.01, false, "talent_toughness_3")
W.Toughness.replenish_percentage(unit, 0.01, false, "talent_toughness_3")
procs(1.25, 0, "talent_toughness_3")
procs(1.25, 0, "talent_toughness_3")

-- Chastise
W.deferred["PlayerCharacterStateLunging.on_enter"].handler({ _lunge_character_state_component = { lunge_template = "zealot_dash" } }, unit, 0.016, W.t, nil, nil)
procs(62.5, 0, "lunging")

-- a fixed-percentage blessing (the game restores it without a reason)
CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy({}), P.unit, nil, 5, false, 10, "died", "ranged", 1, false)
procs(12.5, 0, nil)

-- a source the mod does not count
procs(10, 0, "zealot_heavy_kill")

-- elite kill: the HUD models the regeneration at full while its buff runs, the game restores
-- without a reason
P.buff.stacks.zealot_elite_kills_empowers_effect = 1
step(8)
P.buff.stacks.zealot_elite_kills_empowers_effect = nil
procs(7.5, 0, nil)

mod.on_game_state_changed("exit", "StateGameplay")
local text = table.concat(W.infos, "\n")
print(text)

check("melee kill side by side", text:find("reason=melee_kill calls=1 wanted=6%.[23] recovered=0%.0 overflowed=6%.[23] | mod events=1 wanted=6%.[23] overflowed=6%.[23]") ~= nil)
check("capture side by side", text:find("reason=talent_toughness_3 calls=2 wanted=2.5 recovered=0.0 overflowed=2.5 | mod events=2 wanted=2.5 overflowed=2.5", 1, true) ~= nil)
check("chastise side by side", text:find("reason=lunging calls=1 wanted=62.5 recovered=0.0 overflowed=62.5 | mod events=1 wanted=62.5 overflowed=62.5", 1, true) ~= nil)
check("missed source shows mod -", text:find("reason=zealot_heavy_kill calls=1 wanted=10.0 recovered=0.0 overflowed=10.0 | mod -", 1, true) ~= nil)
check("nil reason sums blessing and window", text:find("reason=<nil> calls=2 wanted=20.0 recovered=0.0 overflowed=20.0 | mod events=", 1, true) ~= nil)
check("blessing part listed", text:find("<nil> part: mod source=blessing events=1 wanted=12.5 overflowed=12.5", 1, true) ~= nil)
check("window part listed", text:find("<nil> part: mod source=continuous_model", 1, true) ~= nil)
check("unlabelled remainder ~0", text:find("unlabelled=0.0", 1, true) ~= nil or text:find("unlabelled=-0.0", 1, true) ~= nil)
check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
