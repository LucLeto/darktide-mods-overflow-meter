-- Tests for sharing the mission totals with the other players in the mission.
-- Usage: luajit mission_sharing.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1]
local new = dofile(here .. "/env.lua")

local passed, failed = 0, 0

local function eq(name, actual, expected)
    if actual == expected then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. " :: expected " .. tostring(expected) .. ", got " .. tostring(actual))
    end
end

-- `mission` is the payload's mission number; version 1.5.0 sends none.
local function totals(generated, class, mission)
    return string.format('{"a":"%s","g":%d,%s"o":0,"pv":2,"r":%d,"sh":0}', class or "zealot", generated, mission and '"m":' .. mission .. "," or "", generated)
end

-- The Scoreboard mod's `DIFF` rows: only increases count, so a wrong first value stays.
local function add_scoreboard(W)
    local rows = {}
    for _, metric in ipairs(W.mod._snapshot.METRICS) do
        rows[metric.row] = { name = metric.row, data = {} }
    end
    W.other_mods.scoreboard = {
        is_enabled = function () return true end,
        registered_scoreboard_rows = {},
        get_scoreboard_row = function (_, name) return rows[name] end,
        update_stat = function (_, row, account_id, value)
            local cell = rows[row].data[account_id] or { value = 0, score = 0 }
            rows[row].data[account_id] = cell
            cell.score = cell.score + math.max(value - cell.value, 0)
            cell.value = value
        end
    }
    W.mod._snapshot.setup()
    W.score = function (account_id)
        local cell = rows.overflow_meter_generated.data[account_id]
        return cell and cell.score
    end
end

local function start(opts)
    local W = new(root, opts)
    W.player = { account_id = function () return "acc_local" end }
    W.mod.on_game_state_changed("enter", "StateGameplay")
    W.round = function (n)
        for _ = 1, n or 1 do W.mod.update(2) end
    end
    W.column = function (account_id)
        local entry = W.mod._snapshot.get(account_id)
        return entry and entry.generated
    end
    W.generate = function (amount)
        W.mod._stats.set_context("zealot", 0)
        W.mod._stats.add_event(amount, 0, 0, 0)
    end
    W.my_total = function ()
        local raw = W.published.overflow_meter_summary
        return raw and raw ~= "" and cjson.decode(raw).g or raw
    end
    -- The seeds every client of a mission has; returns the mission number that follows from them.
    W.seeds = function (level_seed, session_seed)
        W.level_seed = level_seed
        Managers.connection = { session_seed = function () return session_seed end }
        return (level_seed + 7 * session_seed) % 100000
    end
    W.my_mission = function ()
        local raw = W.published.overflow_meter_summary
        return raw and raw ~= "" and cjson.decode(raw).m or nil
    end
    W.end_screen = function () W.deferred["EndView.on_enter"].handler() end
    return W
end

-- ---------------------------------------------------------------------------- who is read
local W = start()
W.teammate("acc_party", totals(100), { party = true })
W.teammate("acc_stranger", totals(200))
W.remote_players.nobody = { remote = true, account_id = function () return "no_account_id" end, unit_is_alive = function () return true end }
W.remote_players.unknown = { remote = true, account_id = function () return nil end, unit_is_alive = function () return true end }
W.round()
eq("a party member's totals are shown", W.column("acc_party"), 100)
eq("a stranger's totals are shown", W.column("acc_stranger"), 200)
W.round(10)
eq("each other player is asked for once", #W.presence_requests, 2)
for i = 1, #W.presence_requests do
    eq("only players with an account are read", W.presence_requests[i]:match("^acc_[ps]") ~= nil, true)
end
eq("the kept entry is marked as used in every later round", W.presence_entries.acc_stranger.asked, 10)

-- a party member who is not in this mission
W.party_members[#W.party_members + 1] = { account_id = function () return "acc_away" end, presence = function () return W.presence_entry("acc_away") end }
W.service.acc_away = { overflow_meter_summary = totals(999) }
W.round(2)
eq("a party member in another mission is not read", W.column("acc_away"), nil)

-- the game dropped the presence entry
W.presence_entries.acc_stranger.alive = false
W.presence_entries.acc_stranger = nil
W.teammate("acc_stranger", totals(250))
W.round()
eq("a dropped entry is asked for again", W.column("acc_stranger"), 250)

-- hub
W = start()
W.game_mode_name = "hub"
W.teammate("acc_hub", totals(300))
W.round(3)
eq("nobody is read in the hub", #W.presence_requests, 0)

-- ---------------------------------------------------------------------------- leaving and dying
W = start()
local leaver = W.teammate("acc_leaver", totals(100))
W.teammate("acc_dead", totals(50)).player_unit = { name = "acc_dead" }
W.round()
W.remote_players.acc_dead.player_unit = nil
W.service.acc_dead.overflow_meter_summary = totals(60)
W.remote_players.acc_leaver = nil
W.service.acc_leaver.overflow_meter_summary = totals(7777)
W.round(3)
eq("a player who left keeps their last totals", W.column("acc_leaver"), 100)
eq("a dead player is still read", W.column("acc_dead"), 60)
W.end_screen()
eq("a player who left keeps them on the end screen", W.column("acc_leaver"), 100)
W.remote_players.acc_leaver = leaver
W.service.acc_leaver.overflow_meter_summary = totals(20)
W.round()
eq("a player who comes back is read again", W.column("acc_leaver"), 20)

W = start()
W.teammate("acc_outro", totals(100))
W.round()
W.game_mode_state = "outro_cinematic"
W.round()
W.remote_players.acc_outro = nil
W.service.acc_outro.overflow_meter_summary = totals(120)
W.round()
eq("final totals of a player who left during the outro", W.column("acc_outro"), 120)
W.service.acc_outro.overflow_meter_summary = ""
W.end_screen()
eq("an emptied value does not clear a column", W.column("acc_outro"), 120)

-- ---------------------------------------------------------------------------- totals of an earlier session
W = start()
add_scoreboard(W)
W.teammate("acc_late", totals(5000), { loading = true })
W.round(2)
eq("old totals of a loading player are not shown", W.column("acc_late"), nil)
W.teammate("acc_late", totals(5000))
W.round(2)
eq("nor when they appear before the old totals are gone", W.column("acc_late"), nil)
W.mod._share.push_peers()
eq("nor when a scoreboard asks", W.column("acc_late"), nil)
W.teammate("acc_late", "")
W.round()
W.teammate("acc_late", totals(40))
W.round()
eq("their new totals are shown", W.column("acc_late"), 40)
eq("the Scoreboard mod counts only the new totals", W.score("acc_late"), 40)
W.mod.on_game_state_changed("enter", "StateGameplay")
W.teammate("acc_late", totals(45))
W.round()
eq("a new mission starts without what it knew", W.column("acc_late"), 45)

-- ---------------------------------------------------------------------------- which mission totals belong to
-- I join a running mission: everybody's totals are there before I see their characters.
W = start()
local here_id = W.seeds(123456, 777)
W.teammate("acc_alive", totals(900, nil, here_id), { loading = true })
W.teammate("acc_dead", totals(3000, nil, here_id), { loading = true })
W.round()
eq("joining late, totals of this mission are shown at once", W.column("acc_alive"), 900)
eq("also of a player who is dead", W.column("acc_dead"), 3000)
W.game_mode_state = "outro_cinematic"
W.round()
W.end_screen()
eq("and they stay to the end", W.column("acc_dead"), 3000)

-- the level is not set up yet in the first round
W = start()
W.teammate("acc_early", totals(900, nil, here_id), { loading = true })
W.round()
eq("unknown mission, totals wait", W.column("acc_early"), nil)
W.seeds(123456, 777)
W.round()
eq("shown once the mission is known", W.column("acc_early"), 900)

-- totals of another mission
W = start()
W.seeds(123456, 777)
W.teammate("acc_other", totals(5000, nil, here_id + 1))
W.round(2)
eq("the first totals found are from another mission", W.column("acc_other"), nil)
W.teammate("acc_other", totals(40, nil, here_id))
W.round()
eq("then those of this mission are shown", W.column("acc_other"), 40)
W.teammate("acc_other", totals(50, nil, here_id + 1))
W.round()
eq("should the numbers ever differ, later totals still count", W.column("acc_other"), 50)

-- a player comes back: the game makes a new player object
W = start()
add_scoreboard(W)
W.seeds(123456, 777)
W.teammate("acc_back", totals(100))
W.round()
W.remote_players.acc_back = nil
W.round()
W.teammate("acc_back", totals(5000), { loading = true })
W.round(2)
eq("coming back, totals from elsewhere are not shown while loading", W.column("acc_back"), 100)
W.teammate("acc_back", "")
W.round()
W.teammate("acc_back", totals(20))
W.round()
eq("coming back, the new totals are shown", W.column("acc_back"), 20)
eq("the Scoreboard mod never saw the others", W.score("acc_back") <= 120, true)

-- the mod is turned off and on while a teammate is dead
W = start()
W.seeds(123456, 777)
W.teammate("acc_dead", totals(3000, nil, here_id))
W.round()
W.remote_players.acc_dead.player_unit = nil
W.toggle(false)
W.round()
W.toggle(true)
W.round()
eq("off and on, a dead teammate is back", W.column("acc_dead"), 3000)

-- a player-hosted session (Realms): several missions with the same players, more than four of them
W = start()
local first = W.seeds(1000, 42)
for i = 1, 7 do W.teammate("acc_realm" .. i, totals(100 * i, nil, first)) end
W.generate(100)
W.round()
for i = 1, 7 do eq("player-hosted, player " .. i, W.column("acc_realm" .. i), 100 * i) end
eq("the own totals name the mission", W.my_mission(), first)
W.mod.on_game_state_changed("enter", "StateGameplay")
local second = W.seeds(2000, 42)
for i = 1, 7 do W.remote_players["acc_realm" .. i].player_unit = nil end
W.round(2)
eq("the next mission of the same session starts empty", W.column("acc_realm1"), nil)
W.teammate("acc_realm1", totals(7, nil, second))
W.generate(5)
W.round()
eq("and fills with its own totals", W.column("acc_realm1"), 7)
eq("the own totals name the next mission", W.my_mission(), second)
eq("two missions have two numbers", first ~= second, true)
W.seeds(1000, 43)
W.mod.on_game_state_changed("enter", "StateGameplay")
W.generate(5)
W.round()
eq("so has the same level in another session", W.my_mission() ~= first and W.my_mission() ~= nil, true)

-- the Psykhanium with others in it, as Realms allows
W = start()
W.game_mode_name = "shooting_range"
W.generate(100)
W.round()
eq("alone in the Psykhanium nothing is published", W.my_total(), "")
W.teammate("acc_guest", totals(10))
W.round()
eq("with a guest it is", W.my_total(), 100)
eq("and theirs are shown", W.column("acc_guest"), 10)

-- ---------------------------------------------------------------------------- publishing
W = start()
W.generate(100)
W.round(3)
eq("nothing is published alone, as in the Psykhanium", W.my_total(), "")
W.teammate("acc_joined", nil, { loading = true })
W.round()
eq("published once somebody joins", W.my_total(), 100)
W.generate(50)
W.round()
eq("published again after a change", W.my_total(), 150)
local pushes = W.presence_pushes
W.round(5)
eq("no update while nothing changes", W.presence_pushes, pushes)
W.game_mode_state = "outro_cinematic"
W.generate(5)
W.round()
eq("final totals are published", W.my_total(), 155)
W.mod.on_game_state_changed("enter", "StateGameplay")
eq("withdrawn at the next level", W.my_total(), "")

W = start()
add_scoreboard(W)
W.generate(70)
W.mod._snapshot.update_local("acc_local")
W.game_mode_state = "outro_cinematic"
W.round()
eq("the own final totals reach the scoreboard alone too", W.score("acc_local"), 70)

-- ---------------------------------------------------------------------------- turning it off
W = start()
W.teammate("acc_mate", totals(200))
W.generate(100)
W.round()
W.mod._settings.share_mission_summary = false
W.mod.on_setting_changed("share_mission_summary")
eq("turning the option off withdraws the totals", W.my_total(), "")
W.teammate("acc_mate", totals(210))
W.round()
eq("with the option off the others are still read", W.column("acc_mate"), 210)
W.mod._settings.share_mission_summary = true
W.mod.on_setting_changed("share_mission_summary")
W.round()
eq("turning it on publishes them again", W.my_total(), 100)

W.toggle(false)
eq("disabling the mod withdraws the totals", W.my_total(), "")
W.published = {}
Managers.presence:_update_my_presence({ overflow_meter_summary = true })
eq("the hook is off after that", W.published.overflow_meter_summary, nil)
local requests = #W.presence_requests
W.round(3)
eq("a disabled mod reads nobody", #W.presence_requests, requests)
eq("a disabled mod shows nobody", W.column("acc_mate"), nil)
W.toggle(true)
W.round()
eq("enabled again in the mission, the others are back", W.column("acc_mate"), 210)
W.generate(30)
W.round()
eq("enabled again, the own totals are published", W.my_total(), 30)
eq("no warnings", table.concat(W.warnings, "; "), "")

W = start({ disabled = true })
W.teammate("acc_mate", totals(200))
W.round(3)
eq("a mod that starts disabled reads nobody", #W.presence_requests, 0)
W.toggle(true)
W.round()
eq("a mod that starts disabled reads after enabling", W.column("acc_mate"), 200)
W.generate(30)
W.round()
W.toggle(false)
eq("a mod that started disabled withdraws its totals too", W.my_total(), "")
eq("starting disabled gives no warnings", table.concat(W.warnings, "; "), "")

W = start()
W.teammate("acc_mate", nil)
W.generate(100)
W.round()
W.mod.on_unload()
eq("unloading withdraws the totals", W.my_total(), "")

-- ---------------------------------------------------------------------------- changed or broken game
W = start()
add_scoreboard(W)
W.teammate("acc_good", totals(10))
W.round()
local get_presence = Managers.presence.get_presence
W.presence_entries.acc_good.alive = false
Managers.presence.get_presence = function () error("no presence") end
eq("an error in the presence stays contained", pcall(W.round), true)
W.generate(70)
W.mod._snapshot.update_local("acc_local")
eq("and the end screen still works", pcall(W.end_screen), true)
eq("with the own final totals", W.score("acc_local"), 70)
Managers.presence.get_presence = get_presence
W.presence_entries.acc_good = nil
W.teammate("acc_good", totals(15))
W.round()
eq("and it recovers", W.column("acc_good"), 15)
Managers.player.human_players = function () error("no players") end
eq("an error in the player list stays contained", pcall(W.round, 2), true)
Managers.player.human_players = nil
eq("a missing player list stays contained", pcall(W.round, 2), true)

-- ---------------------------------------------------------------------------- what a stranger can send
W = start()
local hostile = {
    acc_class = totals(10, "made up\\n<b>"),
    acc_known = totals(10, "veteran"),
    acc_negative = '{"a":"zealot","g":-5,"o":-1,"pv":2,"r":-5,"sh":0}',
    acc_huge = '{"a":"zealot","g":1e300,"o":0,"pv":2,"r":0,"sh":1,"s":1e300,"st":1e300,"e":1e300}',
    acc_text = '{"a":"zealot","g":"x","o":"nan","pv":2,"r":"inf","sh":0}',
    acc_broken = "{",
    acc_long = string.rep("x", 1025)
}
for account_id, payload in pairs(hostile) do
    W.teammate(account_id, payload)
end
eq("bad payloads give no error", pcall(W.round, 2), true)
local Snapshot = W.mod._snapshot
eq("an unknown class is left out", Snapshot.get("acc_class").archetype, nil)
eq("its totals still count", W.column("acc_class"), 10)
eq("a known class stays", Snapshot.get("acc_known").archetype, "veteran")
eq("negative totals become 0", W.column("acc_negative"), 0)
eq("huge totals are capped", W.column("acc_huge"), 1000000000)
eq("a huge percentage is capped", Snapshot.get("acc_huge").efficiency, 100)
eq("text becomes 0", W.column("acc_text"), 0)
eq("a broken payload is ignored", W.column("acc_broken"), nil)
eq("an oversized payload is ignored", W.column("acc_long"), nil)
eq("no warnings from any of it", table.concat(W.warnings, "; "), "")

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
