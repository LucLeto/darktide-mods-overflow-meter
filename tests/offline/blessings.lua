-- Checks Inspiring Barrage's steps through every class's real pulse module. The on-kill blessings are in
-- kill_blessings.lua. Usage: luajit blessings.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local F = dofile(here .. "/fakes.lua")
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end

local function near(a, b) return math.abs(a - b) < 1e-6 end

local FIRE = "weapon_trait_bespoke_autopistol_p1_toughness_on_continuous_fire"

for _, class in ipairs({ "cryptic", "veteran", "zealot", "psyker" }) do
    local W = dofile(here .. "/env.lua")(arg[1])
    local mod, Stats = W.mod, W.mod._stats
    local P = F.make_player(W, class, { max = 100, damage = 0 })
    P.components.inventory = { wielded_slot = "slot_secondary" }

    local status = { num_shots = 0 }
    local reloading = false
    local fire = F.buff_instance(FIRE, {
        toughness_fixed_percentage = 0.01,
        continuous_fire_step_func = function() return reloading and 0 or 3 end
    }, { override = { toughness_fixed_percentage = 0.02 }, visual = 5, data = { shooting_status_component = status } })
    fire._ctx.item_slot_name = "slot_secondary"
    P.buff:add(fire, 1)

    mod.on_game_state_changed("enter", "StateGameplay")
    local hud = W.new_hud()
    local function step(n) for _ = 1, n or 1 do W.t = W.t + 0.25 hud:update(0.25, W.t) end end
    step(5)
    check(class .. ": supported", hud._supported == true)

    local function counted(fn)
        local before = Stats.overflowed
        fn()
        step(1)
        return Stats.overflowed - before
    end
    local function active(index) CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, index, W.t, false) end
    local function shot()
        status.num_shots = status.num_shots + 1
        CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, "on_ammo_consumed", {})
    end

    -- 24 shots, a step every 3: steps 1 to 8, each times at most 5, 2 % per step.
    local got = counted(function() for _ = 1, 24 do shot() end end)
    check(class .. ": 24 shots give every step once", near(got, 2 * (1 + 2 + 3 + 4 + 5 + 5 + 5 + 5)), got)
    check(class .. ": stopping restores nothing", near(counted(function() active(1) end), 0))
    status.num_shots = 0
    got = counted(function() for _ = 1, 7 do shot() end end)
    check(class .. ": a new burst starts over", near(got, 2 * (1 + 2)), got)
    status.num_shots = 0
    check(class .. ": tap fire below a step: nothing", near(counted(function() for _ = 1, 6 do shot() status.num_shots = 0 active(1) end end), 0))
    reloading = true
    status.num_shots = 8
    check(class .. ": reloading: nothing", near(counted(shot), 0))
    reloading = false
    P.components.inventory.wielded_slot = "slot_primary"
    status.num_shots = 11
    check(class .. ": not wielded: nothing", near(counted(shot), 0))
    P.components.inventory.wielded_slot = "slot_secondary"
    P.unit.ext.unit_data_system.is_resimulating = true
    check(class .. ": re-simulated shots ignored", near(counted(shot), 0))
    P.unit.ext.unit_data_system.is_resimulating = false

    check(class .. ": no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))
end

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
