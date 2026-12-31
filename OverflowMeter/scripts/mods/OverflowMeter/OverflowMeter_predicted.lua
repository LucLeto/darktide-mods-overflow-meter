--- Restores a client knows from its own prediction, held until the bar shows them.
-- A client plays its own swings, shots and abilities at once. The server plays them later, restores, and
-- only then sends the new bar. Counted at once, such a restore misses the damage that lands in between, which
-- the bar does not show yet either, so too much of it counts as overflow. What the server reports itself, such as
-- kills and new buffs, comes together with its bar and does not wait here. When hosting, nothing does.
--
-- Each restore keeps what it asks for, worked out at the event, and waits for the round trip to the server and
-- a little more. That is only about the moment its rise reaches the bar, so it is then counted like a reported
-- one, for which the bar may have moved already or not (see `OverflowMeter_headroom.lua`).
--
-- The rest of the time comes from the game's clocks (`AdaptiveClockHandlerServer`, `AdaptiveClockHandlerClient`).
-- A client's clock runs ahead of the server's by half the round trip, two fixed steps and about a frame, so that
-- its input arrives in time. The server restores one step after the event, and its bar waits for the client's next
-- frame. Two steps more or less change the overflow by 2 to 3 % in a heavy fight. Only a wait that is longer by the
-- credit time of the headroom module (0.1 s) does real harm, because the rise is forgotten by then.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._predicted`. The active pulse module passes it
-- its context, the restores to hold and every frame.
-- module: OverflowMeter_predicted
-- alias: Predicted
-- author: LucLeto
local mod = get_mod("OverflowMeter")

local Managers = Managers
local math_max = math.max
local math_min = math.min

local DEAD_STATE_NAME = "dead"

--- How many restores can wait at once. One round trip holds a few swings, or the shots of half a second.
local MAX_WAITING = 64
--- What the wait is longer than the round trip, in fixed steps and in frames.
local EXTRA_STEPS = 3
local EXTRA_FRAMES = 1.5
--- The round trip when there is no connection to ask, and the longest one believed, in seconds.
local DEFAULT_ROUND_TRIP = 0.08
local MAX_ROUND_TRIP = 0.5
--- The longest frame believed, in seconds, so a hitch does not lengthen the wait.
local MAX_FRAME_TIME = 0.05
--- The game's fixed step, in seconds, should the session not tell it.
local DEFAULT_FIXED_STEP = 1 / 52

--- The waiting restores, used in turn: `num_waiting` of them from `first_waiting` on, the oldest first. The
-- `source` is TEMPORARY, for the solo-play comparison.
local waiting = {}
local first_waiting = 1
local num_waiting = 0

for i = 1, MAX_WAITING do
    waiting[i] = {
        wanted = 0,
        source = "",
        due_t = 0
    }
end

--- The pulse module's function that counts a restore, the local player's `character_state` component, and how
-- long a restore waits now, in seconds.
local count_restore = nil
local character_state = nil
local wait_time = 0

--- TEMPORARY: compares the wait with how long the server's answer really takes, once at a time: the frame and
-- the time of the measured event, then the sums since the last log line, one a minute.
local MEASURE_LOG_INTERVAL = 60
local measured_frame = nil
local measured_t = 0
local num_measured = 0
local real_sum, real_min, real_max = 0, 0, 0
local wait_sum = 0
local measure_log_t = 0

local Predicted = {}

--- Returns the current gameplay time, or 0 before the gameplay timer exists.
-- treturn: number
local function _now()
    local time_manager = Managers.time

    if time_manager and time_manager.has_timer and time_manager:has_timer("gameplay") then
        return time_manager:time("gameplay")
    end

    return 0
end

--- Returns the round trip to the server, as the game's own clock reads it. The engine is only asked about the
-- server's peer, and only as a client: when hosting, `ConnectionManager.host` names the own peer.
-- treturn: number seconds
local function _round_trip()
    local connection_manager = Managers.connection
    local host_peer_id = connection_manager and connection_manager:is_client() and connection_manager:host()

    if not host_peer_id then
        return DEFAULT_ROUND_TRIP
    end

    return math_min(math_max(Network.ping(host_peer_id), 0), MAX_ROUND_TRIP)
end

--- TEMPORARY: starts a measurement with a restore that begins to wait. The server restores in the frame after
-- the event, so its answer is there once that frame has arrived.
-- number: now current gameplay time
local function _start_measuring(now)
    local pulses = mod._debug_truth and mod._active_pulses
    local unit_data_extension = pulses and pulses.unit_data_extension

    if unit_data_extension and unit_data_extension.last_fixed_frame and unit_data_extension.last_received_fixed_frame then
        measured_frame = unit_data_extension:last_fixed_frame() + 1
        measured_t = now
    end
end

--- TEMPORARY: ends the measurement when the server's frame has arrived, and logs the averages in milliseconds.
local function _measure()
    local pulses = mod._active_pulses
    local unit_data_extension = pulses and pulses.unit_data_extension

    if not unit_data_extension or not unit_data_extension.last_received_fixed_frame then
        measured_frame = nil

        return
    end

    if unit_data_extension:last_received_fixed_frame() < measured_frame then
        return
    end

    local now = _now()
    local real = now - measured_t

    measured_frame = nil
    real_min = num_measured == 0 and real or math_min(real_min, real)
    real_max = num_measured == 0 and real or math_max(real_max, real)
    num_measured = num_measured + 1
    real_sum = real_sum + real
    wait_sum = wait_sum + wait_time

    if now >= measure_log_t then
        mod:info("[OFM] predicted: n=%d waited=%.0f ms, the server's answer took %.0f ms (%.0f to %.0f), round trip %.0f ms", num_measured, 1000 * wait_sum / num_measured, 1000 * real_sum / num_measured, 1000 * real_min, 1000 * real_max, 1000 * _round_trip())

        num_measured = 0
        real_sum = 0
        wait_sum = 0
        measure_log_t = now + MEASURE_LOG_INTERVAL
    end
end

--- Takes the oldest restore out and counts it.
local function _count_oldest()
    local restore = waiting[first_waiting]

    first_waiting = first_waiting % MAX_WAITING + 1
    num_waiting = num_waiting - 1

    count_restore(restore.wanted, restore.source)
end

--- Forgets every waiting restore, when a pulse module's context starts or ends.
Predicted.reset = function ()
    first_waiting = 1
    num_waiting = 0

    -- TEMPORARY: the running measurement and its log line.
    measured_frame = nil
    num_measured = 0
    real_sum = 0
    wait_sum = 0
    measure_log_t = 0
end

--- Sets who counts the restores and reads how long they wait. The pulse modules call it on a client with their
-- context, once a second.
-- func: count_func called with the Toughness points and the TEMPORARY label of a restore that is due
-- ?tab: character_state_component local player's `character_state` component
Predicted.set_context = function (count_func, character_state_component)
    count_restore = count_func
    character_state = character_state_component

    local time_manager = Managers.time
    local game_session_manager = Managers.state and Managers.state.game_session
    local fixed_step = game_session_manager and game_session_manager.fixed_time_step or DEFAULT_FIXED_STEP
    local frame_time = time_manager and time_manager.mean_dt and time_manager:mean_dt() or 0

    wait_time = _round_trip() + EXTRA_STEPS * fixed_step + EXTRA_FRAMES * math_min(frame_time, MAX_FRAME_TIME)
end

--- Holds one restore until it is due. When there is no room left, the oldest one is counted early.
-- number: wanted what the restore asks for, in Toughness points
-- string: source TEMPORARY label of the source
Predicted.hold = function (wanted, source)
    if num_waiting == MAX_WAITING then
        _count_oldest()
    end

    local restore = waiting[(first_waiting + num_waiting - 1) % MAX_WAITING + 1]

    num_waiting = num_waiting + 1

    restore.wanted = wanted
    restore.source = source
    restore.due_t = _now() + wait_time

    -- TEMPORARY: how long the server's answer takes.
    if not measured_frame then
        _start_measuring(_now())
    end
end

--- Counts the restores that are due; the pulse modules call it every frame, after the bar was followed. A dead
-- player gets nothing any more.
Predicted.update = function ()
    -- TEMPORARY: how long the server's answer takes.
    if measured_frame then
        _measure()
    end

    if num_waiting == 0 then
        return
    end

    if character_state and character_state.state_name == DEAD_STATE_NAME then
        Predicted.reset()

        return
    end

    local now = _now()

    while num_waiting > 0 and waiting[first_waiting].due_t <= now do
        _count_oldest()
    end
end

return Predicted
