-- Checks four Zealot restores the mod used to miss: Chorus of Spiritual Fortitude, The Voice of Terra,
-- Stalwart's burst and Got Your Back. The game's own code restores (the Chorus action, the talents' buffs, the
-- buff and Toughness extensions, the attack reports, the enemy's target field); what it wanted and what fitted
-- is set against what the mod counted. As a client a second machine plays the server: it runs the same frames
-- later, and its reports, buffs and fields arrive later still. Only the engine and the frame loop are fakes.
-- Usage: luajit -joff gaps_zealot.lua <root>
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

local function near(name, got, want, tolerance)
    check(name, type(got) == "number" and math.abs(got - want) <= (tolerance or 1e-6), tostring(got) .. ", expected " .. tostring(want))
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

--- Stands in for a game module or engine table that has no part in the restores.
local anything_mt = {}

local function anything()
    return setmetatable({}, anything_mt)
end

local function one() return 1 end

anything_mt.__index = function (t, k) local v = k ~= nil and anything() or nil if v then t[k] = v end return v end
anything_mt.__call = function () return anything() end
anything_mt.__add, anything_mt.__sub, anything_mt.__mul, anything_mt.__div, anything_mt.__unm = one, one, one, one, one

local identity = setmetatable({}, { __index = function (_, k) return k end })

local function box(value)
    return { value = value, unbox = function (self) return self.value end, store = function (self, new) self.value = new end }
end

-- What the game's files see: the real globals, and the engine here. Positions are numbers.
local G = setmetatable({}, { __index = _G })
local rpcs = nil

G.Script = { new_array = function () return {} end, new_map = function () return {} end, new_table = function () return {} end }
G.Network = { type_info = function () return { min = -1000, max = 1000, max_size = 32 } end }
G.NetworkConstants = setmetatable({ toughness = { min = 0, max = 2047 }, invalid_game_object_id = 65535, fixed_time_offset_unset = -1000 }, { __index = function () return { min = 0, max = 1000 } end })
G.NetworkLookup = setmetatable({}, { __index = function () return identity end })
G.Vector3 = setmetatable({ distance_squared = function (a, b) return (a - b) * (a - b) end, zero = function () return 0 end }, { __call = function () return 0 end })
G.Vector3Box = box
for _, name in ipairs({ "EngineOptimized", "Level", "Log", "Unit", "World", "Wwise", "WwiseWorld" }) do G[name] = anything() end
G.Log.exception = function (_, text) error(text) end
G.GameParameters = {}
G.settings = function (_, values) return values end
G.POSITION_LOOKUP = setmetatable({}, { __index = function () return 0 end })
G.ferror = function (...) error(string.format(...)) end
G.RPC = setmetatable({}, { __index = function (_, name)
    return function (channel_id, game_object_id, ...)
        rpcs[#rpcs + 1] = { target = "buff", name = name, n = select("#", ...) + 2, channel_id, game_object_id, ... }
    end
end })

--- The game's modules that run for real. Every other one is `anything`.
local REAL = {}

for path in ([[
    extension_systems/buff/buff_extension_base extension_systems/buff/buffs/buff extension_systems/buff/buffs/proc_buff
    extension_systems/buff/buffs/server_only_proc_buff extension_systems/buff/player_unit_buff_extension
    extension_systems/buff/utility/buff_args extension_systems/perception/minion_perception_extension
    extension_systems/toughness/player_husk_toughness_extension extension_systems/toughness/player_unit_toughness_extension
    extension_systems/weapon/actions/action_ability_base extension_systems/weapon/actions/action_base
    extension_systems/weapon/actions/action_zealot_channel foundation/managers/unit_spawner/unit_spawner_manager
    foundation/utilities/class foundation/utilities/math foundation/utilities/portable_random foundation/utilities/table
    managers/attack_report/attack_report_manager settings/ability/special_rules_settings settings/breed/breed_settings
    settings/buff/archetype_buff_templates/zealot_buff_templates settings/buff/buff_settings
    settings/buff/helper_functions/check_proc_functions settings/damage/attack_settings
    settings/equipment/weapon_templates/combat_abilities/zealot_relic settings/player_character/player_character_constants
    settings/talent/talent_settings settings/talent/talent_settings_shared settings/talent/talent_settings_zealot
    settings/toughness/toughness_settings utilities/attack/player_unit_status utilities/breed utilities/fixed_frame
    utilities/minion_perception utilities/toughness/toughness
]]):gmatch("%S+") do
    REAL["scripts/" .. path] = true
end

local BuffTemplates, BuffClasses, PROFILE = {}, {}, { name = "plain" }
local loaded = {
    ["scripts/settings/buff/buff_templates"] = BuffTemplates,
    ["scripts/settings/buff/buff_classes"] = BuffClasses,
    ["scripts/settings/damage/damage_profile_templates"] = { plain = PROFILE },
    ["scripts/utilities/health"] = { current_health_percent = function () return 1 end }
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

local GameToughness = game("utilities/toughness/toughness")
local talent_settings = game("settings/talent/talent_settings")
local zealot_settings, zealot_3_settings = talent_settings.zealot, talent_settings.zealot_3

for name, template in pairs(game("settings/buff/archetype_buff_templates/zealot_buff_templates").__data) do
    template.name = name
    BuffTemplates[name] = template
end

-- Effects from outside the four talents, as buffs of the game's own kind.
local buff_settings = game("settings/buff/buff_settings")

local function effect(name, stat_buffs, keyword)
    BuffTemplates[name] = { name = name, class_name = "buff", predicted = false, max_stacks = 1, stat_buffs = stat_buffs, keywords = keyword and { buff_settings.keywords[keyword] } }
end

effect("test_replenish_bonus", { toughness_replenish_modifier = 0.5, toughness_replenish_multiplier = 0.9 })
effect("test_no_replenish", nil, "prevent_toughness_replenish")
effect("test_only_abilities", nil, "prevent_toughness_replenish_except_abilities")

BuffClasses.buff = game("extension_systems/buff/buffs/buff") and G.CLASSES.Buff
BuffClasses.proc_buff = game("extension_systems/buff/buffs/proc_buff") and G.CLASSES.ProcBuff
BuffClasses.server_only_proc_buff = game("extension_systems/buff/buffs/server_only_proc_buff") and G.CLASSES.ServerOnlyProcBuff

local BuffExtension = game("extension_systems/buff/player_unit_buff_extension")
local ServerToughness = game("extension_systems/toughness/player_unit_toughness_extension")
local ClientToughness = game("extension_systems/toughness/player_husk_toughness_extension")
local ChorusAction = game("extension_systems/weapon/actions/action_zealot_channel")
local AttackReports = game("managers/attack_report/attack_report_manager")
local UnitSpawner = game("foundation/managers/unit_spawner/unit_spawner_manager")
local EnemyPerception = game("extension_systems/perception/minion_perception_extension")
local CHORUS = game("settings/equipment/weapon_templates/combat_abilities/zealot_relic").actions.action_zealot_channel

-- ---------------------------------------------------------------------------- the mod's hooks on the game's code
-- The harness installs the mod's hooks on stand-in classes. Here the game's classes run them, each at the
-- moment DMF would. `world.old` leaves out what is new, which is how the mod was before.
local world

local function run_safe_hook(class_name, method, ...)
    local hooked = rawget(CLASS[class_name], method)
    local named = world.W.deferred[class_name .. "." .. method]

    if hooked then
        hooked(...)
    elseif named then
        named.handler(...)
    end
end

for class_name, methods in pairs({
    PlayerUnitBuffExtension = { "_on_add_buff", "_set_proc_active_start_time", "add_proc_event" },
    AttackReportManager = { "add_attack_result" },
    PlayerUnitToughnessExtension = { "_handle_procs" }
}) do
    local class_table = G.CLASSES[class_name]

    for i = 1, #methods do
        local method = methods[i]
        local original = class_table[method]

        class_table[method] = function (self, ...)
            local result = original(self, ...)

            if method == "_handle_procs" then
                world:record_game(self._unit, ...)
            end

            if not (world.old and method == "_on_add_buff") then
                run_safe_hook(class_name, method, self, ...)
            end

            return result
        end
    end
end

local chorus_fixed_update = ChorusAction.fixed_update

ChorusAction.fixed_update = function (self, ...)
    local hook = world.W.deferred["ActionZealotChannel.fixed_update"]

    if hook and not world.old then
        return hook.handler(chorus_fixed_update, self, ...)
    end

    return chorus_fixed_update(self, ...)
end

local replenish_percentage = GameToughness.replenish_percentage

GameToughness.replenish_percentage = function (unit, ...)
    world.W.Toughness.replenish_percentage(unit, ...)

    return replenish_percentage(unit, ...)
end

-- ---------------------------------------------------------------------------- engine: game objects
-- A session is a table of game objects. Reading one that is gone, or a field it does not have, is an error, as
-- in the engine.
GameSession = {
    game_object_field = function (session, id, field)
        local value = assert(session[id], "no such game object")[field]

        assert(value ~= nil, "no such field " .. field)

        return value
    end,
    has_game_object_field = function (session, id, field) return assert(session[id], "no such game object")[field] ~= nil end,
    set_game_object_field = function (session, id, field, value) assert(session[id], "no such game object")[field] = value end,
    destroy_game_object = function (session, id)
        assert(session[id], "no such game object")

        session[id] = nil
        world.destroyed[#world.destroyed + 1] = id
    end
}

-- ---------------------------------------------------------------------------- world
local DT = 1 / 52
local FIRST_FRAME = 5200
local ZEALOT_ID, ALLY_ID, FIRST_ENEMY_ID = 1, 2, 10
local World = {}

World.__index = World

local function toughness_template()
    return { max = 100, regeneration_delay = 3, recovery_percentages = { melee_kill = 0.05 }, regeneration_speed = { moving = 5, still = 5 } }
end

--- One machine of the session: the server or the client, with its own copy of everything.
local function new_side(is_server, shared_state)
    local side = { is_server = is_server, frame = FIRST_FRAME, session = {}, actions = {}, players = {} }
    local spawner = setmetatable({ _network_units = {}, _game_object_ids = {}, _husk_units = {}, _units_awaiting_sync = {}, mark_for_deletion = function () end }, { __index = UnitSpawner })
    local systems = {
        fx_system = { unit_to_particle_group_lookup = {} },
        buff_system = {},
        side_system = { side_by_unit = setmetatable({}, { __index = function () return { name = function () return "heroes" end } end }) }
    }

    side.spawner = spawner
    side.state = setmetatable({
        unit_spawner = spawner,
        extension = {
            latest_fixed_t = function () return side.frame * DT end,
            latest_fixed_frame = function () return side.frame end,
            system = function (_, name) return systems[name] end
        },
        game_session = {
            fixed_time_step = DT,
            is_server = function () return is_server end,
            game_session = function () return side.session end,
            currently_lowest_reliable_send_buffer_size = function () return world.send_queue_full and 0 or 100000 end,
            send_rpc_clients = function (_, name, ...) rpcs[#rpcs + 1] = { target = "report", name = name, n = select("#", ...) + 1, 1, ... } end
        },
        player_unit_spawn = { owner = function (_, unit) return side.players[unit] end },
        minion_death = { client_finalize_death = function () end },
        pacing = { aggroed_minions = function () return {} end },
        mission = { mission_name = function () return nil end }
    }, { __index = shared_state })

    return side
end

--- Runs `fn` as one machine: its managers and its time are the global ones meanwhile.
function World:as(side, fn)
    local state, t = Managers.state, self.W.t

    Managers.state, self.W.t = side.state, side.frame * DT
    fn(side)
    Managers.state, self.W.t = state, t
end

--- Adds a player's unit to a machine, with the game's extensions where a restore passes through them.
function World:add_player(side, id, name, tiers, rules)
    local unit = { name = name, ext = {} }
    local ext = unit.ext
    local components = {
        assisted_state_input = { force_assist = false },
        character_state = { state_name = "walking" },
        inventory = { wielded_slot = "slot_secondary" },
        shooting_status = { shooting = false, shooting_end_time = -1000, num_shots = 0 },
        talent_resource = { current_resource = 0, max_resource = 25 }
    }

    local function component(_, component_name)
        components[component_name] = components[component_name] or {}

        return components[component_name]
    end

    local player = {
        remote = side.is_server and self.client ~= nil and id == ZEALOT_ID,
        player_unit = unit,
        channel_id = function () return 1 end,
        is_human_controlled = function () return false end,
        profile = function () return { talents = {}, loadout = {} } end
    }

    ALIVE[unit], HEALTH_ALIVE[unit] = true, true
    side.players[unit] = player
    side.spawner:_add_network_unit(unit, id, false)
    side.session[id] = { toughness = 100, toughness_damage = 0, toughness_bonus = 0 }

    ext.unit_data_system = { components = components, is_resimulating = false, read_component = component, write_component = component, breed = function () return { name = "human", breed_type = "player" } end }
    ext.talent_system = { buff_template_tier = function (_, buff) return tiers and tiers[buff] end, has_special_rule = function (_, rule) return rules and rules[rule] or false end }
    ext.ability_system = { remaining_ability_charges = function () return 1 end, pause_ability_resource_regen = function () end, resume_ability_resource_regen = function () end }
    ext.fx_system = anything()
    ext.slot_system = { num_occupied_slots = 1 }
    ext.weapon_system = { toughness_template = function () return { recovery_percentage_modifiers = { melee_kill = 1 } } end }
    ext.coherency_system = { in_coherence_units = function () return side.coherency end }

    local context = { is_server = side.is_server, world = {}, network_event_delegate = { register_session_unit_events = function () end } }
    local data = { player = player, buff_seed = 1, is_local_unit = true, breed = { name = "human" }, toughness_template = toughness_template() }

    self:as(side, function ()
        if side.is_server then
            ext.buff_system = BuffExtension:new(context, unit, data, {})
            ext.buff_system:game_object_initialized(side.session, id)
            ext.toughness_system = ServerToughness:new(context, unit, data, {})
            ext.toughness_system:game_object_initialized(side.session, id)
        else
            ext.buff_system = BuffExtension:new(context, unit, data, side.session, id)
            ext.toughness_system = ClientToughness:new(context, unit, data, side.session, id)
        end

        ext.buff_system:extensions_ready({}, unit)

        for name in pairs(side.is_server and tiers or {}) do
            ext.buff_system:add_internally_controlled_buff(name, side.frame * DT)
        end
    end)

    return unit
end

--- Starts a mission. Options: `client` with the frames a message takes (`latency`) and whether a packet's
-- fields are read before its reports (`fields_first`), `old`, the talents, and the missing Toughness.
local function start(options)
    local W = dofile(here .. "/env.lua")(root)

    world = setmetatable({ W = W, old = options.old, fields_first = options.fields_first, latency = options.client and (options.latency or 3) or 0, step_number = 0, inputs = {}, packets = {}, destroyed = {}, dying = {}, game = {}, counted = {}, next_enemy = FIRST_ENEMY_ID }, World)
    rpcs = {}
    HEALTH_ALIVE = {}
    BLACKBOARDS = {}
    NetworkConstants = G.NetworkConstants
    Managers.stats = { record_private = function () end }
    Managers.event = { trigger = function () end }

    local shared = Managers.state

    world.server = new_side(true, shared)
    world.client = options.client and new_side(false, shared) or nil

    for _, side in pairs({ world.server, world.client }) do
        side.state.attack_report = AttackReports:new(side.is_server, { register_session_events = function () end })
        side.reports = side.state.attack_report
    end

    -- The machine the mod runs on.
    local own = world.client or world.server

    world.own = own
    world.zealot = world:add_player(world.server, ZEALOT_ID, "zealot", options.tiers, options.rules)
    world.ally = world:add_player(world.server, ALLY_ID, "ally", options.ally_tiers)
    world.server.coherency = { [world.zealot] = true, [world.ally] = true }
    world.unit = world.zealot

    if world.client then
        world.unit = world:add_player(world.client, ZEALOT_ID, "zealot (client)", options.tiers, options.rules)
        world:add_player(world.client, ALLY_ID, "ally (client)")
    end

    world:set_damage(options.damage or 0)

    Managers.state = own.state
    W.t = own.frame * DT
    W.player = {
        player_unit = world.unit,
        archetype_name = function () return "zealot" end,
        profile = function () return { talents = {} } end,
        account_id = function () return "acc_local" end,
        name = function () return "Me" end
    }

    local mod = W.mod
    local record_mod = mod._debug_truth.record_mod
    local set_context = mod._pulses_zealot.set_context

    mod._debug_truth.record_mod = function (source, wanted, overflowed)
        local entry = world.counted[source] or { events = 0, wanted = 0, overflowed = 0 }

        world.counted[source] = entry
        entry.events, entry.wanted, entry.overflowed = entry.events + 1, entry.wanted + wanted, entry.overflowed + overflowed

        return record_mod(source, wanted, overflowed)
    end

    if options.old then
        mod._pulses_zealot.set_context = function (...)
            set_context(...)
            mod._pulses_zealot.has_ally_target_talent = false
            mod._pulses_zealot.has_shooting_talent = false
        end
    end

    mod.on_game_state_changed("enter", "StateGameplay")
    world.hud = W.new_hud()
    world:run(60)
    world.game, world.counted = {}, {}

    return world
end

--- Sets the missing Toughness on every machine.
function World:set_damage(damage)
    self.zealot.ext.toughness_system._toughness_damage = damage

    for _, side in pairs({ self.server, self.client }) do
        side.session[ZEALOT_ID].toughness_damage = damage
    end
end

--- Notes what the game wanted to restore and what fitted, per unit, reason and the player it came from.
function World:record_game(unit, amount, recovered, reason)
    local key = unit.name .. "|" .. (reason or "<nil>") .. "|" .. (self.acting or unit).name
    local entry = self.game[key] or { calls = 0, wanted = 0, overflowed = 0 }

    self.game[key] = entry
    entry.calls, entry.wanted, entry.overflowed = entry.calls + 1, entry.wanted + amount, entry.overflowed + amount - recovered
end

--- What the server gave the Zealot under a reason, from the Zealot's own build or from `from`.
function World:given(reason, from)
    return self.game["zealot|" .. (reason or "<nil>") .. "|" .. (from or self.zealot).name] or { calls = 0, wanted = 0, overflowed = 0 }
end

function World:of(source)
    return self.counted[source] or { events = 0, wanted = 0, overflowed = 0 }
end

--- Does something in the next frame: on the server, or as input of the Zealot on every machine.
function World:on_server(fn) self:input(fn, true) end

function World:input(fn, server_only)
    local frame = self.own.frame + 1
    local list = self.inputs[frame] or {}

    self.inputs[frame] = list
    list[#list + 1] = { fn = fn, server_only = server_only }
end

function World:run_inputs(side)
    local list = self.inputs[side.frame] or {}

    for i = 1, #list do
        if side.is_server or not list[i].server_only then
            list[i].fn(side, side.spawner:unit(ZEALOT_ID), side.frame * DT)
        end
    end
end

--- Starts a Chorus of a unit on one machine, with the real action and its real settings.
function World:start_chorus(side, unit)
    local data = unit.ext.unit_data_system
    local action = ChorusAction:new({ player_unit = unit, unit_data_extension = data, is_server = side.is_server, ability_extension = unit.ext.ability_system, fx_extension = unit.ext.fx_system, locomotion_component = { position = 0 }, weapon_action_component = {} }, {}, CHORUS)

    action.trigger_anim_event = function () end
    action._consume_ability_usage_cost = function () return 0 end
    action._coherency_extension = unit.ext.coherency_system
    action:start(CHORUS, side.frame * DT, 1, { slot_name = "slot_combat_ability" })
    side.actions[#side.actions + 1] = { action = action, unit = unit, start_t = side.frame * DT }
end

--- Runs one fixed frame of a machine, in the game's order: buffs, actions, and what the script does.
function World:fixed_frame(side)
    side.frame = side.frame + 1

    local t = side.frame * DT

    for _, id in ipairs({ ZEALOT_ID, ALLY_ID }) do
        local unit = side.spawner:unit(id)

        self.acting = unit
        unit.ext.buff_system:fixed_update(unit, DT, t, side.frame)
    end

    for i = #side.actions, 1, -1 do
        local running = side.actions[i]

        self.acting = running.unit
        running.action:fixed_update(DT, t, t - running.start_t, side.frame)

        if running.start_t + CHORUS.total_time < t then
            running.action:finish("action_complete", nil, t, t - running.start_t, CHORUS)
            table.remove(side.actions, i)
        end
    end

    self.acting = nil
    self:run_inputs(side)
    side.reports:update(DT, t)
end

--- One frame of the server, up to sending: the restores, the reports, then the dying enemies, as in
-- `GameplayStateRun.update`.
function World:server_frame()
    self:as(self.server, function (side)
        self:fixed_frame(side)

        for _, unit in ipairs({ self.zealot, self.ally }) do
            unit.ext.toughness_system:update({}, DT, side.frame * DT)
        end

        for i = #self.dying, 1, -1 do
            self.dying[i]()
            self.dying[i] = nil
        end

        if self.client then
            local fields = {}

            for id, object in pairs(side.session) do
                fields[id] = table.shallow_copy(object)
            end

            self.packets[#self.packets + 1] = { step = self.step_number + self.latency, rpcs = rpcs, fields = fields, destroyed = self.destroyed, resource = self.zealot.ext.unit_data_system.components.talent_resource.current_resource }
        end

        rpcs, self.destroyed = {}, {}
    end)
end

--- Takes in what the server sent: a packet's reports and buffs, its fields, and then what was destroyed.
function World:receive(packet)
    local client = self.client

    local function fields()
        for id, object in pairs(packet.fields) do
            for field, value in pairs(object) do
                client.session[id][field] = value
            end
        end

        self.unit.ext.unit_data_system.components.talent_resource.current_resource = packet.resource
    end

    if self.fields_first then fields() end

    for i = 1, #packet.rpcs do
        local rpc = packet.rpcs[i]
        local target = rpc.target == "buff" and self.unit.ext.buff_system or client.reports

        target[rpc.name](target, unpack(rpc, 1, rpc.n))
    end

    if not self.fields_first then fields() end

    for i = 1, #packet.destroyed do
        client.spawner:destroy_game_object_unit(packet.destroyed[i])
        client.session[packet.destroyed[i]] = nil
    end
end

--- Runs frames. The client runs a frame before the server gets to the same one.
function World:run(frames)
    for _ = 1, frames do
        self.step_number = self.step_number + 1

        if self.step_number > self.latency then
            self:server_frame()
        end

        if self.client then
            self:as(self.client, function (side)
                while self.packets[1] and self.packets[1].step <= self.step_number do
                    self:receive(table.remove(self.packets, 1))
                end

                self:fixed_frame(side)
            end)
        end

        self.W.t = self.own.frame * DT
        self.hud:update(DT, self.W.t)
    end
end

function World:seconds(seconds) self:run(math.floor(seconds / DT + 0.5)) end

--- Adds an enemy to every machine and sets its target with the game's own function.
function World:add_enemy(target)
    local id = self.next_enemy
    local enemy = { id = id }

    self.next_enemy = id + 1

    for _, side in pairs({ self.server, self.client }) do
        local unit = { name = "enemy", ext = {} }

        unit.ext.unit_data_system = { breed = function () return { name = "renegade_melee", breed_type = "minion", tags = {} } end, is_owned_by_death_manager = function () return enemy.dead or false end }
        side.spawner:_add_network_unit(unit, id, false)
        side.session[id] = { target_unit_id = G.NetworkConstants.invalid_game_object_id }
        ALIVE[unit] = true

        if side.is_server then
            enemy.unit = unit
            enemy.perception = setmetatable({ _unit = unit, _perception_component = {}, _game_session = side.session, _game_object_id = id, _behavior_extension = { prioritize_staggered_update = function () end } }, { __index = EnemyPerception })
        end
    end

    self:as(self.server, function () enemy.perception:_set_target_unit(target) end)
    self:run(2 * self.latency + 1)

    return enemy
end

--- Kills an enemy on the server, in the order of `attack.lua`: the target is read from the blackboard
-- (242-247), the kill event is queued (392), the melee restore given (1030) and the report added (396).
-- `quick` takes the enemy away in the same frame, as an instant ragdoll does.
function World:kill(enemy, attacker, attack_type, quick)
    self:on_server(function (side)
        local buffs = attacker.ext.buff_system
        local params = buffs:request_proc_event_param_table()

        params.attacked_unit, params.attacked_unit_target_unit = enemy.unit, enemy.perception._perception_component.target_unit
        params.attack_type, params.attack_result = attack_type, "died"
        buffs:add_proc_event("on_kill", params)

        if attack_type == "melee" then
            GameToughness.replenish(attacker, "melee_kill")
        end

        side.reports:add_attack_result(PROFILE, enemy.unit, attacker, 0, 0, false, 10, "died", attack_type, "full", false)

        if quick then
            self.dying[#self.dying + 1] = function ()
                enemy.dead = true
                side.spawner:make_network_unit_local_unit(enemy.unit)
            end
        end
    end)
end

--- Lets enemies die near the Zealot, each a stack of Fanatic Rage.
function World:enemies_die(count)
    self:on_server(function ()
        local buffs = self.zealot.ext.buff_system

        for _ = 1, count do
            local params = buffs:request_proc_event_param_table()

            params.position, params.side_name = box(0), "villains"
            buffs:add_proc_event("on_minion_death", params)
        end
    end)
end

--- Gives the Zealot a buff from outside on the server.
function World:give(name)
    self:on_server(function (side) self.zealot.ext.buff_system:add_internally_controlled_buff(name, side.frame * DT) end)
    self:run(2 * self.latency + 2)
end

local CLIENT_AND_HOST = {
    { name = "host" },
    { name = "client", client = true }
}

local function options(mode, more)
    more.client = mode.client

    return more
end

--- Checks that the mod found what the game wanted and wasted.
local function compare(name, w, source, reason, wanted_tolerance, overflow_tolerance)
    local game_side, mod_side = w:given(reason), w:of(source)

    near(name .. ": wanted", mod_side.wanted, game_side.wanted, wanted_tolerance)
    near(name .. ": overflowed", mod_side.overflowed, game_side.overflowed, overflow_tolerance or wanted_tolerance)
end

-- ---------------------------------------------------------------------------- Chorus of Spiritual Fortitude
local CHORUS_REASON = "zealot_channel"

local function sing(w, unit)
    w:input(function (side, own)
        if not unit then
            w:start_chorus(side, own)
        elseif side.is_server then
            w:start_chorus(side, unit)
        end
    end)
end

for _, mode in ipairs(CLIENT_AND_HOST) do
    -- A client prices the frames after a tick with the maximum it still sees, a round trip late.
    local slack = mode.client and 3 or 1e-6
    local w = start(options(mode, {}))

    sing(w)
    w:seconds(5)

    local prayer = zealot_3_settings.bolstering_prayer
    local given = w:given(CHORUS_REASON)

    -- Five ticks, each on 15 more maximum Toughness than the one before.
    check(mode.name .. " Chorus: the game gave five ticks and the rest", given.wanted > prayer.toughness_percentage * (100 + 115 + 130 + 145 + 160) + 100 and given.overflowed == given.wanted, given.wanted)
    compare(mode.name .. " Chorus at full", w, CHORUS_REASON, CHORUS_REASON, slack)
    near(mode.name .. " Chorus at full: as many restores as the game", w:of(CHORUS_REASON).events, given.calls, 0)
    near(mode.name .. " Chorus at full: in the statistics", w.W.mod._stats.overflowed, given.overflowed, slack)

    w = start(options(mode, { damage = 90 }))
    sing(w)
    w:seconds(5)
    given = w:given(CHORUS_REASON)
    check(mode.name .. " Chorus below full: some of it fitted", given.overflowed > 50 and given.overflowed < given.wanted - 85, given.overflowed)
    compare(mode.name .. " Chorus below full", w, CHORUS_REASON, CHORUS_REASON, slack, mode.client and 6 or 1e-6)

    -- The prayer of another Zealot in Coherency restores under the same reason.
    w = start(options(mode, {}))
    sing(w, w.ally)
    w:seconds(5)
    check(mode.name .. " another Zealot's Chorus reached the player", w:given(CHORUS_REASON, w.ally).wanted > 200)
    near(mode.name .. " another Zealot's Chorus is not counted", w:of(CHORUS_REASON).events, 0, 0)

    w = start(options(mode, {}))
    sing(w)
    w:run(20)
    sing(w, w.ally)
    w:seconds(5)
    check(mode.name .. " both sing: the player got both", w:given(CHORUS_REASON).calls > 180 and w:given(CHORUS_REASON, w.ally).calls > 180)
    compare(mode.name .. " both sing: only the own one is counted", w, CHORUS_REASON, CHORUS_REASON, mode.client and 6 or 1e-6)

    w = start(options(mode, {}))
    w:give("test_replenish_bonus")
    sing(w)
    w:seconds(5)
    check(mode.name .. " Chorus with a modifier and a multiplier: the game applied them", w.zealot.ext.buff_system:stat_buffs().toughness_replenish_modifier == 1.5)
    compare(mode.name .. " Chorus with a modifier and a multiplier", w, CHORUS_REASON, CHORUS_REASON, slack)

    w = start(options(mode, {}))
    w:give("test_only_abilities")
    sing(w)
    w:seconds(5)
    check(mode.name .. " Chorus in fire: the game restored", w:given(CHORUS_REASON).wanted > 200)
    compare(mode.name .. " Chorus in fire", w, CHORUS_REASON, CHORUS_REASON, slack)

    w = start(options(mode, {}))
    w:give("test_no_replenish")
    sing(w)
    w:seconds(5)
    near(mode.name .. " Chorus while nothing restores: the game refused", w:given(CHORUS_REASON).calls, 0, 0)
    near(mode.name .. " Chorus while nothing restores: not counted", w:of(CHORUS_REASON).events, 0, 0)

    w = start(options(mode, { old = true }))
    sing(w)
    w:seconds(5)
    check(mode.name .. " Chorus: the old mod missed all of it", w:given(CHORUS_REASON).overflowed > 200 and w:of(CHORUS_REASON).events == 0)

    -- The comparison with the game sets the two side by side.
    if not mode.client then
        w = start(options(mode, {}))
        sing(w)
        w:seconds(5)
        w.W.infos = {}
        w.W.mod._debug_truth.report()

        local line = ""

        for i = 1, #w.W.infos do
            if w.W.infos[i]:find("truth reason=zealot_channel ", 1, true) then line = w.W.infos[i] end
        end

        local wanted, mod_wanted = line:match("wanted=([%d.]+).*mod events=%d+ wanted=([%d.]+)")

        check("the comparison line has both sides of Chorus", wanted ~= nil and wanted == mod_wanted, line)
    end
end

do -- a correction makes the client run its last frames again, action included
    local w = start({ client = true })

    sing(w)
    w:run(30)

    local before = w:of(CHORUS_REASON).events
    local running = w.client.actions[1]
    local data = w.unit.ext.unit_data_system

    w:as(w.client, function (side)
        data.is_resimulating = true

        for frame = side.frame - 10, side.frame do
            running.action:fixed_update(DT, frame * DT, frame * DT - running.start_t, frame)
        end

        data.is_resimulating = false
    end)
    near("Chorus: frames that run again are not counted again", w:of(CHORUS_REASON).events, before, 0)
    w:seconds(5)
    compare("Chorus after a correction", w, CHORUS_REASON, CHORUS_REASON, 3)
end

do -- an error in the counting must not stop the ability
    local w = start({})
    local take = w.W.mod._headroom.take

    w.W.mod._headroom.take = function () error("boom") end
    sing(w)
    w:seconds(5)
    w.W.mod._headroom.take = take
    check("Chorus: an error in the counting does not stop it", w:given(CHORUS_REASON).calls > 180)
end

-- ---------------------------------------------------------------------------- The Voice of Terra
local TERRA = "zealot_toughness_while_shooting"
local TERRA_TIERS = { [TERRA] = 1 }
--- What one sample of the bar stands for, which is how exact the rate can be.
local TERRA_SAMPLE = 0.25 * 100 * zealot_settings[TERRA].toughness

local function shoot(w, seconds)
    w:input(function (_, unit) unit.ext.unit_data_system.components.shooting_status.shooting = true end)
    w:seconds(seconds)
    w:input(function (_, unit, t)
        local status = unit.ext.unit_data_system.components.shooting_status

        status.shooting, status.shooting_end_time = false, t
    end)
    w:seconds(2)
end

for _, mode in ipairs(CLIENT_AND_HOST) do
    local w = start(options(mode, { tiers = TERRA_TIERS }))

    shoot(w, 5)
    near(mode.name .. " The Voice of Terra: the game restored for 5.5 s", w:given(nil).wanted, 55, 0.5)
    compare(mode.name .. " The Voice of Terra at full", w, "continuous_model", nil, TERRA_SAMPLE)

    -- A knife is no shot of the weapon in hand and never sets `shooting`, but it does set the end time.
    w = start(options(mode, { tiers = TERRA_TIERS }))

    for _ = 1, 4 do
        w:input(function (_, unit, t)
            local components = unit.ext.unit_data_system.components

            components.inventory.wielded_slot = "slot_primary"
            components.shooting_status.shooting_end_time = t
        end)
        w:seconds(1)
    end

    near(mode.name .. " thrown knives: the game restored half a second each", w:given(nil).wanted, 20, 1)
    compare(mode.name .. " thrown knives", w, "continuous_model", nil, 2 * TERRA_SAMPLE)

    w = start(options(mode, { tiers = TERRA_TIERS, damage = 95 }))
    shoot(w, 3)
    check(mode.name .. " The Voice of Terra below full: the bar shows it", w:given(nil).wanted > 30 and w:given(nil).overflowed < 1e-6)
    near(mode.name .. " The Voice of Terra below full: nothing counted beside the bar", w:of("continuous_model").events, 0, 0)

    w = start(options(mode, { tiers = TERRA_TIERS }))
    w:give("test_only_abilities")
    shoot(w, 3)
    near(mode.name .. " The Voice of Terra in fire: the game refused", w:given(nil).calls, 0, 0)
    near(mode.name .. " The Voice of Terra in fire: not counted", w:of("continuous_model").events, 0, 0)

    w = start(options(mode, { tiers = TERRA_TIERS }))
    w:give("test_replenish_bonus")
    shoot(w, 5)
    compare(mode.name .. " The Voice of Terra with a modifier and a multiplier", w, "continuous_model", nil, TERRA_SAMPLE)

    w = start(options(mode, {}))
    shoot(w, 3)
    near(mode.name .. " shooting without the talent", w:of("continuous_model").events, 0, 0)

    -- Both sources without a reason at once: their rates add up.
    w = start(options(mode, { tiers = TERRA_TIERS }))
    w:give("zealot_elite_kills_empowers_effect")
    shoot(w, 3)
    check(mode.name .. " The Voice of Terra and Prime Target: the game gave both", w:given(nil).wanted > 35 + 10, w:given(nil).wanted)
    compare(mode.name .. " The Voice of Terra and Prime Target", w, "continuous_model", nil, 2 * TERRA_SAMPLE)

    w = start(options(mode, { tiers = TERRA_TIERS, old = true }))
    shoot(w, 3)
    check(mode.name .. " The Voice of Terra: the old mod missed all of it", w:given(nil).overflowed > 30 and w:of("continuous_model").events == 0)
end

-- ---------------------------------------------------------------------------- Stalwart
local RAGE_TIERS = { zealot_fanatic_rage = 1 }
local STALWART = { zealot_fanatic_rage_toughness = true }
local BURST = 100 * zealot_3_settings.passive_1.toughness_on_max_stacks

for _, mode in ipairs(CLIENT_AND_HOST) do
    -- The regeneration at maximum stacks runs on the client when it learns of the stacks, so it differs a little.
    local slack = mode.client and 0.5 or 1e-6
    local w = start(options(mode, { tiers = RAGE_TIERS, rules = STALWART }))

    w:enemies_die(25)
    w:seconds(1)
    check(mode.name .. " Stalwart: the game gave one burst", w:given("fanatic_rage").wanted > BURST and w:given("fanatic_rage").wanted < BURST + 3, w:given("fanatic_rage").wanted)
    compare(mode.name .. " Stalwart at full", w, "fanatic_rage", "fanatic_rage", slack)

    -- Kills at maximum only renew the buff. A lull ends it, and the next maximum gives another burst.
    for _ = 1, 3 do
        w:enemies_die(2)
        w:seconds(1)
    end

    check(mode.name .. " Stalwart: renewing gave no burst", w:given("fanatic_rage").wanted < BURST + 9, w:given("fanatic_rage").wanted)
    compare(mode.name .. " Stalwart renewed", w, "fanatic_rage", "fanatic_rage", slack)
    w:seconds(9)
    w:enemies_die(25)
    w:seconds(1)
    check(mode.name .. " Stalwart: a second burst after a lull", w:given("fanatic_rage").wanted > 2 * BURST, w:given("fanatic_rage").wanted)
    compare(mode.name .. " Stalwart after a lull", w, "fanatic_rage", "fanatic_rage", 2 * slack)

    w = start(options(mode, { tiers = RAGE_TIERS, rules = STALWART, damage = 20 }))
    w:enemies_die(25)
    w:seconds(1)
    check(mode.name .. " Stalwart below full: some of it fitted", w:given("fanatic_rage").overflowed > BURST - 20 and w:given("fanatic_rage").overflowed < w:given("fanatic_rage").wanted - 15)
    compare(mode.name .. " Stalwart below full", w, "fanatic_rage", "fanatic_rage", slack)

    w = start(options(mode, { tiers = RAGE_TIERS, rules = STALWART }))
    w:give("test_only_abilities")
    w:enemies_die(25)
    w:seconds(1)
    near(mode.name .. " Stalwart in fire: the game refused", w:given("fanatic_rage").calls, 0, 0)
    near(mode.name .. " Stalwart in fire: not counted", w:of("fanatic_rage").events, 0, 0)

    w = start(options(mode, { tiers = RAGE_TIERS }))
    w:enemies_die(25)
    w:seconds(1)
    check(mode.name .. " Fanatic Rage without Stalwart: the buff came", w.unit.ext.buff_system:current_stacks("zealot_fanatic_rage_buff") > 0)
    near(mode.name .. " Fanatic Rage without Stalwart: not counted", w:of("fanatic_rage").events, 0, 0)

    w = start(options(mode, { tiers = RAGE_TIERS, rules = STALWART, old = true }))
    w:enemies_die(25)
    w:seconds(1)
    near(mode.name .. " Stalwart: what the old mod missed", w:given("fanatic_rage").wanted - w:of("fanatic_rage").wanted, mode.client and BURST or 0, slack)
end

-- ---------------------------------------------------------------------------- Got Your Back
local BACK = "zealot_melee_kills_restore_toughness_to_target"
local BACK_TIERS = { [BACK] = 1 }
local BACK_AMOUNT = 100 * zealot_settings[BACK].self_toughness

for _, mode in ipairs(CLIENT_AND_HOST) do
    for _, fields_first in ipairs({ false, true }) do
        local name = mode.name .. (fields_first and " (fields before reports)" or "")
        local w = start(options(mode, { tiers = BACK_TIERS, ally_tiers = BACK_TIERS, fields_first = fields_first }))

        w:kill(w:add_enemy(w.ally), w.zealot, "melee")
        w:seconds(1)
        near(name .. " Got Your Back: the game gave the own part", w:given(BACK).wanted, BACK_AMOUNT)
        compare(name .. " Got Your Back at full", w, BACK, BACK, 1e-6)
        compare(name .. " the melee kill beside it", w, "melee_kill", "melee_kill", 1e-6)

        -- An instant ragdoll takes the enemy away in the frame of the kill.
        w:kill(w:add_enemy(w.ally), w.zealot, "melee", true)
        w:seconds(1)
        near(name .. " an enemy gone at once: the game gave it again", w:given(BACK).calls, 2, 0)
        compare(name .. " an enemy gone at once", w, BACK, BACK, 1e-6)

        -- An enemy that changes its mind before it dies counts as it was at the end.
        local turned = w:add_enemy(w.zealot)

        w:on_server(function () turned.perception:_set_target_unit(w.ally) end)
        w:run(8)
        w:kill(turned, w.zealot, "melee")
        w:seconds(1)
        near(name .. " an enemy that turned to the ally: the game gave it", w:given(BACK).calls, 3, 0)
        compare(name .. " an enemy that turned to the ally", w, BACK, BACK, 1e-6)

        -- None of these restores the Zealot's own part.
        w:kill(w:add_enemy(w.zealot), w.zealot, "melee")
        w:kill(w:add_enemy(nil), w.zealot, "melee")
        w:kill(w:add_enemy(w.ally), w.zealot, "ranged")
        w:seconds(1)
        near(name .. " enemies after the player or nobody, and a shot: the game gave nothing", w:given(BACK).calls, 3, 0)
        near(name .. " enemies after the player or nobody, and a shot: not counted", w:of(BACK).events, 3, 0)

        -- Another Zealot with the talent saves the player: 7.5 % under the same reason, not from this build.
        w:kill(w:add_enemy(w.zealot), w.ally, "melee")
        w:seconds(1)
        near(name .. " another Zealot's Got Your Back reached the player", w:given(BACK, w.ally).wanted, 100 * zealot_settings[BACK].toughness)
        near(name .. " another Zealot's Got Your Back is not counted", w:of(BACK).events, 3, 0)
    end

    -- 7 missing: the melee kill fills 5 and the talent 2 of its 5.
    local w = start(options(mode, { tiers = BACK_TIERS, damage = 7 }))

    w:kill(w:add_enemy(w.ally), w.zealot, "melee")
    w:seconds(1)
    near(mode.name .. " Got Your Back below full: the game wasted 3", w:given(BACK).overflowed, 3)
    near(mode.name .. " Got Your Back below full: with the melee kill 3 too much", w:of(BACK).overflowed + w:of("melee_kill").overflowed, 3)

    w = start(options(mode, { tiers = BACK_TIERS }))
    w:give("test_only_abilities")
    w:kill(w:add_enemy(w.ally), w.zealot, "melee")
    w:seconds(1)
    near(mode.name .. " Got Your Back in fire: the game refused", w:given(BACK).calls, 0, 0)
    near(mode.name .. " Got Your Back in fire: not counted", w:of(BACK).events, 0, 0)

    w = start(options(mode, { tiers = BACK_TIERS }))
    w:give("test_replenish_bonus")
    w:kill(w:add_enemy(w.ally), w.zealot, "melee")
    w:seconds(1)
    compare(mode.name .. " Got Your Back with a modifier and a multiplier", w, BACK, BACK, 1e-6)

    w = start(options(mode, {}))
    w:kill(w:add_enemy(w.ally), w.zealot, "melee")
    w:seconds(1)
    near(mode.name .. " a kill for an ally without the talent", w:of(BACK).events, 0, 0)

    w = start(options(mode, { tiers = BACK_TIERS, old = true }))
    w:kill(w:add_enemy(w.ally), w.zealot, "melee")
    w:seconds(1)
    check(mode.name .. " Got Your Back: the old mod missed it", w:given(BACK).overflowed > 0 and w:of(BACK).events == 0)
end

do -- a full send queue delays the report until the enemy is gone: it arrives without the enemy
    local w = start({ client = true, tiers = BACK_TIERS })
    local enemy = w:add_enemy(w.ally)

    w.send_queue_full = true
    w:kill(enemy, w.zealot, "melee", true)
    w:run(10)
    w.send_queue_full = false
    w:seconds(1)
    near("a late report without its enemy: the melee kill counts", w:of("melee_kill").events, 1, 0)
    near("a late report without its enemy: Got Your Back is left out", w:of(BACK).events, 0, 0)
    check("a late report without its enemy: no error", #w.W.warnings == 0, table.concat(w.W.warnings, "; "))
end

check("no hook of the mod failed or was dropped", #world.W.warnings == 0, table.concat(world.W.warnings, "; "))

finish()
