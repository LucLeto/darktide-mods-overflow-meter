--- How much Toughness a restore could still fill: the missing Toughness just before the game applies it.
-- A restore's overflow is what it asks for minus the missing Toughness at that moment, and the
-- replicated bar rarely shows exactly that moment. One kill can trigger several restores. When
-- hosting, the game applies the melee restore before it reports the kill and the talents' restores
-- one tick after, so the bar shows the first and not the others. On a client the report can come
-- before the bar moves at all, or after it has moved for everything.
--
-- So the bar is followed every frame, and three amounts are kept next to it:
--
-- * `unshown`: what the counted restores filled and the bar does not show yet. The missing
--   Toughness for the next restore is the bar's less this.
-- * `expected`: the same for restores seen before the game applies them. Regeneration counted tick by
--   tick is among them.
-- * `credit`: what the bar rose without a counted restore to explain it. A restore that is reported
--   after the game applied it takes its own rise back from here.
--
-- A rise first settles `expected`, the oldest first, so regeneration stays in step with a bar that arrives
-- late. Then it settles `unshown`, the newest first, so a restore the bar never showed is not handed on from
-- kill to kill. Only the rest becomes credit.
-- Regeneration also raises the bar, so a rise only counts as credit when it is larger than what regeneration
-- can add in that time. The bar is rarely ahead of a report on a client (3.5 % of the restores of a long
-- mission), and then only briefly, so credit is forgotten after `CREDIT_TIME`: otherwise a teammate's
-- restore shortly before a kill would pass for the kill's own. `expected` and `unshown` are forgotten after
-- one to two times the memory time: by then the bar shows whatever really happened. When hosting, the bar
-- moves in the same tick or the next one, so that time is short.
--
-- The two are kept apart because of regeneration. Each of its ticks adds to one end while its rise settles
-- the other, so a restore the bar never showed (a hit in the same frame hid it) would be handed on from tick
-- to tick and never be forgotten. Apart, regeneration settles its own ticks and `unshown` runs out in time.
--
-- A few errors remain, all small. Three give too much overflow. A restore the mod counts but the game never
-- gave leaves less room for the ones that follow, until it is forgotten. So does damage taken in the same
-- frame as a restore, because it hides the restore's rise. What a hit hides of the regeneration stays while
-- that goes on, at most one memory time's worth. Three give too little: a teammate's restore less than
-- `CREDIT_TIME` before an own one is taken for it; on a client a kill's rise uses up the regeneration that is
-- still on its way; and several kills in a row lose one that is on its way if the bar follows their reports
-- 0.1 s late or more, which the server, sending both in one tick, should not do.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._headroom`. The active pulse module
-- starts and stops it and asks it for each restore's overflow; the HUD element passes it the bar every
-- frame.
-- module: OverflowMeter_headroom
-- alias: Headroom
-- author: LucLeto
local Managers = Managers

--- How long a rise without a counted restore waits for a report that explains it, in seconds.
local CREDIT_TIME = 0.1
--- Smallest rise that can be a single restore, as a fraction of maximum Toughness. The smallest real one
-- is 1 %, less with a replenish penalty.
local SINGLE_RESTORE_FRACTION = 0.005
--- A regeneration rate no build sustains, as a fraction of maximum Toughness per second, unless the class's
-- pulse module names a higher one. A slow frame holds several of the game's ticks, so what regeneration adds
-- between two frames grows with their distance.
local MAX_REGENERATION_RATE = 0.25
--- How long `expected` and `unshown` keep the restores of one half before they forget them, in seconds: as a
-- client, where the bar arrives late, and when hosting.
local CLIENT_MEMORY_TIME = 0.25
local HOST_MEMORY_TIME = 0.05

--- The local player's Toughness extension, the bar as last seen and when, `expected` and `unshown` in two
-- halves each, the newer and the older restores, with the time they last moved on and how long a half lasts,
-- and `credit` with the time of its last rise.
local toughness_extension = nil
local bar_damage = 0
local bar_max = 0
local track_t = 0
local expected_new, expected_old = 0, 0
local unshown_new, unshown_old = 0, 0
local memory_t = 0
local memory_time = CLIENT_MEMORY_TIME
local max_regeneration_rate = MAX_REGENERATION_RATE
local credit = 0
local credit_t = 0

local Headroom = {}

--- Returns the current gameplay time, or 0 before the gameplay timer exists.
-- treturn: number
local function _now()
    local time_manager = Managers.time

    if time_manager and time_manager.has_timer and time_manager:has_timer("gameplay") then
        return time_manager:time("gameplay")
    end

    return 0
end

--- Returns whether this game is the server of the session, so its own bar is never late.
-- treturn: bool
local function _is_host()
    local state_managers = Managers.state
    local game_session_manager = state_managers and state_managers.game_session

    return game_session_manager and game_session_manager:is_server() or false
end

--- Forgets every amount.
local function _forget()
    expected_new, expected_old = 0, 0
    unshown_new, unshown_old = 0, 0
    credit = 0
end

--- Takes in the bar as it is now.
-- A lower maximum Toughness moves the bar without a restore, so everything starts over from it. A higher one
-- leaves the missing Toughness alone.
-- number: damage missing Toughness
-- number: max_toughness maximum Toughness
-- number: smallest_credit smallest unexplained rise that counts as a restore
local function _follow(damage, max_toughness, smallest_credit)
    local rise = bar_damage - damage

    bar_damage = damage

    if max_toughness < bar_max then
        bar_max = max_toughness

        _forget()

        return
    end

    bar_max = max_toughness

    if rise <= 0 then
        return
    end

    if expected_old > 0 then
        local settled = rise < expected_old and rise or expected_old

        expected_old = expected_old - settled
        rise = rise - settled
    end

    if expected_new > 0 then
        local settled = rise < expected_new and rise or expected_new

        expected_new = expected_new - settled
        rise = rise - settled
    end

    if unshown_new > 0 then
        local settled = rise < unshown_new and rise or unshown_new

        unshown_new = unshown_new - settled
        rise = rise - settled
    end

    if unshown_old > 0 then
        local settled = rise < unshown_old and rise or unshown_old

        unshown_old = unshown_old - settled
        rise = rise - settled
    end

    if rise > smallest_credit then
        local now = _now()

        credit = now - credit_t > CREDIT_TIME and rise or credit + rise
        credit_t = now
    end
end

--- Starts following a new unit's bar.
-- tab: extension the local player's Toughness extension
-- ?number: class_max_regeneration_rate a regeneration rate no build of this class sustains, as a fraction of
-- maximum Toughness per second, where the general one is too low
Headroom.start = function(extension, class_max_regeneration_rate)
    toughness_extension = extension
    max_regeneration_rate = class_max_regeneration_rate or MAX_REGENERATION_RATE
    bar_damage = extension:toughness_damage()
    bar_max = extension:max_toughness()
    track_t = _now()
    memory_t = track_t
    memory_time = _is_host() and HOST_MEMORY_TIME or CLIENT_MEMORY_TIME

    _forget()
end

--- Stops following and forgets the unit.
Headroom.stop = function()
    toughness_extension = nil
    bar_damage = 0
    bar_max = 0

    _forget()
end

--- Follows the bar and forgets old restores; the HUD element calls it once per frame with the values it
-- read.
-- number: damage missing Toughness
-- number: max_toughness maximum Toughness
Headroom.track = function(damage, max_toughness)
    if not toughness_extension then
        return
    end

    local now = _now()

    _follow(damage, max_toughness, (SINGLE_RESTORE_FRACTION + max_regeneration_rate * (now - track_t)) * max_toughness)

    track_t = now

    if now - memory_t >= memory_time then
        expected_old, expected_new = expected_new, 0
        unshown_old, unshown_new = unshown_new, 0
        memory_t = now
    end
end

--- Counts one restore and returns its overflow.
-- What the bar rose since the last frame belongs to a restore the game already applied, or to others of
-- the same moment, so for one of those even a small rise is credited. For a restore still to come such a
-- rise is something else's, mostly regeneration.
-- number: wanted what the restore asks for, in Toughness points
-- ?bool: before_applied true when the restore is seen before the game applies it, so the bar cannot
-- show it yet
-- treturn: number overflow in Toughness points, 0 or more
Headroom.take = function(wanted, before_applied)
    if not toughness_extension or wanted <= 0 then
        return 0
    end

    _follow(toughness_extension:toughness_damage(), toughness_extension:max_toughness(), before_applied and SINGLE_RESTORE_FRACTION * bar_max or 0)

    local shown = 0

    if not before_applied and credit > 0 then
        if _now() - credit_t > CREDIT_TIME then
            credit = 0
        else
            shown = wanted < credit and wanted or credit
            credit = credit - shown
        end
    end

    local missing = bar_damage - expected_old - expected_new - unshown_old - unshown_new

    if missing < 0 then
        missing = 0
    end

    local headroom = missing + shown
    local filled = wanted < headroom and wanted or headroom

    if before_applied then
        expected_new = expected_new + filled
    elseif filled > shown then
        unshown_new = unshown_new + filled - shown
    end

    return wanted - filled
end

return Headroom
