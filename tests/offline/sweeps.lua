-- Checks the own count of the enemies a melee sweep hits (OverflowMeter_sweeps.lua) and what depends on it:
-- which hits belong to a sweep, sweeps whose start or end is only seen while the unit re-simulates, and the
-- blessings Confident Strike and Syphon after a correction by the server took hits away.
-- Then the game's own code swings: ActionSweep and Attack run for a server and for a client, which is also
-- corrected at random moments, the game's blessing templates restore on the server, and the mod has to come to
-- the same restores and the same overflow, on the client and when hosting. That part needs the game source
-- beside the repository, or its path in DARKTIDE_SOURCE; without it, it is skipped.
-- Usage: luajit -joff sweeps.lua <root>
local lua_require = require
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1] or (here .. "/../..")
local F = dofile(here .. "/fakes.lua")
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local function eq(name, got, want)
    check(name, type(got) == "number" and math.abs(got - want) < 1e-6, tostring(got) .. ", expected " .. tostring(want))
end

-- ---------------------------------------------------------------------------- the module alone
do
    local W = dofile(here .. "/env.lua")(root)
    local Sweeps, Blessings = W.mod._sweeps, W.mod._blessings
    local buff = F.buff_ext()

    check("loaded without warnings", Sweeps ~= nil and #W.warnings == 0, table.concat(W.warnings, "; "))

    local function event(name, params) return Blessings.on_event(buff, name, params) end

    local function breed(breed_type)
        local unit = F.enemy({})

        unit.ext.unit_data_system._breed.breed_type = breed_type

        return unit
    end

    local index = 0

    --- One hit of a sweep on a unit; the options overwrite what the game passes.
    local function hit(unit, options)
        index = index + 1

        local params = { attack_type = "melee", attacked_unit = unit, target_index = index, target_number = index, is_instakill = false }

        for key, value in pairs(options or {}) do params[key] = value end

        event("on_hit", params)
    end

    --- Swings once at what `fn` hits and returns the count at the end, with the number the game sends.
    local function swing(game_count, fn, starts)
        index = 0

        if starts ~= false then event("on_sweep_start", {}) end
        if fn then fn() end

        local params = { num_hit_units = game_count, combo_count = 0 }

        event("on_sweep_finish", params)

        return Sweeps.hit_count(params)
    end

    local A, B, C = breed("minion"), breed("minion"), breed("minion")

    eq("three enemies, the game forgot two", swing(1, function () hit(A) hit(B) hit(C) end), 3)
    eq("three enemies, the game forgot all", swing(0, function () hit(A) hit(B) hit(C) end), 3)
    eq("the game knows more", swing(4, function () hit(A) end), 4)
    eq("an enemy hit twice counts once", swing(0, function () hit(A) hit(B) hit(A) end), 2)
    eq("a miss", swing(0), 0)
    eq("the sawing of a stuck weapon is one enemy", swing(0, function () for _ = 1, 6 do hit(A, { target_index = 1, target_number = 1 }) end end), 1)
    eq("a player, an objective and a living prop count", swing(0, function () hit(breed("player")) hit(breed("objective_prop")) hit(breed("living_prop")) end), 3)
    eq("a barrel does not", swing(0, function () hit(breed("prop")) hit(A) end), 1)
    eq("a lunge, slide or dodge into enemies does not", swing(0, function () hit(A) hit(B, { target_index = 0, target_number = 0 }) end), 1)
    eq("other attack types do not", swing(0, function () hit(A, { attack_type = "explosion" }) hit(B, { attack_type = "push" }) hit(C, { attack_type = "ranged" }) end), 0)
    eq("Hyper-Critical's second attack does not", swing(0, function () hit(A) hit(B, { is_instakill = true }) end), 1)
    eq("a hit without a unit does not", swing(0, function () hit(nil) end), 0)
    eq("a unit without a breed counts", swing(0, function () hit({}) end), 1)
    eq("no event parameters", swing(0, function () event("on_hit") end), 0)
    check("no parameters at the end", pcall(event, "on_sweep_finish") and Sweeps.hit_count(nil) == 0)

    swing(0, function () hit(A) hit(B) end)
    eq("the start was only seen while re-simulating", swing(0, function () hit(C) end, false), 1)
    swing(0, function () hit(A) hit(B) end)
    eq("the same, and a miss", swing(0, nil, false), 0)
    swing(0, function () hit(A) hit(B) end)
    hit(C, { is_instakill = true })
    eq("a second attack after the sweep starts nothing", swing(0, nil, false), 0)
    event("on_sweep_start", {})
    hit(A)
    eq("a sweep broken off before its end leaves nothing", swing(0, function () hit(B) end), 1)
    event("on_sweep_start", {})
    hit(A)
    Blessings.reset()
    eq("a reset forgets the running sweep", swing(0, nil, false), 0)

    collectgarbage()
    collectgarbage("stop")

    local start, finish = {}, { num_hit_units = 1, combo_count = 1 }
    local hits = {
        { attack_type = "melee", attacked_unit = A, target_index = 1, target_number = 1 },
        { attack_type = "melee", attacked_unit = B, target_index = 2, target_number = 2 },
        { attack_type = "ranged", attacked_unit = C, target_index = 1, target_number = 1 }
    }
    local before = collectgarbage("count")

    for _ = 1, 1000 do
        Blessings.on_event(buff, "on_sweep_start", start)
        for i = 1, 3 do Blessings.on_event(buff, "on_hit", hits[i]) end
        Blessings.on_event(buff, "on_sweep_finish", finish)
    end

    local grown = collectgarbage("count") - before

    collectgarbage("restart")
    check("1000 sweeps allocate nothing (run with -joff)", grown < 0.5, grown .. " KB")
end

-- ---------------------------------------------------------------------------- through the pulse modules
local CHAINED = "weapon_trait_bespoke_powermaul_p3_toughness_recovery_on_chained_attacks"
local SYPHON = "weapon_trait_bespoke_bespoke_powersword_p2_regain_toughness_on_multiple_hits_by_weapon_special"

for _, class in ipairs({ "cryptic", "veteran", "zealot", "psyker" }) do
    local W = dofile(here .. "/env.lua")(root)
    local mod, Stats = W.mod, W.mod._stats
    local P = F.make_player(W, class, { max = 100, damage = 0 })
    local name = class .. ": "

    P.components.inventory = { wielded_slot = "slot_primary" }

    for i, blessing in ipairs({ { CHAINED, 0.07 }, { SYPHON, 0.08 } }) do
        local instance = F.buff_instance(blessing[1], { toughness_fixed_percentage = 0.01, buff_data = { required_num_hits = 3 } }, { override = { toughness_fixed_percentage = blessing[2] } })

        instance._ctx.item_slot_name = "slot_primary"
        P.buff:add(instance, i)
    end

    mod.on_game_state_changed("enter", "StateGameplay")

    local hud = W.new_hud()

    local function step(n)
        for _ = 1, n or 1 do
            W.t = W.t + 0.25
            hud:update(0.25, W.t)
        end
    end

    step(5)

    local function event(event_name, params, extension)
        CLASS.PlayerUnitBuffExtension.add_proc_event(extension or P.buff, event_name, params or {})
    end

    local function counted(fn)
        local before = Stats.overflowed

        fn()
        step(1)

        return Stats.overflowed - before
    end

    local unit_data = P.unit.ext.unit_data_system
    local enemies = { F.enemy({}), F.enemy({}), F.enemy({}) }

    --- A sweep whose hits the game forgot at the end. `restart` is the target number after the correction.
    local function swing(hits, combo, options)
        options = options or {}
        event("on_sweep_start", { is_weapon_special_active = options.powered or false })

        for i = 1, hits do
            local number = options.restart and i > options.restart and i - options.restart or i

            event("on_hit", { attack_type = "melee", attacked_unit = enemies[i], target_index = number, target_number = number }, options.extension)
        end

        event("on_sweep_finish", { num_hit_units = options.game_count or 0, combo_count = combo })
    end

    eq(name .. "Confident Strike: the first attack", counted(function () swing(1, 0) end), 0)
    eq(name .. "Confident Strike: a chained hit the game forgot", counted(function () swing(1, 1) end), 7)
    eq(name .. "Confident Strike: a miss", counted(function () swing(0, 2) end), 0)
    eq(name .. "Confident Strike: another player's hits", counted(function () swing(1, 3, { extension = F.buff_ext() }) end), 0)
    eq(name .. "Confident Strike: hits only seen while re-simulating", counted(function ()
        event("on_sweep_start", {})
        unit_data.is_resimulating = true
        event("on_hit", { attack_type = "melee", attacked_unit = enemies[1], target_index = 1, target_number = 1 })
        unit_data.is_resimulating = false
        event("on_sweep_finish", { num_hit_units = 0, combo_count = 4 })
    end), 0)
    eq(name .. "Syphon: the third enemy after a correction", counted(function () swing(3, 0, { powered = true, restart = 2 }) end), 8)
    eq(name .. "Syphon: two enemies, the target number started over", counted(function () swing(2, 0, { powered = true, restart = 1 }) end), 0)
    eq(name .. "the refresh every second does not cut a sweep", counted(function ()
        event("on_sweep_start", {})
        event("on_hit", { attack_type = "melee", attacked_unit = enemies[1], target_index = 1, target_number = 1 })
        step(6)
        event("on_sweep_finish", { num_hit_units = 0, combo_count = 1 })
    end), 7)
    event("on_sweep_start", {})
    event("on_hit", { attack_type = "melee", attacked_unit = enemies[1], target_index = 1, target_number = 1 })
    mod.on_game_state_changed("exit", "StateGameplay")
    mod.on_game_state_changed("enter", "StateGameplay")
    step(5)
    eq(name .. "nothing is left for the next mission", mod._sweeps.hit_count({ num_hit_units = 0 }), 0)
    check(name .. "no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))
end

-- ---------------------------------------------------------------------------- the game's own sweeps
local function finish()
    print(string.format("passed=%d failed=%d", passed, failed))
    os.exit(failed == 0 and 0 or 1)
end

local SOURCE

for _, place in ipairs({ os.getenv("DARKTIDE_SOURCE") or false, root .. "/" .. (os.getenv("DARKTIDE_SOURCE") or "../Darktide-Source-Code") }) do
    local file = place and io.open(place .. "/scripts/extension_systems/weapon/actions/action_sweep.lua", "rb")

    if file then
        file:close()
        SOURCE = place

        break
    end
end

if not SOURCE then
    print("the game's own sweeps skipped: no game source (set DARKTIDE_SOURCE)")
    finish()
end

--- Stands in for a game module or engine table that has no part in the count.
local anything_mt = {}

local function anything() return setmetatable({}, anything_mt) end
local function one() return 1 end

anything_mt.__index = function (t, k) local v = k ~= nil and anything() or nil if v then t[k] = v end return v end
anything_mt.__call = function () return anything() end
anything_mt.__add, anything_mt.__sub, anything_mt.__mul, anything_mt.__div, anything_mt.__unm = one, one, one, one, one

local G = setmetatable({}, { __index = _G })
local LIVING = {} -- per machine: which enemies it knows to be alive
local machine -- the machine whose code runs now

for _, name in ipairs({ "EngineOptimized", "Level", "Log", "PhysicsWorld", "Quaternion", "Unit", "World", "Wwise", "WwiseWorld" }) do G[name] = anything() end

G.Vector3 = setmetatable({ zero = one, distance = one }, { __call = one, __index = function () return one end })
G.Vector3Box = function (value) return { unbox = function () return value end } end
G.Script = { new_array = function () return {} end, new_map = function () return {} end, new_table = function () return {} end }
G.Network = { type_info = function () return { min = -1000, max = 1000, max_size = 32 } end }
G.NetworkConstants = setmetatable({}, { __index = function () return { min = 0, max = 1000 } end })
G.HEALTH_ALIVE = setmetatable({}, { __index = function (_, unit) return LIVING[machine][unit] end })
G.ALIVE = setmetatable({}, { __index = function (_, unit) return unit ~= nil end })
G.BLACKBOARDS = {}
G.POSITION_LOOKUP = setmetatable({}, { __index = function () return 0 end })
G.settings = function (_, values) return values end
G.ferror = function (...) error(string.format(...)) end
G.ScriptUnit = {
    extension = function (unit, system) return unit.extension(system) end,
    has_extension = function (unit, system) return unit and unit.extension(system) or nil end
}
G.Managers = {
    state = {
        game_session = { is_server = function () return false end, fixed_time_step = 1 / 52 },
        extension = { system = function () return { is_ally = function () return false end } end },
        game_mode = { game_mode_name = function () return "coop" end, game_mode = function () return { extension = function () return nil end } end }
    },
    stats = { record_private = function () end },
    time = { time = function () return 0 end }
}

local PROFILE = { name = "swing", melee_attack_strength = "light" }
local NO = function () return false, false end
local REAL, loaded = {}, {
    ["scripts/utilities/action/action"] = { damage_template = function () return PROFILE end },
    ["scripts/utilities/attack/armor"] = { armor_type = function () return "unarmored" end, aborts_attack = NO },
    ["scripts/utilities/attack/attack_positioning"] = { is_backstabbing = NO, is_flanking = NO },
    ["scripts/utilities/attack/attacking_unit_resolver"] = { resolve = function (unit) return unit, false end },
    ["scripts/utilities/attack/block"] = { is_blocking = NO },
    ["scripts/utilities/attack/damage_calculation"] = { calculate = function () return 10, "full" end },
    ["scripts/utilities/attack/damage_profile"] = { target_settings = function () return {} end, lerp_values = function () return {} end, max_hit_mass = function () return 100, 100 end },
    ["scripts/utilities/attack/damage_taken_calculation"] = {
        calculation_parameters = function () return false, true, nil, 0, 0, 100 end,
        calculate_attack_result = function () return machine.result, 10, 0, 0, 0, 0, 0 end
    },
    ["scripts/utilities/attack/hit_mass"] = { target_hit_mass = function () return 1 end },
    ["scripts/utilities/attack/hit_zone"] = { get_name = function () return "torso" end },
    ["scripts/utilities/attack/weakspot"] = { hit_weakspot = NO },
    ["scripts/utilities/health"] = { is_ragdolled = function (unit) return not LIVING[machine][unit] end, is_damagable = function (unit) return LIVING[machine][unit] or false end },
    ["scripts/utilities/level_props/hazard_prop"] = { status = function (unit) return unit.breed.breed_type == "prop", true end },
    ["scripts/utilities/fixed_frame"] = { get_latest_fixed_time = function () return 0 end },
    ["scripts/utilities/toughness/toughness"] = {},
    ["scripts/settings/equipment/action_sweep_settings"] = { multi_sweep_process_mode = { shared = "shared", separate = "separate" }, hit_anim_types = {} },
    ["scripts/extension_systems/weapon/actions/action_weapon_base"] = {}
}

for path in ([[
    extension_systems/weapon/actions/action_sweep foundation/utilities/class foundation/utilities/math foundation/utilities/table
    settings/breed/breed_settings settings/buff/buff_settings settings/buff/helper_functions/check_proc_functions
    settings/buff/helper_functions/conditional_functions settings/buff/helper_functions/shared_buff_functions
    settings/buff/weapon_traits_buff_templates/base_weapon_trait_buff_templates
    settings/buff/weapon_traits_buff_templates/weapon_traits_bespoke_ogryn_pickaxe_2h_p1_buff_templates
    settings/damage/attack_settings settings/damage/power_level_settings
    utilities/attack/attack utilities/breed
]]):gmatch("%S+") do
    REAL["scripts/" .. path] = true
end

G.require = function (path)
    if path:find("^table%.") then return lua_require(path) end

    if loaded[path] == nil then
        if REAL[path] then
            local file = assert(io.open(SOURCE .. "/" .. path .. ".lua", "rb"))
            local text = file:read("*a"):gsub("^\239\187\191", "")

            file:close()
            loaded[path] = setfenv(assert(loadstring(text, "@" .. path .. ".lua")), G)() or true
        else
            loaded[path] = anything()
        end
    end

    return loaded[path]
end

local function game(path) return G.require("scripts/" .. path) end

lua_require("table.clear")
game("foundation/utilities/class")
game("foundation/utilities/table")
game("foundation/utilities/math")

local base = G.class("ActionWeaponBase")
local nothing = function () end

for _, method in ipairs({ "init", "start", "finish", "server_correction_occurred", "_check_for_critical_strike", "_add_weapon_blood", "_increase_action_duration" }) do base[method] = nothing end

game("extension_systems/weapon/actions/action_sweep")

local ActionSweep = G.CLASSES.ActionSweep
local PICKAXE = game("settings/buff/weapon_traits_buff_templates/weapon_traits_bespoke_ogryn_pickaxe_2h_p1_buff_templates")
local CHAINED_NAME = "weapon_trait_bespoke_ogryn_pickaxe_2h_p1_toughness_recovery_on_chained_attacks"
local CHARGE_NAME = "weapon_trait_bespoke_ogryn_pickaxe_2h_p1_toughness_on_hit_based_on_charge_time"
local ITEM = { name = "pickaxe" }
local ACTION = { sweeps = { {} }, damage_window_start = 4 / 52, damage_window_end = 14 / 52 }
local LAST_FRAME = 18 -- the frame in which the action ends

-- The touched units of this frame stand in for the physics sweep; the rest of the hit is the game's. A client that
-- stands wrong does not touch the hidden ones before the server has corrected it.
ActionSweep._play_hit_effects = nothing
ActionSweep._exit_damage_window = nothing
ActionSweep._do_overlap = function (self, t, _, _, _, _, is_final_frame, action_settings, sweep_index)
    local hit_units = self._hit_units[sweep_index]

    for _, touch in ipairs(machine.touches) do
        local is_seen = not touch.is_hidden or not machine.is_client or machine.is_corrected or machine.unit_data.is_resimulating

        if is_seen and machine.frame >= touch.first and machine.frame <= touch.last and not hit_units[touch.unit] then
            self:_process_hit(t, touch.unit, {}, hit_units, action_settings, 0, 0, "torso", 0, sweep_index)
        end
    end
end

local HEALTH = { is_invulnerable = function () return false end, damage_taken = function () return 10 end, max_health = function () return 100 end }

--- One machine: the player's action with its components, and what listens to the events it queues.
local function new_machine(on_event)
    local side = { touches = {}, frame = 0, result = "damaged", components = {}, snapshots = {} }

    LIVING[side] = {}

    local function component(_, name)
        side.components[name] = side.components[name] or { time_scale = 1, wielded_slot = "slot_primary", special_active = false, special_active_at_start = false, is_active = false, sweep_aborted_bit_array = 0 }

        return side.components[name]
    end

    side.unit_data = { is_resimulating = false, read_component = component, write_component = component, breed = function () return { breed_type = "player" } end }

    local buff_extension = {
        has_keyword = function () return false end,
        stat_buffs = function () return {} end,
        request_proc_event_param_table = function () return {} end,
        add_proc_event = function (_, event, params) on_event(side, event, params) end
    }
    local visual_loadout = { current_wielded_slot_scripts = function () return nil end }

    side.buff_extension = buff_extension
    side.unit = { extension = function (system)
        return system == "buff_system" and buff_extension or system == "unit_data_system" and side.unit_data or system == "visual_loadout_system" and visual_loadout or nil
    end }

    local action = setmetatable({}, { __index = ActionSweep })

    for name, value in pairs({
        _player_unit = side.unit, _player = {}, _buff_extension = buff_extension, _is_server = false, _action_settings = ACTION, _weapon = { item = ITEM, fx_sources = {} }, _weapon_template = {}, _unit_data_extension = side.unit_data,
        _inventory_component = component(nil, "inventory"), _critical_strike_component = component(nil, "critical_strike"), _first_person_component = component(nil, "first_person"),
        _inventory_slot_component = component(nil, "slot_primary"), _weapon_tweak_templates_component = component(nil, "tweaks"), _weapon_extension = anything(), _fx_extension = anything(), _animation_extension = anything()
    }) do action[name] = value end

    machine = side
    action:init({ unit_data_extension = side.unit_data }, { weapon = action._weapon }, ACTION)
    side.action = action

    return side
end

local function copy(components)
    local out = {}

    for name, component in pairs(components) do
        out[name] = {}
        for key, value in pairs(component) do out[name][key] = value end
    end

    return out
end

--- Runs one frame of a swing on one machine: the start in frame 0, the end in the last one.
local function run_frame(side, frame, combo_count)
    machine = side
    side.frame = frame

    if frame == 0 then
        side.action:start(ACTION, 0, 1, { combo_count = combo_count, is_chain_action = combo_count > 0 })
    elseif frame == LAST_FRAME then
        side.action:finish("action_complete", nil, frame / 52, frame / 52)
    else
        side.action:fixed_update(1 / 52, frame / 52, frame / 52)
    end

    side.snapshots[frame] = copy(side.components)
end

--- The server corrects the client: the last frames run again from the state before them.
local function correct(side, frame, frames, combo_count)
    local first = math.max(frame - frames, -1)

    machine = side

    if first >= 0 then
        for name, component in pairs(side.snapshots[first]) do
            for key in pairs(side.components[name]) do side.components[name][key] = nil end
            for key, value in pairs(component) do side.components[name][key] = value end
        end
    end

    side.unit_data.is_resimulating = true
    side.action:server_correction_occurred()

    for again = first + 1, frame do run_frame(side, again, combo_count) end

    side.unit_data.is_resimulating = false
end

--- The game's blessings of the server's player: what their templates restore for its events, from the `damage` its
-- Toughness has taken (of 100), and what of it overflows.
local function new_game_blessings()
    local B = { restored = 0, overflowed = 0, damage = 0, queue = {} }
    local toughness = { recover_percentage_toughness = function (_, fraction)
        local filled = math.min(fraction * 100, B.damage)

        B.restored = B.restored + fraction
        B.damage = B.damage - filled
        B.overflowed = B.overflowed + fraction * 100 - filled
    end }
    local unit = { extension = function (system) return system == "toughness_system" and toughness or nil end }

    B.buffs = {}

    for _, entry in ipairs({ { CHAINED_NAME, 0.05 }, { CHARGE_NAME, 0.08 } }) do
        local template = PICKAXE[entry[1]]
        local data = { toughness_extension = toughness, num_windup_procs = 0, counter = 0, inventory_component = { wielded_slot = "slot_primary" } }

        B.buffs[#B.buffs + 1] = { template = template, data = data, context = { unit = unit, template = template, item = ITEM, item_slot_name = "slot_primary", template_override_data = { toughness_fixed_percentage = entry[2] } } }
    end

    --- Handles the events of the last frame, as the buff system does in the next one.
    function B.update()
        for _, buff in ipairs(B.buffs) do
            local template = buff.template

            for _, queued in ipairs(B.queue) do
                local event, params = queued[1], queued[2]

                if template.proc_events[event] then
                    local check_func = template.specific_check_proc_funcs and template.specific_check_proc_funcs[event]
                    local func = template.specific_proc_func and template.specific_proc_func[event] or template.proc_func

                    if func and (not check_func or check_func(params, buff.data, buff.context, 0)) then func(params, buff.data, buff.context, 0) end
                end
            end
        end

        B.queue = {}
    end

    return B
end

--- Swings again and again on the server and on the client, with damage before the swings, and returns what the
-- game and the mod made of it. The mod listens to the client, or to the server when hosting. The bar shows the
-- server's Toughness `delay` frames late, and in a share of the frames (`corrections`) the server corrects the
-- client. With `mispredicted` the client stands wrong in every third swing and misses who the server hits, until
-- the server corrects it once, between the hit and the end of the sweep.
local function fight(options)
    local W = dofile(here .. "/env.lua")(root)
    local Sweeps, Blessings, Headroom = W.mod._sweeps, W.mod._blessings, W.mod._headroom
    local mod_buff = F.buff_ext()

    mod_buff._is_server = options.hosting
    Managers.state.game_session = { is_server = function () return options.hosting end }

    for i, entry in ipairs({ { CHAINED_NAME, 0.05 }, { CHARGE_NAME, 0.08 } }) do
        local instance = F.buff_instance(entry[1], { toughness_fixed_percentage = 0.01 }, { override = { toughness_fixed_percentage = entry[2] } })

        instance._ctx.item_slot_name, instance._ctx.item = "slot_primary", ITEM
        mod_buff:add(instance, i)
    end

    local bar = F.toughness_ext(100, 0)

    Blessings.reset()
    Blessings.refresh(mod_buff, { weapon_toughness_proc_templates = {}, continuous_fire_templates = {} })
    Headroom.start(bar)

    local blessings = new_game_blessings()
    local counts = { server = {}, game = {}, mod = {} }
    local R = { counts = counts, blessings = blessings, restored = 0, overflowed = 0, late = 0, corrected = 0, wrong = 0, too_low = 0, wrong_restore = 0, unseen_props = 0 }
    local inventory = { wielded_slot = "slot_primary" }
    local saw_hit = false

    local function listen(side, event, params)
        if side.unit_data.is_resimulating then return end

        local fraction, is_late = Blessings.on_event(mod_buff, event, params, inventory)

        if fraction then
            R.restored = R.restored + fraction
            R.overflowed = R.overflowed + Headroom.take(fraction * 100, not is_late)
            R.late = R.late + (is_late and 1 or 0)
        end

        if event == "on_hit" then
            saw_hit = true
        elseif event == "on_sweep_finish" then
            counts.game[#counts.game + 1] = params.num_hit_units
            counts.mod[#counts.mod + 1] = Sweeps.hit_count(params)
        end
    end

    local server = new_machine(function (side, event, params)
        blessings.queue[#blessings.queue + 1] = { event, params }
        if event == "on_sweep_finish" then counts.server[#counts.server + 1] = params.num_hit_units end
        if options.hosting then listen(side, event, params) end
    end)
    local client = not options.hosting and new_machine(listen) or nil

    if client then client.is_client = true end

    math.randomseed(7)

    local kinds = { "minion", "minion", "minion", "living_prop", "objective_prop", "prop" }
    local shown, tick = {}, 0

    for number = 1, options.swings do
        local touches, correction = {}, nil
        local is_mispredicted = options.mispredicted and number % 3 == 0

        for i = 1, math.random(is_mispredicted and 1 or 0, is_mispredicted and 1 or 4) do
            local first = math.random(3, is_mispredicted and 11 or 15)
            local breed = { name = "x", breed_type = kinds[math.random(#kinds)], tags = {} }
            local unit = { breed = breed, extension = function (system) return system == "unit_data_system" and { breed = function () return breed end } or system == "health_system" and HEALTH or nil end }

            -- The mod asks for the breed in its own world.
            unit.ext = { unit_data_system = F.unit_data_ext({}, breed) }
            touches[i] = { unit = unit, first = first, last = first + math.random(0, 6), is_hidden = is_mispredicted }
            correction = is_mispredicted and first + math.random(0, 2) or nil
            LIVING[server][unit] = true
            if client then LIVING[client][unit] = true end
        end

        server.touches = touches
        if client then client.touches, client.is_corrected = touches, false end

        local combo_count = number % 5
        local windups = math.random(0, 4)
        local before_server, before_mod = blessings.restored, R.restored

        saw_hit = false

        -- Between two swings the bar comes to rest, and the damage is on it before the next one.
        for frame = -2 * options.delay - 3, LAST_FRAME do
            tick = tick + 1
            W.t = W.t + 1 / 52
            blessings.update()

            if frame == -options.delay - 2 and math.random() < 0.7 then
                blessings.damage = math.min(blessings.damage + math.random(1, 25), 100)
            end

            if frame == -1 then
                for _ = 1, windups do
                    for _, side in ipairs({ server, client }) do
                        machine = side
                        side.buff_extension:add_proc_event("on_windup_trigger", {})
                    end
                end
            end

            shown[tick + options.delay] = blessings.damage
            bar.damage, shown[tick] = shown[tick] or 0, nil

            if frame >= 0 then
                run_frame(server, frame, combo_count)

                if client then
                    run_frame(client, frame, combo_count)

                    if frame == correction or math.random() < options.corrections then
                        R.corrected = R.corrected + 1
                        correct(client, frame, frame == correction and 8 or math.random(1, 8), combo_count)
                        client.is_corrected = true
                    end
                end
            end

            Headroom.track(bar.damage, 100)
        end

        blessings.update()

        if counts.mod[number] ~= counts.server[number] then R.wrong = R.wrong + 1 end
        if (counts.game[number] or 0) < (counts.server[number] or 0) then R.too_low = R.too_low + 1 end

        local missed = blessings.restored - before_server - (R.restored - before_mod)

        if math.abs(missed) > 1e-9 then
            -- The client found a barrel, and nothing else, only while re-simulating: no event and no number tells.
            if not saw_hit and counts.game[number] == 0 and math.abs(missed - 0.08 * math.min(windups, 3)) < 1e-9 then
                R.unseen_props = R.unseen_props + 1
            else
                R.wrong_restore = R.wrong_restore + 1
            end
        end
    end

    return R
end

do
    local swings = 1500
    local R = fight({ hosting = false, swings = swings, corrections = 0.2, delay = 4 })

    eq("the game's sweeps: every swing ended once on the server", #R.counts.server, swings)
    eq("and once on the client", #R.counts.mod, swings)
    check("corrections took hits from the client's number", R.corrected > 1000 and R.too_low > 50, R.corrected .. " corrections, " .. R.too_low .. " swings too low")
    eq("swings with another number than the server's", R.wrong, 0)
    eq("swings with another restore than the game's", R.wrong_restore, 0)
    eq("every hit had its event before", R.late + R.unseen_props, 0)
    eq("the overflow is the game's", R.overflowed, R.blessings.overflowed)
    print(string.format("%d swings, %d corrections: the client's own number was too low %d times, the mod's %d times", swings, R.corrected, R.too_low, R.wrong))

    -- Enemies the client only found while re-simulating: the end of the sweep gives their restore.
    R = fight({ hosting = false, swings = swings, corrections = 0, mispredicted = true, delay = 4 })
    eq("mispredicted: swings with another restore than the game's", R.wrong_restore, 0)
    check("mispredicted: many hits had no event, and were marked as possibly applied", R.late > 100, R.late)
    check("mispredicted: only barrels without an event are missed", R.unseen_props > 10 and R.unseen_props < R.late / 2, R.unseen_props)
    check("mispredicted: the overflow stays close to the game's", math.abs(R.overflowed / R.blessings.overflowed - 1) < 0.1, R.overflowed .. ", the game's " .. R.blessings.overflowed)
    print(string.format("%d swings, %d mispredicted: %d restores without a hit event, %d barrels missed; overflow %+.1f %%", swings, R.corrected, R.late, R.unseen_props, 100 * (R.overflowed / R.blessings.overflowed - 1)))

    -- Without corrections: when hosting, and as a client with the bar up to 0.23 s late.
    for _, case in ipairs({ { true, 0 }, { false, 1 }, { false, 4 }, { false, 8 }, { false, 12 } }) do
        local name = case[1] and "hosting: " or string.format("client, the bar %d frames late: ", case[2])

        R = fight({ hosting = case[1], swings = 500, corrections = 0, delay = case[2] })
        eq(name .. "swings with another restore than the game's", R.wrong_restore + R.unseen_props, 0)
        eq(name .. "restores marked as possibly applied", R.late, 0)
        check(name .. "restored, and part of it overflowed", R.blessings.overflowed > 1000 and R.blessings.restored * 100 - R.blessings.overflowed > 1000, R.blessings.overflowed)
        eq(name .. "the overflow", R.overflowed, R.blessings.overflowed)
    end
end

finish()
