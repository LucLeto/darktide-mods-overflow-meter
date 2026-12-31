-- A stricter stand-in for the game: the REAL PlayerUnitToughnessExtension of build 1.14.3, fixed ticks of
-- 1/52 s, the runner's own actions() against a fake engine, and the HUD sampler with its catch-up rule.
-- Frame order as in the game: mod.update, time, fixed ticks, extension update, spawns, GameplayStateRun hook, HUD.
local MOD, RUNNER = arg[1], arg[2]
local SRC = (os.getenv("DARKTIDE_SOURCE") or "../Darktide-Source-Code") .. "/scripts/extension_systems/toughness/player_unit_toughness_extension.lua"
local BASE_MAX = 168
local TICK = 1 / 52

local function read(path)
    local f = assert(io.open(path, "rb"), path)
    local s = f:read("*a")
    f:close()
    return (s:gsub("\r\n", "\n"):gsub("^\239\187\191", ""))
end

local function vec(x, y, z) return setmetatable({ x, y, z }, getmetatable(Vector3.proto)) end
Vector3 = {}
local vmt = {
    __add = function(a, b) return vec(a[1] + b[1], a[2] + b[2], a[3] + b[3]) end,
    __sub = function(a, b) return vec(a[1] - b[1], a[2] - b[2], a[3] - b[3]) end,
    __unm = function(a) return vec(-a[1], -a[2], -a[3]) end,
    __mul = function(a, b) return vec(a[1] * b, a[2] * b, a[3] * b) end
}
Vector3.proto = setmetatable({}, vmt)
Vector3.normalize = function(v) local l = math.sqrt(v[1] ^ 2 + v[2] ^ 2 + v[3] ^ 2) return vec(v[1] / l, v[2] / l, v[3] / l) end
Vector3.flat = function(v) return vec(v[1], v[2], 0) end
Vector3.up = function() return vec(0, 0, 1) end
Vector3.length_squared = function(v) return v[1] ^ 2 + v[2] ^ 2 + v[3] ^ 2 end
Quaternion = { forward = function() return vec(0, 1, 0) end, look = function(v) return v end }
math.clamp = function(v, a, b) return math.max(a, math.min(b, v)) end
table.clear = table.clear or function(t) for k in pairs(t) do t[k] = nil end end

local BREEDS = {
    renegade_melee = { name = "renegade_melee", tags = { minion = true } },
    renegade_executor = { name = "renegade_executor", tags = { minion = true, elite = true } },
    chaos_plague_ogryn = { name = "chaos_plague_ogryn", is_boss = true, tags = { minion = true, monster = true } },
    renegade_captain = { name = "renegade_captain", tags = { minion = true, captain = true } },
    human = { name = "human", tags = {} }
}

--- The arithmetic the mod had before OverflowMeter_headroom.lua: the larger of the bar now and the bar at the
-- last sample less what the restores since then took. Wrong when one kill triggers several restores.
local function old_headroom(plain_bar)
    local ext, sample, used = nil, 0, 0
    return {
        start = function(e) ext, sample, used = e, e:toughness_damage(), 0 end,
        stop = function() ext = nil end,
        track = function() end,
        sample = function() sample, used = ext and ext:toughness_damage() or 0, 0 end,
        take = function(wanted, before_applied)
            local headroom = ext:toughness_damage()
            if not plain_bar and not before_applied and sample - used > headroom then headroom = sample - used end
            local excess = math.max(0, wanted - headroom)
            used = used + (excess > 0 and headroom or wanted)
            return excess
        end
    }
end

local function world(o)
    rawset(_G, "OFM_TEST", nil)
    local W = { now = 100, tick = math.floor(100 / TICK), server = true, host = "singleplay", mode = "shooting_range", despawned = 0, spawned = 0,
        echoes = {}, shared = 0, queue = {}, log = {}, broken = 0, kills = {}, despawned_dead = 0, updates = 0, fps = o.fps or 79 }
    local unit, hooks = { name = "player" }, {}
    W.unit, W.hooks = unit, hooks
    local mod = { _settings = { share_mission_summary = o.share ~= false } }
    W.mod = mod
    local procs = {}
    function mod:hook_safe(cls, method, fn) if method == "_handle_procs" then procs[1] = fn else hooks[method] = fn end end
    function mod:hook() end
    function mod:get(id) return id == "share_mission_summary" and o.share ~= false end
    function mod:info() end
    function mod:echo(_, text) W.echoes[#W.echoes + 1] = text end
    mod._share = { refresh = function() W.shared = W.shared + 1 end }
    get_mod = function() return mod end
    CLASS = setmetatable({}, { __index = function(_, k) return k end })
    cjson = { encode = function(v) return v end }
    NetworkConstants = { toughness = { min = 0, max = 2047 } }
    GameSession = { set_game_object_field = function() end }
    local classes = {}
    class = function(name) classes[name] = classes[name] or {} return classes[name] end
    W.stat_buffs = { toughness = 0, toughness_bonus = 1, toughness_bonus_flat = 0, in_combat_toughness_coherency_regen_rate_multiplier = 1,
        toughness_coherency_regen_rate_modifier = o.coherency or 0, min_toughness_coherency_regen_rate_modifier = 0, toughness_regen_rate_modifier = 1,
        toughness_regen_rate_multiplier = 1, toughness_coherency_regen_rate_multiplier = 1, toughness_regen_percent = 0, toughness_replenish_modifier = 1,
        toughness_melee_replenish = 1, toughness_replenish_multiplier = o.replenish_multiplier or 1 }

    local ext
    local Attack = {}
    require = function(path)
        if path:find("attack_settings") then return { attack_results = { died = "died" }, attack_types = { melee = "melee", ranged = "ranged" } } end
        if path:find("buff_settings") then return { proc_events = {}, keywords = {} } end
        if path:find("player_unit_status") then return { is_knocked_down = function() return W.knocked_down end } end
        if path:find("damage_settings") or path:find("damage_profile_templates") or path:find("weapon_templates$") then return {} end
        if path:find("toughness_settings") then return { replenish_types = { melee_kill = "melee_kill" } } end
        if path:find("toughness_on_hit") then return {} end
        if path:find("attack/attack$") then return Attack end
        if path:find("hit_zone") then
            return { get_actor_names = function(enemy, zone) return enemy.breed and (zone == "head" or zone == "torso") and { "j_" .. zone } or nil end,
                hit_zone_center_of_mass = function() return vec(0, 3, 1) end }
        end
        if path:find("nav_queries") then return { position_on_mesh = function(_, want) return want end } end
        if path:find("breed/breeds") then return BREEDS end
        error("unexpected require " .. path)
    end
    local PUTE = assert(loadstring(read(SRC), "@player_unit_toughness_extension.lua"))()

    local player = { player_unit = unit, archetype_name = function() return o.class end, profile = function() return { talents = { b = 1, a = 1 }, loadout = {} } end }
    W.player, W.humans = player, { player }
    Managers = {
        time = { has_timer = function() return true end, time = function() return W.now end },
        connection = { host_type = function() return W.host end },
        stats = { record_private = function(_, name) if name == "hook_toughness_broken" then W.broken = W.broken + 1 end end },
        player = { local_player_safe = function() return player end, human_players = function() return W.humans end },
        state = {
            game_session = { is_server = function() return W.server end }, game_mode = { game_mode_name = function() return W.mode end },
            nav_mesh = { nav_world = function() end }, player_unit_spawn = { owner = function() return player end },
            minion_spawn = {
                queue_minion_to_spawn = function(_, breed) local e = { breed_name = breed, at = W.now } W.queue[#W.queue + 1] = e return e end,
                despawn_minion = function(_, enemy)
                    assert(W.in_frame, "despawn outside the frame")
                    if not HEALTH_ALIVE[enemy] then W.despawned_dead = W.despawned_dead + 1 end
                    HEALTH_ALIVE[enemy] = nil
                    W.despawned = W.despawned + 1
                end
            }
        }
    }
    HEALTH_ALIVE = { [unit] = true }
    ALIVE = HEALTH_ALIVE

    local components = {
        first_person = { rotation = 1 }, inventory = { wielded_slot = "slot_primary" }, character_state = { state_name = "walking" },
        assisted_state_input = {}, movement_state = {}, weapon_action = {}, alternate_fire = {}, locomotion = { velocity_current = vec(0, 0, 0) }, disabled_character_state = {}
    }
    W.components = components
    local buffs = { stat_buffs = function() return W.stat_buffs end, has_keyword = function() return false end, current_stacks = function() return 0 end,
        has_buff_using_buff_template = function() return false end, request_proc_event_param_table = function() return nil end }
    local weapons = { slot_primary = { item = "sword", weapon_template = { actions = {
        action_push = { kind = "push", damage_profile = { name = "push" } },
        action_z = { kind = "sweep", damage_profile = { name = "z_profile" }, damage_type = "z" },
        action_a = { kind = "sweep", damage_profile = { name = "a_profile" }, damage_type = { default = "a_type" } },
        action_0 = { kind = "sweep", damage_profile = { name = "skipped", skip_on_hit_proc = true } } } } } }
    local exts = {
        unit_data_system = { read_component = function(_, n) return components[n] end }, buff_system = buffs, fx_system = {},
        weapon_system = { _weapons = weapons, toughness_template = function() return nil end }, slot_system = { num_occupied_slots = 0 }
    }
    local function find(u, system)
        if u.breed then
            if system == "unit_data_system" then return { breed = function() return u.breed end } end
            if system == "perception_system" then return { set_perception_disabled = function(_, v) u.blind = v end } end
            return nil
        end
        return exts[system]
    end
    ScriptUnit = { has_extension = find, extension = function(u, s) return assert(find(u, s), "no extension " .. s) end }
    Unit = { world_position = function(u) return u == unit and vec(0, 0, 0) or vec(0, 3, 0) end, actor = function(u, n) return n end }

    ext = setmetatable({}, { __index = PUTE })
    exts.toughness_system = ext
    ext._unit, ext._is_server, ext._stat_coherency_tougness_counter, ext._total_amount_restored, ext._toughness_regen_delay = unit, true, 0, 0, 0
    ext._toughness_template = { max = BASE_MAX, regeneration_delay = 3, regeneration_speed = { moving = 5, still = 5 }, recovery_percentages = { melee_kill = 0.05 } }
    ext:_initialize_toughness(ext._toughness_template)
    ext._buff_extension, ext._weapon_extension = buffs, exts.weapon_system
    ext._character_state_component, ext._assisted_state_input_component = components.character_state, components.assisted_state_input
    ext._handle_procs = function(self, amount, recovered, reason)
        PUTE._handle_procs(self, amount, recovered, reason)
        procs[1](self, amount, recovered, reason)
    end
    W.ext = ext

    local function module(name) return assert(loadstring(read(MOD .. "/" .. name .. ".lua"), "=" .. name))() end
    mod._stats = module("OverflowMeter_stats")
    mod._debug_truth = module("OverflowMeter_debug_truth")
    local Truth, Stats = mod._debug_truth, mod._stats
    Stats.set_context(o.class, 0)
    mod._sweeps = module("OverflowMeter_sweeps")
    mod._blocked_replenish, mod._chained_hits = module("OverflowMeter_blocked_replenish"), module("OverflowMeter_chained_hits")
    mod._headroom = o.old_headroom and old_headroom(o.old_headroom == "plain") or module("OverflowMeter_headroom")
    mod._blessings = module("OverflowMeter_blessings")
    local names = { weakspot_talent_buff_name = "w", dissector_talent_buff_name = "d", discharge_toughness_talent_buff_name = "h", discharge_damage_profile_name = "discharge",
        discharge_hit_fraction = 0.01, weapon_toughness_proc_templates = {}, continuous_fire_templates = {}, melee_kill_base_fraction = 0.05,
        weakspot_kill_fraction = 0.05, dissector_kill_fraction = 0.15 }
    mod._sources, mod._sources_veteran = names, names
    local cryptic = o.class == "cryptic"
    local pulses = module(cryptic and "OverflowMeter_pulses" or "OverflowMeter_pulses_veteran")
    W.pulses = pulses
    local talent = { buff_template_tier = function(_, n) return o.talents and (n == "w" or n == "d" or n == "h") and 1 or nil end, has_special_rule = function() return false end }
    pulses.set_context(unit, buffs, ext, talent)
    mod._active_pulses = pulses

    -- The game's talents restore from a buff file; the truth module reads the template from the stack.
    local buff_call = assert(loadstring("local f = ... return function(template_data, template_context, a, b, c) f(a, b, c) end", "@scripts/settings/buff/fake.lua"))
    buff_call = buff_call(function(fraction, reason, raw) ext:recover_percentage_toughness(fraction, raw or false, reason) end)
    function W.restore(points, reason, template) buff_call({}, { template = { name = template } }, points / ext:max_toughness(), reason, true) end
    local pending = {}
    W.pending = pending
    --- Restores `points` in the fixed tick `delay` seconds from now.
    function W.later(points, reason, template, delay) pending[#pending + 1] = { W.now + (delay or 0), points, reason, template } end

    function Attack.execute(enemy, profile, ...)
        local a = {}
        for i = 1, select("#", ...), 2 do a[(select(i, ...))] = (select(i + 1, ...)) end
        W.kills[#W.kills + 1] = { t = W.now, enemy = enemy, args = a, profile = profile, damage = ext:toughness_damage() }
        local weak = a.hit_zone_name == "head" and not W.no_weakspot
        if not HEALTH_ALIVE[enemy] then W.dead_kills = (W.dead_kills or 0) + 1 return 100, "died", nil, nil, weak end
        if W.fail_kill then error("engine said no", 0) end
        if (W.survive or 0) > 0 then W.survive = W.survive - 1 return 0, "damaged", nil, nil, weak end
        W.die(enemy, a.hit_zone_name, a.attack_type, weak)
        return 100, "died", nil, nil, weak
    end
    function W.die(enemy, zone, attack_type, weak)
        HEALTH_ALIVE[enemy] = nil
        if attack_type == "melee" and not W.no_restore then ext:recover_toughness("melee_kill") end
        if W.before_report then W.before_report(enemy) end
        if not W.no_restore then pulses.on_attack_result({ name = "x" }, enemy, unit, nil, nil, weak, 1, "died", attack_type) end
        if o.talents then
            local list = {}
            if weak then list[#list + 1] = { 0.05, "cryptic_weakspot_kills_restore_toughness" } end
            if enemy.breed.tags.elite then list[#list + 1] = { 0.15, "cryptic_dissector" } end
            for i = 1, #list do W.later(list[i][1] * ext:max_toughness(), "cryptic_talent", list[i][2], W.proc_delay) end
        end
        if W.on_kill then W.on_kill(enemy) end
    end

    local hud = { _sample_timer = 0.25 }
    W.hud, mod._hud_element = hud, hud
    local gain, last, last_max = 0, 0, BASE_MAX
    function W.hud_update(dt)
        local damage, max = ext:toughness_damage(), ext:max_toughness()
        if last > damage and last_max == max then gain = gain + last - damage end
        last, last_max = damage, max
        mod._headroom.track(damage, max)
        if W.freeze_hud then return end
        local timer = hud._sample_timer - dt
        if timer > 0 then hud._sample_timer = timer return end
        hud._sample_timer = math.max(timer + 0.25, -0.75)
        W.sample_t = W.now
        if mod._headroom.sample then mod._headroom.sample() end -- the old arithmetic's reference
        Truth.record_sample(damage, max, false)
        local over
        if cryptic then pulses.consume() pulses.consume_burst_fraction() over = pulses.consume_overflow() else over = pulses.consume() end
        local full = ext:current_toughness_percent() >= 0.999
        for _, r in ipairs(o.regens or {}) do
            if full and not r.unmodelled and (not r.active or r.active(W)) then
                over = over + r.rate * 0.25
                Truth.record_mod(r.label, r.rate * 0.25, r.rate * 0.25)
            end
        end
        Stats.add_event(math.max(0, gain - (W.lose_gain or 0)), math.max(0, over + (W.lose_over or 0)), 0, 0)
        gain = 0
    end

    local original = Truth.update
    Truth.update = function(dt) W.updates = W.updates + 1 return original(dt) end
    W.truth_update = Truth.update
    function W.load() return assert(loadstring(read(RUNNER), "=runner"))() end
    assert(W.load() == "runner ready")
    local R = OFM_TEST
    W.R = R

    function W.frame(dt)
        dt = dt or W.next_dt or 1 / W.fps
        W.next_dt = nil
        Truth.update(dt)
        W.now = W.now + dt
        W.in_frame = true
        local last_tick = math.floor(W.now / TICK)
        for tick = W.tick + 1, last_tick do
            if W.on_tick then W.on_tick(tick) end
            for i = #pending, 1, -1 do
                local p = pending[i]
                if W.now >= p[1] then table.remove(pending, i) W.restore(p[2], p[3], p[4]) end
            end
            for _, r in ipairs(o.regens or {}) do
                if not r.active or r.active(W) then W.restore(r.rate * TICK, r.reason, r.template) end
            end
        end
        W.tick = last_tick
        ext:_update_toughness(dt, W.now)
        if #W.queue > 0 and not W.hold_queue then
            local entry = table.remove(W.queue, 1)
            local enemy = { breed = BREEDS[entry.breed_name], spawned_at = W.now, aggro = entry.optional_aggro_state }
            HEALTH_ALIVE[enemy], W.spawned, W.enemy = true, W.spawned + 1, enemy
            entry.optional_on_spawned(enemy)
        end
        if W.act then W.act() end
        if hooks.update then hooks.update() end
        W.in_frame = false
        if W.after then W.after() end
        W.hud_update(dt)
    end
    function W.run(limit)
        local stop = W.now + (limit or 300)
        while R.active and W.now < stop do W.frame() end
        return R.reason
    end
    for _ = 1, 100 do W.frame() end
    return W
end

local function tally(R)
    local c, lines = { pass = 0, fail = 0, invalid = 0 }, {}
    for _, row in ipairs(R.rows or {}) do
        if row.verdict then
            c[row.verdict] = c[row.verdict] + 1
            if row.verdict ~= "pass" then
                lines[#lines + 1] = string.format("#%d %s %s missing=%.1f error=%.1f: %s", row.trial, row.verdict, row.id, row.missing or -1, row.over_error, table.concat(row.failures, ", ") .. table.concat(row.problems, ", "))
            end
        end
    end
    return c, table.concat(lines, " | ")
end

local function alive()
    local n = 0
    for e in pairs(HEALTH_ALIVE) do if e.breed then n = n + 1 end end
    return n
end

return { world = world, tally = tally, alive = alive, max = BASE_MAX, tick = TICK }
