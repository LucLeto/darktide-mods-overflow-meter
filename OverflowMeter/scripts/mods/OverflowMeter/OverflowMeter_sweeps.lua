--- How many enemies the local player's running melee sweep has hit.
-- The game sends that number with the end of the sweep, and several restores depend on it. On a client it
-- can be too low: when the server corrects the client in the middle of a sweep, the game sets it back to 0
-- (`ActionSweep.server_correction_occurred`) and finds only the enemies again that the re-simulated frames
-- still touch. So the enemies are counted here as well, one by one from the hits the client queues itself,
-- and the larger number counts.
--
-- The own count follows the game's rule, so it is never above the number of a sweep without a correction.
-- The game counts living enemies and objectives, each once per sweep, but no props such as barrels. Other
-- attacks also count as melee: a lunge, a slide or a dodge into enemies. A sweep numbers its targets from 1,
-- and those attacks leave the number at 0.
--
-- `OverflowMeter_blessings.lua` passes on the events of the local player's own unit, without those seen
-- while the unit re-simulates. The start of a sweep can be one of these, so the first hit after a finished
-- sweep starts a new count as well.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._sweeps`.
-- module: OverflowMeter_sweeps
-- alias: Sweeps
-- author: LucLeto
local AttackSettings = require("scripts/settings/damage/attack_settings")

local ScriptUnit = ScriptUnit
local pairs = pairs
local table_clear = table.clear
    or function (t)
        for k in pairs(t) do
            t[k] = nil
        end
    end

local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local BREED_TYPE_PROP = "prop"

--- The enemies the sweep has hit, as keys, how many they are, and whether the sweep they belong to is over.
local hit_units = {}
local num_hit_units = 0
local is_finished = false

local Sweeps = {}

--- Starts a new count: with a new sweep, and when a pulse module's context starts or ends.
local function _start()
    if num_hit_units > 0 then
        table_clear(hit_units)

        num_hit_units = 0
    end

    is_finished = false
end

Sweeps.reset = _start
Sweeps.on_sweep_start = _start

--- Counts the enemy of one hit, if a sweep dealt it.
-- Hyper-Critical, a Hive Scum talent, kills an enemy the sweep has hit with a second attack; that one can
-- come after the sweep and is left out.
-- ?tab: params hit event parameters
-- treturn: number enemies the running sweep has hit so far, 0 for a hit that is not a sweep's
Sweeps.on_hit = function (params)
    if not params or params.attack_type ~= ATTACK_TYPE_MELEE or params.target_index == 0 or params.is_instakill then
        return 0
    end

    local unit = params.attacked_unit

    if not unit then
        return 0
    end

    if is_finished then
        _start()
    end

    if not hit_units[unit] then
        local unit_data_extension = ScriptUnit.has_extension(unit, "unit_data_system")
        local breed = unit_data_extension and unit_data_extension.breed and unit_data_extension:breed()

        if not breed or breed.breed_type ~= BREED_TYPE_PROP then
            hit_units[unit] = true
            num_hit_units = num_hit_units + 1
        end
    end

    return num_hit_units
end

--- Notes that the sweep is over. The count stays readable until the next sweep.
Sweeps.on_sweep_finish = function ()
    if is_finished then
        _start()
    end

    is_finished = true
end

--- Returns how many enemies the sweep hit that just finished. To be called for the event of its end, after
-- `Blessings.on_event` has seen that event.
-- ?tab: params sweep-finish event parameters
-- treturn: number
Sweeps.hit_count = function (params)
    local game_count = params and params.num_hit_units or 0

    return num_hit_units > game_count and num_hit_units or game_count
end

return Sweeps
