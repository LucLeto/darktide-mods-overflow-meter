-- Checks for one archetype that a destroyed corruptor growth gives no melee-kill restore: the game reports it
-- like a kill, but restores only for an enemy. Growths are living props. The game never reports the other two
-- kinds of props as killed; they are here in case that changes. What a kill talent or a blessing gives for a
-- growth is checked too, because the game asks no side there.
-- Usage: luajit prop_kills.lua <root> <archetype>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local archetype = arg[2]
local mod = W.mod
local Stats = mod._stats
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL [" .. archetype .. "] " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local function near(a, b)
    return math.abs(a - b) < 1e-6
end

local tiers = {
    cryptic = { cryptic_shared_toughness = 1 },
    dauntless = { dauntless_passive_toughness_sharing = 1 },
    veteran = { veteran_share_toughness_gained = 1 },
    zealot = { zealot_toughness_on_heavy_kills = 1 }
}

local P = F.make_player(W, archetype, { max = 100, damage = 0, tiers = tiers[archetype] or {} })

-- The sides as the game keeps them: a unit without the side extension is nobody's enemy.
local enemies = {}
local asked = 0
local has_side_system = true
local other_systems = Managers.state.extension.system

Managers.state.extension.system = function (self, name)
    if name ~= "side_system" then
        return other_systems(self, name)
    end

    return has_side_system and {
        is_enemy = function (_, unit, target)
            asked = asked + 1

            check("the side is asked for the local player", unit == P.unit)

            return enemies[target] == true
        end
    } or nil
end

local function target(breed_type, is_enemy)
    local unit = { ext = { unit_data_system = F.unit_data_ext({}, { breed_type = breed_type, tags = {} }) } }

    enemies[unit] = is_enemy or nil

    return unit
end

mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

step(4)
check("supported", hud._supported == true)

local function counted(attacked_unit, options)
    options = options or {}

    local overflowed, generated, shared = Stats.overflowed, Stats.generated, Stats.shared

    CLASS.AttackReportManager.add_attack_result({}, options.profile or { name = "x" }, attacked_unit, P.unit, nil, nil, false, 10, options.result or "died", options.attack_type or "melee", 1, false)
    step(1)

    return Stats.overflowed - overflowed, Stats.generated - generated, Stats.shared - shared
end

local kill, kill_generated, kill_shared = counted(target("minion", true))
local shares = archetype == "cryptic" or archetype == "dauntless" or archetype == "veteran"

check("an enemy restores", kill > 0 and near(kill, kill_generated), kill)
check("only the sharing talents share it", (kill_shared > 0) == shares, kill_shared)
check("an ordinary enemy needs no look at the sides", asked == 0, asked)

for _, breed_type in ipairs({ "living_prop", "objective_prop", "prop" }) do
    local overflowed, generated, shared = counted(target(breed_type, false))

    check(breed_type .. ": nothing overflows", overflowed == 0, overflowed)
    check(breed_type .. ": nothing is generated", generated == 0, generated)
    check(breed_type .. ": nothing is shared", shared == 0, shared)
end

check("every prop was looked up", asked == 3, asked)
check("a living prop on the enemy side restores", near((counted(target("living_prop", true))), kill))
check("an enemy that is a ragdoll already, without a side, restores", near((counted(target("minion", false))), kill))
check("a body a client no longer finds restores", near((counted(nil)), kill))
check("a target without breed restores", near((counted({})), kill))
check("a target whose breed is not set up restores", near((counted({ ext = { unit_data_system = F.unit_data_ext({}, nil) } })), kill))
check("a hit restores nothing", counted(target("minion", true), { result = "damaged" }) == 0)
check("a shot restores nothing", counted(target("minion", true), { attack_type = "ranged" }) == 0)

has_side_system = false
check("a prop without the side system: nothing", counted(target("living_prop", true)) == 0)
has_side_system = true

-- Below full, the restore the game refused must not show as Toughness gained either.
P.toughness.damage = 50
step(1)

local replenished = Stats.replenished

counted(target("living_prop", false))
check("below full: nothing either", near(Stats.replenished, replenished) and near((counted(target("living_prop", false))), 0))

P.toughness.damage = 0
step(8)

if archetype == "zealot" then
    local heavy = { name = "x", melee_attack_strength = "heavy" }
    local both = counted(target("minion", true), { profile = heavy })

    check("Vicious Offering restores for a growth, the melee kill does not", near((counted(target("living_prop", false), { profile = heavy })), both - kill), both)
end

-- Reassuringly Accurate asks for a critical kill with the gun and Born in Blood for a close one, whatever died.
local guns = {
    adamant = "shotgun_p4_toughness_on_close_range_kills",
    broker = "dual_stubpistols_p1_toughness_on_close_range_kills",
    dauntless = "crossbow_p1_toughness_on_close_range_kills",
    ogryn = "ogryn_gauntlet_p1_toughness_on_crit_kills"
}
local gun = P.buff:add(F.buff_instance("weapon_trait_bespoke_" .. (guns[archetype] or "laspistol_p1_toughness_on_crit_kills"), { toughness_fixed_percentage = 0.1 }), 1)

gun._ctx.item_slot_name = "slot_secondary"
P.components.inventory = { wielded_slot = "slot_secondary" }
W.positions[P.unit] = 0
step(8)

local before = Stats.overflowed

CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, target("living_prop", false), P.unit, nil, 5, false, 10, "died", "ranged", 1, true)
step(1)
check("a blessing restores for a growth", near(Stats.overflowed - before, 10), Stats.overflowed - before)

check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
