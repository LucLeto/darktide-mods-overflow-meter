-- Checks the Veteran restores that the audit of 2026-12-30 found missing, against the game's own code: On Your
-- Toes for every way a weapon is drawn, Target Down! for a Focus Target that dies without a `died` report, and
-- Field Improvisation when hosting. Each runs once with this machine as the server and once as a client that
-- hears of the server LATENCY later and runs its last frames again when the server corrects it. The game's
-- side is real: the talents' buff templates, the weapon draw, the stunned state, a dropped luggable, the ranged
-- stance, minion deaths, the Combustion mark, both health extensions, the Medi-Pack and the Toughness extension.
-- Needs the decompiled game source beside this repository, or its path in DARKTIDE_SOURCE.
-- Usage: luajit -joff gaps_veteran.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1] or (here .. "/../..")
local SRC = (os.getenv("DARKTIDE_SOURCE") or (root .. "/../Darktide-Source-Code")) .. "/"
local TICK = 1 / 52
local LATENCY = 0.1
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local function near(a, b)
    return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-6
end

local function eq(name, got, want)
    check(name, near(got, want), tostring(got) .. ", expected " .. tostring(want))
end

local source_file = io.open(SRC .. "scripts/utilities/luggable.lua", "rb")

if not source_file then
    print("skipped: no game source (set DARKTIDE_SOURCE)")
    print("passed=0 failed=0")
    os.exit(0)
end

source_file:close()

-- ---------------------------------------------------------------------------- the game's code
-- Files named here are the game's; every other one it requires, and the engine, is a stand-in that accepts
-- anything.
local REAL = {
    ["scripts/foundation/utilities/table"] = true,
    ["scripts/foundation/utilities/class"] = true,
    ["scripts/settings/ability/special_rules_settings"] = true,
    ["scripts/settings/boss/grudge_marks/grudge_marks_settings"] = true,
    ["scripts/settings/buff/buff_settings"] = true,
    ["scripts/settings/buff/archetype_buff_templates/veteran_buff_templates"] = true,
    ["scripts/settings/buff/grudge_marks_buff_templates"] = true,
    ["scripts/settings/damage/attack_settings"] = true,
    ["scripts/settings/damage/disorientation_settings"] = true,
    ["scripts/settings/player_character/player_character_constants"] = true,
    ["scripts/settings/toughness/toughness_settings"] = true,
    ["scripts/extension_systems/ability/actions/action_veteran_combat_ability"] = true,
    ["scripts/extension_systems/character_state_machine/character_states/player_character_state_stunned"] = true,
    ["scripts/extension_systems/health/health_extension"] = true,
    ["scripts/extension_systems/health/health_extension_base"] = true,
    ["scripts/extension_systems/health/health_system"] = true,
    ["scripts/extension_systems/health/husk_health_extension"] = true,
    ["scripts/extension_systems/proximity/side_relation_gameplay_logic/proximity_heal"] = true,
    ["scripts/extension_systems/toughness/player_unit_toughness_extension"] = true,
    ["scripts/extension_systems/visual_loadout/utilities/player_unit_visual_loadout"] = true,
    ["scripts/managers/minion/minion_death_manager"] = true,
    ["scripts/utilities/attack/player_unit_status"] = true,
    ["scripts/utilities/fixed_frame"] = true,
    ["scripts/utilities/luggable"] = true,
    ["scripts/utilities/toughness/toughness"] = true
}

local stand_in_mt = {}

local function stand_in()
    return setmetatable({}, stand_in_mt)
end

stand_in_mt.__index = function (t, k)
    local v = stand_in()

    rawset(t, k, v)

    return v
end
stand_in_mt.__call = stand_in
stand_in_mt.__lt = function () return false end
stand_in_mt.__le = function () return false end

for _, operator in ipairs({ "__add", "__sub", "__mul", "__div", "__unm", "__concat" }) do
    stand_in_mt[operator] = stand_in
end

--- The world of the running test (see `new_world`).
local world

local G = setmetatable({}, { __index = _G })

G._G = G
G.table = setmetatable({ clear = function (t) for key in pairs(t) do t[key] = nil end end }, { __index = table })
G.math = setmetatable({ clamp = function (v, a, b) return math.max(a, math.min(b, v)) end }, { __index = math })
G.settings = function (_, t) return t end
G.Script = {
    new_map = function () return {} end,
    new_array = function () return {} end,
    new_table = function () return {} end
}

for _, name in ipairs({ "Unit", "World", "Vector3", "Vector3Box", "Quaternion", "QuaternionBox", "Color", "Log", "EngineOptimized", "CLASS", "POSITION_LOOKUP" }) do
    G[name] = stand_in()
end

local blackboard = { stagger = { num_triggered_staggers = 0 } }

G.BLACKBOARDS = setmetatable({}, { __index = function () return blackboard end })
G.NetworkConstants = { toughness = { min = 0, max = 2047 }, fixed_time_offset_unset = 0 }

-- What the server writes to a game object; a client reads it LATENCY later.
G.GameSession = {
    set_game_object_field = function (_, id, field, value)
        if id then
            world.send(function () id[field] = value end)
        end
    end,
    game_object_field = function (_, id, field) return id[field] end
}

local minion_death = {}
local side = {
    name = function () return "villains" end,
    valid_enemy_player_units = {},
    player_units = {}
}
local game_systems = {
    side_system = {
        side_by_unit = setmetatable({}, { __index = function () return side end }),
        get_side_from_name = function () return side end
    }
}
local quiet = stand_in()

G.Managers = {
    event = quiet,
    stats = quiet,
    time = { time = function () return world.W.t end },
    state = {
        extension = {
            latest_fixed_t = function () return world.W.t end,
            system = function (_, name) return game_systems[name] or quiet end
        },
        difficulty = quiet,
        game_mode = { default_wielded_slot_name = function () return "slot_primary" end },
        game_session = { fixed_time_step = TICK, is_server = function () return world.acting_as_server end },
        minion_spawn = { despawn_minion = function (_, unit) world.despawn(unit) end },
        pacing = setmetatable({ tension = function () return 100 end }, stand_in_mt),
        player_unit_spawn = { owner = function () return nil end },
        unit_spawner = { game_object_id_or_level_index = function () return false, 1 end }
    }
}

local loaded = {
    ["scripts/utilities/breed"] = {
        is_player = function (breed) return breed and breed.is_player or false end,
        unit_breed_or_nil = function () return nil end
    },
    ["scripts/extension_systems/blackboard/utilities/blackboard"] = {
        write_component = function () return world.death_component end
    },
    ["scripts/utilities/health"] = { add = function () return 0 end },
    -- Its gore needs the engine; the death itself is the manager's.
    ["scripts/utilities/minion_death"] = { die = function (...) return minion_death.manager:die(...) end },
    ["scripts/extension_systems/character_state_machine/character_states/utilities/accelerated_local_space_movement"] = {
        wanted_movement = function () return 0, 0, 0, 0, false, true, false end,
        refresh_local_move_variables = function () end
    },
    ["scripts/extension_systems/character_state_machine/character_states/utilities/health_state_transitions"] = { poll = function () return nil end },
    ["scripts/extension_systems/character_state_machine/character_states/utilities/disruptive_state_transition"] = { poll = function () return nil end },
    ["scripts/extension_systems/character_state_machine/character_states/utilities/intoxicated_movement"] = {
        update = function (_, _, _, _, _, direction, speed) return direction, speed end,
        initialize_component = function () end
    }
}

G.require = function (path)
    if path == "table.fatshark" then
        error("engine only")
    end

    if loaded[path] == nil then
        if REAL[path] or path:find("scripts/settings/talent/", 1, true) then
            local file = assert(io.open(SRC .. path .. ".lua", "rb"), path)
            local code = file:read("*a"):gsub("^\239\187\191", "")

            file:close()

            loaded[path] = true
            loaded[path] = setfenv(assert(loadstring(code, "@" .. path .. ".lua")), G)() or true
        else
            loaded[path] = stand_in()
        end
    end

    return loaded[path]
end

G.require("scripts/foundation/utilities/table")
G.require("scripts/foundation/utilities/class")

G.class("ActionAbilityBase").start = function () end
G.class("PlayerCharacterStateBase").on_enter = function () end
G.require("scripts/extension_systems/health/health_extension_base")

local SPECIALIST = G.require("scripts/settings/buff/archetype_buff_templates/veteran_buff_templates").veteran_weapon_switch_passive_buff
local FOCUS_TARGET = G.require("scripts/settings/buff/archetype_buff_templates/veteran_buff_templates").veteran_improved_tag
local COMBUSTION = G.require("scripts/settings/buff/grudge_marks_buff_templates").grudge_mark_combustion
local Loadout = G.require("scripts/extension_systems/visual_loadout/utilities/player_unit_visual_loadout")
local Luggable = G.require("scripts/utilities/luggable")
local Stunned = G.require("scripts/extension_systems/character_state_machine/character_states/player_character_state_stunned")
local CombatAbility = G.require("scripts/extension_systems/ability/actions/action_veteran_combat_ability")
local HealthExtension = G.require("scripts/extension_systems/health/health_extension")
local HealthSystem = G.require("scripts/extension_systems/health/health_system")
local HuskHealthExtension = G.require("scripts/extension_systems/health/husk_health_extension")
local MinionDeathManager = G.require("scripts/managers/minion/minion_death_manager")
local ProximityHeal = G.require("scripts/extension_systems/proximity/side_relation_gameplay_logic/proximity_heal")
local ToughnessExtension = G.require("scripts/extension_systems/toughness/player_unit_toughness_extension")
local Toughness = G.require("scripts/utilities/toughness/toughness")

-- The mod's hook on the replenish runs before the original, on the machine that restores.
local replenish_percentage = Toughness.replenish_percentage

Toughness.replenish_percentage = function (unit, ...)
    if unit == world.P.unit then
        world.W.Toughness.replenish_percentage(unit, ...)
    end

    return replenish_percentage(unit, ...)
end

-- ---------------------------------------------------------------------------- world
local F = dofile(here .. "/fakes.lua")
local MELEE, RANGED, GRENADE, UNARMED, LUGGABLE = "slot_primary", "slot_secondary", "slot_grenade_ability", "slot_unarmed", "slot_luggable"
local WEAPONS = {
    [MELEE] = { keywords = { "melee" } },
    [RANGED] = { keywords = { "ranged" } },
    [GRENADE] = { keywords = { "grenade" } },
    [UNARMED] = { keywords = { "unarmed" } },
    [LUGGABLE] = { keywords = { "luggable" } }
}
local PROFILE = { name = "plain" }
local YOUR_TOES = { veteran_weapon_switch_replenish_toughness = true }
local TARGET_DOWN = { veteran_improved_tag_dead_bonus = true }
local TAG = "enemy_over_here_veteran"

local function noop() end

--- Adds one restore to a list of sums by reason or label.
local function add(sums, key, wanted, overflowed)
    local sum = sums[key]

    if not sum then
        sum = { calls = 0, wanted = 0, overflowed = 0 }
        sums[key] = sum
    end

    sum.calls = sum.calls + 1
    sum.wanted = sum.wanted + wanted
    sum.overflowed = sum.overflowed + overflowed
end

--- Starts a mission. When not hosting, the server has its own copy of the player and of every enemy, and what
-- it sends arrives LATENCY later.
-- @param host whether this machine is the server
-- @param rules the build's talent rules
-- @param o optional `tiers`, `damage` (missing Toughness), `keystone` (the buff template the server runs) and
-- `report_delay` (how much later than the rest attack reports arrive)
local function new_world(host, rules, o)
    o = o or {}

    local W = dofile(here .. "/env.lua")(root)
    local A = { W = W, mod = W.mod, host = host, game = {}, counted = {}, acting_as_server = true, server_buffs = {} }
    local mail, husks = {}, {}

    world = A
    W.t = 100
    HEALTH_ALIVE = {}

    --- Sends something to the client, which gets it `delay` seconds later than usual.
    A.send = function (deliver, delay)
        if host then
            deliver()
        else
            local t, i = W.t + LATENCY + (delay or 0), #mail + 1

            while mail[i - 1] and mail[i - 1].t > t do
                i = i - 1
            end

            table.insert(mail, i, { t = t, deliver = deliver })
        end
    end

    local P = F.make_player(W, "veteran", { max = 100, damage = o.damage or 0, tiers = o.tiers, rules = rules })

    A.P = P
    P.ally1.ext.toughness_system.recover_percentage_toughness = function () return 0 end
    P.ally2.ext.toughness_system.recover_percentage_toughness = function () return 0 end

    local stat_buffs, keywords = P.buff.sb, P.buff.keywords

    stat_buffs.toughness, stat_buffs.toughness_bonus, stat_buffs.toughness_bonus_flat, stat_buffs.movement_speed = 0, 1, 0, 1

    --- Gives one copy of the player what the game's code needs to draw weapons and queue buff events.
    local function complete(unit, buff, components)
        components.inventory = { wielded_slot = MELEE, [LUGGABLE] = "not_equipped" }

        for _, name in ipairs({ "slot_secondary", "combat_ability", "weapon_action", LUGGABLE }) do
            components[name] = {}
        end

        local loadout = { NO_WIELDED_SLOT = "none", UNEQUIPPED_SLOT = "not_equipped" }

        function loadout:weapon_template_from_slot(slot) return WEAPONS[slot] end
        function loadout:wield_slot(slot) components.inventory.wielded_slot = slot end
        function loadout:unwield_slot() components.inventory.wielded_slot = "none" end
        function loadout:unequip_item_from_slot(slot) components.inventory[slot] = "not_equipped" end

        local ext = unit.ext

        ext.visual_loadout_system = loadout
        ext.weapon_system = setmetatable({ toughness_template = function () return nil end }, stand_in_mt)
        ext.animation_system, ext.action_input_system, ext.fx_system, ext.attack_intensity_system = quiet, quiet, quiet, quiet
        ext.health_system = { is_alive = function () return true end, max_health = function () return 200 end, reduce_permanent_damage = noop }
        ext.unit_data_system.write_component = ext.unit_data_system.read_component
        ext.unit_data_system._breed = { is_player = true }

        function ext.ability_system:get_current_ability_name() return "ability" end

        buff.queue = {}

        function buff:request_proc_event_param_table() return {} end

        function buff:add_proc_event(event, params)
            self.queue[#self.queue + 1] = { event = event, params = params }

            if unit == P.unit then
                CLASS.PlayerUnitBuffExtension.add_proc_event(self, event, params)
            end
        end

        function buff:add_externally_controlled_buff() return nil, 1 end

        buff.remove_externally_controlled_buff = noop
        buff.add_internally_controlled_buff = noop
        buff.add_internally_controlled_buff_with_stacks = noop
        HEALTH_ALIVE[unit] = true
    end

    complete(P.unit, P.buff, P.components)

    local S = P

    if host then
        P.buff._is_server = true
    else
        local buff = F.buff_ext()
        local components = {
            character_state = P.components.character_state,
            assisted_state_input = P.components.assisted_state_input,
            disabled_character_state = P.components.disabled_character_state,
            talent_resource = { current_resource = 0 }
        }

        buff.sb, buff.keywords, buff._is_server = stat_buffs, keywords, true
        S = { unit = { name = "server_unit" }, buff = buff, components = components }
        S.unit.ext = {
            buff_system = buff,
            talent_system = P.talent,
            unit_data_system = F.unit_data_ext(components),
            ability_system = F.ability_ext(2),
            coherency_system = F.coherency_ext({})
        }
        S.unit.ext.coherency_system.units[S.unit] = true
        complete(S.unit, buff, components)
    end

    A.S = S
    side.valid_enemy_player_units = { S.unit }
    side.player_units = { S.unit }

    -- The game's Toughness extension of the server's copy.
    local toughness = setmetatable({}, { __index = ToughnessExtension })

    toughness._unit, toughness._is_server, toughness._total_amount_restored = S.unit, true, 0
    toughness._toughness_template = { max = 100, recovery_percentages = { melee_kill = 0.05 } }
    toughness:_initialize_toughness(toughness._toughness_template)
    toughness._toughness_damage = o.damage or 0
    toughness._buff_extension, toughness._weapon_extension = S.buff, S.unit.ext.weapon_system
    toughness._character_state_component, toughness._assisted_state_input_component = S.components.character_state, S.components.assisted_state_input

    toughness._handle_procs = function (self, amount, recovered, reason)
        if amount > 0 then
            add(A.game, reason or "<nil>", amount, amount - recovered)
        end

        if host then
            W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler(self, amount, recovered, reason)
        end

        return ToughnessExtension._handle_procs(self, amount, recovered, reason)
    end

    S.unit.ext.toughness_system = toughness
    A.toughness = toughness

    if host then
        P.toughness = toughness
    end

    local record_mod = W.mod._debug_truth.record_mod

    W.mod._debug_truth.record_mod = function (source, wanted, overflowed)
        add(A.counted, source, wanted, overflowed)

        return record_mod(source, wanted, overflowed)
    end

    minion_death.manager = setmetatable({ _unit_id_or_level_index = {} }, { __index = MinionDeathManager })
    A.death_component = { attack_direction = { store = noop } }

    --- Lets the server run a buff template on a unit.
    A.add_server_buff = function (template, unit, data)
        local context = { unit = unit, is_server = true, buff_extension = unit.ext.buff_system, player = {}, template = template }

        data = data or {}
        A.server_buffs[#A.server_buffs + 1] = { template = template, unit = unit, data = data, context = context }

        return data, context
    end

    if o.keystone then
        o.keystone.start_func(A.add_server_buff(o.keystone, S.unit))
    end

    W.mod.on_game_state_changed("enter", "StateGameplay")

    local hud = W.new_hud()
    local sent_resource, sent_damage
    local actions = {}

    --- Runs the client's own actions since a moment again, as `PlayerUnitDataExtension` does when the server
    -- corrects it.
    local function run_again(since)
        local first = #actions + 1

        while actions[first - 1] and actions[first - 1].t > since do
            first = first - 1
        end

        if not actions[first] then
            return
        end

        for name, value in pairs(actions[first].inventory) do
            P.components.inventory[name] = value
        end

        P.unit.ext.unit_data_system.is_resimulating, A.acting_as_server = true, false

        for i = first, #actions do
            actions[i].action(P)
        end

        P.unit.ext.unit_data_system.is_resimulating, A.acting_as_server = false, true
    end

    --- One frame with one fixed tick: what arrived, the players' actions, the server's buffs, the clients'
    -- view of the enemies, and the HUD.
    A.tick = function (action)
        W.t = W.t + TICK

        while mail[1] and mail[1].t <= W.t do
            table.remove(mail, 1).deliver()
        end

        if action then
            action()
        end

        for i = 1, #A.server_buffs do
            local entry = A.server_buffs[i]

            if entry.template.update_func then
                entry.template.update_func(entry.data, entry.context, TICK, W.t)
            end
        end

        local queue = S.buff.queue

        S.buff.queue, P.buff.queue = {}, {}

        if host then
            P.buff.queue = S.buff.queue
        end

        for i = 1, #queue do
            for j = 1, #A.server_buffs do
                local entry = A.server_buffs[j]
                local proc_func = entry.unit == S.unit and entry.template.specific_proc_func[queue[i].event]

                if proc_func then
                    proc_func(queue[i].params, entry.data, entry.context, W.t)
                end
            end
        end

        if A.medi_pack then
            A.medi_pack:update(TICK, W.t)
        end

        if not host then
            local resource, damage, t = S.components.talent_resource.current_resource, toughness:toughness_damage(), W.t

            if resource ~= sent_resource or damage ~= sent_damage then
                local is_correction = resource ~= sent_resource

                sent_resource, sent_damage = resource, damage

                A.send(function ()
                    P.components.talent_resource.current_resource, P.toughness.damage = resource, damage

                    if is_correction then
                        run_again(t)
                    end
                end)
            end

            HealthSystem._update_is_dead_status_husk({ _husk_health_extensions = husks }, TICK, W.t)
        end

        hud:update(TICK, W.t)
    end

    A.run = function (seconds)
        for _ = 1, math.ceil(seconds / TICK) do
            A.tick()
        end
    end

    --- Runs an action of the player: predicted on a client, and the server's own copy.
    A.act = function (action)
        A.tick(function ()
            if not host then
                local inventory = {}

                for name, value in pairs(P.components.inventory) do
                    inventory[name] = value
                end

                actions[#actions + 1] = { t = W.t, action = action, inventory = inventory }
                A.acting_as_server = false
                action(P)
                A.acting_as_server = true
            end

            action(S)
        end)
    end

    --- Spawns an enemy with the game's health extension, and its husk on a client.
    A.spawn = function (tags)
        local breed = { name = "enemy", tags = tags or {}, hit_zones = {}, challenge_rating = 0 }
        local object, keywords_of_enemy = {}, {}
        local server = {
            keywords = keywords_of_enemy,
            ext = {
                unit_data_system = F.unit_data_ext({}, breed),
                buff_system = {
                    keywords = function () return keywords_of_enemy end,
                    has_keyword = function (_, keyword) return keywords_of_enemy[keyword] or false end,
                    has_buff_using_buff_template = function () return false end,
                    request_proc_event_param_table = function () return nil end,
                    add_externally_controlled_buff = function () return nil, 1 end
                },
                behavior_system = quiet,
                navigation_system = { is_using_smart_object = function () return false end }
            }
        }

        server.ext.health_system = HealthExtension:new({}, server, { health = 1000 }, object)
        server.ext.health_system:game_object_initialized({}, object)
        A.death_component.is_dead = false

        local enemy = { server = server, client = server }

        if not host then
            enemy.client = { ext = { unit_data_system = F.unit_data_ext({}, breed) } }
            enemy.client.ext.health_system = HuskHealthExtension:new({}, enemy.client, {}, {}, object, 1)
            husks[enemy.client] = enemy.client.ext.health_system
        end

        HEALTH_ALIVE[server], HEALTH_ALIVE[enemy.client] = true, true
        ALIVE[server], ALIVE[enemy.client] = true, true
        A.enemies = A.enemies or {}
        A.enemies[server] = enemy

        return enemy
    end

    --- Removes an enemy without a death.
    A.despawn = function (server)
        local enemy = A.enemies[server]

        for _, unit in pairs(enemy) do
            HEALTH_ALIVE[unit], ALIVE[unit], husks[unit] = nil, nil, nil
            unit.ext = {}
        end
    end

    --- The server's report of an attack to every machine.
    A.report = function (enemy, attack_type, result, attacker)
        A.send(function ()
            CLASS.AttackReportManager.add_attack_result({}, PROFILE, enemy.client, attacker or P.unit, nil, nil, false, 10, result, attack_type, 1, false)
        end, o.report_delay)
    end

    --- Hands a dead enemy to the death manager and takes its object away, as the death action and
    -- `MinionDeathManager.update` do.
    -- @param delay optional, see `A.send`
    A.remove_dead = function (enemy, delay)
        A.send(function ()
            CLASS.MinionDeathManager.set_dead({}, enemy.client, 1, "torso", PROFILE.name, true)

            enemy.client.ext.health_system, husks[enemy.client] = nil, nil
        end, delay)
    end

    --- Kills an enemy, in the order of the game's `Attack.execute`: the death, the attacker's `on_kill`, the
    -- melee restore, the report. Called within a tick.
    A.kill = function (enemy, attack_type, attacker)
        minion_death.manager:die(enemy.server, attacker or S.unit, {}, nil, "torso", PROFILE, attack_type, nil, false, nil)

        if not attacker then
            S.buff:add_proc_event("on_kill", { attacked_unit = enemy.server })

            if attack_type == "melee" then
                Toughness.replenish(S.unit, "melee_kill")
            end
        end

        A.report(enemy, attack_type, "died", attacker)
    end

    --- Draws a weapon by hand: the unwield action, whose draw comes in the same tick. The mod followed that
    -- action before and does not now; it still starts, for whatever hooks it.
    A.draw = function (slot)
        A.act(function (copy)
            local loadout = copy.unit.ext.visual_loadout_system
            local unwield_start = CLASS.ActionUnwield.start

            if copy == P and unwield_start then
                unwield_start({ _player_unit = P.unit, _action_unwield_component = { slot_to_wield = slot }, _visual_loadout_extension = loadout }, {}, W.t)
            end

            Loadout.wield_slot(slot, copy.unit, W.t)
        end)
    end

    --- Uses the combat ability through the game's action.
    A.use_ability = function (tweak_data)
        A.act(function (copy)
            local ext = copy.unit.ext
            local wielded_slot = copy.components.inventory.wielded_slot

            CombatAbility.start(setmetatable({
                _player_unit = copy.unit,
                _is_server = copy == S,
                _inventory_component = copy.components.inventory,
                _visual_loadout_extension = ext.visual_loadout_system,
                _talent_extension = ext.talent_system,
                _unit_data_extension = ext.unit_data_system,
                _combat_ability_component = copy.components.combat_ability,
                _inventory_slot_secondary_component = copy.components.slot_secondary,
                _ability_template_tweak_data = tweak_data,
                trigger_anim_event = noop
            }, { __index = CombatAbility }), {}, W.t, 1, {})

            if copy == P then
                CLASS.ActionVeteranCombatAbility.start({ _player_unit = P.unit, _ability_template_tweak_data = tweak_data, _inventory_component = { wielded_slot = wielded_slot } }, {}, W.t)
            end
        end)
    end

    --- Tags an enemy for Focus Target.
    A.tag = function (enemy)
        A.tick(function ()
            S.buff:add_proc_event("on_tag_unit", { tagger_unit = S.unit, tag_name = TAG, unit = enemy.server })
            A.send(function () CLASS.SmartTagSystem._create_tag_locally({}, 1, TAG, P.unit, enemy.client) end)
        end)
    end

    A.run(0.5)

    return A
end

--- Checks that the mod counted a source exactly as the game restored it.
local function same(name, A, reason, calls, wanted, overflowed)
    A.run(0.6)

    local game = A.game[reason] or { calls = 0, wanted = 0, overflowed = 0 }
    local counted = A.counted[reason] or { calls = 0, wanted = 0, overflowed = 0 }
    local figures = string.format("game %d calls %.4f of %.4f, mod %d calls %.4f of %.4f", game.calls, game.overflowed, game.wanted, counted.calls, counted.overflowed, counted.wanted)

    check(name .. ": the game restores as expected", (calls == nil or game.calls == calls) and near(game.wanted, wanted) and near(game.overflowed, overflowed), figures)
    check(name .. ": the mod counts the same", counted.calls == game.calls and near(counted.wanted, game.wanted) and near(counted.overflowed, game.overflowed), figures)
    check(name .. ": no warnings", #A.W.warnings == 0, table.concat(A.W.warnings, "; "))
end

--- How long after the hit that stuns the melee key is pressed, within the 0.05 to 0.25 s in which the stunned
-- state draws the weapon itself.
local STUN_TIME = 0.06

--- Runs one tick of the game's stunned state with the melee key pressed.
local function melee_key_while_stunned(A, copy)
    local ext = copy.unit.ext
    local state = {
        _inventory_component = copy.components.inventory,
        _visual_loadout_extension = ext.visual_loadout_system,
        _stunned_character_state_component = { disorientation_type = "toughness_melee", start_time = A.W.t - STUN_TIME, actions_interrupted = true },
        _character_state_component = { entered_t = A.W.t - STUN_TIME },
        _action_input_extension = { peek_next_input = function () return "wield", "wield_1" end },
        _should_hang_on_ledge = function () return false end,
        _update_move_method = noop
    }

    Stunned.fixed_update(setmetatable(state, {
        __index = function (_, key) return Stunned[key] or key ~= "_previous_frame_state" and quiet or nil end
    }), copy.unit, TICK, A.W.t, {}, 0)
end

local TOES, TAG_REASON, MEDI_PACK = "veteran_weapon_switch", "veteran_tag", "proximity_heal"
local NOT_WIELDING_STANCE = { class_tag = "ranger" }
local STANCE = { class_tag = "ranger", wield_secondary_slot = true }
local KILLS_WITH = { [MELEE] = "melee", [RANGED] = "ranged", [GRENADE] = "explosion", [UNARMED] = "buff" }

for _, host in ipairs({ true, false }) do
    local as = host and "host, " or "client, "

    local function toes(o)
        o = o or {}
        o.keystone = SPECIALIST

        return new_world(host, YOUR_TOES, o)
    end

    --- Kills an enemy with what is in hand. The client may hear of it only after what happens next.
    local function kill_now(A, attack_type)
        A.tick(function () A.kill(A.spawn(), attack_type or KILLS_WITH[A.S.components.inventory.wielded_slot]) end)
    end

    --- Kills an enemy with what is in hand and waits until the client has heard of it.
    local function kill(A, attack_type)
        kill_now(A, attack_type)
        A.run(LATENCY + 2 * TICK)
    end

    -- ------------------------------------------------------------------------ On Your Toes
    -- 1. By hand, both ways.
    local A = toes()
    kill(A, "melee")
    A.draw(RANGED)
    kill(A, "ranged")
    A.draw(MELEE)
    same(as .. "a draw by hand on each side", A, TOES, 2, 40, 40)

    -- 2. The melee key while a stun blocks actions: the stunned state draws the weapon itself.
    A = toes()
    A.draw(RANGED)
    kill(A, "ranged")
    A.act(function (copy) melee_key_while_stunned(A, copy) end)
    check(as .. "stun: the melee weapon is in hand", A.P.components.inventory.wielded_slot == MELEE and A.S.components.inventory.wielded_slot == MELEE)
    same(as .. "a draw out of a stun", A, TOES, 1, 20, 20)

    -- 3. A luggable is dropped, which draws the melee weapon.
    A = toes()
    A.draw(RANGED)
    kill(A, "ranged")
    A.act(function (copy)
        copy.components.inventory[LUGGABLE] = "luggable"
        Loadout.wield_slot(LUGGABLE, copy.unit, A.W.t)
    end)
    A.run(1)
    A.act(function (copy) Luggable.drop_luggable(A.W.t, copy.unit, copy.components.inventory, copy.unit.ext.visual_loadout_system, false) end)
    same(as .. "a draw after a dropped luggable", A, TOES, 1, 20, 20)

    -- 4. The stance draws the ranged weapon and queues two events for it.
    A = toes()
    kill(A, "melee")
    A.use_ability(STANCE)
    check(as .. "stance: the ranged weapon is in hand", A.P.components.inventory.wielded_slot == RANGED)
    same(as .. "the stance's own draw", A, TOES, 1, 20, 20)

    A = toes()
    kill(A, "melee")
    A.use_ability(NOT_WIELDING_STANCE)
    same(as .. "a stance that draws nothing", A, TOES, 0, 0, 0)

    -- 5. Taking the same weapon back in hand spends nothing and pays nothing; the stacks stay for the other one.
    A = toes()
    kill(A, "melee")
    A.act(function (copy) Loadout.wield_slot(UNARMED, copy.unit, A.W.t) end)
    A.act(function (copy) Loadout.wield_slot(MELEE, copy.unit, A.W.t) end)
    same(as .. "back in hand after a ladder", A, TOES, 0, 0, 0)
    A.draw(RANGED)
    same(as .. "the stacks outlast the ladder", A, TOES, 1, 20, 20)

    -- 6. By way of the grenade the counter keeps showing spent stacks.
    A = toes()
    kill(A, "melee")
    A.draw(GRENADE)
    A.draw(MELEE)
    same(as .. "grenade and back", A, TOES, 0, 0, 0)
    A.draw(GRENADE)
    A.draw(RANGED)
    A.run(4)
    check(as .. "the counter still shows the spent stack", A.P.components.talent_resource.current_resource == 1)
    A.draw(MELEE)
    same(as .. "spent stacks do not pay again", A, TOES, 1, 20, 20)

    -- 7. A kill with the grenade in hand charges nothing.
    A = toes()
    A.draw(GRENADE)
    kill(A, "explosion")
    A.draw(RANGED)
    A.draw(MELEE)
    same(as .. "a kill with a grenade in hand", A, TOES, 0, 0, 0)

    -- 8. Each side once in 3 s.
    A = toes()
    for _ = 1, 3 do
        kill(A, "melee")
        A.draw(RANGED)
        kill(A, "ranged")
        A.draw(MELEE)
        A.run(1.2)
    end
    same(as .. "3 s cooldown on each side", A, TOES, 4, 80, 80)

    -- 9. Partly below full, with a replenish bonus, and refused.
    A = toes({ damage = 13 })
    kill(A, "melee")
    A.draw(RANGED)
    same(as .. "8 missing after the kill", A, TOES, 1, 20, 12)
    eq(as .. "8 missing: nothing else overflows", A.mod._stats.overflowed, 12)

    A = toes()
    A.P.buff.sb.toughness_replenish_modifier = 1.5
    kill(A, "melee")
    A.draw(RANGED)
    same(as .. "a replenish bonus counts", A, TOES, 1, 30, 30)

    A = toes()
    kill(A, "melee")
    A.P.buff.keywords.prevent_toughness_replenish_except_abilities = true
    A.draw(RANGED)
    same(as .. "refused in gas", A, TOES, 0, 0, 0)
    A.P.buff.keywords.prevent_toughness_replenish_except_abilities = nil
    kill(A, "ranged")
    A.draw(MELEE)
    kill(A, "melee")
    A.draw(RANGED)
    same(as .. "a refused restore starts the cooldown", A, TOES, 1, 20, 20)

    -- 10. The next weapon is in hand before a client hears of the kill. Attack reports come with the other news,
    -- or a little after it.
    -- A kill report that comes after the bar already shows the restore: there was room, so nothing overflows.
    if not host then
        for _, report_delay in ipairs({ 0, 0.05, 0.1 }) do
            A = toes({ damage = 25, report_delay = report_delay })
            kill_now(A, "melee")
            A.run(0.02)
            A.draw(RANGED)
            A.run(1)
            same(as .. "report " .. report_delay .. " s after the bar, with room", A, TOES, 1, 20, 0)
        end
    end

    for _, report_delay in ipairs({ 0, 0.03 }) do
        local late = as .. "report " .. report_delay .. " s late, "

        --- Kills with one weapon in hand and then takes others, each `pause` seconds after the last.
        local function kill_and_draw(first, slots, o, pause)
            o = o or {}
            o.report_delay = report_delay

            local B = toes(o)

            if first ~= MELEE then
                B.draw(first)
            end

            kill_now(B)

            for i = 1, #slots do
                B.run(pause or 0.02)
                B.draw(slots[i])
            end

            return B
        end

        same(late .. "melee kill, gun", kill_and_draw(MELEE, { RANGED }), TOES, 1, 20, 20)
        same(late .. "gun kill, melee weapon", kill_and_draw(RANGED, { MELEE }), TOES, 1, 20, 20)
        same(late .. "melee kill, grenade, gun", kill_and_draw(MELEE, { GRENADE, RANGED }), TOES, 1, 20, 20)
        same(late .. "8 missing after the kill", kill_and_draw(MELEE, { RANGED }, { damage = 13 }), TOES, 1, 20, 12)

        for _, slot in ipairs({ GRENADE, UNARMED }) do
            local B = kill_and_draw(MELEE, { slot })
            B.run(1)
            B.draw(MELEE)
            same(late .. slot .. " and back", B, TOES, 0, 0, 0)
            B.draw(RANGED)
            same(late .. slot .. " and back, gun", B, TOES, 1, 20, 20)
        end

        -- The cooldown counts from draw to draw, however late the kill is known: here two ticks short of 3 s.
        local B = kill_and_draw(MELEE, { RANGED })
        B.run(1)
        B.draw(MELEE)
        B.run(98.5 * TICK)
        kill_now(B)
        B.draw(RANGED)
        B.run(0.5)
        same(late .. "drawn just before the cooldown ends", B, TOES, 1, 20, 20)
    end

    -- Two draws within a round trip: the frames run again make up for the late report.
    A = toes()
    kill_now(A)
    A.run(0.02)
    A.draw(RANGED)
    A.run(0.02)
    A.draw(MELEE)
    same(as .. "kill, gun and back at once", A, TOES, 1, 20, 20)

    -- A blow with the gun charges the melee weapon. The gun cannot strike sooner than this after its draw.
    A = toes()
    A.draw(RANGED)
    A.run(0.36)
    kill(A, "melee")
    same(as .. "a blow with the gun does not pay for the gun", A, TOES, 0, 0, 0)
    A.draw(MELEE)
    same(as .. "a blow with the gun", A, TOES, 1, 20, 20)

    -- A fight: every swap comes at any moment after the last kill, a third of them by way of something else.
    for seed = 1, 3 do
        math.randomseed(seed)
        A = toes({ report_delay = seed == 3 and 0.03 or 0 })

        for _ = 1, 400 do
            local slot = A.S.components.inventory.wielded_slot

            for _ = 1, math.random(3) do
                A.run(0.4 + math.random() * 0.3)
                kill_now(A)
            end

            A.run(math.random() * (seed == 1 and 0.5 or 0.1))

            if math.random(3) == 1 then
                A.draw(math.random(2) == 1 and GRENADE or UNARMED)
                A.run(math.random() * 0.5)

                if math.random(2) == 1 then
                    A.draw(slot)
                    A.run(math.random() * 0.5)
                end
            end

            A.draw(slot == MELEE and RANGED or MELEE)
        end

        check(as .. "fight " .. seed .. ": enough restores to mean something", A.game[TOES].calls > 150, A.game[TOES].calls)
        same(as .. "fight " .. seed, A, TOES, nil, A.game[TOES].wanted, A.game[TOES].wanted)
    end

    -- 11. Any order of kills and draws.
    math.randomseed(20261230)
    A = toes()

    local actions = {
        function () kill(A) end,
        function () kill(A) end,
        function () A.draw(MELEE) end,
        function () A.draw(RANGED) end,
        function () A.draw(GRENADE) end,
        function () A.act(function (copy) Loadout.wield_slot(UNARMED, copy.unit, A.W.t) end) end,
        function () if A.P.components.inventory.wielded_slot ~= RANGED then A.use_ability(STANCE) end end,
        function () A.run(math.random() * 2) end
    }
    local trace, wrong = {}, nil

    for i = 1, 1500 do
        local action = math.random(#actions)

        trace[#trace + 1] = action
        actions[action]()
        A.tick()

        if not wrong and (A.game[TOES] and A.game[TOES].calls or 0) ~= (A.counted[TOES] and A.counted[TOES].calls or 0) then
            wrong = i .. ": " .. table.concat(trace, " ", math.max(1, i - 12), i)
        end
    end

    check(as .. "1500 random kills and draws", not wrong, wrong)
    check(as .. "random: enough restores to mean something", A.game[TOES].calls > 50, A.game[TOES].calls)
    same(as .. "random", A, TOES, nil, A.game[TOES].wanted, A.game[TOES].wanted)

    -- ------------------------------------------------------------------------ Target Down!
    local function focus(seconds, o)
        o = o or {}
        o.keystone = FOCUS_TARGET

        local B = new_world(host, TARGET_DOWN, o)

        B.run(seconds or 0)

        local enemy = B.spawn({ monster = true })

        B.stacks = B.S.components.talent_resource.current_resource
        B.tag(enemy)
        B.run(LATENCY + 2 * TICK)

        return B, enemy
    end

    -- 1. Combustion burns its own bearer to death: no attack, no report. Its body goes one server frame later,
    -- and a client may take in both at once (`delay` one tick less).
    local function burn_to_death(B, enemy, delay)
        enemy.server.ext.health_system._damage = 999
        B.add_server_buff(COMBUSTION, enemy.server, { next_self_damage_t = B.W.t })
        B.tick()
        check(as .. "Combustion: the boss is dead", not HEALTH_ALIVE[enemy.server])
        B.tick(function () B.remove_dead(enemy, delay) end)
        B.run(LATENCY + 4 * TICK)
    end

    local B, enemy = focus(5)
    burn_to_death(B, enemy)
    check(as .. "Focus Target: several stacks", B.stacks >= 3, B.stacks)
    same(as .. "Target Down! for a boss that burned to death", B, TAG_REASON, 1, 5 * B.stacks, 5 * B.stacks)

    B, enemy = focus(5)
    burn_to_death(B, enemy, -TICK)
    same(as .. "Target Down! for a boss whose death and removal come at once", B, TAG_REASON, 1, 5 * B.stacks, 5 * B.stacks)

    B, enemy = focus(5, { damage = 4 })
    burn_to_death(B, enemy)
    same(as .. "the same with 4 missing", B, TAG_REASON, 1, 5 * B.stacks, 5 * B.stacks - 4)

    -- 2. A scripted death: the enemy dies, but the report says `damaged` (attack.lua, `_handle_attack`). Its body
    -- stays for a while, and the player tags the next enemy meanwhile.
    B, enemy = focus(5)
    B.tick(function ()
        minion_death.manager:die(enemy.server, B.S.unit, {}, nil, "torso", PROFILE, "ranged", nil, false, nil)
        B.report(enemy, "ranged", "damaged")
    end)
    B.run(1)
    B.tag(B.spawn())
    B.run(1)
    B.tick(function () B.remove_dead(enemy) end)
    same(as .. "Target Down! for a scripted death", B, TAG_REASON, 1, 5 * B.stacks, 5 * B.stacks)

    -- 3. Ordinary deaths still count once, whoever kills.
    B, enemy = focus(5)
    B.tick(function () B.kill(enemy, "ranged") end)
    B.tick(function () B.remove_dead(enemy) end)
    same(as .. "Target Down! for an own kill", B, TAG_REASON, 1, 5 * B.stacks, 5 * B.stacks)

    B, enemy = focus(5)
    B.tick(function () B.kill(enemy, "ranged", { name = "teammate" }) end)
    B.tick(function () B.remove_dead(enemy) end)
    same(as .. "Target Down! for a teammate's kill", B, TAG_REASON, 1, 5 * B.stacks, 5 * B.stacks)

    -- 4. No restore: another enemy, a despawned one, one that outlived the tag, a refused one.
    B, enemy = focus(5)
    local other = B.spawn()
    burn_to_death(B, other)
    same(as .. "another enemy burns to death", B, TAG_REASON, 0, 0, 0)

    B, enemy = focus(5)
    B.tick(function () B.despawn(enemy.server) end)
    same(as .. "a despawned Focus Target", B, TAG_REASON, 0, 0, 0)

    B, enemy = focus(5)
    B.run(26)
    burn_to_death(B, enemy)
    same(as .. "dead after the tag's 25 s", B, TAG_REASON, 0, 0, 0)

    B, enemy = focus(5)
    B.P.buff.keywords.prevent_toughness_replenish = true
    burn_to_death(B, enemy)
    same(as .. "Target Down! refused", B, TAG_REASON, 0, 0, 0)

    -- 5. The Veteran's body is gone before the boss dies: nothing may read its extensions.
    B, enemy = focus(5)
    HEALTH_ALIVE[B.P.unit], ALIVE[B.P.unit] = nil, nil

    local extensions = B.P.unit.ext

    for _, extension in pairs({ extensions.buff_system, extensions.unit_data_system, host and {} or extensions.toughness_system }) do
        for key in pairs(extension) do extension[key] = nil end

        setmetatable(extension, { __index = function (_, key) error("Cannot access property " .. tostring(key) .. " on destroyed object") end })
    end

    enemy.client.ext.health_system.is_dead = true

    local pulses = B.mod._pulses_veteran
    local ok, message = pcall(pulses.update or noop)
    check(as .. "a boss burns to death after the Veteran's own death", ok and not B.counted[TAG_REASON], message)
    ok, message = pcall(pulses.on_attack_result, PROFILE, enemy.client, { name = "teammate" }, nil, nil, false, 10, "died", "ranged", 1, false)
    check(as .. "a teammate's kill after the Veteran's own death", ok and not B.counted[TAG_REASON], message)
    ok, message = pcall(pulses.on_minion_set_dead or noop, enemy.client)
    check(as .. "the boss's body goes after the Veteran's own death", ok and not B.counted[TAG_REASON], message)

    -- ------------------------------------------------------------------------ Field Improvisation
    local FIELD_IMPROVISATION = { veteran_better_deployables = 1 }

    --- Puts the player next to an improved Medi-Pack for two seconds.
    local function medi_pack(tiers, damage, keyword)
        local C = new_world(host, {}, { tiers = tiers, damage = damage })

        C.P.buff.keywords.improved_medical_crate = true
        C.P.buff.keywords[keyword or "none"] = true
        C.medi_pack = ProximityHeal:new({ side_name = "heroes" }, { heal_rate_percentage = 0.02, fx_interval = 1, optional_heal_reserve = 500, optional_heal_time = 300 })
        C.medi_pack:unit_entered_proximity(C.W.t, C.S.unit)
        C.medi_pack:start_job()
        C.run(2)
        C.medi_pack = nil

        return C
    end

    local wanted = math.ceil(2 / TICK) * TICK
    local C = medi_pack(FIELD_IMPROVISATION)

    if host then
        same(as .. "Field Improvisation at full", C, MEDI_PACK, nil, wanted, wanted)
        eq(as .. "Field Improvisation overflows in the statistics", C.mod._stats.overflowed, wanted)
        C.mod.on_game_state_changed("exit", "StateGameplay")
        check(as .. "Field Improvisation in the comparison", table.concat(C.W.infos, "\n"):find("[OFM] truth reason=proximity_heal calls=104 wanted=2.0 recovered=0.0 overflowed=2.0 | mod events=104 wanted=2.0 overflowed=2.0", 1, true) ~= nil)

        C = medi_pack(FIELD_IMPROVISATION, 1.5)
        same(as .. "Field Improvisation with 1.5 missing", C, MEDI_PACK, nil, wanted, wanted - 1.5)
        eq(as .. "1.5 missing: the bar shows the rest", C.mod._stats.replenished, 1.5)

        C = medi_pack(FIELD_IMPROVISATION, 0, "prevent_toughness_replenish")
        same(as .. "Field Improvisation refused", C, MEDI_PACK, 0, 0, 0)
    else
        eq(as .. "Field Improvisation: the server restores", C.game[MEDI_PACK].wanted, wanted)
        check(as .. "Field Improvisation: a client is told nothing and counts nothing", not C.counted[MEDI_PACK] and C.mod._stats.overflowed == 0)
    end

    C = medi_pack({})
    check(as .. "a teammate's Field Improvisation is not the build's", C.game[MEDI_PACK] ~= nil and not C.counted[MEDI_PACK])

    -- ------------------------------------------------------------------------ hosting only through the event
    if host then
        -- An event mutator makes enemies vanish on death: reported as died, but the talent hears of nothing.
        B, enemy = focus(5)
        enemy.server.keywords.despawn_on_death = true
        B.tick(function () B.kill(enemy, "ranged") end)
        same(as .. "a Focus Target that vanishes on death", B, TAG_REASON, 0, 0, 0)
    else
        -- Frames run again after a misprediction: neither a draw nor the shout counts a second time, also not
        -- when the cooldown has run out or the counter shows new stacks.
        A = toes()
        kill(A)
        A.draw(RANGED)
        A.run(4)
        A.P.components.talent_resource.current_resource = 1
        A.P.unit.ext.unit_data_system.is_resimulating = true
        CLASS.PlayerUnitBuffExtension.add_proc_event(A.P.buff, "on_wield", { previously_wielded_slot = MELEE, new_wielded_slot = RANGED })
        CLASS.PlayerUnitBuffExtension.add_proc_event(A.P.buff, "on_wield_ranged", { previously_wielded_slot = MELEE })
        A.P.unit.ext.unit_data_system.is_resimulating = false
        same(as .. "a draw that is run again", A, TOES, 1, 20, 20)

        -- Only the server applies the hit that stuns. The client's first run of these frames knows nothing of it and
        -- draws nothing here. The correction comes LATENCY after the hit and has it draw while it runs them again.
        -- Four seconds before, the same side restored for an ordinary draw.
        A = toes()
        A.draw(RANGED)
        kill(A)
        A.draw(MELEE)
        A.run(1)
        A.draw(RANGED)
        A.run(3)
        kill(A)
        A.tick(function () melee_key_while_stunned(A, A.S) end)
        A.run(LATENCY - STUN_TIME)
        A.tick(function ()
            A.P.unit.ext.unit_data_system.is_resimulating, A.acting_as_server = true, false
            melee_key_while_stunned(A, A.P)
            A.P.unit.ext.unit_data_system.is_resimulating, A.acting_as_server = false, true
        end)
        check(as .. "stun known late: the melee weapon is in hand", A.P.components.inventory.wielded_slot == MELEE)
        same(as .. "a draw that happens only in the frames run again", A, TOES, 2, 40, 40)

        -- A known limit: an enemy that bleeds to death just before a draw. Nothing in its late report tells which
        -- weapon was in hand, so the restore is missed; it is not given to the wrong side.
        A = toes()
        kill_now(A, "buff")
        A.draw(RANGED)
        A.run(1)
        A.draw(MELEE)
        A.run(1)
        check(as .. "bled to death just before the draw: missed, not given to the wrong side", A.game[TOES].calls == 1 and not A.counted[TOES], A.counted[TOES] and A.counted[TOES].calls)

        A = toes()
        A.use_ability({ class_tag = "squad_leader" })
        A.P.unit.ext.unit_data_system.is_resimulating = true
        CLASS.ActionVeteranCombatAbility.start({ _player_unit = A.P.unit, _ability_template_tweak_data = { class_tag = "squad_leader" }, _inventory_component = { wielded_slot = MELEE } }, {}, A.W.t)
        A.P.unit.ext.unit_data_system.is_resimulating = false
        same(as .. "Voice of Command run again", A, "ability_stance", 1, 100, 100)
    end
end

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
