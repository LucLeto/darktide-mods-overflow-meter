-- Checks the Confident Strike chain rule for one archetype.
-- Usage: luajit chained.lua <root> <cryptic|veteran|zealot|psyker>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local archetype = arg[2]
local mod = W.mod
local Stats = mod._stats
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL [" .. archetype .. "] " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local function near(a, b)
    return math.abs(a - b) < 1e-6
end

local tiers = {
    cryptic = { cryptic_shared_toughness = 1 },
    veteran = { veteran_share_toughness_gained = 1 }
}

local P = F.make_player(W, archetype, { max = 100, damage = 0, tiers = tiers[archetype] or {} })
P.components.inventory = { wielded_slot = "slot_primary" }

local BLESSING = "weapon_trait_bespoke_powermaul_p3_toughness_recovery_on_chained_attacks"
local blessing = F.buff_instance(BLESSING, { toughness_fixed_percentage = 0.05 }, { override = { toughness_fixed_percentage = 0.07 } })
blessing._ctx.item_slot_name = "slot_primary"
P.buff:add(blessing, 30)
-- Stat buffs must not scale the blessing.
P.buff.sb.toughness_replenish_modifier = 1.5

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
check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

local function sweep(hits, combo)
    CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, "on_sweep_finish", { num_hit_units = hits, combo_count = combo })
end

local function counted(fn)
    local before = Stats.overflowed
    fn()
    step(1)
    return Stats.overflowed - before
end

check("first hit of a combo: no restore", near(counted(function () sweep(1, 0) end), 0))
check("second chained hit restores 7", near(counted(function () sweep(1, 1) end), 7), Stats.overflowed)
check("third chained hit restores 7", near(counted(function () sweep(2, 2) end), 7))
check("a miss restarts the chain", near(counted(function () sweep(0, 3) end), 0))
check("next hit after the miss restores", near(counted(function () sweep(1, 4) end), 7))

P.components.inventory.wielded_slot = "slot_secondary"
check("not wielded: nothing", near(counted(function () sweep(1, 5) end), 0))
P.components.inventory.wielded_slot = "slot_primary"
check("wielded again: the chain went on", near(counted(function () sweep(1, 6) end), 7))

check("activation alone counts nothing", near(counted(function ()
    CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 30, W.t, false)
end), 0))

P.unit.ext.unit_data_system.is_resimulating = true
check("re-simulated sweeps ignored", near(counted(function () sweep(1, 7) end), 0))
P.unit.ext.unit_data_system.is_resimulating = false
check("chain unchanged by the re-simulation", near(counted(function () sweep(1, 8) end), 7))

check("another player's sweep ignored", near(counted(function ()
    CLASS.PlayerUnitBuffExtension.add_proc_event(F.buff_ext(), "on_sweep_finish", { num_hit_units = 1, combo_count = 9 })
end), 0))

-- Without the blessing a sweep restores nothing.
P.buff:remove(blessing)
check("no blessing: nothing", near(counted(function () sweep(1, 9) end), 0))

check("no warnings at the end", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
