--- Shares mission totals between the Overflow Meter users in a mission through their presence.
-- Each client publishes its own totals as a small JSON payload under one presence key,
-- `overflow_meter_summary`, which a hook on `PresenceEntryMyself.create_key_values` adds to the
-- local presence. It reads the same key from the presence of every other player in the mission, in
-- the party or not, and their totals reach the snapshot as remote entries, so the scoreboards can
-- fill their columns.
--
-- `mod.update` drives it at most every 2 s while in a mission: the payload is republished when
-- the totals change and once more when the mission ends, and the other players are read on the same
-- interval and again when the end-of-round screen opens. Nothing is published until another human
-- player is there, so nothing in solo play or alone in the Psykhanium. Payloads are size-capped (250
-- bytes out, 1 KiB in) and decoded defensively.
--
-- A player's presence can still hold the totals of an earlier mission while they load into this one.
-- Each payload therefore names its mission (`m`), and totals from this mission always count. Without
-- that, as from version 1.5.0, totals count only when they arrived after the player's character
-- appeared.
--
-- Payload version 2 adds `sh`, whether the build has a sharing talent. Without one the payload
-- leaves the share values out, and a version 1 reader takes them as 0. A version 1 payload has no
-- `sh` and always comes from a build with a sharing talent. Version 2 also adds `m`, a number that is
-- the same for everyone in a mission and different in the next one.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._share`. Turning off
-- `share_mission_summary` withdraws the published payload; the other players' payloads are still read.
-- module: OverflowMeter_share
-- alias: Share
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local Stats = mod._stats
local Snapshot = mod._snapshot

local Managers = Managers
local cjson = cjson
local math_floor = math.floor
local pairs = pairs
local pcall = pcall
local tostring = tostring
local type = type

-- ----------------------------------------------------------------------------
-- Constants and state
-- ----------------------------------------------------------------------------

--- Presence key and payload format version.
local KEY = "overflow_meter_summary"
local PAYLOAD_VERSION = 2

--- Size caps for the published payload and for a payload read from another player.
local MAX_PUBLISH_BYTES = 250
local MAX_INBOUND_BYTES = 1024

--- Seconds between publishing and reading rounds.
local PUBLISH_INTERVAL = 2

--- Account id the game gives a player without an account (`PlayerManager.NO_ACCOUNT_ID`).
local NO_ACCOUNT_ID = "no_account_id"

--- Number of different mission numbers.
local MISSION_ID_RANGE = 100000

--- TEMPORARY: logs once per mission what arrived from each other player, without their account id.
-- Shows whether the totals of players outside the party arrive. Remove before release.
local DEBUG_PEERS = true

local Share = {}

--- Publishing state: whether the presence hook is installed, the payload currently published
-- (`""` for none), the time to the next round, the statistics version last published and whether
-- the mission-end payload went out.
local hook_installed = false
local my_encoded = nil
local publish_timer = 0
local published_version = nil
local end_published = false
local debug_logged = false

--- This mission's number, nil until the game has set up the level.
local mission_id = nil

--- Every other player seen in this mission by account id, and those who are in it now.
-- A peer holds its `account_id`, the game's `player` object, whether their character has `appeared`,
-- the presence `entry`, the `raw` value last read with its decoded `payload`, whether that value is
-- `suspect`, possibly from an earlier mission, and whether it is `shown` already.
local peers = {}
local roster = {}
local roster_count = 0

--- Reused payload table. The short keys keep the encoded summary small: `a` archetype,
-- `g` generated, `r` replenished, `o` overflowed, `m` the mission's number, `sh` 1 with a sharing
-- talent and 0 without, and only with one `s` shared per ally, `st` shared with all allies and `e`
-- efficiency in percent.
local payload = {
    pv = PAYLOAD_VERSION,
    a = "",
    g = 0,
    r = 0,
    o = 0,
    sh = 1,
    s = 0,
    st = 0,
    e = 0
}

-- ----------------------------------------------------------------------------
-- Encoding and presence
-- ----------------------------------------------------------------------------

--- Encodes the local totals as the payload.
-- Without a sharing talent the share values are cleared from the reused table, so they are left
-- out of the encoded payload.
-- treturn: ?string JSON payload, or nil when sharing is off, nothing was generated yet, or the
-- payload would exceed the size cap
local function _encode_summary()
    if not cjson or not mod._settings.share_mission_summary then
        return nil
    end

    local archetype = Stats.archetype

    if not archetype or Stats.generated <= 0 then
        return nil
    end

    payload.a = archetype
    payload.g = math_floor(Stats.generated + 0.5)
    payload.r = math_floor(Stats.replenished + 0.5)
    payload.o = math_floor(Stats.overflowed + 0.5)
    payload.m = mission_id

    if Stats.has_share_metrics then
        payload.sh = 1
        payload.s = math_floor(Stats.shared + 0.5)
        payload.st = math_floor(Stats.shared_total + 0.5)
        payload.e = math_floor(Stats.efficiency() * 100 + 0.5)
    else
        payload.sh = 0
        payload.s = nil
        payload.st = nil
        payload.e = nil
    end

    local ok, encoded = pcall(cjson.encode, payload)

    if not ok or type(encoded) ~= "string" or #encoded > MAX_PUBLISH_BYTES then
        return nil
    end

    return encoded
end

--- Decodes another player's payload.
-- ?string: raw raw presence value
-- treturn: ?tab decoded payload, or nil for anything empty, oversized or malformed
local function _decode_summary(raw)
    if type(raw) ~= "string" or raw == "" or #raw > MAX_INBOUND_BYTES or not cjson then
        return nil
    end

    local ok, decoded = pcall(cjson.decode, raw)

    if not ok or type(decoded) ~= "table" then
        return nil
    end

    return decoded
end

--- Asks the presence manager to republish the local presence with the summary key.
local function _push_presence()
    local presence_manager = Managers.presence

    if not presence_manager or type(presence_manager._update_my_presence) ~= "function" then
        return
    end

    pcall(presence_manager._update_my_presence, presence_manager, { [KEY] = true })
end

--- Publishes a payload, pushing the presence only when it changed.
-- string: encoded payload, or `""` to withdraw it
local function _set_published(encoded)
    if encoded == my_encoded then
        return
    end

    my_encoded = encoded

    _push_presence()
end

-- ----------------------------------------------------------------------------
-- Other players
-- ----------------------------------------------------------------------------

--- Returns this mission's number from the two random seeds every client knows.
-- The level seed alone can repeat, as an Expedition's layout does, and the session seed stays the same
-- when a player-hosted session goes on to another mission. Errors while the level is not set up yet;
-- call it through `pcall`.
-- treturn: int
local function _read_mission_id()
    local level_seed = Managers.state.extension:system("component_system"):get_level_seed()

    return (level_seed + 7 * Managers.connection:session_seed()) % MISSION_ID_RANGE
end

--- Lists the other human players who are in the mission now.
-- Players who left drop off the list and their last totals stay: presence belongs to the account, so
-- reading on would show the totals of their next mission. The game makes a new player object for
-- someone who comes back, and they have to appear again. Errors when the game's player list is
-- missing; call it through `pcall`.
local function _read_roster()
    local count = 0

    for _, player in pairs(Managers.player:human_players()) do
        local account_id = player.remote and player:account_id()

        if account_id and account_id ~= NO_ACCOUNT_ID then
            local peer = peers[account_id]

            if not peer then
                peer = {
                    account_id = account_id,
                    player = nil,
                    appeared = false,
                    entry = nil,
                    raw = nil,
                    payload = nil,
                    suspect = false,
                    shown = false
                }
                peers[account_id] = peer
            end

            if peer.player ~= player then
                peer.player = player
                peer.appeared = false
            end

            if not peer.appeared and player:unit_is_alive() then
                peer.appeared = true
            end

            count = count + 1
            roster[count] = peer
        end
    end

    roster_count = count
end

--- Returns the raw payload from a player's presence.
-- The game drops a presence entry nobody asked about for 30 s, and only `is_alive` counts as asking,
-- so the entry is kept and asked on every read. Errors when the game's presence is missing; call it
-- through `pcall`.
-- tab: peer entry of `peers`
-- treturn: ?string raw payload, nil until the presence arrived or without one
local function _read_raw(peer)
    local entry = peer.entry

    if not entry or not entry:is_alive() then
        entry = Managers.presence:get_presence(peer.account_id)
        peer.entry = entry
    end

    return entry:_key_value_string(KEY)
end

--- Reads every other player's payload into the snapshot and publishes it to the scoreboards.
-- A payload is only decoded when its raw value changed. One that was there before the character is left
-- out unless it names this mission, and so is the first one found when it names another.
-- bool: force hand over every payload again and republish even without changes
local function _push_peers(force)
    local changed = false

    for i = 1, roster_count do
        local peer = roster[i]
        local ok, raw = pcall(_read_raw, peer)

        if ok and raw and raw ~= peer.raw then
            local decoded = _decode_summary(raw)

            peer.suspect = not peer.appeared or peer.raw == nil and decoded ~= nil and decoded.m ~= nil
            peer.raw = raw
            peer.payload = decoded
            peer.shown = false
        end

        local peer_payload = peer.payload

        if peer_payload and (force or not peer.shown) and (not peer.suspect or mission_id and peer_payload.m == mission_id) then
            Snapshot.update_peer(peer.account_id, peer_payload)

            peer.shown = true
            changed = true
        end
    end

    if changed or force then
        Snapshot.publish(force)
    end
end

-- ----------------------------------------------------------------------------
-- Mission
-- ----------------------------------------------------------------------------

--- Returns the game mode manager while in a mission, nil in the hub or without a game mode.
-- treturn: ?tab game mode manager
local function _in_mission()
    local state_managers = Managers.state
    local game_mode_manager = state_managers and state_managers.game_mode

    if not game_mode_manager then
        return nil
    end

    local game_mode_name = game_mode_manager:game_mode_name()

    if game_mode_name == "hub" or game_mode_name == "prologue_hub" then
        return nil
    end

    return game_mode_manager
end

--- Returns whether the mission has ended (outro, done, or end conditions met).
-- tab: game_mode_manager game mode manager
-- treturn: bool
local function _mission_ended(game_mode_manager)
    if game_mode_manager.game_mode_state then
        local game_mode_state = game_mode_manager:game_mode_state()

        if game_mode_state == "outro_cinematic" or game_mode_state == "done" then
            return true
        end
    end

    if game_mode_manager.end_conditions_met and game_mode_manager:end_conditions_met() then
        return true
    end

    return false
end

--- TEMPORARY: returns whether an account belongs to the local player's party.
-- Errors when the game's party is missing; call it through `pcall`.
-- string: account_id backend account id
-- treturn: bool
local function _is_in_party(account_id)
    local members = Managers.party_immaterium:all_members()

    for i = 1, #members do
        if members[i]:account_id() == account_id then
            return true
        end
    end

    return false
end

--- TEMPORARY: logs what arrived from each other player, for `DEBUG_PEERS` only.
-- `presence` tells a player whose presence never arrived from one who does not publish totals.
local function _log_peers()
    mod:info("[OFM] share: players=%d published=%d bytes", roster_count, my_encoded and #my_encoded or 0)

    for i = 1, roster_count do
        local peer = roster[i]
        local entry = peer.entry
        local _, in_party = pcall(_is_in_party, peer.account_id)
        local _, raw = pcall(_read_raw, peer)
        local shown = Snapshot.get(peer.account_id)

        mod:info(
            "[OFM] share: player=%d party=%s appeared=%s presence=%s payload=%s mission=%s shown=%s",
            i,
            tostring(in_party),
            tostring(peer.appeared),
            tostring(entry ~= nil and entry:_key_value_string("activity_id") ~= nil),
            type(raw) == "string" and #raw .. " bytes" or "none",
            peer.payload and peer.payload.m and (peer.payload.m == mission_id and "same" or "other") or "unknown",
            shown and tostring(shown.generated) or "nothing"
        )
    end
end

-- ----------------------------------------------------------------------------
-- Interface
-- ----------------------------------------------------------------------------

--- Installs the presence hook that adds the payload to the local presence, once.
-- Called from `mod.on_all_mods_loaded`; without `PresenceEntryMyself` sharing stays off.
Share.setup = function ()
    if hook_installed then
        return
    end

    local presence_class = CLASS and CLASS.PresenceEntryMyself

    if not presence_class or type(presence_class.create_key_values) ~= "function" then
        mod:error("PresenceEntryMyself.create_key_values is missing; the mission summary cannot be shared.")

        return
    end

    hook_installed = true

    -- Adds the payload to the local presence's key values whenever the key is requested.
    mod:hook(presence_class, "create_key_values", function (func, self, white_list)
        local key_values = func(self, white_list)

        if my_encoded and (not white_list or white_list[KEY]) then
            key_values[KEY] = my_encoded
        end

        return key_values
    end)
end

--- Applies the sharing setting: republishes on the next round when sharing is on, withdraws the
-- payload when it is off or the mod is disabled.
Share.refresh = function ()
    if mod:is_enabled() and mod._settings.share_mission_summary then
        published_version = nil

        return
    end

    _set_published("")
end

--- Starts a new mission: withdraws the payload and forgets every other player.
Share.reset = function ()
    publish_timer = 0
    published_version = nil
    end_published = false
    debug_logged = false
    mission_id = nil

    for account_id in pairs(peers) do
        peers[account_id] = nil
    end

    for i = #roster, 1, -1 do
        roster[i] = nil
    end

    roster_count = 0

    _set_published("")
end

--- Withdraws the payload and resets, when the mod is disabled or unloaded.
-- DMF turns a mod's hooks off before it calls `on_disabled`, but only the hook puts the empty payload
-- into the update that withdraws the totals. So it is turned on again for that one update.
Share.teardown = function ()
    local hook_is_off = hook_installed and not mod:is_enabled()

    if hook_is_off then
        mod:hook_enable(CLASS.PresenceEntryMyself, "create_key_values")
    end

    Share.reset()

    if hook_is_off then
        mod:hook_disable(CLASS.PresenceEntryMyself, "create_key_values")
    end
end

--- Runs one publishing and reading round every `PUBLISH_INTERVAL` seconds while in a mission.
-- Republishes when the totals changed, publishes the final totals and flushes the snapshot once
-- the mission ends, and reads the other players' payloads. DMF calls `update` for a disabled mod too.
-- number: dt frame delta time
Share.update = function (dt)
    if not hook_installed then
        return
    end

    publish_timer = publish_timer - dt

    if publish_timer > 0 then
        return
    end

    publish_timer = PUBLISH_INTERVAL

    local game_mode_manager = mod:is_enabled() and _in_mission()

    if not game_mode_manager then
        return
    end

    local mission_ended = _mission_ended(game_mode_manager)

    -- From the end of the mission on the list stays, so the final totals of players who leave first
    -- are still read.
    if not mission_ended then
        pcall(_read_roster)
    end

    if not mission_id then
        local ok, id = pcall(_read_mission_id)

        mission_id = ok and id or nil
    end

    if roster_count > 0 and Stats.version ~= published_version then
        published_version = Stats.version

        _set_published(_encode_summary() or "")
    end

    if mission_ended and not end_published then
        end_published = true

        if roster_count > 0 then
            _set_published(_encode_summary() or "")
        end

        Snapshot.flush()
    end

    _push_peers(false)
end

--- Rereads every other player's payload and republishes the snapshot, from the end-of-round screen
-- and when a scoreboard collects its values.
Share.push_peers = function ()
    _push_peers(true)

    -- TEMPORARY
    if DEBUG_PEERS and roster_count > 0 and not debug_logged then
        debug_logged = true

        pcall(_log_peers)
    end
end

return Share
