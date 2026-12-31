-- Checks OverflowMeter_predicted.lua, which holds the restores a client knows from its own prediction until the
-- server's restore is about to reach the bar: first the module alone, then through the pulse modules that use it.
-- Then a client and a server fight on a simulated wire, with the game's own clocks: the restores must be counted
-- when the bar shows them, and the overflow must be the server's, although he is hit all the time. That part needs
-- the game source beside the repository, or its path in DARKTIDE_SOURCE; without it, it is skipped.
-- Usage: luajit -joff predicted.lua <root>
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

local function finish()
    print(string.format("passed=%d failed=%d", passed, failed))
    os.exit(failed == 0 and 0 or 1)
end

local STEP = 1 / 52

-- ---------------------------------------------------------------------------- the module alone
do
    local now, mean_dt, round_trip, pings, is_client = 100, 0, 0.08, 0, true
    local asked_other, seen_before = false, false

    Managers = {
        time = { has_timer = function () return true end, time = function () return now end, mean_dt = function () return mean_dt end },
        state = { game_session = { fixed_time_step = STEP } },
        connection = { is_client = function () return is_client end, host = function () return "server" end }
    }
    Network = {
        ping = function (peer_id)
            pings = pings + 1
            asked_other = asked_other or peer_id ~= "server"

            return round_trip
        end
    }

    local lines, stub_mod = {}, {}

    function stub_mod:info(format, ...) lines[#lines + 1] = string.format(format, ...) end
    get_mod = function () return stub_mod end

    local Predicted = assert(loadfile(root .. "/OverflowMeter/scripts/mods/OverflowMeter/OverflowMeter_predicted.lua"))()
    local character_state = { state_name = "walking" }
    local counted, num_counted, last_source = 0, 0, nil

    local function count(wanted, source, before_applied)
        counted = counted + wanted
        num_counted = num_counted + 1
        last_source = source
        seen_before = seen_before or before_applied
    end

    local function set_context() Predicted.set_context(count, character_state) end

    --- Returns how long a restore waits now, in seconds, to a tenth of a millisecond.
    local function wait()
        local before, start = num_counted, now

        Predicted.hold(1, "wait")

        while num_counted == before and now < start + 5 do
            now = now + 0.0001
            Predicted.update()
        end

        return now - start
    end

    local function waits(name, seconds)
        local got = wait()

        check(name, math.abs(got - seconds) < 0.00021, got .. ", expected " .. seconds)
    end

    Predicted.update()
    check("nothing waits at the start", num_counted == 0)
    set_context()
    waits("the round trip and three steps", 0.08 + 3 * STEP)
    round_trip, mean_dt = 0.19, 1 / 60
    waits("the ping is not read in between", 0.08 + 3 * STEP)
    check("one ping for each context", pings == 1, pings)
    set_context()
    waits("and one and a half frames", 0.19 + 3 * STEP + 1.5 / 60)
    mean_dt = 1 / 30
    set_context()
    waits("at 30 frames a second", 0.19 + 3 * STEP + 1.5 / 30)
    mean_dt = 0.4
    set_context()
    waits("after a hitch", 0.19 + 3 * STEP + 1.5 * 0.05)
    mean_dt = 0

    for _, case in ipairs({ { 7, 0.5 }, { math.huge, 0.5 }, { -1, 0 }, { 0, 0 } }) do
        round_trip = case[1]
        set_context()
        waits("a ping of " .. case[1], case[2] + 3 * STEP)
    end

    -- Without a server to ask nobody is asked: when hosting, the connection names the own peer.
    pings = 0
    is_client = false
    set_context()
    waits("not a client", 0.08 + 3 * STEP)
    is_client = true

    local connection = Managers.connection

    Managers.connection = { is_client = function () return true end, host = function () return nil end }
    set_context()
    waits("no server yet", 0.08 + 3 * STEP)
    Managers.connection = nil
    set_context()
    waits("no connection", 0.08 + 3 * STEP)
    Managers.connection, Managers.state = connection, nil
    check("nobody was asked", pings == 0, pings)
    round_trip = 0.08
    set_context()
    waits("no session", 0.08 + 3 / 52)
    Managers.state = { game_session = { fixed_time_step = STEP } }

    -- TEMPORARY: the measured answer time. The answer to an event of frame 10 has come with frame 11.
    do
        local received = 5

        stub_mod._debug_truth = {}
        stub_mod._active_pulses = {
            unit_data_extension = {
                last_fixed_frame = function () return 10 end,
                last_received_fixed_frame = function () return received end
            }
        }

        Predicted.reset()
        Predicted.hold(1, "measured")
        now = now + 0.1
        received = 10
        Predicted.update()
        check("the event's own frame is no answer yet", #lines == 0)
        now = now + 0.05
        received = 11
        Predicted.update()
        check("one line with the first answer", #lines == 1 and lines[1]:find("n=1 waited=138 ms, the server's answer took 150 ms (150 to 150), round trip 80 ms", 1, true) ~= nil, lines[1])

        for _ = 1, 3 do
            received = 5
            Predicted.hold(1, "measured")
            now = now + 0.1
            received = 11
            Predicted.update()
        end

        check("then once a minute", #lines == 1, #lines)
        now = now + 60
        received = 5
        Predicted.hold(1, "measured")
        now = now + 0.2
        received = 11
        Predicted.update()
        check("the averages since the last line", #lines == 2 and lines[2]:find("n=4 waited=138 ms, the server's answer took 125 ms (100 to 200)", 1, true) ~= nil, lines[2])

        received = 5
        Predicted.hold(1, "measured")
        stub_mod._active_pulses = nil
        Predicted.update()
        check("no error without a module", #lines == 2)
        stub_mod._debug_truth = nil
        Predicted.reset()
    end

    -- In the order they came, each when it is due.
    counted, num_counted = 0, 0
    Predicted.hold(3, "first")
    now = now + 0.05
    Predicted.hold(4, "second")
    Predicted.update()
    check("not yet", num_counted == 0)
    now = now + 0.09
    Predicted.update()
    check("the first one", counted == 3 and last_source == "first", counted)
    now = now + 0.05
    Predicted.update()
    check("the second one", counted == 7 and last_source == "second", counted)

    -- A full ring counts the oldest at once, and none is lost, wherever the ring starts.
    for start = 0, 130 do
        Predicted.reset()

        for _ = 1, start do
            Predicted.hold(1, "turn")
            now = now + 1
            Predicted.update()
        end

        counted, num_counted = 0, 0

        for i = 1, 100 do Predicted.hold(i, i) end

        check("36 of 100 are early, from " .. start, num_counted == 36 and last_source == 36 and counted == 36 * 37 / 2, num_counted)
        now = now + 1
        Predicted.update()
        check("and none is lost, from " .. start, num_counted == 100 and last_source == 100 and counted == 5050, num_counted)
    end

    counted, num_counted = 0, 0
    Predicted.hold(5, "forgotten")
    Predicted.reset()
    now = now + 1
    Predicted.update()
    check("forgotten", num_counted == 0)
    Predicted.hold(5, "dead")
    character_state.state_name = "dead"
    Predicted.update()
    character_state.state_name = "walking"
    now = now + 1
    Predicted.update()
    check("a dead player gets nothing", num_counted == 0)
    Predicted.set_context(count, nil)
    Predicted.hold(5, "no component")
    now = now + 1
    Predicted.update()
    check("no component", num_counted == 1)

    collectgarbage()
    collectgarbage("stop")

    local before = collectgarbage("count")

    for _ = 1, 10000 do
        now = now + 0.01
        Predicted.hold(1, "one")
        Predicted.update()
        Predicted.set_context(count, character_state)
    end

    local grown = collectgarbage("count") - before

    collectgarbage("restart")
    check("10000 frames allocate nothing (run with -joff)", grown < 0.5, grown .. " KB")
    check("only the server's ping", not asked_other)
    check("always counted as if the bar may have moved already", not seen_before)
end

-- ---------------------------------------------------------------------------- through the pulse modules
--- Loads the whole mod and starts a mission with 100 maximum Toughness.
local function world(class, host, options)
    options = options or {}

    local W = dofile(here .. "/env.lua")(root)
    local A = { W = W, Stats = W.mod._stats, round_trip = options.round_trip or 0.08, pings = 0 }
    local Sources = W.mod._sources_by_archetype[class]
    local P = F.make_player(W, class, { max = 100, tiers = {
        [Sources.stagger_buff_name or ""] = 1,
        [Sources.single_hit_buff_name or ""] = 1,
        [Sources.multiple_hits_buff_name or ""] = 1
    }, rules = {
        [Sources.stance_rule or ""] = true,
        [Sources.syringe_rule or ""] = true
    } })

    A.P = P
    A.Pulses = W.mod._pulses_by_archetype[class]
    -- Whoever exists lives, unless a test says otherwise.
    HEALTH_ALIVE = setmetatable({}, { __index = function (_, unit) return ALIVE[unit] end })
    P.buff._is_server = host
    P.components.inventory = { wielded_slot = "slot_primary" }
    P.components.alternate_fire = { is_active = false }
    P.components.shooting_status = { shooting = false, shooting_end_time = -100 }
    P.components.lunge_character_state = { is_lunging = false }
    P.components.knocked_down_state_input = { knock_down = false }
    W.positions[P.unit] = 0
    W.stagger_result = "light"
    Managers.time.mean_dt = function () return options.frame_time or 1 / 60 end
    Managers.state.game_session = { is_server = function () return host end, fixed_time_step = STEP }
    Managers.connection = { is_client = function () return not host end, host = function () return "server" end }
    Network = {
        ping = function ()
            A.pings = A.pings + 1

            return A.round_trip
        end
    }

    if class ~= "broker" then
        local name = class == "ogryn" and "weapon_trait_bespoke_ogryn_club_p1" or "weapon_trait_bespoke_powermaul_p2"
        local blessing = F.buff_instance(name .. "_toughness_recovery_on_chained_attacks", nil, { override = { toughness_fixed_percentage = 0.06 } })

        blessing._ctx.item_slot_name = "slot_primary"
        P.buff:add(blessing)
    end

    if class == "ogryn" then
        P.buff:add(F.buff_instance(Sources.stance_buff_name))
    end

    function A.frames(n, dt)
        for _ = 1, n do
            W.t = W.t + (dt or 1 / 60)
            A.hud:update(dt or 1 / 60, W.t)
        end
    end

    function A.event(name, params) CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, name, params or {}) end

    W.t = 600
    W.mod.on_game_state_changed("enter", "StateGameplay")
    A.hud = W.new_hud()

    return A
end

--- The event of an own melee hit on a new enemy, which staggers.
local function melee_hit(index)
    local enemy = F.enemy()

    enemy.ext.unit_data_system._breed.breed_type = "minion"

    return { attack_type = "melee", attacked_unit = enemy, damage_profile = { name = "x" }, target_index = index, target_number = index, stagger_result = "stagger" }
end

local TRIGGERS = {
    adamant = { "on_hit", melee_hit(1), 7.5 },
    ogryn = { "on_sweep_finish", { num_hit_units = 1, is_heavy = true, combo_count = 0 }, 15 },
    broker = { "on_syringe_used", {}, 50 }
}

for class, trigger in pairs(TRIGGERS) do
    local name, params, points = trigger[1], trigger[2], trigger[3]

    local A = world(class, true)

    A.frames(90)
    A.Pulses.consume()
    A.event(name, params)
    eq(class .. ", hosting: counted at once", A.Pulses.pending_excess, points)
    check(class .. ", hosting: no ping", A.pings == 0, A.pings)

    A = world(class, false)
    A.frames(300)
    check(class .. ", client: a ping at most once a second", A.pings >= 4 and A.pings <= 6, A.pings)

    local Pulses, buffs, keywords = A.Pulses, A.P.buff.sb, A.P.buff.keywords
    local before = A.Stats.overflowed

    local function overflowed()
        A.frames(60)

        local got = A.Stats.overflowed - before

        before = A.Stats.overflowed

        return got
    end

    -- The stat buffs and the check for refused restores are those of the event.
    overflowed()
    A.event(name, params)
    A.frames(5)
    eq(class .. ", client: not counted yet", A.Stats.overflowed - before + Pulses.pending_excess, 0)
    buffs.toughness_replenish_modifier = 3
    keywords.prevent_toughness_replenish = true
    eq(class .. ", client: counted as it was at the event", overflowed(), points)
    A.event(name, params)
    keywords.prevent_toughness_replenish = nil
    eq(class .. ", client: refused at the event", overflowed(), 0)
    buffs.toughness_replenish_modifier = 1

    -- A restore the game's own code repeats while it re-simulates was seen the first time.
    A.P.unit.ext.unit_data_system.is_resimulating = true
    A.event(name, params)
    A.P.unit.ext.unit_data_system.is_resimulating = false
    eq(class .. ", client: re-simulated", overflowed(), 0)

    -- More than the ring holds.
    if class ~= "broker" then
        for _ = 1, 150 do A.event(name, params) end

        eq(class .. ", client: 150 at once, none is lost", overflowed(), 150 * points)
    end

    -- What waits stays behind with its unit, and with the module.
    A.event(name, params)

    local other = F.make_player(A.W, class, { max = 100 })

    Pulses.set_context(other.unit, other.buff, other.toughness, other.talent)
    A.W.t = A.W.t + 1
    Pulses.update()
    eq(class .. ", client: a new unit", Pulses.pending_excess, 0)
    Pulses.set_context(A.P.unit, A.P.buff, A.P.toughness, A.P.talent)
    A.event(name, params)
    Pulses.disable()
    Pulses.set_context(A.P.unit, A.P.buff, A.P.toughness, A.P.talent)
    A.W.t = A.W.t + 1
    Pulses.update()
    eq(class .. ", client: disabled", Pulses.pending_excess, 0)
    check(class .. ": no warnings", #A.W.warnings == 0, table.concat(A.W.warnings, "; "))
end

-- ---------------------------------------------------------------------------- a client and a server
local SOURCE

for _, place in ipairs({ os.getenv("DARKTIDE_SOURCE") or false, root .. "/" .. (os.getenv("DARKTIDE_SOURCE") or "../Darktide-Source-Code") }) do
    local file = place and io.open(place .. "/scripts/managers/player/player_game_states/utilities/adaptive_clock_handler_client.lua", "rb")

    if file then
        file:close()
        SOURCE = place

        break
    end
end

if not SOURCE then
    print("the fights with the game's clocks skipped: no game source (set DARKTIDE_SOURCE)")
    finish()
end

--- Loads one of the game's clock classes with its own globals.
local function load_clock(name, globals)
    local file = assert(io.open(SOURCE .. "/scripts/managers/player/player_game_states/utilities/" .. name .. ".lua", "rb"))
    local text = file:read("*a"):gsub("^\239\187\191", "")

    file:close()

    globals.math = setmetatable({ lerp = function (a, b, p) return a * (1 - p) + b * p end }, { __index = math })
    globals.Log = { info = function () end }
    globals.Script = { new_array = function () return {} end }
    globals.class = function ()
        local cls = {}

        cls.__index = cls

        return cls
    end

    local cls = setfenv(assert(loadstring(text, "@" .. name)), setmetatable(globals, { __index = _G }))()

    return function (...)
        local self = setmetatable({}, cls)

        self:init(...)

        return self
    end
end

--- Fights for some minutes and returns what the server gave and what the mod counted. The client plays its fixed
-- frame n, the server the same frame when its clock gets there, and it restores in the frame after. Each frame of
-- the server sends a packet with the bar and the reports of the kills. He is hit about once a second.
local function fight(class, round_trip, fps, jitter, minutes)
    local A = world(class, false, { round_trip = round_trip + 2 * jitter, frame_time = 1 / fps })
    local W, P, Predicted = A.W, A.P, A.W.mod._predicted
    local random = math.random
    local WARM_UP = 12
    local real_t, client_t, scale = 0, 0, 1
    local client_frame, server_frame, input_frame, done_frame
    local G = { damage = 0, wanted = 0, overflowed = 0 }
    local R = { game = G, late = 0, restores = 0, worst_early = 0, worst_late = 0 }

    -- The clocks. The server's tells the client how far to run ahead, and the client's follows.
    local offset_sent
    local function ping() return round_trip + 2 * jitter end
    local start_t, start_offset
    local server_clock = load_clock("adaptive_clock_handler_server", {
        Network = { ping = ping, peer_id = function () return "client" end },
        Managers = {
            time = { time = function () return real_t end },
            telemetry_reporters = { reporter = function () return { register_event = function () end } end }
        },
        RPC = {
            rpc_sync_clock = function (_, clock_start, offset) start_t, start_offset = clock_start, offset end,
            rpc_sync_clock_offset = function (_, offset) offset_sent = offset end
        }
    })({ channel_id = function () return 1 end }, STEP)
    local client_clock = load_clock("adaptive_clock_handler_client", {
        Network = { ping = ping },
        Managers = {
            connection = { host = function () return "server" end },
            time = {
                time = function (_, name) return name == "main" and real_t or client_t end,
                mean_dt = function () return 1 / fps end,
                register_timer = function (_, _, _, t) client_t = t end,
                set_local_scale = function (_, _, s) scale = s end
            },
            state = { extension = { initialize_client_fixed_frame = function () end } },
            player = { state_initialize_client_fixed_frame = function () end }
        }
    })({ register_session_events = function () end }, STEP)

    client_clock:rpc_sync_clock(start_t, start_offset, 0)
    client_frame = math.floor(client_t / STEP)
    input_frame, done_frame, server_frame = client_frame, client_frame, 0

    -- When each frame's restores are counted, and when the bar shows them.
    local held, first_held, num_held = {}, 1, 0
    local shown_t = {}
    local hold, set_context = Predicted.hold, Predicted.set_context

    Predicted.hold = function (wanted, source)
        num_held = num_held + 1
        held[num_held] = client_frame + 1
        hold(wanted, source)
    end
    Predicted.set_context = function (count, character_state)
        A.count = A.count or function (wanted, source)
            held[first_held] = { held[first_held], client_t }
            first_held = first_held + 1
            count(wanted, source)
        end
        set_context(A.count, character_state)
    end

    -- What the server does with the actions, by frame, and the rules of the restores.
    local actions, queued, planned = {}, {}, {}
    local chain, best, reports = 0, 0, {}

    local function at(list, frame, fn)
        local entry = list[frame] or {}

        list[frame] = entry
        entry[#entry + 1] = fn
    end

    local function restore(points)
        local filled = math.min(points, G.damage)

        G.damage = G.damage - filled

        if real_t >= WARM_UP then
            G.wanted = G.wanted + points
            G.overflowed = G.overflowed + points - filled
        end
    end

    --- Queues an own event; `points` tells the server's rule what it restores in the next frame.
    local function act(name, params, points)
        A.event(name, params)
        at(actions, client_frame, function ()
            queued[#queued + 1] = function ()
                local amount = points and points() or 0

                if amount > 0 then restore(amount) end
            end
        end)
    end

    local function kill()
        at(actions, client_frame, function ()
            restore(5)
            reports[#reports + 1] = true
        end)
    end

    local function chained(num_hits, combo)
        return function ()
            chain = num_hits > 0 and combo > 0 and chain + 1 or 1

            return chain > 1 and 6 or 0
        end
    end

    local busy = 0

    local function play(frame)
        if frame < busy then return end

        if class == "broker" then
            if random() < 0.3 then act("on_syringe_used", {}, function () return 50 end) end
            if random() < 0.1 then act("on_combat_ability", {}, function () return 100 end) end

            kill()
            busy = frame + random(40, 100)

            return
        elseif class == "ogryn" and random() < 0.2 then
            for i = 0, 15 do
                at(planned, frame + 6 * i, function () act("on_shoot", {}, function () return 2.5 end) end)
            end

            busy = frame + 110

            return
        end

        local num_hits, length, combo, is_heavy = random(0, 3), random(2, 12), random(0, 2), random() < 0.5

        act("on_sweep_start", {})

        for i = 1, num_hits do
            at(planned, frame + math.floor(i * length / 4), function ()
                act("on_hit", melee_hit(i), class == "adamant" and i == 1 and function () return 7.5 end)

                if random() < 0.4 then kill() end
            end)
        end

        at(planned, frame + length, function ()
            local finish_params = { num_hit_units = num_hits, combo_count = combo, is_heavy = is_heavy }
            local chained_points = chained(num_hits, combo)

            act("on_sweep_finish", finish_params, function () return chained_points() + (class == "ogryn" and num_hits > 0 and (is_heavy and 15 or 5) or 0) end)
        end)
        busy = frame + length + random(5, 30)
    end

    local function run_list(list, frame)
        local entry = list[frame]

        if entry then
            for i = 1, #entry do entry[i]() end

            list[frame] = nil
        end
    end

    -- The wire, one queue for each direction. A packet never overtakes another.
    local down, up, last_down, last_up = {}, {}, 0, 0

    local function arrival(last) return math.max(last, real_t + round_trip / 2 - jitter * math.log(1 - random())) end

    local next_client_t, next_server_t, client_dt, last_server_t, next_hit_t = 0.003, 0.001, 1 / fps, 0, 1
    local stop, overflowed_before = WARM_UP + 60 * minutes, 0

    while real_t < stop do
        if next_server_t <= next_client_t then
            real_t = next_server_t

            while up[1] and up[1].t <= real_t do
                input_frame = table.remove(up, 1).frame
                server_clock:frame_received(input_frame)
            end

            local last_frame = math.floor(real_t / STEP)

            for frame = server_frame + 1, last_frame do
                local todo = queued

                queued = {}

                for i = 1, #todo do todo[i]() end

                if real_t >= next_hit_t then
                    next_hit_t = real_t + 0.3 + 1.4 * random()
                    G.damage = math.min(G.damage + random(3, 30), 100)
                end

                if frame > input_frame then server_clock:frame_missed(frame) end

                for done = done_frame + 1, math.min(frame, input_frame) do
                    run_list(actions, done)
                    done_frame = done
                end
            end

            server_clock:update(real_t - last_server_t, real_t)

            if last_frame > server_frame then
                last_down = arrival(last_down)
                down[#down + 1] = { t = last_down, damage = G.damage, reports = #reports, frame = last_frame, rest = real_t - last_frame * STEP, dt = real_t - last_server_t, offset = offset_sent }
                reports, offset_sent, server_frame = {}, nil, last_frame
            end

            last_server_t = real_t
            next_server_t = real_t + STEP * (0.9 + 0.2 * random())
        else
            real_t = next_client_t
            client_t = client_t + client_dt * scale
            W.t = client_t

            local newest

            while down[1] and down[1].t <= real_t do
                newest = table.remove(down, 1)

                for _ = 1, newest.reports do
                    CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy(), P.unit, nil, nil, false, 10, "died", "melee", 1, false)
                end

                P.toughness.damage = newest.damage

                if newest.offset then client_clock:rpc_sync_clock_offset(1, newest.offset, 0) end
            end

            if newest then
                shown_t[#shown_t + 1] = { newest.frame, client_t }
                client_clock:frame_parsed(newest.frame, newest.rest, newest.dt)
            end

            local last_frame = math.floor(client_t / STEP)

            if last_frame > client_frame then
                for frame = client_frame + 1, last_frame do
                    client_frame = frame

                    if real_t < stop - 2 then play(frame) end

                    run_list(planned, frame)
                end

                last_up = arrival(last_up)
                up[#up + 1] = { t = last_up, frame = last_frame }
            end

            A.hud:update(client_dt, client_t)
            client_clock:post_update(client_dt)
            client_dt = (0.8 + 0.4 * random()) / fps
            next_client_t = real_t + client_dt

            if real_t < WARM_UP then overflowed_before = A.Stats.overflowed end
        end
    end

    -- How much later than the bar each restore was counted.
    local packet = 1

    for i = 1, first_held - 1 do
        local frame, count_t = held[i][1], held[i][2]

        while shown_t[packet] and shown_t[packet][1] < frame do packet = packet + 1 end

        if shown_t[packet] and count_t > start_t + WARM_UP then
            local late = count_t - shown_t[packet][2]

            R.restores = R.restores + 1
            R.late = R.late + late
            R.worst_early = math.min(R.worst_early, late)
            R.worst_late = math.max(R.worst_late, late)
        end
    end

    R.late = R.late / R.restores
    R.overflowed = A.Stats.overflowed - overflowed_before
    R.error = 100 * (R.overflowed / G.overflowed - 1)
    R.warnings = #W.warnings

    return R
end

math.randomseed(5215)

for _, case in ipairs({ { 0, 60, 0.004 }, { 0.04, 60, 0.004 }, { 0.08, 30, 0.004 }, { 0.08, 60, 0.004 }, { 0.08, 144, 0.004 }, { 0.19, 60, 0.004 }, { 0.19, 30, 0.012 }, { 0.3, 60, 0.012 } }) do
    for _, class in ipairs({ "adamant", "ogryn", "broker" }) do
        local round_trip, fps, jitter = case[1], case[2], case[3]
        local label = string.format("%s, %d ms, %d frames a second", class, round_trip * 1000, fps)
        local R = fight(class, round_trip, fps, jitter, 8)

        check(label .. ": enough restores and overflow", R.restores > 100 and R.game.overflowed > 500, R.restores .. " " .. R.game.overflowed)
        check(label .. ": counted when the bar shows them", math.abs(R.late) < STEP, string.format("%.1f ms late, from %.1f to %.1f", 1000 * R.late, 1000 * R.worst_early, 1000 * R.worst_late))
        check(label .. ": never so late that the rise is forgotten", R.worst_late < 0.1, R.worst_late)
        check(label .. ": the server's overflow", math.abs(R.error) < 4, string.format("%.1f, the server's %.1f: %+.1f %%", R.overflowed, R.game.overflowed, R.error))
        check(label .. ": no warnings", R.warnings == 0, R.warnings)

        if os.getenv("SHOW") then
            print(string.format("%-40s %4d restores, %+5.1f ms late [%+.1f %+.1f], overflow %7.1f, the server's %7.1f: %+.1f %%", label, R.restores, 1000 * R.late, 1000 * R.worst_early, 1000 * R.worst_late, R.overflowed, R.game.overflowed, R.error))
        end
    end
end

finish()
