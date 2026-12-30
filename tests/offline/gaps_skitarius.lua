-- Checks Data Sensor Protocol and Flensing Protocols against the game's own code: the buffs with their cooldown,
-- the damage events, the kill reports, the dying enemies and both machines' health and Toughness, all loaded
-- from the decompiled source. A server world plays the fight. The mod runs either on it (hosting) or on a
-- client world that gets only what the server sends. What the mod counted for each talent is compared with
-- what the game asked for. Usage: luajit gaps_skitarius.lua <root>
-- Needs the game source beside the repository, or its path in DARKTIDE_SOURCE.
local here = arg[0]:match("^(.*)[/\\]") or "."
local F = dofile(here .. "/fakes.lua")
local root = arg[1]
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end
local function near(a, b, tolerance) return math.abs(a - b) <= (tolerance or 1e-6) end

local SOURCE_DIR
for _, dir in ipairs({ os.getenv("DARKTIDE_SOURCE") or false, root .. "/" .. (os.getenv("DARKTIDE_SOURCE") or "../Darktide-Source-Code") }) do
    local file = dir and io.open(dir .. "/scripts/utilities/attack/damage.lua", "rb")
    if file then file:close() SOURCE_DIR = dir break end
end
if not SOURCE_DIR then
    print("skipped: no game source (set DARKTIDE_SOURCE)")
    print("passed=0 failed=0")
    os.exit(0)
end

-- ----------------------------------------------------------------------------
-- The game's code
-- ----------------------------------------------------------------------------

local STEP = 1 / 50 -- one frame, which holds one fixed step
local SENSOR = "cryptic_ally_coherency_defenses_toughness"
local DISSECTOR = "cryptic_dissector"

--- Stands in for everything of the game these talents do not need: any field and any call gives it again.
local Any = {}
setmetatable(Any, { __index = function() return Any end, __newindex = function() end, __call = function() return Any end,
    __unm = function() return 0 end, __add = function() return 0 end, __sub = function() return 0 end, __mul = function() return 0 end, __div = function() return 0 end })

--- The game's files that run for real. Every other `require` gives `Any`.
local REAL = {}
for path in ([[
    settings/buff/buff_settings settings/damage/attack_settings settings/damage/damage_settings settings/breed/breed_settings
    settings/ability/special_rules_settings settings/talent/talent_settings_cryptic settings/toughness/toughness_settings
    settings/buff/helper_functions/check_proc_functions settings/buff/archetype_buff_templates/cryptic_buff_templates
    settings/damage/damage_profiles/archetypes/cryptic_damage_profile_templates settings/health/health_settings
    utilities/attack/damage utilities/attack/player_unit_status utilities/breed utilities/health utilities/fixed_frame utilities/minion_death
    extension_systems/buff/utility/buff_args extension_systems/buff/buff_extension_base extension_systems/buff/player_unit_buff_extension
    extension_systems/buff/buffs/buff extension_systems/buff/buffs/proc_buff extension_systems/buff/buffs/server_only_proc_buff
    extension_systems/buff/buffs/stepped_stat_buff extension_systems/health/health_extension_base
    extension_systems/health/player_unit_health_extension extension_systems/health/player_husk_health_extension
    extension_systems/toughness/player_unit_toughness_extension extension_systems/toughness/player_husk_toughness_extension
    managers/attack_report/attack_report_manager managers/minion/minion_death_manager foundation/utilities/table
]]):gmatch("%S+") do REAL["scripts/" .. path] = true end

local function copy(t) local c = {} for k, v in pairs(t) do c[k] = v end return c end

local GAME_MATH = setmetatable({
    clamp = function(v, a, b) return math.max(a, math.min(b, v)) end,
    clamp01 = function(v) return math.max(0, math.min(1, v)) end,
    round = function(v) return math.floor(v + 0.5) end,
    degrees_to_radians = math.rad
}, { __index = math })
local NAMES = setmetatable({}, { __index = function(_, name) return name end }) -- the network's name lookups
local DIED = { died = true }

local function direction(x, y, z) return { x = x, y = y, z = z } end
local function box(value)
    return { value = value, store = function(self, v) self.value = v end, unbox = function(self) return self.value end }
end

--- Loads the game's files with the globals of one machine.
local function load_game(globals)
    local env, loaded, classes = {}, {}, {}
    env._G = env
    env.table = setmetatable({ clear = function(t) for k in pairs(t) do t[k] = nil end end }, { __index = table })
    env.math = GAME_MATH
    env.Script = { new_array = function() return {} end, new_map = function() return {} end, new_table = function() return {} end, callstack = function() return "" end }
    env.Log = { debug = function() end, info = function() end, warning = function() end, error = function(...) error(string.format(select(2, ...))) end }
    env.Vector3 = setmetatable({}, { __call = function(_, x, y, z) return direction(x, y, z) end, __index = Any })
    env.Vector3Box = box
    env.NetworkLookup = setmetatable({}, { __index = function() return NAMES end })
    env.NetworkConstants = { health_small = { max = 1000 }, toughness = { min = 0, max = 2047 } }
    env.Network = { type_info = function() return { max_size = 32 } end }
    env.GameParameters, env.DEDICATED_SERVER, env.Unit = {}, false, Any
    env.settings = function(_, t) return t end
    env.ferror = function(...) error(string.format(...)) end
    env.class = function(name, super)
        local new = classes[name] or { __class_name = name, super = classes[super] }
        classes[name] = new
        new.new = function(_, ...) local object = setmetatable({}, { __index = new }) object:init(...) return object end
        return setmetatable(new, { __index = classes[super] })
    end
    for name, value in pairs(globals) do env[name] = value end
    setmetatable(env, { __index = function(_, name) local value = _G[name] if value == nil then return Any end return value end })

    env.require = function(path)
        if loaded[path] == nil then
            assert(path:sub(1, 8) == "scripts/", path)
            if REAL[path] then
                local file = assert(io.open(SOURCE_DIR .. "/" .. path .. ".lua", "rb"), path)
                local text = file:read("*a"):gsub("^\239\187\191", "")
                file:close()
                loaded[path] = setfenv(assert(loadstring(text, "@" .. path .. ".lua")), env)() or true
            else
                loaded[path] = Any
            end
        end
        return loaded[path]
    end
    env.require("scripts/foundation/utilities/table")
    loaded["scripts/settings/talent/talent_settings"] = env.require("scripts/settings/talent/talent_settings_cryptic")
    loaded["scripts/settings/player_character/player_character_constants"] = { max_component_buffs = 0, buff_component_key_lookup = {}, critical_health = {} }
    loaded["scripts/foundation/utilities/portable_random"] = { new = function() return { seed = function() return 1 end, next_random = function() return 0 end } end }
    loaded["scripts/ui/hud/elements/player_health/hud_element_player_health_settings"] = { critical_health_threshold = 0 }
    loaded["scripts/settings/damage/damage_profile_templates"] = globals.damage_profiles
    loaded["scripts/utilities/toughness/toughness"] = globals.toughness
    loaded["scripts/extension_systems/blackboard/utilities/blackboard"] = {
        write_component = function(blackboard, name) return blackboard[name] end,
        has_component = function(blackboard, name) return blackboard[name] ~= nil end
    }
    local templates = env.require("scripts/settings/buff/archetype_buff_templates/cryptic_buff_templates")
    for name, template in env.upairs(templates) do template.name = name end
    loaded["scripts/settings/buff/buff_templates"] = templates
    local path = "scripts/extension_systems/buff/buffs/"
    loaded["scripts/settings/buff/buff_classes"] = { buff = env.require(path .. "buff"), proc_buff = env.require(path .. "proc_buff"),
        server_only_proc_buff = env.require(path .. "server_only_proc_buff"), stepped_stat_buff = env.require(path .. "stepped_stat_buff") }
    return env.require, env.Managers.state
end

local ELITE = { name = "renegade_executor", breed_type = "minion", tags = { minion = true, elite = true }, hit_zones = {}, challenge_rating = 1 }
local SPECIAL = { name = "renegade_sniper", breed_type = "minion", tags = { minion = true, special = true }, hit_zones = {}, challenge_rating = 1 }
local TRASH = { name = "renegade_rifleman", breed_type = "minion", tags = { minion = true }, hit_zones = {}, challenge_rating = 1 }
local HUMAN = { name = "human", breed_type = "player", tags = {} }
local SKULL_SHOT, SKULL_FLAMES = "default_companion_servo_skull_lasgun_killshot", "companion_servo_skull_flamer"

-- ----------------------------------------------------------------------------
-- The two machines
-- ----------------------------------------------------------------------------

--- A mission. `o.host`: the mod runs on the server. `o.rpc_delay` and `o.field_delay`: how many frames the
-- server's messages and its values take to a client, so either can come first. `o.missing`: missing Toughness
-- at the start. `o.tiers`: talents the mod sees. `o.second_sensor`: an ally is a Skitarius with the talent too.
local function mission(o)
    o = o or {}
    local W = dofile(here .. "/env.lua")(root)
    local A = { W = W, mod = W.mod, frame_number = 0, fixed_steps = 1, server_behaviour = {}, game = { [SENSOR] = {}, [DISSECTOR] = {} }, lowest_buffer = 100000 }
    local rpc_delay, field_delay = o.rpc_delay or 1, o.field_delay or 1
    W.t = 100
    if W.mod._debug_truth then
        local record_mod = W.mod._debug_truth.record_mod
        A.mod_counts = {}
        W.mod._debug_truth.record_mod = function(source, wanted, excess)
            A.mod_counts[#A.mod_counts + 1] = { source = source, wanted = wanted, excess = excess, t = W.t }
            return record_mod(source, wanted, excess)
        end
    end

    -- ------------------------------------------------ the network
    local server_fields, client_fields, packets, outgoing = {}, {}, {}, {}
    local units_by_id = {}
    local server_session = { is_server = function() return true end, fixed_time_step = STEP, currently_lowest_reliable_send_buffer_size = function() return A.lowest_buffer end }
    local function send(name, ...)
        local rpc = { name = name, n = select("#", ...), ... }
        for i = 1, rpc.n do if type(rpc[i]) == "table" then rpc[i] = copy(rpc[i]) end end -- the game reuses its tables
        outgoing[#outgoing + 1] = rpc
    end
    function server_session:send_rpc_clients(name, ...) send(name, ...) end
    local function rounded(v) return direction(math.floor(v.x * 128 + 0.5) / 128, math.floor(v.y * 128 + 0.5) / 128, math.floor(v.z * 128 + 0.5) / 128) end

    local HEALTH = {}
    local function managers(session, unit_spawner)
        local systems = { side_system = A.side_system }
        return {
            time = Managers.time, stats = Any, event = Any, telemetry_events = Any, player = Any,
            state = setmetatable({
                game_session = session, unit_spawner = unit_spawner,
                extension = setmetatable({ system = function(_, name) return systems[name] or Any end, latest_fixed_t = function() return W.t end, latest_fixed_frame = function() return A.frame_number end }, { __index = Any }),
                player_unit_spawn = { owner = function() return nil end },
                pacing = { tension = function() return 1000 end, is_auric = function() return false end, add_damage_tension = function() end, remove_aggroed_minion = function() end },
                game_mode = { game_mode_name = function() return "coop_complete_objective" end }
            }, { __index = Any })
        }
    end
    local damage_profiles = {
        [SKULL_SHOT] = { name = SKULL_SHOT }, [SKULL_FLAMES] = { name = SKULL_FLAMES }, lasgun = { name = "lasgun" }, burning = { name = "burning" }, minion_melee = { name = "minion_melee" }
    }
    local side = { valid_player_units = {}, name = function() return "heroes" end }
    local enemy_side = { valid_enemy_player_units = {}, name = function() return "villains" end }
    A.side_system = { is_ally = function() return false end, is_enemy = function() return true end, side_by_unit = setmetatable({}, { __index = function(_, unit) return unit.enemy and enemy_side or side end }) }

    -- ------------------------------------------------ the server
    local server_units = { game_object_id = function(_, unit) return unit and unit.id end, unit = function(_, id) return units_by_id[id] end }
    function server_units:game_object_id_or_level_index(unit) return false, unit.id end
    local in_restore
    local ServerToughness = {
        replenish_percentage = function(unit, fraction, ignore_stat_buffs, reason)
            local result
            local function restore() result = unit.ext.toughness_system:recover_percentage_toughness(fraction, ignore_stat_buffs, reason) end
            -- The mod's hook runs its own part first and then the game's function, a stub in this harness.
            if A.mod_runs_on == "server" then W.Toughness.replenish_percentage(unit, fraction, ignore_stat_buffs, reason) end
            restore()
            return result
        end,
        replenish_flat = function() return 0 end,
        current_toughness_percent = function(unit) return unit.ext.toughness_system:current_toughness_percent() end
    }
    local server, server_state = load_game({
        Managers = managers(server_session, server_units), HEALTH_ALIVE = HEALTH, ALIVE = HEALTH, POSITION_LOOKUP = {}, BLACKBOARDS = setmetatable({}, { __index = function(_, unit) return unit.blackboard end }),
        damage_profiles = damage_profiles, toughness = ServerToughness,
        GameSession = { set_game_object_field = function(_, id, name, value) server_fields[id] = server_fields[id] or {} server_fields[id][name] = value end },
        RPC = setmetatable({}, { __index = function(_, name) return function(_, id, ...) send(name, id, ...) end end })
    })
    -- The profile of the Skitarius' own corruption, with the flag that keeps it from activating anything.
    damage_profiles.corruption = server("scripts/settings/damage/damage_profiles/archetypes/cryptic_damage_profile_templates").base_templates.cryptic_corruption_resistance_doom_tick
    damage_profiles.corruption.name = "corruption"
    local Damage = server("scripts/utilities/attack/damage")
    local MinionDeath = server("scripts/utilities/minion_death")
    local proc_events = server("scripts/settings/buff/buff_settings").proc_events

    -- ------------------------------------------------ the client
    local client_units = { unit = function(_, id) return units_by_id["client " .. tostring(id)] end }
    local client, client_state = load_game({
        Managers = managers({ is_server = function() return false end, fixed_time_step = STEP }, client_units), HEALTH_ALIVE = HEALTH, ALIVE = HEALTH, POSITION_LOOKUP = {}, BLACKBOARDS = {},
        damage_profiles = damage_profiles, toughness = Any,
        GameSession = { game_object_field = function(_, id, name) return client_fields[id][name] end },
        RPC = Any
    })
    A.mod_runs_on = o.host and "server" or "client"

    --- Lets the mod's hook see a method of the game's class, on the machine that runs the mod.
    local function hooked(machine, class, name, method)
        if machine ~= A.mod_runs_on then return end
        local original = class[method]
        class[method] = function(self, ...)
            local result = original(self, ...)
            local hook = CLASS[name][method]
            if hook then hook(self, ...) end
            return result
        end
    end

    local events = { register_session_events = function() end, register_session_unit_events = function() end }
    local Server = { buffs = server("scripts/extension_systems/buff/player_unit_buff_extension"), health = server("scripts/extension_systems/health/player_unit_health_extension"),
        toughness = server("scripts/extension_systems/toughness/player_unit_toughness_extension"), reports = server("scripts/managers/attack_report/attack_report_manager"), deaths = server("scripts/managers/minion/minion_death_manager") }
    local Client = { buffs = client("scripts/extension_systems/buff/player_unit_buff_extension"), health = client("scripts/extension_systems/health/player_husk_health_extension"),
        toughness = client("scripts/extension_systems/toughness/player_husk_toughness_extension"), reports = client("scripts/managers/attack_report/attack_report_manager"), deaths = client("scripts/managers/minion/minion_death_manager") }
    for machine, classes in pairs({ server = Server, client = Client }) do
        hooked(machine, classes.buffs, "PlayerUnitBuffExtension", "_set_proc_active_start_time")
        hooked(machine, classes.buffs, "PlayerUnitBuffExtension", "add_proc_event")
        hooked(machine, classes.reports, "AttackReportManager", "add_attack_result")
        hooked(machine, classes.deaths, "MinionDeathManager", "set_dead")
    end
    -- Restores are attributed to the buff whose function runs, as the mod's comparison does it by the stack.
    local templates = server("scripts/settings/buff/buff_templates")
    local sensor_restore, kill_restore = templates[SENSOR].proc_func, templates[DISSECTOR].specific_proc_func[proc_events.on_kill]
    templates[SENSOR].proc_func = function(params, data, context, t) in_restore = context.unit == A.player and SENSOR sensor_restore(params, data, context, t) in_restore = nil end
    templates[DISSECTOR].specific_proc_func[proc_events.on_kill] = function(params, data, context, t) in_restore = context.unit == A.player and DISSECTOR kill_restore(params, data, context, t) in_restore = nil end
    local handle_procs = Server.toughness._handle_procs
    Server.toughness._handle_procs = function(self, amount, recovered, reason)
        if self._unit == A.player and in_restore then
            local list = A.game[in_restore]
            list[#list + 1] = { wanted = amount, excess = amount - recovered, t = W.t }
            W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler({ _unit = W.player.player_unit, max_toughness = function() return self:max_toughness() end }, amount, recovered, reason)
        end
        return handle_procs(self, amount, recovered, reason)
    end

    A.reports = { server = Server.reports:new(true, events), client = Client.reports:new(false, events) }
    A.deaths = { server = setmetatable({ _is_server = true, _minions_awaiting_death = {}, _unit_id_or_level_index = {} }, { __index = Server.deaths }),
        client = setmetatable({ _is_server = false, _minions_awaiting_death = {} }, { __index = Client.deaths }) }
    server_state.minion_death, server_state.attack_report = A.deaths.server, A.reports.server
    client_state.minion_death, client_state.attack_report = A.deaths.client, A.reports.client

    -- ------------------------------------------------ the players
    local rules = { cryptic_dissector_extra_max_stacks = false }
    local tiers = o.tiers or { cryptic_shared_toughness = 1, [DISSECTOR] = 1 }
    local function talents() return F.talent_ext(tiers, rules) end
    local function weapon() return { toughness_template = function() return nil end } end
    local coherency = {}
    A.coherency = coherency
    local function server_player(id, remote)
        local components = { character_state = { state_name = "walking" }, assisted_state_input = { force_assist = false }, talent_resource = {}, buff = {}, movement_state = {}, inventory = {}, weapon_action = {}, alternate_fire = {}, locomotion = {} }
        local unit = { id = id, name = "player " .. id, components = components, ext = {} }
        units_by_id[id] = unit
        server_fields[id] = {}
        HEALTH[unit] = true
        coherency[unit] = true
        side.valid_player_units[#side.valid_player_units + 1] = unit
        enemy_side.valid_enemy_player_units = side.valid_player_units
        local player = { remote = remote, channel_id = function() return id end, is_human_controlled = function() return false end, profile = function() return { loadout = {} } end }
        local unit_data = F.unit_data_ext(components, HUMAN)
        function unit_data:write_component(name) return components[name] end
        unit.ext.unit_data_system, unit.ext.talent_system, unit.ext.weapon_system, unit.ext.fx_system = unit_data, talents(), weapon(), Any
        unit.ext.side_system, unit.ext.attack_intensity_system = { side = side }, Any
        unit.ext.coherency_system = { is_unit_in_coherency = function(_, other) return coherency[unit] and coherency[other] or false end, in_coherence_units = function() return coherency end }
        local context = { is_server = true, network_event_delegate = events }
        unit.ext.buff_system = Server.buffs:new(context, unit, { player = player, breed = HUMAN, buff_seed = 1 }, {})
        unit.ext.buff_system._game_object_id = id
        unit.ext.toughness_system = Server.toughness:new(context, unit, { toughness_template = { max = 100, regeneration_delay = 3, recovery_percentages = { melee_kill = 0.05 } } }, {})
        local values = {}
        unit.ext.health_system = Server.health:new(context, unit, { player = player, health = 200, knocked_down_health = 1000, wounds = 3, golden_health = 0, max_golden_health = 0 }, values)
        unit.ext.health_system:extensions_ready(nil, unit)
        for _, extension in pairs({ unit.ext.toughness_system, unit.ext.health_system }) do extension:game_object_initialized({}, id) end
        for name, value in pairs(values) do server_fields[id][name] = value end
        server_fields[id].toughness, server_fields[id].toughness_damage, server_fields[id].toughness_bonus = 100, 0, 0
        return unit
    end
    A.player = server_player(1, not o.host)
    A.ally = server_player(2, false)
    if o.missing then
        A.player.ext.toughness_system._toughness_damage = o.missing
        server_fields[1].toughness_damage = o.missing
    end
    client_fields[1], client_fields[2] = copy(server_fields[1]), copy(server_fields[2])

    -- The unit of the mod's player, with the parts of the harness the HUD element reads.
    local P = F.make_player(W, "cryptic", { max = 100, tiers = tiers, rules = rules })
    local unit = o.host and A.player or P.unit
    if o.host then
        for system, extension in pairs(P.unit.ext) do unit.ext[system] = unit.ext[system] or extension end
        for name, component in pairs(P.components) do unit.components[name] = unit.components[name] or component end
        ALIVE[unit] = true
        W.player.player_unit = unit
    else
        units_by_id["client 1"] = unit
        P.components.talent_resource, P.components.buff = P.components.talent_resource or {}, {}
        local unit_data = unit.ext.unit_data_system
        function unit_data:write_component(name) return P.components[name] end
        unit.ext.fx_system = Any
        local context = { is_server = false, network_event_delegate = events }
        local player = { remote = false, channel_id = function() return 1 end, is_human_controlled = function() return false end, profile = function() return { loadout = {} } end }
        unit.ext.buff_system = Client.buffs:new(context, unit, { player = player, breed = HUMAN, buff_seed = 1 }, {}, 1)
        unit.ext.toughness_system = Client.toughness:new(context, unit, { toughness_template = {}, is_local_unit = true }, {}, 1)
        unit.ext.health_system = Client.health:new(context, unit, { is_local_unit = true, wounds = 3 }, {}, 1)
        unit.ext.health_system:fixed_update(unit, STEP, W.t)
    end
    A.unit = unit
    if not o.no_sensor then A.player.ext.buff_system:add_externally_controlled_buff(SENSOR, W.t) end
    if not o.no_dissector then A.player.ext.buff_system:add_externally_controlled_buff(DISSECTOR, W.t) end
    if o.second_sensor then A.ally.ext.buff_system:add_externally_controlled_buff(SENSOR, W.t) end

    -- ------------------------------------------------ what happens in a mission
    --- A hit, in the order of the game's `Attack.execute`: the damage with its events, then the report.
    local function attack(target, attacker, profile, damage, permanent, toughness_damage, result, way, attack_type)
        local breed = target.ext.unit_data_system:breed()
        way = way or direction(0, 1, 0)
        Damage.deal_damage(target, breed, attacker, attacker, result, attack_type, profile, damage, permanent, toughness_damage or 0, nil, way, nil, nil, false, nil, nil, nil, false, 0, 0, 0)
        if DIED[result] and attacker and attacker.ext.buff_system then
            local params = attacker.ext.buff_system:request_proc_event_param_table()
            params.attack_result, params.attacked_unit, params.attacking_unit, params.tags, params.damage_profile = result, target, attacker, breed.tags, profile
            attacker.ext.buff_system:add_proc_event(proc_events.on_kill, params)
        end
        A.reports.server:add_attack_result(profile, target, attacker, way, nil, false, damage + permanent, result, attack_type, "full", false)
    end
    --- An enemy hits a player: `health` damage, and `toughness` damage before it.
    function A.hit(target, health, toughness) attack(target, nil, damage_profiles.minion_melee, health, 0, toughness, "damaged", nil, "melee") end
    --- The Skitarius' own corruption ticks and takes health with it.
    function A.corruption(target, amount) attack(target, nil, damage_profiles.corruption, amount, amount, 0, "damaged", nil, "buff") end
    function A.enemy(breed)
        local id = #units_by_id + 1
        while units_by_id[id] do id = id + 1 end
        local function make(machine_id, server_side)
            local data = F.unit_data_ext({}, breed)
            function data:is_owned_by_death_manager() return self.owned or false end
            function data:set_owned_by_death_manager(owned) self.owned = owned end
            local enemy = { id = id, enemy = true, name = "enemy " .. id, ext = { unit_data_system = data } }
            units_by_id[machine_id] = enemy
            HEALTH[enemy] = true
            if server_side then
                enemy.blackboard = { death = { attack_direction = box() }, stagger = { num_triggered_staggers = 0 } }
                enemy.ext.health_system = { alive = true, damage_taken = function() return 0 end, max_health = function() return 1 end, is_alive = function(self) return self.alive end,
                    current_health = function(self) return self.alive and 1 or 0 end, current_health_percent = function(self) return self.alive and 1 or 0 end,
                    add_damage = function(_, damage) return damage end, health_depleted = function() return true end, kill = function(self) self.alive = false end }
                enemy.ext.buff_system = { has_keyword = function() return false end, keywords = function() return {} end, request_proc_event_param_table = function() return nil end }
                enemy.ext.behavior_system, enemy.ext.navigation_system = Any, { is_using_smart_object = function() return false end }
            end
            return enemy
        end
        make("client " .. id, false)
        return make(id, true)
    end
    --- The enemy's brain turns it into a ragdoll, as the game's death action does.
    local function ragdoll(enemy)
        local death = enemy.blackboard.death
        enemy.ragdoll_frame = nil
        MinionDeath.set_dead(enemy, death.attack_direction:unbox(), "torso", death.damage_profile_name, false, nil, nil)
    end
    A.dying = {}
    --- A kill credited to `killer`. `after`: frames until the enemy is a ragdoll, 0 for at once.
    function A.kill(enemy, killer, profile_name, way, after)
        attack(enemy, killer, damage_profiles[profile_name], 100, 0, 0, "died", way, "ranged")
        enemy.ragdoll_frame = A.frame_number + (after or 0)
        A.dying[#A.dying + 1] = enemy
    end
    --- Runs `fn` in the behaviour update of the next frame, where the companions act and the brains follow.
    function A.behave(fn) A.server_behaviour[#A.server_behaviour + 1] = fn end

    --- One frame of both machines, in the order of the game's `GameplayStateRun`.
    function A.frame(n)
        for _ = 1, n or 1 do
            W.t = W.t + STEP
            A.frame_number = A.frame_number + 1
            -- the server: fixed steps, reports, behaviour, sending
            for _ = 1, A.fixed_steps do
                for _, player in ipairs(side.valid_player_units) do
                    player.ext.health_system:fixed_update(player, STEP, W.t)
                    player.ext.buff_system:fixed_update(player, STEP, W.t, A.frame_number)
                end
                if A.in_fixed_step then local fn = A.in_fixed_step A.in_fixed_step = nil fn() end
            end
            A.reports.server:update(STEP, W.t)
            local behaviour = A.server_behaviour
            A.server_behaviour = {}
            for i = 1, #behaviour do behaviour[i]() end
            for i = #A.dying, 1, -1 do
                if A.frame_number >= A.dying[i].ragdoll_frame then ragdoll(table.remove(A.dying, i)) end
            end
            packets[#packets + 1] = { at = A.frame_number + rpc_delay, rpcs = outgoing }
            packets[#packets + 1] = { at = A.frame_number + field_delay, fields = { copy(server_fields[1]), copy(server_fields[2]) } }
            outgoing = {}
            -- the client: receiving, fixed step, reports
            if not o.host then
                for i = 1, #packets do
                    local packet = packets[i]
                    if packet.at == A.frame_number and packet.fields then client_fields[1], client_fields[2] = packet.fields[1], packet.fields[2] end
                end
                for i = 1, #packets do
                    local packet = packets[i]
                    for _, rpc in ipairs(packet.at == A.frame_number and packet.rpcs or {}) do
                        for k = 1, rpc.n do if type(rpc[k]) == "table" and rpc[k].x then rpc[k] = rounded(rpc[k]) end end
                        if rpc.name == "rpc_add_attack_result" then A.reports.client:rpc_add_attack_result(1, unpack(rpc, 1, rpc.n))
                        elseif rpc.name == "rpc_minion_set_dead" then A.deaths.client:rpc_minion_set_dead(1, unpack(rpc, 1, rpc.n))
                        elseif rpc[1] == 1 and rpc.name ~= "rpc_buff_set_start_time" then unit.ext.buff_system[rpc.name](unit.ext.buff_system, 1, unpack(rpc, 1, rpc.n)) end
                    end
                end
                while packets[1] and packets[1].at <= A.frame_number and packets[2] and packets[2].at <= A.frame_number do table.remove(packets, 1) table.remove(packets, 1) end
                unit.ext.health_system:fixed_update(unit, STEP, W.t)
                A.reports.client:update(STEP, W.t)
            end
            A.hud:update(STEP, W.t)
        end
    end

    --- What the mod and the game counted for a talent since the last call: how often, asked for, overflow.
    function A.counts(name)
        local source = "cryptic_talent:" .. name
        local mine, games = { n = 0, wanted = 0, excess = 0 }, { n = 0, wanted = 0, excess = 0 }
        local function add(into, entry) into.n, into.wanted, into.excess = into.n + 1, into.wanted + entry.wanted, into.excess + entry.excess end
        for i = #A.mod_counts, 1, -1 do if A.mod_counts[i].source == source then add(mine, table.remove(A.mod_counts, i)) end end
        for i = #A.game[name], 1, -1 do add(games, table.remove(A.game[name], i)) end
        return mine, games
    end

    W.mod.on_game_state_changed("enter", "StateGameplay")
    A.hud = W.new_hud()
    A.frame(60) -- the HUD element looks for the talents once a second
    A.pulses = W.mod._pulses
    return A
end

--- Compares the mod with the game for one talent, and the number of restores with `expected`.
local function same(name, A, talent, expected, tolerance)
    local mine, games = A.counts(talent)
    check(name .. ": the game restored", games.n == expected, games.n .. " times, expected " .. expected)
    check(name .. ": counted", mine.n == games.n and near(mine.wanted, games.wanted), string.format("%d times, %.2f; the game %d times, %.2f", mine.n, mine.wanted, games.n, games.wanted))
    if tolerance then check(name .. ": overflow", near(mine.excess, games.excess, tolerance), string.format("%.2f; the game %.2f", mine.excess, games.excess)) end
end

-- ----------------------------------------------------------------------------
-- Data Sensor Protocol
-- ----------------------------------------------------------------------------

--- Who sees the fight, and which message is first: a host, and clients whose values come with, before or after
-- the server's messages.
local MACHINES = {
    { name = "host", host = true },
    { name = "client, all at once", rpc_delay = 1, field_delay = 1 },
    { name = "client, activation first", rpc_delay = 1, field_delay = 6 },
    { name = "client, health first", rpc_delay = 5, field_delay = 1 }
}

for _, machine in ipairs(MACHINES) do
    local name = machine.name .. ": "
    local function start(o)
        o = o or {}
        o.host, o.rpc_delay, o.field_delay = machine.host, machine.rpc_delay, machine.field_delay
        return mission(o)
    end
    -- A hit from an enemy's brain, one frame before the buffs see it.
    local function hit(A, target, health, toughness, frames) A.behave(function() A.hit(target, health, toughness) end) A.frame(frames or 20) end
    local function seconds(A, s) A.frame(math.floor(s / STEP + 0.5)) end

    -- The own hit at full Toughness, through its cooldown.
    local A = start()
    check(name .. "supported", A.hud._supported == true and A.pulses.has_data_sensor == true)
    check(name .. "hosting as expected", A.pulses.is_host == (machine.host or false))
    hit(A, A.player, 10)
    same(name .. "own hit at full", A, SENSOR, 1, 0.01)
    hit(A, A.player, 10)
    same(name .. "own hit during the cooldown", A, SENSOR, 0)
    seconds(A, 15)
    hit(A, A.player, 10)
    same(name .. "own hit after the cooldown", A, SENSOR, 1, 0.01)

    -- A teammate's hit restores the teammate and uses the cooldown up.
    seconds(A, 16)
    hit(A, A.ally, 10)
    same(name .. "a teammate's hit", A, SENSOR, 0)
    seconds(A, 5)
    hit(A, A.player, 10)
    same(name .. "own hit during the cooldown a teammate started", A, SENSOR, 0)
    seconds(A, 10)
    hit(A, A.player, 10)
    same(name .. "own hit less than 15 s after the one that gave nothing", A, SENSOR, 1, 0.01)

    -- A teammate out of Coherency activates nothing.
    seconds(A, 16)
    A.coherency[A.ally] = nil
    hit(A, A.ally, 10)
    hit(A, A.player, 10)
    same(name .. "own hit after one of a teammate far away", A, SENSOR, 1, 0.01)
    A.coherency[A.ally] = true

    -- Corruption takes health and activates nothing, so it uses nothing up either.
    seconds(A, 16)
    A.behave(function() A.corruption(A.player, 15) end)
    A.frame(20)
    same(name .. "own corruption", A, SENSOR, 0)
    hit(A, A.player, 10)
    same(name .. "own hit right after corruption", A, SENSOR, 1, 0.01)

    -- A hit the Toughness absorbs activates nothing.
    seconds(A, 16)
    hit(A, A.player, 0, 30)
    same(name .. "a hit on the Toughness only", A, SENSOR, 0)
    A.player.ext.toughness_system:recover_max_toughness("x")

    -- Below full the bar shows the restore, and its overflow is what did not fit.
    A.player.ext.toughness_system._toughness_damage = 0
    hit(A, A.player, 10, 60)
    same(name .. "a hit that takes 60 Toughness", A, SENSOR, 1, 0.01)
    seconds(A, 16)
    A.player.ext.toughness_system:recover_max_toughness("x")
    A.frame(20)
    hit(A, A.player, 10, 10)
    same(name .. "a hit that takes 10 Toughness", A, SENSOR, 1, 0.01)
    seconds(A, 16)

    -- The stat buffs apply to it.
    local A2 = start()
    for _, player_unit in ipairs({ A2.player, A2.unit }) do
        local buffs = player_unit.ext.buff_system
        local update = buffs._update_stat_buffs_and_keywords
        buffs._update_stat_buffs_and_keywords = function(self, t) update(self, t) self._stat_buffs.toughness_replenish_modifier = 1.2 self._stat_buffs.toughness_replenish_multiplier = 0.5 end
        buffs:_update_stat_buffs_and_keywords(A2.W.t)
    end
    hit(A2, A2.player, 10)
    local mine = A2.counts(SENSOR)
    check(name .. "stat buffs apply", near(mine.wanted, 15) and near(mine.excess, 15), mine.wanted)

    -- Refused: standing in fire. The game's cooldown starts all the same.
    A2 = start()
    local prevent = "prevent_toughness_replenish"
    for _, player_unit in ipairs({ A2.player, A2.unit }) do
        local buffs = player_unit.ext.buff_system
        local update = buffs._update_stat_buffs_and_keywords
        buffs._update_stat_buffs_and_keywords = function(self, t) update(self, t) self._keywords[prevent] = A2.in_fire or nil end
        A2.in_fire = true
        buffs:_update_stat_buffs_and_keywords(A2.W.t)
    end
    hit(A2, A2.player, 10)
    same(name .. "own hit in fire", A2, SENSOR, 0)
    A2.in_fire = nil
    A2.unit.ext.buff_system:_update_stat_buffs_and_keywords(A2.W.t)
    hit(A2, A2.player, 10)
    same(name .. "own hit after the refused restore", A2, SENSOR, 0)

    -- A hit that knocks down.
    A2 = start()
    hit(A2, A2.player, 500)
    same(name .. "a deadly hit", A2, SENSOR, 0)
    check(name .. "no warnings", #A.W.warnings == 0 and #A2.W.warnings == 0, A.W.warnings[1] or A2.W.warnings[1])

    -- Power Overflow shares only what lands at full.
    A2 = start()
    local shared = 0
    local consume = A2.pulses.consume
    A2.pulses.consume = function() local fraction = consume() shared = shared + fraction return fraction end
    hit(A2, A2.player, 10)
    check(name .. "a restore at full is shared", near(shared, 0.25), shared)
    shared = 0
    seconds(A2, 16)
    hit(A2, A2.player, 10, 60)
    check(name .. "a restore below full is not", near(shared, 0), shared)

    -- The comparison finds the game's restores and the mod's under the same name.
    A2.mod.on_game_state_changed("exit", "StateGameplay")
    local text = table.concat(A2.W.infos, "\n")
    check(name .. "labels match", text:find("truth reason=cryptic_talent:%S+ calls=2 wanted=50%.0 [^\n]*| mod events=2 wanted=50%.0") ~= nil, text:match("truth reason[^\n]*") or text:match("mod%-only[^\n]*"))
end

-- A host sees who was restored even when both are hit in one frame, in either order.
for _, first in ipairs({ "teammate", "player" }) do
    local A = mission({ host = true })
    A.behave(function()
        A.hit(first == "teammate" and A.ally or A.player, 10)
        A.hit(first == "teammate" and A.player or A.ally, 10)
    end)
    A.frame(20)
    same("host: both hit in one frame, the " .. first .. " first", A, SENSOR, first == "player" and 1 or 0, 0.01)
end

-- A slow frame holds the hit and the restore, so the bar never shows the hit alone. A host sees it all the same:
-- 40 missing leave no overflow, 10 missing leave 15.
for missing, expected in pairs({ [40] = 0, [10] = 15 }) do
    local A = mission({ host = true })
    A.fixed_steps = 2
    A.in_fixed_step = function() A.hit(A.player, 5, missing) end
    A.frame(20)
    local mine, games = A.counts(SENSOR)
    check("host: a slow frame, the hit takes " .. missing .. " Toughness", near(mine.excess, expected, 0.01) and near(games.excess, expected, 0.01), mine.excess .. ", the game " .. games.excess)
end

-- Another Skitarius' talent restores the player with the same call. Only the own activation counts.
do
    local A = mission({ host = true, second_sensor = true })
    A.behave(function() A.hit(A.player, 10) end)
    A.frame(20)
    same("host: a second Skitarius' talent, both activate", A, SENSOR, 1)
    A = mission({ host = true, second_sensor = true })
    A.ally.ext.buff_system._buffs_by_index[1]:set_active_start_time(-100)
    A.player.ext.buff_system._buffs_by_index[1]:set_active_start_time(A.W.t)
    A.behave(function() A.hit(A.player, 10) end)
    A.frame(20)
    same("host: a second Skitarius' talent alone", A, SENSOR, 0)
    -- That call does not wait for the own activation, which here restores the teammate.
    A.frame(16 / STEP)
    A.behave(function() A.hit(A.ally, 10) end)
    A.frame(20)
    same("host: a teammate's hit after such a call", A, SENSOR, 0)
end

-- A restore just before belongs to something else, so the talent's own finds the bar full.
do
    local A = mission({ host = true, missing = 10 })
    A.behave(function()
        A.player.ext.toughness_system:recover_flat_toughness(10, true, "x")
        A.hit(A.player, 10)
    end)
    A.frame(20)
    same("host: another restore just before", A, SENSOR, 1, 0.01)
end

-- A client whose health drops long after a teammate's activation does not take it for its own. When both are hit
-- in one frame it cannot tell who was first, so only the order that gives the player the restore is right.
do
    local A = mission({})
    A.behave(function() A.hit(A.player, 10) A.hit(A.ally, 10) end)
    A.frame(20)
    same("client: both hit in one frame, the player first", A, SENSOR, 1, 0.01)
    A = mission({})
    A.behave(function() A.hit(A.ally, 10) end)
    A.frame(20)
    A.behave(function() A.hit(A.player, 10) end)
    A.frame(20)
    same("client: own hit 0.4 s after a teammate's", A, SENSOR, 0)
end

-- A new mission starts from nothing, although its clock starts again.
do
    local A = mission({})
    A.behave(function() A.hit(A.ally, 10) end)
    A.frame(3)
    A.mod.on_game_state_changed("exit", "StateGameplay")
    check("client: nothing waits for the next mission", A.pulses.data_sensor_t == -math.huge and A.pulses.health_drop_t == -math.huge)
end

-- A long fight with hits on both, corruption and pauses: the mod counts what the game restored.
for _, machine in ipairs(MACHINES) do
    local A = mission({ host = machine.host, rpc_delay = machine.rpc_delay, field_delay = machine.field_delay })
    math.randomseed(7)
    local mine_n, game_n, worst = 0, 0, 0
    for _ = 1, 120 do
        A.frame(math.random(20, 200))
        for _, target in ipairs({ A.player, A.ally }) do target.ext.health_system:_set_permanent_damage(0) target.ext.health_system:_set_damage(20) end
        A.frame(20)
        local roll = math.random()
        A.behave(function()
            if roll < 0.4 then A.hit(A.player, 10) elseif roll < 0.8 then A.hit(A.ally, 10) else A.corruption(A.player, 30) end
        end)
        A.frame(20)
        local mine, games = A.counts(SENSOR)
        mine_n, game_n, worst = mine_n + mine.n, game_n + games.n, math.max(worst, math.abs(mine.n - games.n))
    end
    check(machine.name .. ": a long fight", game_n > 5 and mine_n == game_n and worst == 0, mine_n .. " counted, the game restored " .. game_n)
end

-- ----------------------------------------------------------------------------
-- Flensing Protocols: the Servo-Skull's kills
-- ----------------------------------------------------------------------------

for _, machine in ipairs({ MACHINES[1], MACHINES[2], MACHINES[4] }) do
    local name = machine.name .. ": "
    local function start(o)
        o = o or {}
        o.host, o.rpc_delay, o.field_delay, o.no_sensor = machine.host, machine.rpc_delay, machine.field_delay, true
        return mission(o)
    end
    local A = start()
    local reported_nil = 0
    local add = A.reports.client.add_attack_result
    A.reports.client.add_attack_result = function(self, profile, attacked, ...) if not attacked then reported_nil = reported_nil + 1 end return add(self, profile, attacked, ...) end
    --- The skull acts in the behaviour update, before the brains; an enemy may be a ragdoll in the same frame.
    local function skull(breed, way, after, profile, killer)
        A.behave(function() A.kill(A.enemy(breed), killer or A.player, profile or SKULL_SHOT, way, after) end)
        A.frame(20)
    end

    skull(ELITE, direction(0.6, 0.8, 0), 0)
    if not machine.host then check(name .. "the report comes without its victim", reported_nil == 1, reported_nil) end
    same(name .. "an Elite, a ragdoll at once", A, DISSECTOR, 1, 0.01)
    skull(SPECIAL, direction(0.8, 0.6, 0), 0, SKULL_FLAMES)
    same(name .. "a Specialist, burned", A, DISSECTOR, 1, 0.01)
    skull(TRASH, direction(0.6, 0.8, 0), 0)
    same(name .. "neither", A, DISSECTOR, 0)
    skull(ELITE, direction(0, 0.8, 0.6), 60)
    same(name .. "an Elite that falls slowly", A, DISSECTOR, 1, 0.01)

    -- The skull kills another enemy in the same direction just after that Elite became a ragdoll.
    A.frame(43)
    skull(TRASH, direction(0, 0.8, 0.6), 0)
    same(name .. "a lesser enemy behind that Elite's body", A, DISSECTOR, 0)

    -- A teammate's kills are the teammate's, also at the same time.
    skull(ELITE, direction(1, 0, 0), 0, "lasgun", A.ally)
    same(name .. "a teammate's Elite", A, DISSECTOR, 0)
    A.behave(function()
        A.kill(A.enemy(ELITE), A.ally, SKULL_SHOT, direction(0, 1, 0), 0)
        A.kill(A.enemy(TRASH), A.player, SKULL_SHOT, direction(1, 0, 0), 0)
    end)
    A.frame(20)
    same(name .. "a teammate's Elite beside an own lesser enemy", A, DISSECTOR, 0)

    -- Several at once: one shot through two Elites and a lesser enemy.
    A.behave(function()
        for _, breed in ipairs({ TRASH, ELITE, ELITE }) do A.kill(A.enemy(breed), A.player, SKULL_SHOT, direction(0, 0.6, 0.8), 0) end
    end)
    A.frame(20)
    same(name .. "two Elites and a lesser enemy with one shot", A, DISSECTOR, 2, 0.01)

    -- The own gun, whose report keeps its victim, counts once.
    A.in_fixed_step = function() A.kill(A.enemy(ELITE), A.player, "lasgun", direction(0, 1, 0), 0) end
    A.frame(20)
    same(name .. "an own shot", A, DISSECTOR, 1, 0.01)

    -- A busy connection holds the report back for a while.
    A.behave(function() A.kill(A.enemy(ELITE), A.player, SKULL_SHOT, direction(0, 1, 0), 0) end)
    A.frame(1)
    A.lowest_buffer = 0
    A.frame(12)
    A.lowest_buffer = 100000
    A.frame(20)
    same(name .. "a report held back", A, DISSECTOR, 1, 0.01)

    -- A teammate's kill long ago does not stand in for a later report.
    if not machine.host then
        A.behave(function() A.kill(A.enemy(ELITE), A.ally, SKULL_SHOT, direction(0, 1, 0), 0) end)
        A.frame(40)
        skull(TRASH, direction(0, 1, 0), 0)
        same(name .. "a teammate's Elite died there before", A, DISSECTOR, 0)
    end

    -- A teammate's skull kills an Elite, and the own one a lesser enemy about 2 degrees beside it: just after
    -- the Elite became a ragdoll, at once or later, and in the same frame with either report first.
    local BESIDE = direction(0.03, 0.99955, 0)
    for _, after in ipairs({ 0, 10 }) do
        A.behave(function() A.kill(A.enemy(ELITE), A.ally, SKULL_SHOT, direction(0, 1, 0), after) end)
        A.frame(after + 5)
        skull(TRASH, BESIDE, 0)
        same(name .. "a lesser enemy beside a teammate's Elite that fell after " .. after .. " frames", A, DISSECTOR, 0)
        A.frame(30)
    end
    for _, first in ipairs({ "teammate", "player" }) do
        for _, elite_killer in ipairs({ "teammate", "player" }) do
            local kills = { teammate = { A.ally, direction(0, 1, 0) }, player = { A.player, BESIDE } }
            A.behave(function()
                for _, killer in ipairs({ first, first == "player" and "teammate" or "player" }) do
                    A.kill(A.enemy(killer == elite_killer and ELITE or TRASH), kills[killer][1], SKULL_SHOT, kills[killer][2], 0)
                end
            end)
            A.frame(50)
            same(name .. "two skulls in one frame, the " .. first .. " first, the Elite is the " .. elite_killer .. "'s", A, DISSECTOR, elite_killer == "player" and 1 or 0, 0.01)
        end
    end

    -- A teammate's explosion kills a crowd in the frame of the own skull's Elite.
    A.in_fixed_step = function() for i = 1, 40 do A.kill(A.enemy(TRASH), A.ally, "lasgun", direction(math.cos(i), math.sin(i), 0), 0) end end
    A.behave(function() A.kill(A.enemy(ELITE), A.player, SKULL_SHOT, direction(0, 1, 0), 0) end)
    A.frame(30)
    same(name .. "an Elite while a teammate kills a crowd", A, DISSECTOR, 1, 0.01)

    -- The same while a busy connection holds the reports back, so none of them has its victim. The Elite falls
    -- first here.
    A.behave(function()
        A.lowest_buffer = 0
        for i = 1, 40 do A.kill(A.enemy(TRASH), A.ally, "lasgun", direction(math.cos(i), math.sin(i), 0), 0) end
        A.kill(A.enemy(ELITE), A.player, SKULL_SHOT, direction(0, 1, 0), 0)
    end)
    A.frame(12)
    A.lowest_buffer = 100000
    A.frame(30)
    same(name .. "an Elite and a crowd, all reports held back", A, DISSECTOR, 1, 0.01)

    -- Burning enemies all die in the same direction, whoever set them on fire. On a busy connection only the
    -- order tells their reports apart.
    math.randomseed(5)
    local mine_n, game_n, wrong = 0, 0, 0
    for _ = 1, 60 do
        A.lowest_buffer = 0
        for _ = 1, 6 do
            local breed, killer = math.random() < 0.5 and ELITE or TRASH, math.random() < 0.5 and A.player or A.ally
            A.behave(function() A.kill(A.enemy(breed), killer, "burning", direction(0, 0, 1), 0) end)
            A.frame(1)
        end
        A.lowest_buffer = 100000
        A.frame(8)
        local mine, games = A.counts(DISSECTOR)
        mine_n, game_n = mine_n + mine.n, game_n + games.n
        if mine.n ~= games.n then wrong = wrong + 1 end
    end
    check(name .. "burning enemies, reports held back", game_n > 20 and mine_n == game_n and wrong == 0, mine_n .. " counted, the game restored " .. game_n .. ", " .. wrong .. " of 60 rounds differ")

    -- A report whose enemy was never seen to die (some vanish at once) takes no other enemy's death: not one by
    -- another weapon, in another direction or long ago.
    if not machine.host then
        local lost = { { "by another weapon", "lasgun", direction(0, 1, 0), 5, 0 }, { "in another direction", SKULL_SHOT, direction(0.1, 0.995, 0), 5, 0 },
            { "long ago", SKULL_SHOT, direction(0, 1, 0), 30, 0 }, { "that is its own", SKULL_SHOT, direction(0, 1, 0), 5, 1 } }
        for _, case in ipairs(lost) do
            A.frame(40)
            A.pulses.on_minion_set_dead({ ext = { unit_data_system = F.unit_data_ext({}, ELITE) } }, case[3], case[2])
            A.frame(case[4])
            A.pulses.on_attack_result({ name = SKULL_SHOT }, nil, A.unit, direction(0, 1, 0), nil, false, 100, "died", "ranged", "full", false)
            check(name .. "a report without its victim after an Elite's death " .. case[1], A.counts(DISSECTOR).n == case[5])
        end
    end

    -- Below full: 20 missing take the 15.
    A.player.ext.toughness_system._toughness_damage = 20
    A.player.ext.toughness_system:recover_percentage_toughness(0, true, "x")
    A.frame(30)
    skull(ELITE, direction(0.6, 0.8, 0), 0)
    same(name .. "with 20 missing", A, DISSECTOR, 1, 0.01)

    check(name .. "no warnings", #A.W.warnings == 0, A.W.warnings[1])

    -- Without the keystone nothing is counted.
    A = start({ no_dissector = true, tiers = { cryptic_shared_toughness = 1 } })
    skull(ELITE, direction(0.6, 0.8, 0), 0)
    same(name .. "without the keystone", A, DISSECTOR, 0)
end

-- Two skulls in a long fight, side by side: enemies die in nearly the same direction, in the same frame or shortly
-- after each other, and fall at once or later. The directions differ by more than the network rounds.
for _, machine in ipairs({ MACHINES[1], MACHINES[2], MACHINES[4] }) do
    local A = mission({ host = machine.host, rpc_delay = machine.rpc_delay, field_delay = machine.field_delay, no_sensor = true })
    math.randomseed(11)
    local mine_n, game_n, wrong = 0, 0, 0
    for _ = 1, 300 do
        A.behave(function()
            local killers = { A.player, A.ally }
            if math.random() < 0.5 then killers[1], killers[2] = killers[2], killers[1] end
            for _, killer in ipairs(killers) do
                local angle = (killer == A.player and 0.03 or 0.06) + math.random() * 0.015
                A.kill(A.enemy(({ ELITE, SPECIAL, TRASH, TRASH })[math.random(4)]), killer, math.random() < 0.8 and SKULL_SHOT or SKULL_FLAMES,
                    direction(math.sin(angle), math.cos(angle), 0), math.random() < 0.6 and 0 or math.random(1, 20))
            end
        end)
        A.frame(math.random(1, 30))
        if A.frame_number % 3 == 0 then
            A.frame(30)
            local mine, games = A.counts(DISSECTOR)
            mine_n, game_n = mine_n + mine.n, game_n + games.n
            if mine.n ~= games.n then wrong = wrong + 1 end
        end
    end
    A.frame(60)
    local mine, games = A.counts(DISSECTOR)
    mine_n, game_n = mine_n + mine.n, game_n + games.n
    check(machine.name .. ": two skulls in a long fight", game_n > 100 and mine_n == game_n and wrong == 0, mine_n .. " counted, the game restored " .. game_n .. ", " .. wrong .. " parts of the fight differ")
end

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
