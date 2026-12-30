-- Strict offline test of ofm_runner.lua: the game's real Toughness extension, the runner's own actions, and
-- one planted event for every guard and rule. Offline evidence only, not an in-game result.
-- Usage, from the repository root: luajit tests/ingame/ofm_runner_strict_test.lua
-- Needs the decompiled game source beside this repository, or its path in DARKTIDE_SOURCE.
arg[1] = arg[1] or "OverflowMeter/scripts/mods/OverflowMeter"
arg[2] = arg[2] or "tests/ingame/ofm_runner.lua"
package.path = arg[0]:gsub("[^/\\]*$", "") .. "?.lua;" .. package.path
local L = require("world")
local world, tally, alive = L.world, L.tally, L.alive
local PER = { template = "cryptic_toughness_per_charge", label = "cryptic_talent:cryptic_toughness_per_charge", reason = "cryptic_talent" }
local function regen(rate, unmodelled) return { template = PER.template, label = PER.label, reason = PER.reason, rate = rate, unmodelled = unmodelled } end
local passed, failed = 0, 0
local function check(name, ok, detail)
    if ok then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end
local function frames(W, n) for _ = 1, n do W.frame() end end
local function kill_plan(n, zone, breed)
    local plan = {}
    for i = 1, n do plan[i] = { id = "k" .. i, kind = "kill", breed = breed or "renegade_melee", zone = zone or "torso", measures = i == 1 } end
    return plan
end
local function run(o, plan, setup, limit)
    local W = world(o)
    if setup then setup(W) end
    W.start = W.R.start(plan or W.R.make_plan("renegade_melee", "torso"), "t")
    W.run(limit)
    frames(W, 3)
    W.c, W.d = tally(W.R)
    return W
end
local function once(W, index, phase, fn) -- runs fn in the first frame of a phase of a trial
    W.act = function() if W.R.index == index and W.R.phase == phase and not W.once then W.once = true fn() end end
end
local function has(text, part) return text:find(part, 1, true) ~= nil end

-- Guards: every condition refuses a start and ends a running plan.
for name, spec in pairs({
    ["another human"] = { function(W) W.humans = { W.player, { remote = true } } end, "another human" },
    ["a dead player"] = { function(W) HEALTH_ALIVE[W.unit] = nil end, "no living player" },
    ["pulses off"] = { function(W) W.pulses.enabled = false end, "not tracked" },
    ["pulses on another unit"] = { function(W) W.pulses.unit = {} end, "not tracked" },
    ["a pending reset"] = { function(W) W.mod._reset_requested = true end, "reset pending" }
}) do
    local W = world({ class = "cryptic" })
    spec[1](W)
    local s = W.R.start(W.R.single_kill(), "x")
    check("guard refuses: " .. name, has(s, "refused") and has(s, spec[2]), s)
    W = world({ class = "cryptic" })
    W.R.start(W.R.make_plan("renegade_melee", "torso"), "x")
    frames(W, 30)
    spec[1](W)
    W.frame()
    check("guard ends the run: " .. name, not W.R.active and has(W.R.reason, spec[2]), W.R.reason)
end
do -- the guard also stops tick_before: no row is written in the frame that lost the session
    local W = world({ class = "cryptic" })
    W.R.start(kill_plan(2), "x")
    while not (W.R.phase == "closing" and W.sample_t == W.now and W.now - W.R.phase_t >= 0.6) do W.frame() end
    local n = #W.R.rows
    W.server = false
    W.frame()
    check("no row after the session was lost", #W.R.rows == n and not W.R.active, #W.R.rows - n)
end
do
    local W = world({ class = "cryptic" })
    W.R.start(kill_plan(2), "first")
    frames(W, 100)
    check("second start refused", W.R.start(kill_plan(1), "second") == "refused: a run is active" and W.R.run == "first" and #W.R.plan == 2)
    check("file refused while active", not pcall(W.load))
    check("remove() while active only asks", has(W.R.remove(), "stopping") and W.R.active and rawget(W.mod._debug_truth, "_ofm_original") ~= nil)
    local n = W.updates
    frames(W, 10)
    check("the wrapped update still runs once a frame", W.updates == n + 10, W.updates - n)
    check("unknown kind refused", has(W.R.start({ { kind = "nope", breed = "renegade_melee" } }), "no known kind"))
    W.R.start(kill_plan(1), "again")
    W.run()
    check("a new run starts with new rows", #W.R.rows == 2 and W.R.rows[1].run == "again", #W.R.rows)
end

-- Judge: one planted event per rule.
local W = run({ class = "cryptic" }, kill_plan(2), function(w) once(w, 2, "closing", function() w.player.player_unit = { name = "new" } HEALTH_ALIVE[w.player.player_unit] = true w.pulses.unit = w.player.player_unit
    local old = ScriptUnit.extension ScriptUnit.extension = function(u, s) return old(u.name and w.unit or u, s) end w.unit2 = true end) end)
check("unit change is invalid", has(W.d, "unit changed"), W.d)
W = run({ class = "cryptic" }, kill_plan(2), function(w) once(w, 2, "closing", function() w.restore(1.6 * L.max, "ability_shout") end) end)
check("outlier is invalid, and the retry passes", has(W.d, "restore above 1.5x maximum") and W.c.pass == 2 and W.c.fail == 0, W.d)
W = run({ class = "cryptic" }, kill_plan(3), function(w) once(w, 3, "closing", function() w.mod._stats.reset() end) end)
check("a reset of the totals is invalid", has(W.d, "totals were reset"), W.d)
W = run({ class = "cryptic" }, kill_plan(2), function(w)
    w.after = function() if w.R.index == 2 and w.R.phase == "closing" and not w.frozen then w.frozen = w.now w.freeze_hud = true end if w.frozen and w.now - w.frozen > 1.2 then w.freeze_hud = false end end
end)
check("missing samples are invalid", has(W.d, "samples missing"), W.d)
W = run({ class = "cryptic" }, kill_plan(3), function(w) w.act = function() if w.R.index == 2 and not w.once then w.once, w.survive = true, 1 end end end)
check("a surviving enemy is invalid, removed and repeated once", has(W.d, "enemy did not die") and W.c.pass == 3 and W.c.invalid == 1 and alive() == 0 and W.despawned == 1, W.d .. " alive=" .. alive() .. " " .. tostring(W.R.reason))
W = run({ class = "cryptic" }, kill_plan(3), function(w) w.act = function() if w.R.index == 2 then w.survive = 1 else w.survive = 0 end end end)
check("an invalid trial is tried 3 times, then the plan goes on", W.c.invalid == 3 and W.c.pass == 2 and W.R.reason == "done", W.d .. " " .. tostring(W.R.reason))
W = run({ class = "cryptic" }, kill_plan(3), function(w) w.act = function() local r = w.R if r.phase == "opening" and w.key ~= r.index and r.index >= 2 then w.key, w.survive = r.index, 2 end end end)
check("retries start again with every trial", W.c.pass == 3 and W.c.invalid == 4, W.d)
W = run({ class = "cryptic" }, kill_plan(2), function(w) w.act = function() w.survive = 1 end end)
check("a measuring kill that stays invalid stops the plan", has(W.R.reason, "could not measure") and W.c.invalid == 3, W.R.reason)
W = run({ class = "cryptic" }, kill_plan(2), function(w) once(w, 1, "closing", function() w.restore(1.6 * L.max, "ability_shout") end) local act = w.act w.act = function() w.once = nil act() end end)
check("a measuring kill with outliers does not measure", has(W.R.reason, "could not measure"), W.R.reason)
W = run({ class = "cryptic" }, kill_plan(2), function(w) w.no_restore = true end)
check("a kill without a restore stops the plan", has(W.R.reason, "could not measure"), W.R.reason)
W = run({ class = "cryptic" }, kill_plan(1, "head"), function(w) w.no_weakspot = true end)
check("a head kill without a weakspot is invalid", has(W.d, "no weakspot hit"), W.d)
W = run({ class = "cryptic", lose = true }, kill_plan(2, "head"), function(w) w.no_weakspot = true w.lose_over = 1 end)
check("invalid wins over fail", W.c.fail == 0 and W.c.invalid == 3, W.d)

local function low(o, setup) -- a kill well below full, where only the asked-for rules can show an error
    local plan = kill_plan(1)
    plan[2] = { id = "below", kind = "kill", breed = "renegade_melee", zone = "torso", share = 3 }
    return run(o, plan, setup)
end
local function record(w, fn) local T = w.mod._debug_truth local old = T.record_mod T.record_mod = function(s, wanted, over) if w.R.index == 2 then fn(old, s, wanted, over) else old(s, wanted, over) end end end
W = low({ class = "cryptic" }, function(w) record(w, function(old, s, wanted, over) old(s, wanted / 2, over) old(s, wanted / 2, 0) end) end)
check("a wrong count fails, and only that", W.c.fail == 1 and has(W.d, "melee_kill count") and not has(W.d, "wanted"), W.d)
W = low({ class = "cryptic" }, function(w) record(w, function(old, s, wanted, over) old(s, wanted + 0.2, over) end) end)
check("0.2 points too much asked for fails, and only that", W.c.fail == 1 and has(W.d, "melee_kill wanted") and not has(W.d, "count"), W.d)
W = low({ class = "cryptic" }, function(w) record(w, function(old, s, wanted, over) old(s, wanted, over) old("ghost", 5, 0) end) end)
check("a source only the mod has fails", W.c.fail == 1 and has(W.d, "ghost only in the mod"), W.d)
W = low({ class = "cryptic" }, function(w) w.act = function() w.lose_gain = w.R.index == 2 and w.R.phase == "closing" and 0.5 or 0 end end)
check("0.5 points missing in Replenished fail", W.c.fail == 1 and has(W.d, "meter Replenished"), W.d)
W = run({ class = "cryptic" }, kill_plan(2), function(w) record(w, function(old, s, wanted, over) old(s, wanted, over + 0.5) end) w.act = function() w.lose_over = w.R.index == 2 and w.R.phase == "closing" and not w.R.closed and 0.5 or 0 end end)
check("0.5 points too much overflow fail", has(W.d, "kill overflow"), W.d)
W = run({ class = "cryptic" }, kill_plan(1), function(w) w.lose_over = 0.3 end)
check("0.3 points not covered by the sources fail", has(W.d, "differs from its own sources"), W.d)
W = run({ class = "cryptic", regens = { regen(6.9) } }, nil, function(w)
    local T = w.mod._debug_truth local old = T.record_mod
    T.record_mod = function(s, wanted, over) old(s, wanted, s == "melee_kill" and over > 0 and over + 4 or over) end
end)
check("4 points too much overflow fail beside 6.9/s regeneration", W.c.fail >= 3 and has(W.d, "kill overflow"), W.d)
W = run({ class = "cryptic", regens = { regen(6.9, true) } }, { { id = "idle_full", kind = "idle", tail = 3 } })
check("regeneration the mod does not know fails in the first idle window", W.c.fail == 1 and has(W.d, "overflow"), W.d)
W = run({ class = "cryptic", talents = true }, kill_plan(2), function(w)
    w.on_kill = function() for i = 1, 7 do w.later(1.68, "ability_shout", nil, i * 0.03) end end
    local restore, n = w.restore, 0
    w.restore = function(p, reason, t) restore(p, reason, t) if reason == "ability_shout" then n = n + 1 if n % 7 ~= 0 then w.pulses.on_attack_result({ name = "discharge" }, nil, w.unit, nil, nil, false, 1, "damaged", "explosion") end end end
end)
check("one of seven 1 % restores missed: the count fails", W.c.fail == 2 and has(W.d, "ability_shout count"), W.d)
check("seven 1 % restores are measured as part of the kill", math.abs(W.R.restore - (8.4 + 7 * 1.68)) < 0.01, W.R.restore)
W = low({ class = "cryptic" }, function(w) w.on_kill = function() w.restore(3, nil) w.mod._debug_truth.record_mod("blessing", 3, w.R.index == 1 and 3 or 0) if w.R.index == 1 then w.lose_over = 3 w.after = function() if w.sample_t == w.now then w.lose_over = 0 end end end end end)
check("a blessing is compared with the game's nameless restore", not has(W.d, "blessing") and not has(W.d, "<nil>"), W.d)
W = run({ class = "cryptic", talents = true }, W.R.make_plan("renegade_executor", "head"), function(w)
    local S = w.mod._stats local add = S.add_event S.add_event = function(a, over, c, d) add(a, over > 0 and over + 1 or 0, c, d) end end)
check("meter_over_error is the meter against the game", math.abs(W.R.rows[8].meter_over_error - (W.R.rows[8].over_error + 1)) < 0.01, W.R.rows[8].meter_over_error)

-- The mod as it is now passes everything; with its old arithmetic back, the runner must find the error.
for _, class in ipairs({ "cryptic", "veteran" }) do
    W = run({ class = class })
    check(class .. ": single source, 11 of 11", W.c.pass == 11, W.d)
end
W = run({ class = "cryptic", talents = true }, W.R.make_plan("renegade_executor", "head"))
check("three sources on one kill, 11 of 11", W.c.pass == 11, W.d)
W = run({ class = "cryptic", talents = true, regens = { regen(6.9) } }, W.R.make_plan("renegade_executor", "head"))
check("three sources beside regeneration, 11 of 11", W.c.pass == 11, W.d)
W = run({ class = "cryptic", talents = true, old_headroom = "sample" }, W.R.make_plan("renegade_executor", "head"))
check("old arithmetic, three sources: found", W.c.pass == 9 and W.c.fail == 2 and has(W.d, "error=-8.4: kill overflow"), W.d)
W = run({ class = "cryptic", talents = true, old_headroom = "sample", regens = { regen(6.9) } }, W.R.make_plan("renegade_executor", "head"))
check("old arithmetic beside regeneration: found", W.c.fail >= 1, W.d)

-- Reading the plain bar: exactly the three partly clamped kills fail, each by the amount missing.
W = run({ class = "veteran", old_headroom = "plain" })
local exact = W.c.pass == 8 and W.c.fail == 3
for _, row in ipairs(W.R.rows) do if row.verdict == "fail" and math.abs(row.over_error - row.missing) > 0.01 then exact = false end end
check("plain bar: 8 pass, 3 fail by exactly what was missing", exact, W.d)
W = run({ class = "cryptic" }, kill_plan(1))
check("Generated is Replenished plus Overflowed", math.abs(W.mod._stats.generated - W.mod._stats.replenished - W.mod._stats.overflowed) < 0.01)

-- Plan and measuring.
W = run({ class = "cryptic" })
local got, want = {}, { 0, 0.3 * L.max, 0, 0, 0, 0.84, 4.2, 7.56, 25.2, 25.2, 25.2 }
for i, row in ipairs(W.R.rows) do if row.missing then got[#got + 1] = row.missing end end
local same = #got == #want
for i = 1, #want do if math.abs((got[i] or -9) - want[i]) > 0.01 then same = false end end
check("the bar states are the planned ones", same, table.concat(got, " "))
check("idle windows last at least 3 s and 5 s", W.R.rows[2].seconds >= 3 and W.R.rows[3].seconds >= 5, W.R.rows[2].seconds .. " " .. W.R.rows[3].seconds)
check("single_kill is one kill", #W.R.single_kill() == 1 and W.R.single_kill()[1].kind == "kill")
local samples_ok, age_ok, since_ok = true, true, true
for _, k in ipairs(W.kills) do if k.t - k.enemy.spawned_at < 0.5 then age_ok = false end end
for _, row in ipairs(W.R.rows) do if row.since_sample and (row.since_sample < 0.05 or row.since_sample > 0.05 + 2 / 79) then since_ok = false end end
check("the enemy stood for half a second", age_ok)
check("the kill comes 0.05 s after a sample", since_ok)
W = run({ class = "cryptic", coherency = 1 }, { { id = "idle_full", kind = "idle", tail = 3 }, W.R.make_plan("x", "y")[2] })
check("coherency regeneration is measured in idle_low", math.abs(W.R.regen_per_s - 5) < 0.2, W.R.regen_per_s)
W = run({ class = "cryptic", regens = { regen(6.9) } })
check("regeneration is no part of the measured restore", math.abs(W.R.restore - 8.4) < 0.01, W.R.restore)

-- Snapshots are taken in the update right after a sample, and wait for late restores.
do
    W = world({ class = "cryptic" })
    local at_sample, quiet, last_before, last_rows = true, true, nil, 1
    W.R.start(W.R.make_plan("renegade_melee", "torso"), "t")
    while W.R.active do
        local sampled_before = W.sample_t == W.now
        W.frame()
        if W.R.before ~= last_before or #W.R.rows ~= last_rows then at_sample = at_sample and sampled_before end
        last_before, last_rows = W.R.before, #W.R.rows
    end
    check("every snapshot follows a sample", at_sample)
end
W = run({ class = "cryptic", talents = true }, W.R.make_plan("renegade_executor", "head"), function(w) w.proc_delay = 0.55 end)
check("a restore 0.55 s after the kill is in the same window", W.c.pass == 11 and math.abs(W.R.restore - 42) < 0.01, W.d)
check("a plan of 11 trials ends within 60 s", W.now < 100 + 2 + 60, W.now)

-- Deaths at the wrong moment, late spawns, trash.
for _, phase in ipairs({ "setup", "opening" }) do
    W = run({ class = "cryptic" }, kill_plan(3), function(w) w.act = function() local r = w.R if r.index == 2 and r.phase == phase and r.enemy and not w.once then w.once = true HEALTH_ALIVE[r.enemy] = nil end end end)
    check("an enemy that dies in " .. phase .. " is replaced", W.R.reason == "done" and W.c.pass == 3 and W.dead_kills == nil and W.spawned == 4, tostring(W.R.reason) .. " " .. W.d)
end
do
    W = world({ class = "cryptic" })
    W.hold_queue = true
    W.R.start(kill_plan(1, "head", "renegade_executor"), "old")
    frames(W, 10)
    W.R.stop() W.frame()
    W.R.start(kill_plan(1), "new")
    frames(W, 5)
    W.hold_queue = false
    W.run() frames(W, 3)
    check("a spawn of an old run is not used", #W.kills == 1 and W.kills[1].enemy.breed.name == "renegade_melee" and alive() == 0, W.kills[1] and W.kills[1].enemy.breed.name)
    W = world({ class = "cryptic" })
    W.R.start(kill_plan(1), "x")
    frames(W, 5)
    check("one spawn asked for", W.spawned == 1 and #W.queue == 0)
    W.R.stop()
    local enemy = W.enemy
    W.act = function() HEALTH_ALIVE[enemy] = nil end
    frames(W, 3)
    check("a corpse is never despawned", W.despawned == 0, W.despawned)
end
W = run({ class = "cryptic" }, kill_plan(1), function(w) w.hold_queue = true end, 40)
check("a spawn that never comes ends the run", has(tostring(W.R.reason), "nothing happened in phase setup") and W.now < 100 + 20, W.R.reason)
W = run({ class = "cryptic" }, kill_plan(1), function(w) w.after = function() w.freeze_hud = w.R.phase == "closing" end end, 40)
check("a meter that stops sampling ends the run", has(tostring(W.R.reason), "nothing happened in phase closing"), W.R.reason)
W = run({ class = "cryptic" }, { { id = "h", kind = "hand", breed = "renegade_melee", zone = "torso" } }, function(w)
    w.act = function() local r = w.R if r.phase == "open" and r.told and w.now - r.phase_t > 40 and r.enemy and HEALTH_ALIVE[r.enemy] then w.die(r.enemy, "torso", "melee", false) end end end)
check("a kill by hand may take 40 s", W.c.pass == 1, W.R.reason)

-- Outside events a trial does not plan for.
W = run({ class = "cryptic" }, kill_plan(3), function(w) once(w, 3, "closing", function() w.ext:add_damage(12, nil, nil, nil, "melee") end) end)
check("a hit inside the window is invalid, not the mod's fault", W.c.fail == 0 and W.c.invalid == 1 and has(W.d, "Toughness was lost"), W.d)
W = run({ class = "cryptic" }, kill_plan(3), function(w) once(w, 3, "closing", function() w.die({ breed = { tags = {} } }, "torso", "melee", false) end) end)
check("a second kill in the window is invalid", W.c.fail == 0 and W.c.invalid == 1 and has(W.d, "not exactly one melee kill"), W.d)
W = run({ class = "cryptic", regens = { regen(18) } })
check("strong regeneration does not move the planned states", W.c.fail == 0 and W.c.invalid == 0, W.d)
W = run({ class = "cryptic" }, kill_plan(3), function(w) once(w, 3, "open", function() w.ext:add_damage(-5, nil, nil, nil, "melee") w.ext:add_damage(9, nil, nil, nil, "melee") end) end)
check("a bar moved just before the kill is invalid", W.c.invalid == 1 and W.c.fail == 0, W.d)

-- A mod reload during a run.
do
    W = world({ class = "cryptic" })
    W.R.start(kill_plan(3), "x")
    frames(W, 30)
    W.mod._debug_truth._ofm_original, W.mod._ofm_test_hook = nil, nil
    check("after a reload the file loads again", W.load() == "runner ready" and not W.R.active and has(W.R.reason, "reloaded"), W.R.reason)
    frames(W, 3)
    check("and the old enemy is removed", alive() == 0)
    check("and a new run works", has(W.R.start(kill_plan(1), "y"), "started") and W.run() == "done")
end

-- Sharing.
W = world({ class = "cryptic", share = false })
W.R.start(kill_plan(1), "x")
W.run()
W.mode = "hub"
frames(W, 3)
check("sharing stays off for a user who had it off", W.mod._settings.share_mission_summary == false and W.shared == 0)

-- The runner's own actions against the fake engine and the game's real Toughness extension.
W = run({ class = "cryptic" }, kill_plan(1, "head"))
local k = W.kills[1]
check("the kill: melee, instakill, with the sweep's own profile and damage type", k.args.attack_type == "melee" and k.args.instakill == true and k.args.hit_zone_name == "head" and k.args.hit_actor == "j_head"
    and k.args.attacking_unit == W.unit and k.args.item == "sword" and k.profile.name == "a_profile" and k.args.damage_type == "a_type" and k.args.target_index == 1)
check("the enemy is passive and blind", k.enemy.aggro == "passive" and k.enemy.blind == true)
for _, breed in ipairs({ "chaos_plague_ogryn", "renegade_captain", "human", "nope" }) do
    W = world({ class = "cryptic" })
    check("breed refused: " .. breed, has(W.R.start({ { kind = "kill", breed = breed, zone = "torso" } }), "refused"))
end
W = run({ class = "cryptic" }, { { id = "a", kind = "idle", missing_share = 0.5 }, { id = "b", kind = "idle", missing_share = 0.2 }, { id = "c", kind = "idle", missing_share = 2 } })
check("the bar is set, also upwards, and never breaks", math.abs(W.R.rows[2].missing - 84) < 0.01 and math.abs(W.R.rows[3].missing - 33.6) < 0.01 and W.R.rows[4].missing == L.max - 1 and W.broken == 0,
    W.R.rows[2].missing .. " " .. W.R.rows[3].missing .. " " .. W.R.rows[4].missing .. " broken=" .. W.broken)
W = world({ class = "cryptic" })
local type_seen
W.ext.add_damage = function(self, amount, a, b, c, attack_type) type_seen = attack_type return getmetatable(self).__index.add_damage(self, amount, a, b, c, attack_type) end
W.R.start(kill_plan(1), "x") W.run()
check("the bar is set as melee damage", type_seen == "melee", type_seen)
W = run({ class = "cryptic" }, kill_plan(1), function(w) w.fail_kill = true end)
check("an error in the frame ends the run and removes the enemy", not W.R.active and has(W.R.reason, "engine said no") and alive() == 0)

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
