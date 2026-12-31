-- Offline stub environment for Overflow Meter. Loads the mod from a root directory into globals.
-- Usage: local W = dofile("env.lua")(root)  -- root contains OverflowMeter/scripts/...
return function (root)
    local W = { warnings = {}, echoes = {}, infos = {}, hooks = {}, deferred = {}, t = 0 }

    -- ------------------------------------------------------------------ cjson (flat objects)
    local function encode_value(v)
        if type(v) == "number" then
            if v == math.floor(v) then
                return string.format("%d", v)
            end
            return string.format("%.14g", v)
        elseif type(v) == "string" then
            return '"' .. v:gsub('\\', '\\\\'):gsub('"', '\\"') .. '"'
        elseif type(v) == "boolean" then
            return tostring(v)
        end
        error("unsupported json value " .. type(v))
    end

    cjson = {
        encode = function (t)
            local keys = {}
            for k in pairs(t) do keys[#keys + 1] = k end
            table.sort(keys)
            local parts = {}
            for i = 1, #keys do
                parts[#parts + 1] = encode_value(keys[i]) .. ":" .. encode_value(t[keys[i]])
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end,
        decode = function (s)
            assert(s:sub(1, 1) == "{" and s:sub(-1) == "}", "malformed json")
            local out = {}
            local body = s:sub(2, -2)
            local pos = 1
            while pos <= #body do
                local k, after = body:match('^"([^"]*)":()', pos)
                assert(k, "malformed key")
                pos = after
                local v
                if body:sub(pos, pos) == '"' then
                    local str, a2 = body:match('^"([^"]*)"()', pos)
                    assert(str, "malformed string")
                    v, pos = str, a2
                else
                    local num, a2 = body:match('^(-?[%d%.eE+-]+)()', pos)
                    assert(num, "malformed number")
                    v, pos = tonumber(num), a2
                end
                out[k] = v
                if body:sub(pos, pos) == "," then pos = pos + 1 end
            end
            return out
        end
    }

    -- ------------------------------------------------------------------ game globals
    local class_mt = { __index = function (t, k) local c = { __class_name = k } rawset(t, k, c) return c end }
    CLASS = setmetatable({}, class_mt)

    Color = setmetatable({}, { __index = function (_, k)
        return function (alpha) return { alpha or 255, 200, 200, 200 } end
    end })

    ScriptUnit = {
        has_extension = function (unit, system) return unit and unit.ext and unit.ext[system] or nil end,
        extension = function (unit, system) return unit.ext[system] end
    }

    ALIVE = {}
    -- A unit that exists lives, until a test sets it to false here: a dead player's body stays for a while.
    HEALTH_ALIVE = setmetatable({}, { __index = function (_, unit) return ALIVE[unit] end })

    W.game_mode_name = "coop_complete_objective"
    W.game_mode_state = "running"

    Managers = {
        time = {
            has_timer = function () return true end,
            time = function () return W.t end
        },
        state = {
            game_mode = {
                game_mode_name = function () return W.game_mode_name end,
                game_mode_state = function () return W.game_mode_state end,
                end_conditions_met = function () return false end
            },
            extension = { system = function () return nil end }
        },
        player = {
            local_player_safe = function () return W.player end,
            players = function () return { W.player } end
        },
        presence = {
            _update_my_presence = function (self, white_list) W.presence_pushes = (W.presence_pushes or 0) + 1 end
        },
        party_immaterium = {
            all_members = function () return W.party_members or {} end
        }
    }

    -- ------------------------------------------------------------------ require stubs
    local modules = {}
    modules["scripts/utilities/toughness/toughness"] = {
        replenish_percentage = function (unit, fixed_percentage, ignore_stat_buffs, reason)
            W.replenish_calls = (W.replenish_calls or 0) + 1
            return 0
        end
    }
    modules["scripts/settings/damage/attack_settings"] = {
        attack_results = { died = "died", damaged = "damaged" },
        attack_types = { melee = "melee", ranged = "ranged" }
    }
    -- Positions and distances, one-dimensional: enough for the close-range check. The game's table of positions
    -- holds invalid vectors while a client handles reports, so the mod must never read it.
    Vector3 = { distance_squared = function (a, b) return (a - b) * (a - b) end }
    W.positions = {}
    Unit = { world_position = function (unit) return W.positions[unit] or unit end }
    POSITION_LOOKUP = setmetatable({}, { __index = function () error("stale Vector3 from POSITION_LOOKUP") end })
    modules["scripts/settings/lunge/lunge_templates"] = {
        zealot_dash = { name = "zealot_dash", restore_toughness = 0.5 },
        ogryn_charge = { name = "ogryn_charge" }
    }
    modules["scripts/settings/toughness/archetype_toughness_templates"] = {
        cryptic = { recovery_percentages = { melee_kill = 0.05 } },
        veteran = { recovery_percentages = { melee_kill = 0.05 } },
        zealot = { recovery_percentages = { melee_kill = 0.05 } },
        psyker = { recovery_percentages = { melee_kill = 0.05 } }
    }
    modules["scripts/settings/talent/talent_settings"] = {
        zealot = { zealot_elite_kills_empowers = { toughness = 0.15, duration = 5 } },
        psyker = { melee_toughness = { duration = 3, instant_toughness = 0.025, toughness = 0.15 } },
        psyker_2 = { toughness_2 = { percent_toughness = 0.075 }, toughness_3 = { multiplier = 0.4 } },
        veteran_2 = { combat_ability = { toughness = 0.1, duration = 6, duration_increased = 9 } }
    }

    -- Psyker warp-attack data: profiles paired with damage types the way the game's templates do.
    local P = {
        force_staff_ball = { name = "force_staff_ball" },
        force_staff_bash = { name = "force_staff_bash" },
        sword_light = { name = "sword_light" },
        sword_special = { name = "sword_special" },
        close_explosion = { name = "close_explosion" },
        far_explosion = { name = "far_explosion" },
        mixed = { name = "mixed" },
        warpfire = { name = "warpfire", damage_type = "warpfire" },
        psyker_throwing_knives = { name = "psyker_throwing_knives", damage_type = "warp" },
        own_physical = { name = "own_physical", damage_type = "physical" },
        skip_warp = { name = "skip_warp", damage_type = "warp", skip_on_hit_proc = true }
    }
    W.profiles = P
    modules["scripts/settings/damage/damage_profile_templates"] = P
    modules["scripts/settings/damage/damage_settings"] = {
        warp_damage_types = { warp = true, warpfire = true, force_staff_single_target = true, force_staff_explosion = true, force_sword_cleave = true }
    }
    modules["scripts/settings/equipment/weapon_templates/weapon_templates"] = {
        forcestaff = {
            actions = {
                action_bash = { damage_profile = P.force_staff_bash, damage_type = "blunt_light" },
                action_mixed = { damage_profile = P.mixed, damage_type = "warp" }
            }
        },
        forcesword = {
            actions = {
                action_light = {
                    damage_profile = P.sword_light,
                    damage_type = "metal_slashing_light",
                    damage_profile_special_active = P.sword_special,
                    damage_type_special_active = "force_sword_cleave"
                }
            }
        },
        other = { actions = { action_mixed = { damage_profile = P.mixed, damage_type = "blunt" } } }
    }
    modules["scripts/settings/projectile/projectile_templates"] = {
        force_staff_ball = { damage = { impact = { damage_profile = P.force_staff_ball, damage_type = "force_staff_single_target" } } }
    }
    modules["scripts/settings/damage/explosion_templates"] = {
        force_staff_demolition = {
            close_damage_profile = P.close_explosion,
            close_damage_type = "force_staff_explosion",
            damage_profile = P.far_explosion,
            damage_type = "force_staff_explosion"
        }
    }
    modules["scripts/settings/buff/buff_settings"] = {
        keywords = {
            prevent_toughness_replenish = "prevent_toughness_replenish",
            prevent_toughness_replenish_except_abilities = "prevent_toughness_replenish_except_abilities",
            prevent_toughness_replenish_except_all_combat_abilities = "prevent_toughness_replenish_except_all_combat_abilities"
        },
        proc_events = { on_warp_charge_changed = "on_warp_charge_changed", on_hit = "on_hit" }
    }
    modules["scripts/settings/buff/buff_templates"] = {
        psyker_marked_enemies_passive = { toughness_percentage = 0.25 }
    }
    modules["scripts/settings/ability/special_rules_settings"] = { special_rules = {} }
    modules["scripts/managers/ui/ui_widget"] = {
        create_definition = function (passes, scenegraph_id) return { passes = passes, scenegraph_id = scenegraph_id } end
    }
    modules["scripts/settings/ui/ui_workspace_settings"] = { screen = {} }
    W.modules = modules

    -- Each newer class adds its own stubs, so every suite can load the whole mod.
    local here = debug.getinfo(1, "S").source:match("^@(.*)[/\\]") or "."
    for _, name in ipairs({ "adamant", "broker", "ogryn" }) do
        dofile(here .. "/stubs_" .. name .. ".lua")(modules, W)
    end

    require = function (path)
        local m = modules[path]
        if m == nil then error("unstubbed require " .. path) end
        return m
    end

    -- ------------------------------------------------------------------ class / HudElementBase
    local function deepcopy(v)
        if type(v) ~= "table" then return v end
        local c = {}
        for k, x in pairs(v) do c[k] = deepcopy(x) end
        return c
    end

    local HudElementBase = {}
    HudElementBase.init = function (self, parent, draw_layer, start_scale, definitions)
        self._widgets_by_name = {}
        for name, def in pairs(definitions.widget_definitions) do
            local widget = { content = { visible = true }, style = {}, dirty = false }
            for i = 1, #def.passes do
                local pass = def.passes[i]
                if pass.value_id then widget.content[pass.value_id] = pass.value end
                if pass.style_id then widget.style[pass.style_id] = deepcopy(pass.style) end
            end
            self._widgets_by_name[name] = widget
        end
    end
    HudElementBase.update = function () end
    HudElementBase.destroy = function () end
    HudElementBase.set_scenegraph_position = function () end
    HudElementBase._set_scenegraph_size = function () end

    class = function (name, super_name)
        local cls = { __class_name = name, super = HudElementBase }
        setmetatable(cls, { __index = HudElementBase })
        W.classes = W.classes or {}
        W.classes[name] = cls
        return cls
    end

    -- ------------------------------------------------------------------ mod
    local mod = {}
    W.mod = mod
    local function hook_key(obj, method)
        return tostring(obj) .. "|" .. method
    end

    local function generic_hook(obj, method, handler, kind)
        local target = obj
        if type(obj) == "string" then
            W.deferred[obj .. "." .. method] = { handler = handler, kind = kind }
            local key = "str:" .. obj .. "|" .. method
            if W.hooks[key] then W.warnings[#W.warnings + 1] = "rehook " .. key return end
            W.hooks[key] = true
            return
        end
        local key = hook_key(target, method)
        if W.hooks[key] then
            W.warnings[#W.warnings + 1] = "Attempting to rehook active hook [" .. method .. "]"
            return
        end
        W.hooks[key] = true
        local orig = target[method] or function () end
        if kind == "hook" then
            target[method] = function (...) return handler(orig, ...) end
        else
            target[method] = function (...)
                local r = { orig(...) }
                local ok, err = pcall(handler, ...)
                if not ok then W.warnings[#W.warnings + 1] = "safe hook error: " .. tostring(err) end
                return unpack(r)
            end
        end
    end

    function mod:hook(obj, method, handler) return generic_hook(obj, method, handler, "hook") end
    function mod:hook_safe(obj, method, handler) return generic_hook(obj, method, handler, "hook_safe") end
    function mod:io_dofile(path)
        local chunk = assert(loadfile(root .. "/" .. path .. ".lua"))
        return chunk()
    end
    function mod:localize(key, ...)
        local n = select("#", ...)
        if n == 0 then return "<" .. key .. ">" end
        local args = {}
        for i = 1, n do args[i] = tostring(select(i, ...)) end
        return "<" .. key .. ":" .. table.concat(args, ",") .. ">"
    end
    function mod:echo(fmt, ...) W.echoes[#W.echoes + 1] = string.format(fmt, ...) end
    function mod:info(fmt, ...) W.infos[#W.infos + 1] = string.format(fmt, ...) end
    function mod:error(fmt, ...) W.warnings[#W.warnings + 1] = "error: " .. string.format(fmt, ...) end
    function mod:warning(fmt, ...) W.warnings[#W.warnings + 1] = "warning: " .. string.format(fmt, ...) end
    function mod:get(id) return nil end
    function mod:is_enabled() return true end
    function mod:register_hud_element(def) W.hud_def = def end

    local other_mods = {}
    W.other_mods = other_mods
    get_mod = function (name)
        if name == "OverflowMeter" then return mod end
        return other_mods[name]
    end

    -- presence class needed by Share.setup
    CLASS.PresenceEntryMyself.create_key_values = function (self, white_list) return {} end

    -- ------------------------------------------------------------------ load
    local entry = assert(loadfile(root .. "/OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter.lua"))
    entry()
    mod.on_all_mods_loaded()

    W.Toughness = modules["scripts/utilities/toughness/toughness"]

    W.new_hud = function ()
        local def = W.hud_def
        local chunk = assert(loadfile(root .. "/" .. def.filename .. ".lua"))
        local cls = chunk()
        local self = setmetatable({}, { __index = cls })
        self:init({}, 0, 1)
        return self
    end

    return W
end
