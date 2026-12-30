-- Probe: prints the [OFM] debug lines the replenish hook writes for a Zealot.
-- Usage: luajit debuglog.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local P = F.make_player(W, "zealot", { max = 125, damage = 0 })
Managers.state.game_session = { is_server = function () return false end }
mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()
W.t = 0.25
hud:update(0.25, W.t)

local T = W.Toughness
for _ = 1, 40 do
    T.replenish_percentage(P.unit, 0.025 / 60, false, "talent_toughness_3")
end
T.replenish_percentage(P.unit, 0.5, false, "zealot_stealth")
T.replenish_percentage(P.unit, 0.03 / 60, nil, nil)
T.replenish_percentage(P.ally1, 0.5, false, "talent_toughness_3")
mod.update(5)
for _ = 1, 10 do
    T.replenish_percentage(P.unit, 0.025 / 60, false, "talent_toughness_3")
end
mod.update(5)

for i = 1, #W.infos do
    print(W.infos[i])
end
print("warnings=" .. #W.warnings)
