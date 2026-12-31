-- Checks what counts as shared: a Skitarius' restore only when it filled nothing, as the game decides it for Power
-- Overflow, and an ally only while the game would give them Toughness. Also the ceiling the meter's levels are measured
-- against. Usage: luajit sharing.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end
local function eq(name, got, want) check(name, math.abs(got - want) < 1e-6, string.format("got %.4f, want %.4f", got, want)) end

local MAX, FRAME = 100, 1 / 60
local MELEE, WEAKSPOT, ELITE = 5, 5, 15

local host = false
Managers.state.game_session = { is_server = function () return host end }

local hud, P

--- Starts a mission as an archetype with its sharing talent, hosting or as a client.
local function start(archetype, hosting, tiers, rules)
    host = hosting
    if hud then mod.on_game_state_changed("exit", "StateGameplay") end
    P = F.make_player(W, archetype, { max = MAX, damage = 0, tiers = tiers, rules = rules })
    P.buff._is_server = hosting
    mod.on_game_state_changed("enter", "StateGameplay")
    hud = W.new_hud()
    for _ = 1, 8 do W.t = W.t + 0.25 hud:update(0.25, W.t) end
    assert(hud._supported, archetype .. " is not supported")
end

local function frames(n) for _ = 1, n do W.t = W.t + FRAME hud:update(FRAME, W.t) end end

local function report(weakspot, elite)
    CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy({ elite = elite }), P.unit, nil, nil, weakspot, 10, "died", "melee", 1, false)
end

local function fill(amount) P.toughness.damage = math.max(0, P.toughness.damage - amount) end

--- Runs something and returns what it added to a total, once the samples have taken it in.
local function added(field, action)
    local before = mod._stats[field]
    action()
    frames(40)
    return mod._stats[field] - before
end

--- What the game shares of a kill's restores: those that found nothing missing. The order of the two talents is
-- the mod's; the game's depends on the build, and the mod cannot know it.
local function game_shares(missing, restores)
    local shared = 0
    for i = 1, #restores do
        if missing <= 0 then shared = shared + restores[i] end
        missing = math.max(0, missing - restores[i])
    end
    return shared
end

-- ----------------------------------------------------------------------------
-- Which restores are shared
-- ----------------------------------------------------------------------------

local SKITARIUS = { cryptic_shared_toughness = 1, cryptic_weakspot_kills_restore_toughness = 1, cryptic_dissector = 1, cryptic_ally_coherency_defenses_toughness = 1 }
local KILLS = {
    { "a melee kill", false, false, { MELEE } },
    { "a weakspot kill", true, false, { MELEE, WEAKSPOT } },
    { "an Elite's weakspot kill", true, true, { MELEE, WEAKSPOT, ELITE } }
}

for _, hosting in ipairs({ true, false }) do
    start("cryptic", hosting, SKITARIUS)

    for _, missing in ipairs({ 0, 1, 3, 5, 7, 10, 12, 25, 60 }) do
        for _, kill in ipairs(KILLS) do
            local label, weakspot, elite, restores = kill[1], kill[2], kill[3], kill[4]
            local want, sum = game_shares(missing, restores), 0
            for i = 1, #restores do sum = sum + restores[i] end

            local function setup() P.toughness.damage = missing frames(40) end
            local function name(how) return string.format("%s, %s, missing %d", how, label, missing) end

            if hosting then
                -- The game restores for the melee kill, reports it, and gives the talents' restores a tick later.
                setup()
                eq(name("hosting"), added("shareable", function () fill(MELEE) report(weakspot, elite) frames(1) fill(sum - MELEE) end), want)
            else
                setup()
                eq(name("client, report first"), added("shareable", function () report(weakspot, elite) frames(3) fill(sum) end), want)
                setup()
                eq(name("client, bar first"), added("shareable", function () fill(sum) frames(2) report(weakspot, elite) end), want)
            end
        end
    end

    P.toughness.damage = 7
    frames(40)
    local label = hosting and "hosting" or "client"
    eq(label .. ": two kills in one frame, missing 7", added("shareable", function ()
        if hosting then fill(MELEE) report(false, false) fill(MELEE) report(false, false) else report(false, false) report(false, false) frames(3) fill(2 * MELEE) end
    end), 0)
    eq(label .. ": and the overflow of both", added("overflowed", function ()
        P.toughness.damage = 7
        frames(40)
        if hosting then fill(MELEE) report(false, false) fill(MELEE) report(false, false) else report(false, false) report(false, false) frames(3) fill(2 * MELEE) end
    end), 3)
end

-- Data Sensor Protocol when hosting: the game's call comes before the restore, the activation right after it.
start("cryptic", true, SKITARIUS)
P.buff:add(F.buff_instance("cryptic_ally_coherency_defenses_toughness"), 7)
for _, missing in ipairs({ 0, 1, 24, 25, 60 }) do
    P.toughness.damage = missing
    frames(40)
    eq("Data Sensor Protocol, missing " .. missing, added("shareable", function ()
        mod._pulses.on_replenish_percentage(P.unit, 0.25, nil, "cryptic_talent")
        fill(25)
        mod._pulses.on_proc_active(P.buff, 7)
    end), missing == 0 and 25 or 0)
end

-- ----------------------------------------------------------------------------
-- Which allies are counted
-- ----------------------------------------------------------------------------

--- Gives an ally a character state, a keyword its buffs carry, and whether an ability revives it. A client is
-- told neither of the last two.
local function set_ally(ally, state_name, keyword, force_assist)
    ally.ext.unit_data_system = F.unit_data_ext({ character_state = { state_name = state_name }, assisted_state_input = { in_progress = false, force_assist = force_assist } })
    ally.ext.buff_system = F.buff_ext()
    if keyword then ally.ext.buff_system.keywords[keyword] = true end
end

local FIRE = "prevent_toughness_replenish_except_abilities"
local CASES = { -- label, first ally, second ally, allies counted, allies missing Toughness
    { "both up", { "walking" }, { "sprinting" }, 2, 1 },
    { "one knocked down", { "walking" }, { "knocked_down" }, 1, 0 },
    { "the healthy one knocked down", { "knocked_down" }, { "walking" }, 1, 1 },
    { "one dead, the body still there", { "dead" }, { "walking" }, 1, 1 },
    { "one waiting to be rescued", { "walking" }, { "hogtied" }, 2, 1 },
    { "one in fire, which a host knows", { "walking", FIRE }, { "walking" }, 1, 1 },
    { "both knocked down", { "knocked_down" }, { "knocked_down" }, 0, 0 },
    { "one revived by a shout, which a host knows", { "walking" }, { "knocked_down", nil, true }, 2, 1 }
}

-- One restore that is shareable as a whole for every archetype: a melee kill at full Toughness.
for _, archetype in ipairs({ "cryptic", "veteran", "dauntless" }) do
    local talent = ({ cryptic = "cryptic_shared_toughness", veteran = "veteran_share_toughness_gained", dauntless = "dauntless_passive_toughness_sharing" })[archetype]
    start(archetype, false, { [talent] = 1 })
    local fraction = mod._sources_by_archetype[archetype].share_fraction

    -- An ally whose state is not known is counted.
    local kill = function () report(false, false) end
    local shareable = added("shareable", kill)
    check(archetype .. ": the kill is shareable", shareable > 0, shareable)
    eq(archetype .. ": allies without a character state", added("shared_total", kill), 2 * fraction * shareable)

    for _, case in ipairs(CASES) do
        local label, first, second, allies, missing = archetype .. ": " .. case[1], case[2], case[3], case[4], case[5]
        set_ally(P.ally1, first[1], first[2], first[3])
        set_ally(P.ally2, second[1], second[2], second[3])
        frames(40)
        check(label .. ": allies", hud._estimator.allies == allies, hud._estimator.allies)
        check(label .. ": missing Toughness", hud._estimator.allies_missing == missing, hud._estimator.allies_missing)
        eq(label .. ": shared", added("shared_total", kill), allies * fraction * shareable)
        eq(label .. ": offered to one ally at least", added("shared", kill), allies > 0 and fraction * shareable or 0)
        eq(label .. ": shareable all the same", added("shareable", kill), shareable)
    end
end

-- ----------------------------------------------------------------------------
-- The meter's levels
-- ----------------------------------------------------------------------------

start("cryptic", false, SKITARIUS)
P.buff:add(F.buff_instance("cryptic_toughness_per_charge"))
local rate, ceiling
local sample = hud._estimator.sample
hud._estimator.sample = function (self, is_full, has_continuous, continuous, pulse, nominal_ceiling, ...)
    rate, ceiling = continuous, nominal_ceiling
    return sample(self, is_full, has_continuous, continuous, pulse, nominal_ceiling, ...)
end
frames(40)
local plain = rate / ceiling
eq("ceiling: Auto-Repair Doctrines at its highest rate for two allies", ceiling, 0.045 * MAX * 0.25 * 2)
P.buff.sb.toughness_replenish_modifier = 1.2
frames(40)
eq("ceiling with +20 % replenishment", ceiling, 0.045 * MAX * 1.2 * 0.25 * 2)
eq("the level does not depend on it", rate / ceiling, plain)
P.buff.sb.toughness_replenish_multiplier = 0.5
frames(40)
eq("nor on a multiplier", rate / ceiling, plain)

check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))
print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
