-- Checks the on-kill blessings (Gloryhunter, Reassuringly Accurate, Born in Blood) through every class's real
-- pulse module: counted from the attack reports alone, as a client and when hosting, for kills made with the
-- blessing's own gun only. Usage: luajit kill_blessings.lua <root>   (next to env.lua and fakes.lua)
local here = arg[0]:match("^(.*)[/\\]") or "."
local F = dofile(here .. "/fakes.lua")
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end

local function near(a, b) return math.abs(a - b) < 1e-6 end

local PREFIX = "weapon_trait_bespoke_"
local ELITES = PREFIX .. "stubrevolver_p1_toughness_on_elite_kills"
local CRITS = PREFIX .. "laspistol_p1_toughness_on_crit_kills"
local CLOSE = PREFIX .. "shotgun_p3_toughness_on_close_range_kills"
-- What each class's guns can have. The Skitarius has no Born in Blood, the Sister no Laspistol.
local HAS_CRITS = { cryptic = true, veteran = true, zealot = true, psyker = true }
local HAS_CLOSE = { veteran = true, zealot = true, psyker = true, dauntless = true }
local ELITE, CRIT, NEAR = 10, 12, 5

for _, class in ipairs({ "cryptic", "veteran", "zealot", "psyker", "dauntless" }) do
    for _, side in ipairs({ "client", "host" }) do
        local W = dofile(here .. "/env.lua")(arg[1])
        local mod, Stats = W.mod, W.mod._stats
        local name = class .. ", " .. side .. ": "

        -- ------------------------------------------------------------------ weapons
        local profiles = W.profiles
        local weapons = W.modules["scripts/settings/equipment/weapon_templates/weapon_templates"]
        local function profile(id, fields)
            local p = fields or {}
            p.name = id
            profiles[id] = p
            return p
        end
        local SHOT, BLAST, BASH = profile("gun_shot"), profile("gun_blast"), profile("gun_bash")
        local RIFLE_SHOT, KNIFE, FRAG = profile("rifle_shot"), profile("throwing_knife"), profile("frag_grenade")
        local AXE, DOG = profile("axe_light"), profile("companion_bite")
        local BLEEDING, BURNING, PHOSPHOR = profile("bleeding"), profile("burning"), profile("phosphor_burning")
        local TOXIN = profile("toxin_variant_3")

        -- Shaped like the game's guns, with the throw action every weapon has, a table used twice and a cycle.
        local hit_scan = { name = "gun_bullet", damage = { impact = { damage_profile = SHOT }, penetration = { stop_explosion_template = { name = "gun_explosion", damage_profile = BLAST, close_damage_profile = BLAST } } } }
        local shoot = { fire_configuration = { hit_scan_template = hit_scan }, kind = "shoot_hit_scan" }
        shoot.itself = shoot
        local throw = { override_origin_slot_func = function() end, projectile_template = { damage = { impact = { damage_profile = KNIFE } } } }
        weapons.gun = { actions = { action_shoot = shoot, action_shoot_zoomed = { fire_configuration = { hit_scan_template = hit_scan } }, action_bash = { damage_profile = BASH }, grenade_ability_zealot_throwing_knives = throw } }
        weapons.rifle = { actions = { action_shoot = { damage_profile = RIFLE_SHOT }, grenade_ability_zealot_throwing_knives = throw } }
        weapons.phosphor = { actions = { action_shoot = { damage_profile = SHOT, explosion_template = { damage_profile = BLAST, on_hit_buff_template_name = "phosphor_burn" } } } }

        -- ------------------------------------------------------------------ player
        local P = F.make_player(W, class, { max = 100, damage = 0 })
        local inventory = { wielded_slot = "slot_secondary" }
        local gun_slot = { last_unwield_t = 0 }
        P.components.inventory = inventory
        P.components.slot_secondary = gun_slot
        P.buff._is_server = side == "host"
        W.positions[P.unit] = 0
        HEALTH_ALIVE = HEALTH_ALIVE or {}

        local function blessing(template_name, fraction, index, weapon, slot)
            local instance = F.buff_instance(template_name, { toughness_fixed_percentage = 0.01 }, { override = { toughness_fixed_percentage = fraction } })
            instance._ctx.item_slot_name = slot or "slot_secondary"
            instance._ctx.item = { name = weapon, weapon_template = weapon }
            return P.buff:add(instance, index)
        end
        local function equip(weapon)
            for i = #P.buff.list, 1, -1 do P.buff.list[i] = nil end
            blessing(ELITES, ELITE / 100, 1, weapon)
            if HAS_CRITS[class] then blessing(CRITS, CRIT / 100, 2, weapon) end
            if HAS_CLOSE[class] then blessing(CLOSE, NEAR / 100, 3, weapon) end
        end
        equip("gun")

        mod.on_game_state_changed("enter", "StateGameplay")
        local hud = W.new_hud()
        local function step(n) for _ = 1, n or 1 do W.t = W.t + 0.25 hud:update(0.25, W.t) end end
        step(5)

        local function counted(fn)
            local before = Stats.overflowed
            fn()
            step(1)
            return Stats.overflowed - before
        end
        local function active(index) CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, index, W.t, false) end
        --- A kill 20 m away with the gun's shot, unless the options say otherwise.
        local function kill(o)
            local target = F.enemy(o.tags or {})
            if o.unknown then target = nil end
            CLASS.AttackReportManager.add_attack_result({}, o.profile or SHOT, target, o.by or P.unit, nil, o.at or 20, false, 10, o.result or "died", o.type or "ranged", 1, o.crit or false)
        end
        local function eq(what, want, fn)
            local got = counted(fn)
            check(name .. what, near(got, want), got .. ", expected " .. want)
        end
        local elite = { elite = true }
        local crit = HAS_CRITS[class] and CRIT or 0
        local close = HAS_CLOSE[class] and NEAR or 0

        -- ------------------------------------------------------------------ reports alone
        eq("an Elite, no activation", ELITE, function() kill({ tags = elite }) end)
        eq("two Elites with one shot", 2 * ELITE, function() kill({ tags = elite }) kill({ tags = elite }) end)
        eq("activations add nothing", ELITE, function() kill({ tags = elite }) active(1) active(1) end)
        eq("activations alone count nothing", 0, function() active(1) active(2) active(3) end)
        eq("a critical kill", crit, function() kill({ crit = true }) end)
        eq("close kills: 5 m and 12.5 m, not 12.6 m", 2 * close, function() kill({ at = 5 }) kill({ at = 12.5 }) kill({ at = 12.6 }) end)
        eq("a close critical Elite kill gives all", ELITE + crit + close, function() kill({ tags = elite, crit = true, at = 5 }) end)
        eq("a hit that kills nothing", 0, function() kill({ tags = elite, crit = true, at = 5, result = "damaged" }) end)
        eq("a teammate's kill", 0, function() kill({ tags = elite, crit = true, at = 5, by = P.ally1 }) end)

        -- ------------------------------------------------------------------ who counts as an Elite
        eq("a Specialist, a Monstrosity and a captain", 0, function() kill({ tags = { special = true } }) kill({ tags = { monster = true } }) kill({ tags = { captain = true } }) end)
        eq("a unit the server no longer had", crit, function() kill({ unknown = true, crit = true }) end)

        -- ------------------------------------------------------------------ made with the gun
        eq("the gun's explosion", ELITE, function() kill({ tags = elite, profile = BLAST, type = "explosion", at = 5 }) end)
        eq("the gun's bash, with the melee-kill restore", ELITE + 5, function() kill({ tags = elite, profile = BASH, type = "melee", at = 5 }) end)
        eq("a grenade that lands with the gun in hand", 0, function() kill({ tags = elite, crit = true, at = 5, profile = FRAG, type = "explosion" }) end)
        eq("a knife thrown with the gun in hand", 0, function() kill({ tags = elite, crit = true, at = 5, profile = KNIFE }) end)
        eq("the companion", 0, function() kill({ tags = elite, at = 5, profile = DOG, type = "companion_dog" }) end)
        eq("the melee weapon's kill, reported after drawing the gun", 5, function() kill({ tags = elite, crit = true, profile = AXE, type = "melee" }) end)
        eq("a report without a profile", 0, function() P.buff._probe = mod._blessings.on_kill(F.enemy(elite), P.unit, nil, 5, "ranged", true) end)
        check(name .. "a report without a profile returns nothing", P.buff._probe == nil)

        -- ------------------------------------------------------------------ damage over time
        eq("bleeding another weapon caused", 0, function() kill({ tags = elite, profile = BLEEDING, type = "buff" }) end)
        eq("the Needle Pistol's toxin", 0, function() kill({ tags = elite, profile = TOXIN, type = "buff" }) end)
        local bleed = P.buff:add(F.buff_instance(PREFIX .. "shotgun_p3_bleed_on_crit", { target_buff_data = { internal_buff_name = "bleed" } }), 4)
        bleed._ctx.item_slot_name = "slot_primary"
        step(5)
        eq("bleeding from the melee weapon's blessing", 0, function() kill({ tags = elite, profile = BLEEDING, type = "buff" }) end)
        bleed._ctx.item_slot_name = "slot_secondary"
        step(5)
        eq("bleeding from the gun's own blessing", ELITE, function() kill({ tags = elite, profile = BLEEDING, type = "buff", at = 5 }) end)
        inventory.wielded_slot = "slot_primary"
        gun_slot.last_unwield_t = W.t - 0.1
        eq("its bleeding, reported just after the swap", side == "client" and ELITE or 0, function() kill({ tags = elite, profile = BLEEDING, type = "buff" }) end)
        gun_slot.last_unwield_t = W.t - 0.21
        eq("its bleeding, long after the swap", 0, function() kill({ tags = elite, profile = BLEEDING, type = "buff" }) end)
        inventory.wielded_slot = "slot_secondary"
        eq("burning stays another weapon's", 0, function() kill({ tags = elite, profile = BURNING, type = "buff" }) end)
        P.buff:remove(bleed)

        -- ------------------------------------------------------------------ in hand
        inventory.wielded_slot = "slot_primary"
        gun_slot.last_unwield_t = W.t - 1
        -- These guns hit at once, so a client's late report means the gun was still in hand.
        eq("a shot reported long after the swap", side == "client" and ELITE + crit + close or 0, function() kill({ tags = elite, crit = true, at = 5 }) end)
        gun_slot.last_unwield_t = W.t - 0.1
        eq("a shot followed by a quick swap", side == "client" and ELITE or 0, function() kill({ tags = elite }) end)
        P.components.slot_secondary = nil
        step(5)
        eq("no slot component", side == "client" and ELITE or 0, function() kill({ tags = elite }) end)
        P.components.slot_secondary = gun_slot
        inventory.wielded_slot = "slot_secondary"
        step(5)

        -- ------------------------------------------------------------------ another weapon, as in the Psykhanium
        equip("rifle")
        step(5)
        eq("after a weapon swap: the old gun's profile", 0, function() kill({ tags = elite }) end)
        eq("after a weapon swap: the new gun's", ELITE, function() kill({ tags = elite, profile = RIFLE_SHOT }) end)
        equip("phosphor")
        step(5)
        eq("fire from the gun's explosion", ELITE, function() kill({ tags = elite, profile = PHOSPHOR, type = "buff", at = 5 }) end)
        equip("not_in_the_game")
        step(5)
        eq("an unknown gun counts its shots", ELITE, function() kill({ tags = elite, profile = RIFLE_SHOT }) kill({ tags = elite, profile = FRAG, type = "explosion" }) end)
        P.buff.list = {}
        step(5)
        eq("no blessing left", 0, function() kill({ tags = elite, crit = true, at = 5 }) end)

        -- ------------------------------------------------------------------ headroom, refusal, cost
        equip("gun")
        step(5)
        P.toughness.damage = 4
        step(2)
        eq("4 missing: 6 of 10 overflow", 6, function() kill({ tags = elite }) P.toughness.damage = 0 end)
        P.buff.keywords.prevent_toughness_replenish = true
        eq("refused", 0, function() kill({ tags = elite, crit = true, at = 5 }) end)
        P.buff.keywords.prevent_toughness_replenish = nil

        local Blessings, target = mod._blessings, F.enemy(elite)
        local templates = mod._sources_by_archetype[class]
        Blessings.refresh(P.buff, templates, P.unit.ext.unit_data_system)
        collectgarbage() collectgarbage("stop")
        local before = collectgarbage("count")
        for _ = 1, 1000 do Blessings.on_kill(target, P.unit, SHOT, 5, "ranged", true) Blessings.on_kill(target, P.unit, FRAG, 5, "explosion", false) end
        for _ = 1, 1000 do Blessings.refresh(P.buff, templates, P.unit.ext.unit_data_system) end
        local grown = collectgarbage("count") - before
        collectgarbage("restart")
        check(name .. "kills and refreshes allocate nothing (run with -joff)", grown < 0.1, grown .. " KB")

        check(name .. "no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))
    end
end

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
