-- Checks Execution Order against the game's own buff code: a marked kill while its buff is still running only
-- renews the buff, which the mod once missed. The real templates and the real buff extension run as the
-- server; as a client a second one gets the server's messages a few frames later. The engine, the Toughness bar
-- and the frame loop are stand-ins, and every enemy counts as marked.
-- Usage: luajit -joff gaps_arbitrator.lua <root>
-- Needs the decompiled game source beside the repository, or its path in DARKTIDE_SOURCE.
local lua_require = require
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1] or (here .. "/../..")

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
    check(name, got == want, tostring(got) .. ", expected " .. tostring(want))
end

local function finish()
    print(string.format("passed=%d failed=%d", passed, failed))
    os.exit(failed == 0 and 0 or 1)
end

-- ---------------------------------------------------------------------------- the game's code
local SOURCE

do
    local given = os.getenv("DARKTIDE_SOURCE")

    for _, place in ipairs(given and { given, root .. "/" .. given } or { root .. "/../Darktide-Source-Code" }) do
        local file = io.open(place .. "/scripts/utilities/toughness/toughness.lua", "rb")

        if file then
            file:close()
            SOURCE = place

            break
        end
    end

    if not SOURCE then
        check("game source found", false, "set DARKTIDE_SOURCE")
        finish()
    end
end

--- Stands in for a game module or engine table that has no part in the restore.
local anything_mt = {}

local function anything()
    return setmetatable({}, anything_mt)
end

local function one() return 1 end

anything_mt.__index = function (t, k) local v = k ~= nil and anything() or nil if v then t[k] = v end return v end
anything_mt.__call = function () return anything() end
anything_mt.__add, anything_mt.__sub, anything_mt.__mul, anything_mt.__div, anything_mt.__unm = one, one, one, one, one

local identity = setmetatable({}, { __index = function (_, k) return k end })
local G = setmetatable({}, { __index = _G })
local rpcs = {}

G.Script = { new_array = function () return {} end, new_map = function () return {} end, new_table = function () return {} end }
G.Network = { type_info = function () return { min = -1000, max = 1000, max_size = 32 } end }
G.NetworkConstants = setmetatable({ toughness = { min = 0, max = 2047 }, invalid_game_object_id = 65535, fixed_time_offset_unset = -1000 }, { __index = function () return { min = 0, max = 1000 } end })
G.NetworkLookup = setmetatable({}, { __index = function () return identity end })

for _, name in ipairs({ "EngineOptimized", "Level", "Log", "Unit", "Vector3", "World", "Wwise", "WwiseWorld" }) do G[name] = anything() end

G.Log.exception = function (_, text) error(text) end
G.GameParameters = {}
G.settings = function (_, values) return setmetatable({ __data = values }, { __index = values }) end
G.ferror = function (...) error(string.format(...)) end
G.RPC = setmetatable({}, { __index = function (_, name)
    return function (channel_id, game_object_id, ...)
        rpcs[#rpcs + 1] = { name = name, n = select("#", ...) + 2, channel_id, game_object_id, ... }
    end
end })

--- The game's modules that run for real. Every other one is `anything`, and every other file of buff templates
-- is empty.
local ADAMANT_TEMPLATES = "scripts/settings/buff/archetype_buff_templates/adamant_buff_templates"
local REAL = { [ADAMANT_TEMPLATES] = true }

for path in ([[
    extension_systems/buff/buff_extension_base extension_systems/buff/buffs/buff extension_systems/buff/buffs/proc_buff
    extension_systems/buff/buffs/server_only_proc_buff extension_systems/buff/player_unit_buff_extension
    extension_systems/buff/utility/buff_args
    foundation/utilities/class foundation/utilities/math foundation/utilities/portable_random foundation/utilities/table
    settings/ability/special_rules_settings settings/buff/buff_settings settings/buff/buff_templates
    settings/damage/attack_settings settings/player_character/player_character_constants settings/talent/talent_settings
    settings/talent/talent_settings_adamant settings/talent/talent_settings_shared utilities/fixed_frame
]]):gmatch("%S+") do
    REAL["scripts/" .. path] = true
end

local BuffClasses = {}
local given = {} -- what the game restored: the reasons, one entry each
local loaded = {
    ["scripts/settings/buff/buff_classes"] = BuffClasses,
    ["scripts/utilities/toughness/toughness"] = {
        replenish_percentage = function (_, fraction, _, reason) given[#given + 1] = { reason = reason, fraction = fraction } end
    }
}

G.require = function (path)
    if path:find("^table%.") then
        return lua_require(path)
    end

    if loaded[path] == nil then
        if REAL[path] then
            local file = assert(io.open(SOURCE .. "/" .. path .. ".lua", "rb"))
            local text = file:read("*a"):gsub("^\239\187\191", "")

            file:close()

            loaded[path] = setfenv(assert(loadstring(text, "@" .. path .. ".lua")), G)() or true
        elseif path:find("buff_templates$") then
            loaded[path] = { __data = {} }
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

Managers = {} -- env.lua makes the real stand-in

-- The cap on stacks, which decides between a new stack and a renewal, is set in this file of the game.
local BuffTemplates = game("settings/buff/buff_templates")

BuffClasses.buff = game("extension_systems/buff/buffs/buff") and G.CLASSES.Buff
BuffClasses.proc_buff = game("extension_systems/buff/buffs/proc_buff") and G.CLASSES.ProcBuff
BuffClasses.server_only_proc_buff = game("extension_systems/buff/buffs/server_only_proc_buff") and G.CLASSES.ServerOnlyProcBuff

local BuffExtension = game("extension_systems/buff/player_unit_buff_extension")

-- Screen effects and looping sounds have no part in the restore.
BuffExtension._update_on_screen_fx = function () end
BuffExtension._move_looping_sfx_sources = function () end
BuffExtension._start_fx = function () end
BuffExtension._stop_fx = function () end
local KEYSTONE_NAME = "adamant_execution_order"
local BUFF_NAME = "adamant_execution_order_buff"
local DURATION = BuffTemplates[BUFF_NAME].duration

-- The keystone without its search for enemies to mark: here every enemy is marked.
BuffTemplates[KEYSTONE_NAME].update_func = nil
BuffTemplates[KEYSTONE_NAME].start_func = function (template_data)
    template_data.targets = setmetatable({}, { __index = function () return 0 end })
    template_data.deleted_units = {}
    template_data.adamant_execution_order_crit = true
    template_data.adamant_execution_order_rending = true
end

check("the game's buff can only be renewed", BuffTemplates[BUFF_NAME].max_stacks_cap == 1, BuffTemplates[BUFF_NAME].max_stacks_cap)

-- ---------------------------------------------------------------------------- the mod's hooks on the game's code
-- The harness installs the mod's hooks on stand-in classes. Here the game's buff extension runs them, each at
-- the moment DMF would, on the machine the mod is on.
local own_extension

for _, method in ipairs({ "_on_add_buff", "_set_proc_active_start_time", "_set_start_time_from_rpc", "add_proc_event" }) do
    local original = G.CLASSES.PlayerUnitBuffExtension[method]

    G.CLASSES.PlayerUnitBuffExtension[method] = function (self, ...)
        local result = original(self, ...)
        local hooked = self == own_extension and rawget(CLASS.PlayerUnitBuffExtension, method)

        if hooked then
            hooked(self, ...)
        end

        return result
    end
end

-- ---------------------------------------------------------------------------- a mission
local DT = 1 / 52
local LATENCY = 3

--- Starts a mission with the mod on the server or on a client, at full Toughness. Returns a table with `kill`,
-- `run` and the counts.
local function start(is_client)
    local W = dofile(here .. "/env.lua")(root)
    local F = dofile(here .. "/fakes.lua")
    local mod = W.mod
    local frame = 5200
    local P = F.make_player(W, "adamant", { max = 100, damage = 0 })
    local M = { counted = 0 }
    local packets, kills = {}, 0

    P.components.inventory = { wielded_slot = "slot_primary" }
    P.unit.ext.unit_data_system.write_component = function () return {} end
    W.positions = { [P.unit] = 0 }
    Managers.stats = { record_private = function () end }
    Managers.event = { trigger = function () end }
    Managers.state.game_session = { fixed_time_step = DT, is_server = function () return not is_client end }
    Managers.state.unit_spawner = { game_object_id = function (_, unit) return unit and 1 or nil end, unit = function (_, id) return id == 1 and P.unit or nil end }
    Managers.state.player_unit_spawn = { owner = function () return nil end }
    Managers.state.mission = { mission_name = function () return nil end }
    GameSession = { set_game_object_field = function () end, game_object_field = function () return {} end }

    local extension_manager = Managers.state.extension
    local system = extension_manager and extension_manager.system

    Managers.state.extension = {
        latest_fixed_t = function () return frame * DT end,
        latest_fixed_frame = function () return frame end,
        system = function (self, name)
            return name == "buff_system" and {} or name == "fx_system" and anything() or system and system(self, name) or anything()
        end
    }

    local function extension(is_server)
        local context = { is_server = is_server, world = {}, network_event_delegate = { register_session_unit_events = function () end } }
        local player = { remote = is_server and is_client, player_unit = P.unit, channel_id = function () return 1 end, is_human_controlled = function () return true end, profile = function () return { talents = {}, loadout = {} } end }
        local data = { player = player, buff_seed = 1, is_local_unit = true, breed = { name = "human" } }
        local buffs = BuffExtension:new(context, P.unit, data, {}, not is_server and 1 or nil)

        if is_server then
            buffs:game_object_initialized({ {} }, 1)
            buffs:add_internally_controlled_buff(KEYSTONE_NAME, frame * DT)
        end

        return buffs
    end

    local server = extension(true)
    local own = is_client and extension(false) or server

    own_extension = own
    P.unit.ext.buff_system = own

    local record_mod = mod._debug_truth.record_mod

    mod._debug_truth.record_mod = function (source, ...)
        if source == "execution_order" then
            M.counted = M.counted + 1
        end

        return record_mod(source, ...)
    end

    W.t = frame * DT
    mod.on_game_state_changed("enter", "StateGameplay")

    local hud = W.new_hud()

    --- Runs frames: the server's buffs and kills, its messages, then the client's buffs and the meter.
    function M.run(frames)
        for _ = 1, frames do
            frame = frame + 1

            local t = frame * DT

            W.t = t

            for _ = 1, kills do
                local params = server:request_proc_event_param_table()

                params.attacked_unit = {}
                server:add_proc_event("on_kill", params)
            end

            kills = 0
            server:fixed_update(P.unit, DT, t, frame)
            server:post_update(P.unit, DT, t)
            packets[#packets + 1], rpcs = rpcs, {}

            if is_client then
                if #packets > LATENCY then
                    local packet = table.remove(packets, 1)

                    for i = 1, #packet do
                        own[packet[i].name](own, unpack(packet[i], 1, packet[i].n))
                    end
                end

                own:fixed_update(P.unit, DT, t, frame)
            end

            hud:update(DT, t)
        end
    end

    function M.is_ready() return mod._active_pulses == mod._pulses_adamant and mod._pulses_adamant.is_host == not is_client end

    --- Lets marked enemies die in the next frame.
    function M.kill(count) kills = kills + (count or 1) end

    M.run(60)
    given, M.counted = {}, 0

    return M
end

for _, side in ipairs({ { name = "host" }, { name = "client", is_client = true } }) do
    local M = start(side.is_client)

    check(side.name .. ": the mod is ready", M.is_ready())
    M.kill()
    M.run(20)
    eq(side.name .. ": the first marked kill restores", #given, 1)
    eq(side.name .. ": and counts once", M.counted, 1)

    for _ = 1, 9 do
        M.kill()
        M.run(104)
    end

    eq(side.name .. ": nine more, two seconds apart, restore", #given, 10)
    eq(side.name .. ": and count", M.counted, 10)

    check(side.name .. ": each time 15 % for Execution Order", given[10].reason == "execution_order" and math.abs(given[10].fraction - 0.15) < 1e-9, given[10].fraction)

    -- Around the end of the buff: whether it is renewed or comes anew, the kill counts once.
    M.kill()
    M.run(LATENCY + 2)

    for gap = math.floor(DURATION / DT) - 6, math.floor(DURATION / DT) + 6 do
        given, M.counted = {}, 0
        M.run(gap - LATENCY - 2)
        M.kill()
        M.run(LATENCY + 2)
        eq(side.name .. ": a kill " .. gap .. " frames after the last one restores", #given, 1)
        eq(side.name .. ": and counts once", M.counted, 1)
    end

    -- Two in one frame: the host sees both, a client gets one message for the renewal.
    given, M.counted = {}, 0
    M.kill(2)
    M.run(20)
    eq(side.name .. ": two marked kills in one frame restore twice", #given, 2)
    eq(side.name .. ": and count " .. (side.is_client and "once, a known limit" or "twice"), M.counted, side.is_client and 1 or 2)

    -- Nothing else of the game's buffs is taken for a kill.
    given, M.counted = {}, 0
    M.run(52 * 12)
    eq(side.name .. ": nothing without a kill", M.counted, 0)
    eq(side.name .. ": and the game restores nothing either", #given, 0)
end

finish()
