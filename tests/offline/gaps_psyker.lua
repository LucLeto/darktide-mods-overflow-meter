-- Checks the Psyker restores that were not counted before: Sanctuary in the own Telekine Dome, Soulstealer with the
-- Blaze Force Sword's special, the Purgatus staff's flames and a locked Brain Burst target, Psychic Leeching, and Warp
-- Expenditure on weapons stuck in an enemy. Also Quietude while the server corrects a client.
-- Every case runs the game's own actions, buffs and Toughness extension of the decompiled source and compares the
-- overflow the game's server had with what the mod counted, as the host and as a client that hears of everything later.
-- Usage: luajit gaps_psyker.lua <root>. Needs the game source beside the repository, or its path in DARKTIDE_SOURCE.
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1]
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local function near(a, b, tolerance)
    return math.abs(a - b) < (tolerance or 1e-6)
end

local function find_source()
    local env = os.getenv("DARKTIDE_SOURCE")
    local candidates = { env or "", root .. "/" .. (env or "../Darktide-Source-Code"), here .. "/../../../Darktide-Source-Code" }

    for i = 1, #candidates do
        -- "a/b/../c" becomes "a/c": Windows opens no path longer than 260 characters
        local path = candidates[i]:gsub("[^/.]+[^/]*/%.%./", "")
        local file = io.open(path .. "/scripts/utilities/fixed_frame.lua", "rb")

        if file then
            file:close()

            return path .. "/"
        end
    end
end

local SOURCE = find_source()

if not SOURCE then
    print("gaps_psyker.lua skipped: no game source (set DARKTIDE_SOURCE)")
    print("passed=0 failed=0")
    os.exit(0)
end

-- ---------------------------------------------------------------------------- the game's code
-- The game's files run in an environment of their own. Whatever the engine would provide is a stand-in that can be
-- indexed, called and calculated with; what a case depends on is set explicitly below.
local G, loaded = {}, {}

local function noop() end

do
    local anything_mt = {}

    local function anything() return setmetatable({}, anything_mt) end

    anything_mt.__index = function (t, k)
        if type(k) == "string" and k:sub(1, 2) == "__" then return nil end

        local v = anything()
        rawset(t, k, v)

        return v
    end
    anything_mt.__call = function () return anything() end

    for _, op in ipairs({ "__add", "__sub", "__mul", "__div", "__unm", "__mod", "__pow" }) do anything_mt[op] = function () return 1 end end

    local function copy(t)
        local c = {}
        for k, v in pairs(t) do c[k] = v end
        return c
    end

    for k, v in pairs(_G) do
        if type(v) == "function" and k ~= "require" and k ~= "get_mod" then G[k] = v end
    end

    G._G, G.string, G.bit, G.debug, G.os, G.coroutine, G.table, G.math = G, string, bit, debug, os, coroutine, copy(table), copy(math)
    G.table.clear = require("table.clear")
    G.table.clear_array = G.table.clear
    G.table.new = function () return {} end
    G.math.next_random = function (seed) return seed, 0.5 end
    G.anything = anything
    G.settings = function (_, t) return t end
    G.ferror = function (...) error(string.format(...), 2) end
    G.Script = { new_array = function () return {} end, new_map = function () return {} end, new_table = function () return {} end, callstack = function () return "" end, id_string_32 = function (s) return s end }
    G.Log = setmetatable({}, { __index = function () return noop end })
    G.Network = { type_info = function () return { min = 0, max = 1000, max_size = 64 } end }
    G.NetworkLookup = setmetatable({}, { __index = function (t, name)
        local identity = setmetatable({}, { __index = function (_, k) return k end })
        rawset(t, name, identity)
        return identity
    end })
    G.NetworkConstants = setmetatable({ toughness = { min = 0, max = 2047 }, fixed_time_offset_unset = 0 }, { __index = function (t, k) local v = anything() rawset(t, k, v) return v end })
    G.BUILD, G.PLATFORM, G.DEDICATED_SERVER, G.IS_XBS, G.IS_PLAYSTATION, G.IS_WINDOWS, G.IS_GDK = "release", "win32", false, false, false, true, false
    G.GameParameters, G.script_data, G.CLASSES, G.ScriptUnit = { tick_rate = 52 }, {}, {}, {}

    loaded.bit, loaded["table.clear"], loaded["table.new"] = bit, G.table.clear, G.table.new

    G.require = function (path)
        if loaded[path] ~= nil then return loaded[path] end

        local file = io.open(SOURCE .. path .. ".lua", "rb")

        if not file then
            -- the decompiled source lacks only some impact effects
            if not path:find("/impact_fx/", 1, true) then error("no game file " .. path) end
            loaded[path] = anything()
            return loaded[path]
        end

        local text = file:read("*a"):gsub("^\239\187\191", "")
        file:close()

        local chunk = assert(loadstring(text, "@" .. path))
        setfenv(chunk, G)
        loaded[path] = true

        local result = chunk()

        if result ~= nil then loaded[path] = result end

        return loaded[path]
    end

    setmetatable(G, { __index = function (t, k) local v = anything() rawset(t, k, v) return v end })

    for _, name in ipairs({ "table", "math", "string", "class", "script_unit" }) do G.require("scripts/foundation/utilities/" .. name) end
end

local STEP = 1 / 52
local ACTIONS = "scripts/extension_systems/weapon/actions/"

-- ---------------------------------------------------------------------------- the mod
-- The mod loads against the stub environment. Its Psyker modules then load again with the game's real tables.
local W = dofile(here .. "/env.lua")(root)
local mod = W.mod

-- The game's restores go through the mod's hook first, as in the game.
local GameToughness = G.require("scripts/utilities/toughness/toughness")
local game_replenish_percentage = GameToughness.replenish_percentage

GameToughness.replenish_percentage = function (unit, ...)
    W.Toughness.replenish_percentage(unit, ...)

    return game_replenish_percentage(unit, ...)
end

local WeaponTemplates = G.require("scripts/settings/equipment/weapon_templates/weapon_templates")
local ProjectileTemplates = G.require("scripts/settings/projectile/projectile_templates")
local DamageProfileTemplates = G.require("scripts/settings/damage/damage_profile_templates")
local DamageSettings = G.require("scripts/settings/damage/damage_settings")
local BuffExtension = G.require("scripts/extension_systems/buff/player_unit_buff_extension")
local ToughnessExtension = G.require("scripts/extension_systems/toughness/player_unit_toughness_extension")
local ToughnessTemplates = G.require("scripts/settings/toughness/archetype_toughness_templates")
local Attack = G.require("scripts/utilities/attack/attack")
local FlamerAction = G.require("scripts/utilities/action/flamer_action")
local ForceField = G.require("scripts/extension_systems/force_field/psyker_force_field_unit_extension")
local ActionSweep = G.require(ACTIONS .. "action_sweep")
local ActionChainLightning = G.require(ACTIONS .. "action_chain_lightning")
local ActionDamageTarget = G.require(ACTIONS .. "action_damage_target")
local ActionSpawnProjectile = G.require(ACTIONS .. "action_spawn_projectile")
local ActionSmiteTargeting = G.require(ACTIONS .. "action_smite_targeting")
local SmiteTargetingModule = G.require(ACTIONS .. "modules/psyker_smite_targeting_action_module")
local WarpCharge = G.require("scripts/utilities/warp_charge")

G.require("scripts/settings/buff/buff_templates")

for _, path in ipairs({
    "scripts/settings/buff/buff_settings", "scripts/settings/buff/buff_templates", "scripts/settings/damage/attack_settings", "scripts/settings/damage/damage_profile_templates",
    "scripts/settings/damage/damage_settings", "scripts/settings/damage/explosion_templates", "scripts/settings/projectile/projectile_templates", "scripts/settings/talent/talent_settings",
    "scripts/settings/toughness/archetype_toughness_templates", "scripts/settings/equipment/weapon_templates/weapon_templates", "scripts/settings/ability/special_rules_settings"
}) do
    W.modules[path] = G.require(path)
end

local PATH = "OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_"

-- the Psyker module's own hook goes with it
W.hooks[tostring(CLASS.PlayerUnitBuffExtension) .. "|_add_buff"] = nil
CLASS.PlayerUnitBuffExtension._add_buff = noop

mod._sources_psyker = mod:io_dofile(PATH .. "sources_psyker")
mod._pulses_psyker = mod:io_dofile(PATH .. "pulses_psyker")
mod._sources_by_archetype.psyker = mod._sources_psyker
mod._pulses_by_archetype.psyker = mod._pulses_psyker

local Sources = mod._sources_psyker
local Pulses = mod._pulses_psyker
local Stats = mod._stats

-- The mod's hooks sit on the stub's classes; the game's buff extension reports to them.
for _, method in ipairs({ "add_proc_event", "_set_proc_active_start_time", "_add_buff" }) do
    local game_method = BuffExtension[method]

    BuffExtension[method] = function (self, ...)
        local result = game_method(self, ...)
        CLASS.PlayerUnitBuffExtension[method](self, ...)

        return result
    end
end

-- The part of the game's `Attack.execute` that queues the buff events; the damage itself is set by the case.
local function upvalue(func, wanted)
    for i = 1, 200 do
        local name, value = debug.getupvalue(func, i)

        if name == wanted then return value end
        if not name then error("no upvalue " .. wanted) end
    end
end

local handle_buffs = upvalue(upvalue(Attack.execute, "_execute"), "_handle_buffs")

G.require("scripts/utilities/attack/hit_zone").get_name = function () return "torso" end
G.require("scripts/utilities/attack/impact_effect").play = noop
G.require("scripts/utilities/attack/stamina").drain_pecentage_of_base_stamina = noop
G.require("scripts/utilities/attack/suppression").apply_area_minion_suppression = noop
G.require("scripts/utilities/smart_targeting").smart_targeting_template = function () return { precision_target = { max_range = 40 } } end
G.Vector3.distance_squared = function () return 100 end
G.require("scripts/utilities/attack/damage_profile").lerp_values = noop
G.require("scripts/utilities/attack/damage_profile").dropoff_scalar = noop
G.require("scripts/utilities/action/chain_lightning_target").remove_all_child_nodes = noop
ActionChainLightning.super.finish = noop

-- ---------------------------------------------------------------------------- host, server and client
local PLAYER_BREED = { name = "human", breed_type = "player", tags = {} }
local ENEMY_BREED = { name = "renegade_melee", breed_type = "minion", tags = { minion = true } }
local ELITE_BREED = { name = "renegade_executor", breed_type = "minion", tags = { minion = true, elite = true } }
local CLIENT_DELAY = 6
local PLAYER_ID, ALLY_ID = 1, 2
local current

local function player_of(machine, id, remote)
    local player = { remote = remote, player_unit = machine.units[id], owned_units = {} }

    player.channel_id = function () return id end
    player.unique_id = function () return id end
    player.is_human_controlled = function () return false end
    player.archetype_name = function () return "psyker" end
    player.profile = function () return { talents = {}, loadout = {} } end
    player.account_id = function () return "acc" .. id end
    player.name = function () return "P" .. id end
    machine.owners[machine.units[id]] = player

    return player
end

local function run_on(machine, fn, ...)
    current = machine
    G.Managers, G.ALIVE, G.HEALTH_ALIVE = machine.managers, machine.alive, machine.alive

    return fn(...)
end

local function add_unit(machine, id, breed)
    local unit = { name = (machine.is_server and "server_" or "client_") .. id, ext = {}, breed = breed }

    machine.units[id], machine.ids[unit], machine.alive[unit] = unit, id, true

    return unit
end

local function remove_unit(machine, id)
    local unit = machine.units[id]

    machine.alive[unit], machine.units[id], machine.ids[unit] = nil, nil, nil
end

local function set_extension(unit, system, extension)
    unit.ext[system] = extension
    G.ScriptUnit.set_extension(unit, system, extension)
end

local function new_machine(world, is_server, remote)
    local machine = { world = world, is_server = is_server, units = {}, ids = {}, owners = {}, alive = {}, frame = 0, t = 0, in_tick = false }
    local systems = {
        side_system = {
            is_ally = function () return false end,
            is_enemy = function () return true end,
            side_by_unit = setmetatable({}, { __index = function () return G.anything() end })
        },
        buff_system = {}
    }

    machine.managers = setmetatable({
        event = { trigger = noop },
        stats = { record_private = noop, record_team = noop },
        time = { time = function () return machine.t end },
        state = {
            extension = {
                system = function (_, name) systems[name] = systems[name] or G.anything() return systems[name] end,
                latest_fixed_t = function () return machine.t end,
                latest_fixed_frame = function () return machine.frame end
            },
            game_session = { fixed_time_step = STEP, is_server = function () return is_server end },
            mission = { mission_name = noop },
            player_unit_spawn = {
                owner = function (_, unit) return machine.owners[unit] end,
                assign_unit_ownership = function (_, unit, player) machine.owners[unit] = player end
            },
            unit_spawner = {
                unit = function (_, id) return machine.units[id] end,
                game_object_id = function (_, unit) return machine.ids[unit] end,
                game_object_id_or_level_index = function (_, unit) return false, machine.ids[unit] end
            }
        }
    }, { __index = function (t, k) local v = G.anything() rawset(t, k, v) return v end })

    local unit = add_unit(machine, PLAYER_ID, PLAYER_BREED)
    local ally = add_unit(machine, ALLY_ID, PLAYER_BREED)
    local components = setmetatable({
        character_state = { state_name = "walking", entered_t = 0 },
        assisted_state_input = { force_assist = false },
        alternate_fire = { is_active = false },
        warp_charge = { current_percentage = 0, state = "idle" },
        inventory = { wielded_slot = "slot_primary" }
    }, { __index = function (t, k) local v = {} rawset(t, k, v) return v end })
    local rules = world.rules

    machine.unit, machine.ally, machine.components = unit, ally, components
    machine.player = player_of(machine, PLAYER_ID, remote)
    player_of(machine, ALLY_ID, true)
    machine.unit_data = {
        is_resimulating = false,
        -- the unit data system runs last, so during a tick this is still the tick before
        last_fixed_frame = function () return machine.in_tick and machine.frame - 1 or machine.frame end,
        last_received_fixed_frame = function () return not is_server and world.received or nil end,
        breed = function () return PLAYER_BREED end,
        read_component = function (_, name) return components[name] end,
        write_component = function (_, name) return components[name] end
    }

    local talents = {
        has_special_rule = function (_, rule) return rules[rule] and true or false end,
        buff_template_tier = function (_, name) return rules[name] and 1 or 0 end
    }

    for _, owner in ipairs({ unit, ally }) do
        set_extension(owner, "unit_data_system", machine.unit_data)
        set_extension(owner, "talent_system", talents)
        set_extension(owner, "fx_system", G.anything())
        set_extension(owner, "weapon_system", { toughness_template = noop, charge_template = function () return machine.charge_template end })
    end

    set_extension(unit, "coherency_system", { in_coherence_units = function () return { [unit] = true, [ally] = true } end, evaluate_and_send_achievement_data = noop })
    set_extension(ally, "buff_system", G.anything())
    set_extension(ally, "coherency_system", G.anything())

    run_on(machine, function ()
        local context = { is_server = is_server, network_event_delegate = G.anything() }

        machine.buffs = BuffExtension:new(context, unit, { player = machine.player, buff_seed = 1, breed = PLAYER_BREED }, {}, PLAYER_ID)
        machine.buffs._game_object_id = PLAYER_ID
        set_extension(unit, "buff_system", machine.buffs)

        if is_server then
            local template = setmetatable({ max = 100 }, { __index = ToughnessTemplates.psyker })

            machine.toughness = ToughnessExtension:new(context, unit, { toughness_template = template }, {})
            machine.toughness._handle_procs = function (self, wanted, recovered, reason)
                local key = reason or "<nil>"
                local sum = world.game[key] or { calls = 0, wanted = 0, overflowed = 0 }

                world.game[key] = sum
                sum.calls, sum.wanted, sum.overflowed = sum.calls + 1, sum.wanted + wanted, sum.overflowed + wanted - recovered
                ToughnessExtension._handle_procs(self, wanted, recovered, reason)
                W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler(self, wanted, recovered, reason)
            end
        else
            -- A client's extension ignores the requests and shows the bar the server sent.
            machine.toughness = {
                damage = world.missing,
                max_toughness = function () return 100 end,
                toughness_damage = function (self) return self.damage end,
                current_toughness_percent = function (self) return 1 - self.damage / 100 end,
                recover_percentage_toughness = function () return 0 end,
                recover_toughness = function () return 0 end
            }
        end

        set_extension(unit, "toughness_system", machine.toughness)
    end)

    return machine
end

-- What the server sends arrives after the delay, in order.
local function send(world, fn, ...)
    local queue = world.queue

    queue[#queue + 1] = { at = world.tick + CLIENT_DELAY, fn = fn, n = select("#", ...), ... }
end

G.RPC = setmetatable({}, { __index = function (_, name)
    return function (_, ...)
        local world = current.world
        local args = { ... }

        for i = 1, select("#", ...) do
            if type(args[i]) == "table" and #args[i] > 0 then args[i] = { unpack(args[i]) } end
        end

        send(world, function (...) world.localm.buffs[name](world.localm.buffs, 0, ...) end, unpack(args, 1, select("#", ...)))
    end
end })

local function report(world, profile, attacked_id, weakspot, result, attack_type)
    local attacked = world.localm.units[attacked_id]

    CLASS.AttackReportManager.add_attack_result({}, profile, attacked, world.localm.unit, nil, nil, weakspot, 10, result, attack_type, "full", false)
end

-- In the order of `Attack.execute`: the buff events, the melee kill's restore, the attack report.
G.require("scripts/utilities/attack/attack").execute = function (attacked, profile, ...)
    local machine, world, args = current, current.world, {}

    for i = 1, select("#", ...), 2 do
        local name, value = select(i, ...)
        args[name] = value
    end

    local id = machine.ids[attacked]
    local outcome = machine.is_server and world.outcome and world.outcome(id, profile) or {}
    local result = outcome.died and "died" or "damaged"
    local weakspot = outcome.weakspot or false

    if not machine.alive[attacked] then
        return 0, result, "full", nil, weakspot
    end

    world.attacks = world.attacks + (machine.is_server and 1 or 0)
    handle_buffs(machine.is_server, args.triggered_proc_events, profile, machine.buffs, nil, attacked, 10, 0, 10, result, nil, false, "torso", false, false, weakspot, false, args.attack_type, machine.unit, machine.unit, nil, "full", args.target_index or 0, args.target_number or 0, PLAYER_BREED, PLAYER_BREED, attacked.breed, args.damage_type, args.charge_level, nil, nil, nil, false, false, nil)

    if machine.is_server then
        if outcome.died then
            machine.alive[attacked] = nil

            if args.attack_type == "melee" then GameToughness.replenish(machine.unit, "melee_kill") end
        end

        if machine == world.localm then
            report(world, profile, id, weakspot, result, args.attack_type)
        else
            send(world, report, world, profile, id, weakspot, result, args.attack_type)
        end
    end

    return 10, result, "full", nil, weakspot
end

local world_mt = {}

world_mt.__index = world_mt

--- A mission as the host (`role` "host") or as a client of another machine ("client"), with the given talents and
-- missing Toughness. The client's own frames come first; the server runs the same frame, and what it sends arrives,
-- `CLIENT_DELAY` ticks later each, the state `state_delay` ticks after the messages. With `ticks_per_frame` the machine
-- draws a frame, and hears of the server, only every so many ticks.
local function new_world(role, rules, missing)
    local world = setmetatable({ role = role, rules = rules, missing = missing or 0, tick = 0, received = -1, queue = {}, states = {}, state_delay = 0, script = {}, late_script = {}, game = {}, attacks = 0 }, world_mt)

    world.server = new_machine(world, true, role == "client")
    world.localm = role == "client" and new_machine(world, false, false) or world.server
    world.server.toughness._toughness_damage = world.missing
    ALIVE[world.localm.unit] = true
    W.player = world.localm.player
    W.infos = {}

    mod.on_game_state_changed("enter", "StateGameplay")

    local buffs = {}

    for name in pairs(rules) do buffs[#buffs + 1] = name end

    table.sort(buffs)
    run_on(world.server, function ()
        for i = 1, #buffs do
            if loaded["scripts/settings/buff/buff_templates"][buffs[i]] then world.server.buffs:add_internally_controlled_buff(buffs[i], 0) end
        end
    end)

    world.hud = W.new_hud()
    world:run(20)

    return world
end

local function run_script(script, machine)
    local actions = script[machine.frame]

    if actions then
        for i = 1, #actions do actions[i](machine) end
    end
end

-- One tick in the order of the game's systems (extension_system_configuration.lua): the buffs handle the events of the
-- tick before, then the player's actions run, then projectiles and burning enemies hit. The unit data counts the tick last.
function world_mt:step(machine, frame)
    machine.frame, machine.t, machine.in_tick = frame, frame * STEP, true

    run_on(machine, function ()
        machine.buffs:fixed_update(machine.unit, STEP, machine.t, frame)
        run_script(self.script, machine)

        if machine.every then machine.every(machine) end

        run_script(self.late_script, machine)
    end)

    machine.in_tick = false
end

function world_mt:run(ticks)
    for _ = 1, ticks do
        self.tick = self.tick + 1

        local queue = self.queue
        local new_frame = self.tick % (self.ticks_per_frame or 1) == 0

        while new_frame and queue[1] and queue[1].at <= self.tick do
            local message = table.remove(queue, 1)

            run_on(self.localm, message.fn, unpack(message, 1, message.n))
        end

        while new_frame and self.states[1] and self.states[1].at <= self.tick do
            local state = table.remove(self.states, 1)

            self.localm.toughness.damage, self.received = state.damage, state.frame
        end

        self:step(self.localm, self.tick)

        if self.role == "client" then
            if self.tick > CLIENT_DELAY then self:step(self.server, self.tick - CLIENT_DELAY) end

            self.states[#self.states + 1] = { at = self.tick + CLIENT_DELAY + self.state_delay, damage = self.server.toughness:toughness_damage(), frame = self.server.frame }
        end

        W.t = self.localm.t

        if new_frame then self.hud:update(STEP * (self.ticks_per_frame or 1), W.t) end
    end
end

-- Runs a function in the tick `ticks` from now, on every machine that simulates the player: with the player's actions,
-- or after them where the game does that later in the tick.
function world_mt:at(ticks, fn, is_late)
    local script = is_late and self.late_script or self.script
    local frame = self.tick + ticks

    script[frame] = script[frame] or {}
    table.insert(script[frame], fn)
end

function world_mt:game_overflowed(reason)
    local sum = 0

    for key, entry in pairs(self.game) do
        if not reason or key == reason then sum = sum + entry.overflowed end
    end

    return sum
end

function world_mt:game_calls(reason)
    return self.game[reason] and self.game[reason].calls or 0
end

function world_mt:mod_overflowed()
    return Stats.overflowed + Pulses.pending_excess
end

-- Runs a case as the host and as a client, at full Toughness and with room for everything.
local function both(name, rules, fn, tolerance)
    for _, role in ipairs({ "host", "client" }) do
        for _, missing in ipairs({ 0, 95 }) do
            local world = new_world(role, rules, missing)
            local label = string.format("%s (%s, %s)", name, role, missing == 0 and "at full" or "below full")

            fn(world, label, missing == 0)
            check(label .. ": the game's overflow is counted", near(world:mod_overflowed(), world:game_overflowed(), tolerance), string.format("mod %.3f, game %.3f", world:mod_overflowed(), world:game_overflowed()))
        end
    end
end

-- ---------------------------------------------------------------------------- profiles
do
    local is_warp, is_sticky = Sources.is_warp_damage_profile, Sources.is_sticky_damage_profile or noop
    local P = DamageProfileTemplates
    local warp_types = DamageSettings.warp_damage_types
    local wrong, sticky_settings, sticky_own, elsewhere = {}, 0, {}, {}

    check("the Blaze Force Sword's last hits are warp", is_warp(P.light_force_sword_sticky_last) and is_warp(P.heavy_force_sword_sticky_last))
    check("the Purgatus staff's flames are warp", is_warp(P.default_warpfire_assault) and is_warp(P.default_warpfire_assault_burst))
    check("other flame weapons are not", not is_warp(P.default_flamer_assault) and not is_warp(P.default_flamer_assault_burst) and not is_warp(P.default_flamer_pistol_assault) and not is_warp(P.default_flamer_pistol_assault_double))
    check("chain weapons, pushes and the force sword's swing are not", not is_warp(P.heavy_chainsword_sticky_last) and not is_warp(P.light_chainaxe_sticky_last_quick) and not is_warp(P.powermaul_weapon_special) and not is_warp(P.sticky_dodge_push) and not is_warp(P.default_push) and not is_warp(P.heavy_force_sword_flat) and not is_warp(P.light_force_sword))

    -- every sweep and flame action of the game, by the type the action itself passes on
    for name, template in pairs(WeaponTemplates) do
        for action_name, action in pairs(template.actions or {}) do
            local fire = action.fire_configuration

            for _, key in ipairs({ "flamer_gas_template", "flamer_gas_template_special" }) do
                local flame = fire and fire[key]

                if flame and is_warp(flame.damage.impact.damage_profile) ~= (warp_types[fire.damage_type] == true) then wrong[#wrong + 1] = name .. "." .. action_name end
            end

            for _, key in ipairs({ "hit_stickyness_settings", "hit_stickyness_settings_special_active" }) do
                local damage = action[key] and action[key].damage

                if damage then
                    sticky_settings = sticky_settings + 1

                    for _, profile in ipairs({ damage.damage_profile, damage.last_damage_profile or damage.damage_profile }) do
                        sticky_own[profile] = true

                        if is_warp(profile) ~= (warp_types[damage.damage_type] == true) or not is_sticky(profile) then wrong[#wrong + 1] = name .. "." .. action_name end
                    end
                end
            end

            for _, key in ipairs({ "damage_profile", "damage_profile_special_active", "damage_profile_on_abort", "damage_profile_on_abort_special_active" }) do
                if action[key] then elsewhere[action[key]] = name .. "." .. action_name end
            end
        end
    end

    check("every sticky and flame profile has the type its action passes", #wrong == 0 and sticky_settings > 40, #wrong .. ": " .. table.concat(wrong, " "):sub(1, 300))

    local shared = {}

    for profile, where in pairs(elsewhere) do
        if sticky_own[profile] or is_sticky(profile) then shared[#shared + 1] = where end
    end

    check("no swing uses a stuck weapon's profile", #shared == 0, table.concat(shared, " "))
    check("the swing's own sticky_attack flag misleads", P.heavy_force_sword_flat.sticky_attack == true and not is_sticky(P.heavy_force_sword_flat))
end

-- ---------------------------------------------------------------------------- Sanctuary
local SPHERE_RULES = { psyker_sphere_shield = true, psyker_boost_allies_in_sphere = true }
local next_dome_id = 100

-- Casts a dome through the game's extension, for the player or the teammate, and lets the player stand in it.
local function stand_in_dome(world, owner_id, from, to)
    local id = next_dome_id
    local domes = {}

    next_dome_id = next_dome_id + 1
    world:at(from - CLIENT_DELAY - 1, function (machine)
        domes[machine] = ForceField:new({ is_server = machine.is_server }, add_unit(machine, id), { owner_unit = machine.units[owner_id] }, {}, id)
    end)
    world:at(from, function (machine) domes[machine]:on_player_enter(machine.unit, machine.t) end)
    world:at(to, function (machine) domes[machine]:on_player_exit(machine.unit, machine.t) end)
end

local one_tick = 0.1 * STEP * 100

for _, role in ipairs({ "host", "client" }) do
    local world = new_world(role, SPHERE_RULES)

    stand_in_dome(world, PLAYER_ID, 10, 114)
    world:run(140)
    check("own dome (" .. role .. "): 10 per second for 2 s", near(world:game_overflowed("psyker_sphere"), 20, 2 * one_tick) and near(world:mod_overflowed(), world:game_overflowed(), one_tick / 2), world:mod_overflowed() .. " of " .. world:game_overflowed())

    world = new_world(role, SPHERE_RULES)
    stand_in_dome(world, ALLY_ID, 10, 114)
    world:run(140)
    check("a teammate's dome (" .. role .. "): support received", world:game_overflowed("psyker_sphere") > 19 and world:mod_overflowed() == 0, world:mod_overflowed())

    world = new_world(role, SPHERE_RULES)
    stand_in_dome(world, PLAYER_ID, 10, 114)
    stand_in_dome(world, ALLY_ID, 10, 114)
    world:run(140)
    check("both domes at once (" .. role .. "): the own half", world:game_overflowed("psyker_sphere") > 39 and near(world:mod_overflowed(), world:game_overflowed() / 2, one_tick / 2), world:mod_overflowed() .. " of " .. world:game_overflowed())

    world = new_world(role, SPHERE_RULES, 60)
    stand_in_dome(world, PLAYER_ID, 10, 114)
    world:run(140)
    check("own dome (" .. role .. ", below full): no overflow", near(world:game_overflowed(), 0) and near(world:mod_overflowed(), 0), world:mod_overflowed())

    world = new_world(role, SPHERE_RULES)
    stand_in_dome(world, PLAYER_ID, 10, 114)
    world:at(9, function (machine) machine.buffs.has_keyword = function (_, k) return k == "prevent_toughness_replenish_except_abilities" end end)
    world:run(140)
    check("own dome (" .. role .. ") while standing in fire: still restores", near(world:mod_overflowed(), world:game_overflowed(), one_tick / 2) and world:mod_overflowed() > 19, world:mod_overflowed())

    world = new_world(role, SPHERE_RULES)
    stand_in_dome(world, PLAYER_ID, 10, 114)
    world:at(60, function (machine) machine.components.character_state.state_name = "knocked_down" end)
    world:run(140)
    check("own dome (" .. role .. ") while knocked down: refused", near(world:mod_overflowed(), world:game_overflowed(), one_tick * (role == "client" and 2 * CLIENT_DELAY + 1 or 1)) and world:mod_overflowed() < 11, world:mod_overflowed() .. " of " .. world:game_overflowed())
end

-- ---------------------------------------------------------------------------- weapons stuck in an enemy
local function new_enemy(world, id, breed)
    add_unit(world.server, id, breed or ENEMY_BREED)

    if world.localm ~= world.server then add_unit(world.localm, id, breed or ENEMY_BREED) end
end

-- One attack that hits `targets` enemies in a swing and sticks in the last one, through the game's own ticks.
-- `kill` is the hit that kills (0 none, the swing included), `weakspot` whether that hit is a weakspot hit.
local function stick(world, start, template_name, action_name, key, targets, kill, weakspot)
    local action = WeaponTemplates[template_name].actions[action_name]
    local settings = action[key or "hit_stickyness_settings"]
    local special = key ~= nil or action.damage_profile_special_active ~= nil and settings.always_sticky ~= true
    local profile = special and action.damage_profile_special_active or action.damage_profile
    local damage_type = special and action.damage_type_special_active or action.damage_type
    local first_id = 1000 + world.tick + start
    local last_id = first_id + targets - 1
    local hits = 0

    for i = 0, targets - 1 do new_enemy(world, first_id + i) end

    world.outcome = function (id)
        if id ~= last_id then return {} end

        hits = hits + 1

        return { died = hits == kill, weakspot = hits == kill and weakspot }
    end

    world:at(start, function (machine)
        for i = 1, targets do
            local target_type = type(damage_type) == "table" and (damage_type[i] or damage_type.default) or damage_type

            Attack.execute(machine.units[first_id + i - 1], profile, "target_index", i, "target_number", i, "attack_type", "melee", "damage_type", target_type)
        end

        local component = { is_sticky = true, sweep_aborted_unit = machine.units[last_id], sweep_aborted_actor_index = 1, sweep_aborted_t = machine.t, attack_direction = {} }
        local sweep = setmetatable({
            _is_server = machine.is_server, _unit_data_extension = machine.unit_data, _player = machine.player, _player_unit = machine.unit, _buff_extension = machine.buffs,
            _critical_strike_component = { is_active = false }, _first_person_component = {}, _character_state_component = machine.components.character_state,
            _action_settings = setmetatable({}, { __index = function (_, k) return k ~= "attack_direction_override" and action[k] or nil end }),
            _weapon = {}, _animation_extension = G.anything(), _num_killed_enemies = 0, _handle_stickyness = noop,
            _stop_hit_stickyness = function () machine.every = nil end
        }, { __index = ActionSweep })

        local tick_settings = setmetatable({ damage = setmetatable({ attack_direction_override = false }, { __index = settings.damage }) }, { __index = settings })

        machine.every = function ()
            if machine.t > component.sweep_aborted_t then sweep:_update_hit_stickyness(STEP, machine.t, component, tick_settings) end
        end
    end)
end

local SWORD_RULES = { psyker_toughness_on_warp_kill = true, psyker_toughness_on_melee = true }

-- name, weapon, action, settings key, hits while stuck, and how many of those give on-hit effects: the game exempts the
-- Shock Maul's and the chain weapons'
for _, case in ipairs({
    { "Blaze Force Sword light special", "forcesword_p1_m1", "action_left_diagonal_light", nil, 3, 3 },
    { "Blaze Force Sword heavy special", "forcesword_p1_m1", "action_left_heavy", nil, 3, 3 },
    { "second Blaze Force Sword light special", "forcesword_p1_m2", "action_left_diagonal_light", nil, 3, 3 },
    { "second Blaze Force Sword heavy special", "forcesword_p1_m2", "action_left_heavy", nil, 3, 3 },
    { "Shock Maul special", "powermaul_p1_m1", "action_special_action", nil, 5, 0 },
    { "chain axe heavy", "chainaxe_p1_m2", "action_heavy_1", nil, 3, 0 },
    { "chain axe heavy special", "chainaxe_p1_m2", "action_heavy_1", "hit_stickyness_settings_special_active", 4, 0 }
}) do
    local name, template_name, action_name, key, ticks, restoring = unpack(case, 1, 6)
    local is_force_sword = template_name:find("forcesword") ~= nil

    both(name .. " without a kill", SWORD_RULES, function (world, label, at_full)
        stick(world, 5, template_name, action_name, key, 3, 0)
        world:run(120)
        check(label .. ": game restores", world.attacks == 3 + ticks and world:game_calls("psyker_melee_toughness") == 1 + restoring, world:game_calls("psyker_melee_toughness"))
        check(label .. ": amount", near(world:mod_overflowed(), at_full and 2.5 * (1 + restoring) or 0), world:mod_overflowed())
    end)

    both(name .. " killing with the last hit", SWORD_RULES, function (world, label, at_full)
        stick(world, 5, template_name, action_name, key, 1, 1 + ticks)
        world:run(120)
        check(label .. ": Soulstealer only for the force sword", world:game_calls("talent_toughness_2") == (is_force_sword and 1 or 0) and world:game_calls("melee_kill") == 1, world:game_calls("talent_toughness_2"))
        check(label .. ": amount", near(world:mod_overflowed(), at_full and 2.5 * (1 + restoring) + 5 + (is_force_sword and 7.5 or 0) or 0), world:mod_overflowed())
    end)

    both(name .. " killing with a weakspot hit", SWORD_RULES, function (world)
        stick(world, 5, template_name, action_name, key, 1, 1 + ticks, true)
        world:run(320)
    end, 0.35)
end

-- dodging out of the enemy ends it with a push, a hit of its own that no weapon exempts
for _, case in ipairs({ { "forcesword_p1_m1", "action_left_heavy", 3 }, { "chainsword_p1_m1", "action_left_heavy", 2 } }) do
    both("dodging out with " .. case[1], SWORD_RULES, function (world, label)
        stick(world, 5, case[1], case[2], nil, 1, 0)
        world:at(30, function (machine)
            machine.components.character_state.state_name = "dodging"
            machine.components.character_state.entered_t = machine.t
        end)
        world:run(100)
        check(label .. ": game restores", world:game_calls("psyker_melee_toughness") == case[3], world:game_calls("psyker_melee_toughness"))
    end)
end

-- plain swings keep their one restore, also right after a special's last hit
both("two swings after a special", SWORD_RULES, function (world, label)
    stick(world, 5, "forcesword_p1_m1", "action_left_diagonal_light", nil, 1, 0)
    world:run(36)

    for i = 0, 5 do new_enemy(world, 500 + i) end

    for swing = 0, 1 do
        world:at(5 + swing * 20, function (machine)
            for i = 1, 3 do Attack.execute(machine.units[500 + swing * 3 + i - 1], DamageProfileTemplates.light_force_sword, "target_index", i, "attack_type", "melee", "damage_type", "metal_slashing_light") end
        end)
    end

    world:run(60)
    check(label .. ": game restores", world:game_calls("psyker_melee_toughness") == 6, world:game_calls("psyker_melee_toughness"))
end)

-- ---------------------------------------------------------------------------- Purgatus staff
for _, case in ipairs({ { "forcestaff_p2_m1", "action_shoot_flame", 1 }, { "forcestaff_p2_m1", "action_shoot_charged_flame", 1 }, { "flamer_p1_m1", "action_shoot", 0 }, { "flamer_p1_m1", "action_shoot_braced", 0 } }) do
    local template_name, action_name, restores = unpack(case)
    local fire = WeaponTemplates[template_name].actions[action_name].fire_configuration

    both(template_name .. " " .. action_name, { psyker_toughness_on_warp_kill = true }, function (world, label, at_full)
        for i = 1, 3 do new_enemy(world, 600 + i) end

        world.outcome = function (id) return { died = id == 602 } end

        for i = 1, 3 do
            world:at(5 * i, function (machine)
                -- the action deals its damage on the server only
                if machine.is_server then FlamerAction.damage_target(machine.unit, machine.units[600 + i], 1, nil, fire.damage_type, false, fire.flamer_gas_template, {}, machine.buffs) end
            end)
        end

        world:run(60)
        check(label .. ": one kill of three hits", world.attacks == 3 and world:game_calls("talent_toughness_2") == restores, world:game_calls("talent_toughness_2"))
        check(label .. ": amount", near(world:mod_overflowed(), at_full and 7.5 * restores or 0), world:mod_overflowed())
    end)
end

-- ---------------------------------------------------------------------------- locked Brain Burst target
-- A component whose unit field holds the network id, as the unit data does: it reads nil once the unit is gone.
local function unit_component(machine)
    local data = {}

    return setmetatable({}, {
        __index = function (_, k) return data[k] and machine.units[data[k]] end,
        __newindex = function (_, k, v) data[k] = v and machine.ids[v] or nil end
    })
end

local LOCK_ON = WeaponTemplates.psyker_smite.actions.action_charge_target_lock_on

-- The game's lock-on action on every machine, holding the charge on one enemy until the case removes it.
local function lock_on(world, start, id)
    world:at(start, function (machine)
        local targeting = { unit = machine.units[id] }
        local component = unit_component(machine)
        local module = setmetatable({
            _action_settings = LOCK_ON, _component = component, _player_unit = machine.unit, _unit_data_extension = machine.unit_data,
            _smart_targeting_extension = { targeting_data = function () return targeting end }
        }, { __index = SmiteTargetingModule })

        component.target_unit_1 = targeting.unit

        local charge = { charge_level = 0 }
        local start_t = machine.t
        local action = setmetatable({
            _action_settings = LOCK_ON, _is_server = machine.is_server, _player_unit = machine.unit, _buff_extension = machine.buffs, _targeting_module = module,
            _action_module_target_finder = component, _action_module_charge_component = charge, _target_locked = LOCK_ON.target_locked, _attack_target = false, _time_on_target = 0,
            _overload_module = { fixed_update = noop }, _charge_module = { fixed_update = function () charge.charge_level = math.min((machine.t - start_t) / 1, 1) end }
        }, { __index = ActionSmiteTargeting })

        machine.lock = { action = action, charge = charge, targeting = targeting, component = component }
        machine.every = function () action:fixed_update(STEP, machine.t, machine.t - start_t, machine.frame) end
    end)
end

-- Somebody else kills the target `ticks` from now: it is dead and its network unit is gone. A client hears of it later.
local function kill_target(world, ticks, id, next_id)
    local server_frame = world.tick + ticks

    world:at(ticks, function (machine)
        if not machine.is_server then return end

        machine.lock.targeting.unit = next_id and machine.units[next_id]
        remove_unit(machine, id)

        if machine ~= world.localm then
            send(world, function ()
                world.localm.lock.targeting.unit = next_id and world.localm.units[next_id]
                remove_unit(world.localm, id)
                world.heard = world.localm.frame - server_frame
            end)
        end
    end)
end

-- A client hears of the death with the charge 12 ticks further on, so in that short time before the half it counts a
-- restore the server did not give. The cases stay clear of it.
for _, case in ipairs({ { "after 60 % of the charge", 32, 1 }, { "after 15 % of the charge", 8, 0 } }) do
    local name, ticks, restores = unpack(case)

    both("locked Brain Burst target dies " .. name, { psyker_toughness_on_warp_kill = true }, function (world, label, at_full)
        new_enemy(world, 700)
        lock_on(world, 5, 700)
        kill_target(world, 5 + ticks, 700)
        world:run(100)
        check(label .. ": game restores", world:game_calls("talent_toughness_2") == restores, world:game_calls("talent_toughness_2"))
        check(label .. ": amount", near(world:mod_overflowed(), at_full and 7.5 * restores or 0), world:mod_overflowed())
    end)
end

for _, role in ipairs({ "host", "client" }) do
    local world = new_world(role, { psyker_toughness_on_warp_kill = true }, 5)

    new_enemy(world, 705)
    lock_on(world, 5, 705)
    kill_target(world, 40, 705)
    world:run(100)
    check("locked Brain Burst target (" .. role .. ") with 5 missing: 2.5 overflow", near(world:game_overflowed(), 2.5) and near(world:mod_overflowed(), 2.5), world:mod_overflowed())
end

do
    local world = new_world("host", { psyker_toughness_on_warp_kill = true }, 10)

    new_enemy(world, 706)
    lock_on(world, 5, 706)
    kill_target(world, 40, 706)
    -- something else restores 5 in the same tick, before the game gives Soulstealer's 7.5
    world:at(40, function (machine) machine.toughness._toughness_damage = 5 end)
    world:run(100)
    check("locked Brain Burst target (host): another rise of the bar is not taken for its own", near(world:game_overflowed(), 2.5) and near(world:mod_overflowed(), 2.5), world:mod_overflowed())
end

both("locked Brain Burst target dies with another in sight", { psyker_toughness_on_warp_kill = true }, function (world, label)
    new_enemy(world, 710)
    new_enemy(world, 711)
    lock_on(world, 5, 710)
    kill_target(world, 40, 710, 711)
    world:run(100)
    check(label .. ": the lock moves on, no restore", world:game_calls("talent_toughness_2") == 0)
end)

both("locked Brain Burst target dies without Soulstealer", { psyker_toughness_on_melee = true }, function (world)
    new_enemy(world, 720)
    lock_on(world, 5, 720)
    kill_target(world, 40, 720)
    world:run(100)
end)

-- The server's correction can reach a client together with the death. The client then runs its last frames again
-- before the next one, and the action queues the event in there and not again afterwards.
for _, resimulated in ipairs({ true, false }) do
    local world = new_world("client", { psyker_toughness_on_warp_kill = true })
    local events = { normal = 0, resimulated = 0 }
    local client = world.localm
    local queue_event = client.buffs.add_proc_event

    client.buffs.add_proc_event = function (self, event, params)
        if event == "on_hit" then
            local kind = client.unit_data.is_resimulating and "resimulated" or "normal"
            events[kind] = events[kind] + 1
        end

        return queue_event(self, event, params)
    end

    new_enemy(world, 730)
    lock_on(world, 5, 730)
    kill_target(world, 40, 730)
    world:run(100 - 56)

    local function run_again()
        local frame, t = client.frame, client.t

        client.unit_data.is_resimulating = true

        for i = 2 * CLIENT_DELAY, 1, -1 do
            client.frame, client.t, client.in_tick = frame - i, (frame - i) * STEP, true
            run_on(client, function ()
                client.buffs:fixed_update(client.unit, STEP, client.t, client.frame)
                if client.every then client.every(client) end
            end)
        end

        client.unit_data.is_resimulating = false
        client.frame, client.t, client.in_tick = frame, t, false
    end

    if resimulated then
        -- run on to the message, then correct in the same frame, before the client's own
        for i = 1, #world.queue + 20 do
            if not client.units[730] then break end

            local message = world.queue[1]
            local at = message and message.at or 0

            if at == world.tick + 1 then
                while world.queue[1] and world.queue[1].at == at do
                    local due = table.remove(world.queue, 1)
                    run_on(client, due.fn, unpack(due, 1, due.n))
                end

                if not client.units[730] then run_again() break end
            end

            world:run(1)
        end
    else
        world:run(20)
        run_again()
    end

    world:run(60)
    check("one event per lock, " .. (resimulated and "in the frames run again" or "in a normal frame"), events.normal == (resimulated and 0 or 1) and events.resimulated == (resimulated and 1 or 0), events.normal .. " / " .. events.resimulated)
    check("and one restore for it", world:game_calls("talent_toughness_2") == 1 and near(world:mod_overflowed(), 7.5), world:mod_overflowed())
end

-- only a warp kill without an attack counts from the event
do
    local world = new_world("host", { psyker_toughness_on_warp_kill = true })
    local before = world:mod_overflowed()

    for _, params in ipairs({
        { attack_result = "damaged", damage_type = "smite" },
        { attack_result = "died", damage_type = "physical" },
        { attack_result = "died" },
        { attack_result = "died", damage_type = "smite", damage_profile = DamageProfileTemplates.psyker_smite_kill }
    }) do
        CLASS.PlayerUnitBuffExtension.add_proc_event(world.server.buffs, "on_hit", params)
    end

    CLASS.PlayerUnitBuffExtension.add_proc_event({}, "on_hit", { attack_result = "died", damage_type = "smite" })
    CLASS.PlayerUnitBuffExtension.add_proc_event(world.server.buffs, "on_hit", nil)
    check("hits, other kills and attacks with a report do not count from the event", world:mod_overflowed() == before, world:mod_overflowed() - before)
    check("no warnings from the events", #W.warnings == 0, table.concat(W.warnings, "; "))
end

-- ---------------------------------------------------------------------------- Psychic Leeching
local LEECHING = { psyker_empowered_grenades_passive = true, psyker_empowered_grenades_toughness_on_attack = true, psyker_empowered_grenades_stack_on_elite_kills = true }
local LEECHING_CHARGED_UP = { psyker_empowered_grenades_passive = true, psyker_empowered_grenades_toughness_on_attack = true, psyker_empowered_grenades_stack_on_elite_kills = true, psyker_empowered_grenades_increased_max_stacks = true }
local LEECHING_IMPROVED = { psyker_empowered_grenades_passive_improved = true, psyker_empowered_grenades_toughness_on_attack = true, psyker_empowered_grenades_stack_on_elite_kills = true }
local WITHOUT_LEECHING = { psyker_empowered_grenades_passive = true, psyker_empowered_grenades_stack_on_elite_kills = true }
local SMITE = WeaponTemplates.psyker_chain_lightning.actions
local next_elite = 5000

-- the game's chance on other kills is 10 %; the cases charge up with Elite kills only
G.math.random = function () return 1 end

local function new_elites(world, count)
    local ids = {}

    for i = 1, count or 0 do
        ids[i], next_elite = next_elite, next_elite + 1
        new_enemy(world, ids[i], ELITE_BREED)
    end

    return ids
end

-- Something else than the blitz kills an Elite: a projectile or a burn, after the player's actions of the tick.
local function elite_kill(world, ticks)
    local id = new_elites(world, 1)[1]

    world:at(ticks, function (machine)
        if machine.is_server then
            world.outcome = function () return { died = true } end
            Attack.execute(machine.units[id], DamageProfileTemplates.default_lasgun_killshot, "attack_type", "ranged", "damage_type", "laser")
        end
    end, true)
end

local function smite_start(action)
    return function (machine) ActionChainLightning._handle_buffs_start({ _action_settings = action, _buff_extension = machine.buffs, _player_unit = machine.unit }) end
end

-- The game's own end of a cast. On the server its last hit kills the given enemies first.
local function smite_finish(action, ids)
    return function (machine)
        local cast = setmetatable({
            _action_settings = action, _is_server = machine.is_server, _buff_extension = machine.buffs, _player_unit = machine.unit, _weapon = {},
            _clear_initial_targets = noop, _handle_modules_and_components_finish = noop,
            _deal_damage = function ()
                machine.world.outcome = function () return { died = true } end

                for i = 1, #ids do Attack.execute(machine.units[ids[i]], action.damage_profile, "attack_type", "ranged", "damage_type", action.damage_type) end
            end
        }, { __index = ActionChainLightning })

        ActionChainLightning.finish(cast, "hold_input_released", {}, machine.t, 1, action, nil)
    end
end

local function cast_smite(world, start, finish, action, kills)
    world:at(start, smite_start(action or SMITE.action_spread))
    world:at(finish, smite_finish(action or SMITE.action_spread, new_elites(world, kills)))
end

local function throw(world, ticks, action, projectile_template)
    world:at(ticks, function (machine)
        ActionSpawnProjectile._proc_buffs({
            _action_settings = action, _player_unit = machine.unit, _buff_extension = machine.buffs, _action_component = { num_shots_fired = 1 },
            _projectile_template = function () return projectile_template or action.projectile_template end
        })
    end)
end

local function brain_burst(world, ticks, kills)
    local id = new_elites(world, 1)[1]

    world:at(ticks, function (machine)
        world.outcome = function () return { died = kills } end
        ActionDamageTarget._deal_damage({
            _action_settings = WeaponTemplates.psyker_smite.actions.action_use_power, _player_unit = machine.unit, _buff_extension = machine.buffs, _is_server = machine.is_server, _weapon = {},
            _action_module_target_finder_component = { target_unit_1 = machine.units[id] }
        }, 1)
    end)
end

local function leeching(name, rules, expected, fn)
    both("Psychic Leeching: " .. name, rules, function (world, label, at_full)
        fn(world)
        world:run(200)
        check(label .. ": game restores", world:game_calls("<nil>") == expected, world:game_calls("<nil>"))

        if expected * 20 <= 95 then check(label .. ": amount", near(world:mod_overflowed(), at_full and expected * 20 or 0), world:mod_overflowed()) end
    end)
end

leeching("a Smite cast with a charge", LEECHING, 1, function (world) elite_kill(world, 2) cast_smite(world, 30, 80) end)
leeching("a charged Smite cast", LEECHING, 1, function (world) elite_kill(world, 2) cast_smite(world, 30, 80, SMITE.action_spread_charged) end)
leeching("a Smite cast with the improved keystone", LEECHING_IMPROVED, 1, function (world) elite_kill(world, 2) cast_smite(world, 30, 80) cast_smite(world, 100, 120) end)
leeching("a Smite cast without one", LEECHING, 0, function (world) cast_smite(world, 30, 80) end)
leeching("the next cast has no charge left", LEECHING, 1, function (world) elite_kill(world, 2) cast_smite(world, 30, 60) cast_smite(world, 61, 90) cast_smite(world, 100, 120) end)
leeching("a charge gained during a cast without one is used up unseen", LEECHING, 0, function (world) cast_smite(world, 10, 60) elite_kill(world, 25) cast_smite(world, 90, 120) end)
leeching("a second charge gained in time serves the next cast", LEECHING_CHARGED_UP, 2, function (world) elite_kill(world, 2) cast_smite(world, 30, 80) elite_kill(world, 40) cast_smite(world, 110, 140) cast_smite(world, 160, 180) end)
leeching("a kill at the most charges adds none", LEECHING, 1, function (world) elite_kill(world, 2) elite_kill(world, 10) cast_smite(world, 40, 70) cast_smite(world, 90, 120) end)
leeching("Brain Burst with a charge, then without", LEECHING, 1, function (world) elite_kill(world, 2) brain_burst(world, 30) brain_burst(world, 70) end)
leeching("three Assail throws with three charges, then one without", LEECHING_CHARGED_UP, 3, function (world)
    for i = 1, 3 do elite_kill(world, i * 4) end
    for i = 0, 3 do throw(world, 40 + i * 20, WeaponTemplates.psyker_throwing_knives.actions[i % 2 == 0 and "action_rapid_right" or "action_rapid_left"]) end
end)
leeching("fast throws use the charges a client still sees", LEECHING_CHARGED_UP, 2, function (world)
    for i = 1, 2 do elite_kill(world, i * 4) end
    for i = 0, 3 do throw(world, 40 + i * 3, WeaponTemplates.psyker_throwing_knives.actions.action_rapid_zoomed, ProjectileTemplates.psyker_throwing_knives_aimed_piercing) end
end)
leeching("the Surge Staff and other projectiles use none", LEECHING, 0, function (world)
    elite_kill(world, 2)

    for _, action in pairs(WeaponTemplates.forcestaff_p3_m1.actions) do
        if action.kind == "chain_lightning" then cast_smite(world, 30, 60, action) end
    end

    throw(world, 70, {}, ProjectileTemplates.force_staff_ball)
end)
leeching("without the talent", WITHOUT_LEECHING, 0, function (world) elite_kill(world, 2) cast_smite(world, 30, 80) end)

-- Kills in the very tick of a use. What the last hit of a Smite cast kills comes before the end of the cast, so the end
-- takes the new charge at once. What a Brain Burst or anything else kills in that tick comes after the use.
leeching("the last hit's charge is used up by the end of the cast", LEECHING, 0, function (world) cast_smite(world, 10, 50, nil, 1) cast_smite(world, 80, 120) end)
leeching("the last hit adds none at the most charges", LEECHING, 1, function (world) elite_kill(world, 2) cast_smite(world, 30, 70, nil, 3) cast_smite(world, 100, 140) end)
leeching("the last hit gives two charges", LEECHING_CHARGED_UP, 1, function (world) cast_smite(world, 10, 50, nil, 2) cast_smite(world, 80, 120) cast_smite(world, 140, 170) end)
leeching("a Brain Burst's kill gives the charge for the next", LEECHING, 3, function (world) brain_burst(world, 10, true) brain_burst(world, 50, true) brain_burst(world, 90, true) brain_burst(world, 130) brain_burst(world, 170) end)
leeching("a knife hits an Elite in the tick of the next throw", LEECHING, 2, function (world)
    elite_kill(world, 2)

    for i = 0, 2 do throw(world, 30 + i * 30, WeaponTemplates.psyker_throwing_knives.actions.action_rapid_left) end

    elite_kill(world, 30)
end)
leeching("an Elite burns to death in the tick a cast starts", LEECHING, 1, function (world) cast_smite(world, 20, 60) elite_kill(world, 20) cast_smite(world, 90, 120) elite_kill(world, 80) end)

for _, setup in ipairs({ { "one charge", LEECHING }, { "three charges", LEECHING_CHARGED_UP } }) do
    for _, role in ipairs({ "host", "client" }) do
        for ticks_per_frame = 1, 3 do
            local label = string.format("Psychic Leeching (%s, %s, %d ticks per frame): ", role, setup[1], ticks_per_frame)
            local world = new_world(role, setup[2])

            world.ticks_per_frame = ticks_per_frame

            for i = 0, 9 do cast_smite(world, 10 + i * 61, 40 + i * 61, nil, 1) end

            world:run(700)
            check(label .. "ten Smite casts whose last hit kills an Elite", world:game_calls("<nil>") == 0 and world:mod_overflowed() == 0, world:mod_overflowed())

            world = new_world(role, setup[2])
            world.ticks_per_frame = ticks_per_frame

            for i = 1, 3 do elite_kill(world, i * 5) end
            for i = 0, 9 do brain_burst(world, 41 + i * 37, true) end

            world:run(500)
            check(label .. "ten Brain Bursts that kill Elites", world:game_calls("<nil>") == 10 and near(world:mod_overflowed(), 200), world:mod_overflowed())
        end
    end
end

-- a slow frame brings the end of a charge's buff together with the frame of the use that took it
for _, role in ipairs({ "host", "client" }) do
    for ticks_per_frame = 2, 4 do
        local world = new_world(role, LEECHING_CHARGED_UP)

        world.ticks_per_frame = ticks_per_frame

        for i = 1, 3 do elite_kill(world, i * 8) end

        brain_burst(world, 60)
        cast_smite(world, 80, 81)
        throw(world, 100, WeaponTemplates.psyker_throwing_knives.actions.action_rapid_left)
        cast_smite(world, 120, 140)
        world:run(200)
        check("Psychic Leeching (" .. role .. ", " .. ticks_per_frame .. " ticks per frame)", world:game_calls("<nil>") == 3 and near(world:mod_overflowed(), 60), world:mod_overflowed())
    end
end

-- the server's state comes later than its messages: a stack is gone before the use that took it counts
for state_delay = 1, 3 do
    local world = new_world("client", LEECHING_CHARGED_UP)

    world.state_delay = state_delay

    for i = 1, 3 do elite_kill(world, i * 8) end
    for i = 0, 3 do throw(world, 40 + i * 3, WeaponTemplates.psyker_throwing_knives.actions.action_rapid_left) end

    world:run(120)
    check("Psychic Leeching (client, state " .. state_delay .. " ticks late)", world:game_calls("<nil>") == 3 and near(world:mod_overflowed(), 60), world:mod_overflowed())
end

-- the replenish stat buffs, refused restores and frames run again
for _, role in ipairs({ "host", "client" }) do
    local world = new_world(role, LEECHING)

    elite_kill(world, 2)
    cast_smite(world, 30, 60)
    world:at(29, function (machine)
        local stat_buffs = setmetatable({ toughness_replenish_modifier = 1.25, toughness_replenish_multiplier = 0.7 }, { __index = machine.buffs:stat_buffs() })
        machine.buffs.stat_buffs = function () return stat_buffs end
    end)
    world:run(100)
    check("Psychic Leeching (" .. role .. ") is scaled by the replenish stat buffs", near(world:game_overflowed(), 17.5) and near(world:mod_overflowed(), 17.5), world:mod_overflowed())

    world = new_world(role, LEECHING)
    elite_kill(world, 2)
    elite_kill(world, 90)
    cast_smite(world, 30, 60)
    cast_smite(world, 120, 150)
    world:at(20, function (machine) machine.buffs.has_keyword = function (_, k) return machine.fire and k == "prevent_toughness_replenish_except_abilities" or false end machine.fire = true end)
    world:at(70, function (machine) machine.fire = false end)
    world:run(200)
    check("Psychic Leeching (" .. role .. ") refused in fire still takes the charge", world:game_calls("<nil>") == 1 and near(world:mod_overflowed(), 20), world:mod_overflowed())

    world = new_world(role, LEECHING, 5)
    elite_kill(world, 2)
    cast_smite(world, 30, 60)
    world:run(100)
    check("Psychic Leeching (" .. role .. ") with 5 missing: 15 overflow", near(world:game_overflowed(), 15) and near(world:mod_overflowed(), 15), world:mod_overflowed())
end

do
    local world = new_world("client", LEECHING)

    elite_kill(world, 2)
    world:at(30, function (machine)
        if not machine.is_server then
            machine.unit_data.is_resimulating = true
            smite_start(SMITE.action_spread)(machine)
            machine.unit_data.is_resimulating = false
        end
    end)
    world:run(60)
    check("Psychic Leeching: a cast in frames run again is not counted twice", world:mod_overflowed() == 0, world:mod_overflowed())

    -- a hit of another kind is no blitz use
    world = new_world("host", LEECHING)
    elite_kill(world, 2)
    world:run(20)
    CLASS.PlayerUnitBuffExtension.add_proc_event(world.server.buffs, "on_action_damage_target", { damage_type = "physical" })
    check("Psychic Leeching: another action's damage restores nothing", world:mod_overflowed() == 0, world:mod_overflowed())

    -- the server took a charge for a use the client only saw in frames run again
    world = new_world("client", LEECHING)
    elite_kill(world, 2)
    world:at(30, function (machine)
        machine.unit_data.is_resimulating = not machine.is_server
        smite_start(SMITE.action_spread)(machine)
        smite_finish(SMITE.action_spread, {})(machine)
        machine.unit_data.is_resimulating = false
    end)
    cast_smite(world, 70, 100)
    world:run(150)
    check("Psychic Leeching: a charge used unseen is not used again", world:game_calls("<nil>") == 1 and world:mod_overflowed() == 0, world:mod_overflowed())
end

-- Long random fights: the count of charges never drifts away from the server's. A client cannot tell whether a kill in the
-- tick a Smite cast ends came from its last hit or after it, and takes it for the last hit's. So in the fights of a client
-- other kills keep clear of that tick.
local BLITZES = {
    { "Smite", function (world, at, taken)
        local length = math.random(15, 90)

        cast_smite(world, at, at + length, nil, math.random() < 1 / 3 and 1 or 0)
        taken[at + length] = true

        return length + math.random(15, 60)
    end },
    { "Brain Burst", function (world, at)
        brain_burst(world, at, math.random() < 0.5)

        return math.random(40, 120)
    end },
    { "Assail", function (world, at)
        throw(world, at, WeaponTemplates.psyker_throwing_knives.actions.action_rapid_left)

        if math.random() < 0.3 then elite_kill(world, at) end

        return math.random(10, 60)
    end }
}

for _, blitz in ipairs(BLITZES) do
    for _, setup in ipairs({ { "one charge", LEECHING }, { "three charges", LEECHING_CHARGED_UP } }) do
        for _, role in ipairs({ "host", "client" }) do
            local worst, total = 0, 0

            for seed = 1, 6 do
                math.randomseed(seed)

                local world = new_world(role, setup[2])
                local taken = {}
                local at = 10

                while at < 5000 do at = at + blitz[2](world, at, taken) end

                at = 5

                while at < 5000 do
                    elite_kill(world, role == "client" and taken[at] and at + 1 or at)
                    at = at + math.random(10, 200)
                end

                world:run(5100)
                total = total + world:game_calls("<nil>")
                worst = math.max(worst, math.abs(world:mod_overflowed() - world:game_overflowed()) / math.max(world:game_overflowed(), 1))
            end

            check(string.format("Psychic Leeching in random fights (%s, %s, %s)", blitz[1], role, setup[1]), total > 100 and worst < 1e-9, string.format("%d restores, worst error %.1f %%", total, worst * 100))
        end
    end
end

-- ---------------------------------------------------------------------------- Quietude
-- The server corrects a client: the Peril is set back to the corrected tick and the ticks since then run again, with
-- the same Peril reports.
local QUIETUDE = { psyker_toughness_on_vent = true, psyker_toughness_on_warp_generation = true }

for _, case in ipairs({ { "quelling 60 % of Peril", 1, -0.01, "toughness_on_vent" }, { "building up 60 % of Peril", 0.2, 0.01, "toughness_on_warp_generation" } }) do
    for _, role in ipairs({ "host", "client" }) do
        for corrections = 0, role == "client" and 5 or 0, 5 do
            local name, from, change, reason = unpack(case)
            local world = new_world(role, QUIETUDE)
            local label = string.format("Quietude: %s (%s, %d corrections)", name, role, corrections)
            local history = {}

            for _, machine in ipairs({ world.server, world.localm }) do machine.components.warp_charge.current_percentage = from end

            -- the first update takes in the Peril the case starts with
            world:run(CLIENT_DELAY + 2)

            local game_before, mod_before = world:game_overflowed(), world:mod_overflowed()

            local function peril_tick(machine)
                local component = machine.components.warp_charge

                if change < 0 then
                    WarpCharge.decrease_immediate(-change, component, machine.unit)
                else
                    WarpCharge.increase_immediate(machine.t, 1, component, { warp_charge_percent = change }, machine.unit)
                end
            end

            for i = 1, 60 do
                world:at(i, function (machine)
                    if machine == world.localm then history[machine.frame] = machine.components.warp_charge.current_percentage end

                    peril_tick(machine)
                end)
            end

            for i = 1, 60 do
                world:run(1)

                if corrections > 0 and i % 12 == 0 then
                    local client = world.localm
                    local frame, t = client.frame, client.t

                    client.components.warp_charge.current_percentage = history[frame - 5]
                    client.unit_data.is_resimulating = true

                    for again = frame - 5, frame do
                        client.frame, client.t, client.in_tick = again, again * STEP, true
                        run_on(client, function ()
                            client.buffs:fixed_update(client.unit, STEP, client.t, again)
                            peril_tick(client)
                        end)
                    end

                    client.unit_data.is_resimulating = false
                    client.frame, client.t, client.in_tick = frame, t, false
                end
            end

            world:run(40)
            check(label .. ": 24", near(world:game_overflowed(reason) - game_before, 24) and near(world:mod_overflowed() - mod_before, 24), string.format("mod %.2f, game %.2f", world:mod_overflowed() - mod_before, world:game_overflowed(reason) - game_before))
        end
    end
end

-- ---------------------------------------------------------------------------- solo comparison
do
    local world = new_world("host", { psyker_empowered_grenades_passive = true, psyker_empowered_grenades_toughness_on_attack = true, psyker_empowered_grenades_stack_on_elite_kills = true, psyker_toughness_on_warp_kill = true, psyker_toughness_on_melee = true })

    elite_kill(world, 2)
    cast_smite(world, 30, 60)
    world:run(90)
    stick(world, 5, "forcesword_p1_m1", "action_left_diagonal_light", nil, 1, 4)
    world:run(100)
    mod.on_game_state_changed("exit", "StateGameplay")

    local text = table.concat(W.infos, "\n")

    check("Psychic Leeching compared under <nil>", text:find("truth reason=<nil> calls=1 wanted=20.0 recovered=0.0 overflowed=20.0 | mod events=1 wanted=20.0 overflowed=20.0", 1, true) ~= nil, text)
    check("Soulstealer compared under its reason", text:find("truth reason=talent_toughness_2 calls=1 wanted=7.5 recovered=0.0 overflowed=7.5 | mod events=1 wanted=7.5 overflowed=7.5", 1, true) ~= nil, text)
    check("Warp Expenditure compared under its reason", text:find("truth reason=psyker_melee_toughness calls=4 wanted=10.0 recovered=0.0 overflowed=10.0 | mod events=4 wanted=10.0 overflowed=10.0", 1, true) ~= nil, text)

    world = new_world("host", SPHERE_RULES)
    stand_in_dome(world, PLAYER_ID, 10, 114)
    world:run(140)
    mod.on_game_state_changed("exit", "StateGameplay")
    text = table.concat(W.infos, "\n")

    local calls = world:game_calls("psyker_sphere")

    check("the own dome compared under its own key, not as ally support", calls > 100 and text:find(string.format("truth reason=psyker_sphere_own calls=%d wanted=%.1f recovered=0.0 overflowed=%.1f | mod events=%d wanted=%.1f", calls, calls * one_tick, calls * one_tick, calls, calls * one_tick), 1, true) ~= nil, text)
end

check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
