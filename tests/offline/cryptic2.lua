-- Checks the Skitarius statistics read (missing Toughness at the last sample), Voltaic
-- Restoration, Data Sensor Protocol and Invigorating Overload. Usage: luajit cryptic2.lua <root> [variant]
-- variant "none": no talents, so the three new restores must stay silent.
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local variant = arg[2] or "all"
local mod = W.mod
local Stats = mod._stats
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local function near(a, b)
    return math.abs(a - b) < 1e-6
end

local with_talents = variant == "all"
local P = F.make_player(W, "cryptic", {
    max = 100,
    damage = 0,
    tiers = with_talents and {
        cryptic_shared_toughness = 1,
        cryptic_coherency_toughness_on_ability = 1
    } or { cryptic_shared_toughness = 1 },
    rules = with_talents and { cryptic_overload_keystone_explosion_restores_toughness_and_stamina = true } or {}
})
local unit = P.unit
local toughness = P.toughness
local Pulses = mod._pulses

-- Data Sensor Protocol grants two buffs, so the game keeps no tier for this one: the passive buff
-- on the unit has to be enough.
local SENSOR_INDEX = 9
if with_talents then
    P.buff:add(F.buff_instance("cryptic_ally_coherency_defenses_toughness"), SENSOR_INDEX)
end

local health = { dmg = 0 }
function health:damage_taken() return self.dmg end
unit.ext.health_system = health
P.buff.stacks.cryptic_overload_keystone_stack = 1

mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

local function counted(fn)
    local before = Stats.overflowed
    fn()
    step(1)
    return Stats.overflowed - before
end

step(4)
check("supported", hud._supported == true)
check("no warnings at start", #W.warnings == 0, table.concat(W.warnings, "; "))

local function kill(tags, attack_type)
    CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, F.enemy(tags or {}), unit, nil, nil, false, 10, "died", attack_type or "melee", 1, false)
end

local function ability_use()
    CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, "on_combat_ability", { ability_cost = 1 })
end

if with_talents then
    check("Voltaic Restoration found", Pulses.has_voltaic_restoration == true)
    check("Data Sensor Protocol found through its buff", Pulses.has_data_sensor == true)
    check("Invigorating Overload found", Pulses.has_overload_restore == true)
end

-- ------------------------------------------------------------ missing Toughness at the last sample
-- The bar already shows a melee kill's 5 when the kill report arrives: 4 were missing at the
-- sample, so only 1 overflowed.
toughness.damage = 4
step(1)
toughness.damage = 0
check("kill the bar already shows: 1 overflowed", near(counted(function () kill() end), 1), Stats.overflowed)

-- Two kills the bar already shows, 8 missing at the sample: the first fills 5, the second 3.
toughness.damage = 8
step(1)
toughness.damage = 0
check("two shown kills: 2 overflowed", near(counted(function () kill() kill() end), 2))

-- The bar has not caught up: the current read is the larger one.
toughness.damage = 2
step(1)
toughness.damage = 3
check("bar behind the sample: current read", near(counted(function () kill() end), 2))

-- The bar is full at the event, but the kill filled the last 4 itself, so Power Overflow does not share it.
toughness.damage = 4
step(1)
toughness.damage = 0
kill()
check("a shown kill that filled the bar is not shared", near(Pulses.pending_fraction, 0), Pulses.pending_fraction)
kill()
check("the next one at full is", near(Pulses.pending_fraction, 0.05), Pulses.pending_fraction)
step(1)
toughness.damage = 0
step(1)

-- ------------------------------------------------------------ Voltaic Restoration
local expected_voltaic = with_talents and 20 or 0
check("ability use at full: 20", near(counted(ability_use), expected_voltaic))

ability_use()
check("ability use at full is shared", near(Pulses.pending_fraction, with_talents and 0.2 or 0), Pulses.pending_fraction)
step(1)

-- The event comes before the game applies the restore, so the current bar counts even when the
-- last sample saw more missing.
toughness.damage = 30
step(1)
toughness.damage = 10
check("ability use reads the bar as it is", near(counted(ability_use), with_talents and 10 or 0))
toughness.damage = 0
step(1)

P.buff.sb.toughness_replenish_modifier = 1.2
check("ability use scaled by stat buffs", near(counted(ability_use), with_talents and 24 or 0))
P.buff.sb.toughness_replenish_modifier = 1

unit.ext.unit_data_system.is_resimulating = true
check("re-simulated ability use ignored", near(counted(ability_use), 0))
unit.ext.unit_data_system.is_resimulating = false

-- Voltaic Overcharge's restore on using Voltaic Emitter: a server correction runs the frames of that use again
local function emitter_use()
    CLASS.ActionCrypticDischarge.start({ _player_unit = unit, _talent_extension = { has_special_rule = function () return true end }, _ability_cost_at_start = 2, _buff_extension = P.buff }, {}, W.t)
end

check("Voltaic Emitter use counted", near(counted(emitter_use), 50))
unit.ext.unit_data_system.is_resimulating = true
check("the same use run again ignored", near(counted(emitter_use), 0))
unit.ext.unit_data_system.is_resimulating = false

P.components.character_state.state_name = "knocked_down"
check("ability use while knocked down refused", near(counted(ability_use), 0))
P.components.character_state.state_name = "walking"

P.buff.keywords.prevent_toughness_replenish = true
check("ability use in fire refused", near(counted(ability_use), 0))
P.buff.keywords.prevent_toughness_replenish = nil

-- ------------------------------------------------------------ Data Sensor Protocol
-- The game decides when it restores, and tells the client that the buff activated; this player is a
-- client. The suite gaps_skitarius.lua runs the game's own code for this.
local expected_sensor = with_talents and 25 or 0
local function hit(activates)
    health.dmg = health.dmg + 10
    if activates then
        CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, SENSOR_INDEX, W.t, false)
    end
end
check("health damage: 25", near(counted(function () hit(true) end), expected_sensor))
W.t = W.t + 5
check("within the 15 s cooldown: nothing", near(counted(hit), 0))
check("healing: nothing", near(counted(function () health.dmg = 0 end), 0))
W.t = W.t + 15
P.components.character_state.state_name = "dead"
check("dead: nothing", near(counted(hit), 0))
P.components.character_state.state_name = "walking"
check("after the cooldown: 25 again", near(counted(function () hit(true) end), expected_sensor))
W.t = W.t + 16
P.components.character_state.state_name = "knocked_down"
check("knocked down: refused", near(counted(function () hit(true) end), 0))
P.components.character_state.state_name = "walking"
check("the refused restore started the cooldown", near(counted(hit), 0))

-- ------------------------------------------------------------ Invigorating Overload
local expected_overload = with_talents and 20 or 0
check("stacks building: nothing", near(counted(function () P.buff.stacks.cryptic_overload_keystone_stack = 6 end), 0))
check("trigger to the base stack: 20", near(counted(function () P.buff.stacks.cryptic_overload_keystone_stack = 1 end), expected_overload))
P.buff.stacks.cryptic_overload_keystone_stack = 6
step(1)
check("trigger with new stacks in the same sample: 20", near(counted(function () P.buff.stacks.cryptic_overload_keystone_stack = 3 end), expected_overload))
check("keystone removed: nothing", near(counted(function () P.buff.stacks.cryptic_overload_keystone_stack = 0 end), 0))

check("no warnings at the end", #W.warnings == 0, table.concat(W.warnings, "; "))

-- The labels reach the solo-play comparison, which needs one restore on the game's side.
W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler({ _unit = unit }, 1, 0, "ability_stance")
mod.on_game_state_changed("exit", "StateGameplay")
local text = table.concat(W.infos, "\n")

if with_talents then
    check("Voltaic Restoration labelled", text:find("mod-only source=cryptic_talent:cryptic_coherency_toughness_on_ability events=", 1, true) ~= nil)
    check("Data Sensor Protocol labelled", text:find("mod-only source=cryptic_talent:cryptic_ally_coherency_defenses_toughness events=2", 1, true) ~= nil)
    check("Invigorating Overload labelled", text:find("mod-only source=cryptic_talent:cryptic_overload_keystone events=2", 1, true) ~= nil)
end

check("bar samples reported", text:find("[OFM] samples all count=", 1, true) ~= nil)

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
