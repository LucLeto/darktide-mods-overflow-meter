-- Checks the blessing rules the Ogryn's weapons bring, through the real pulse modules, as a client and when
-- hosting: Slow and Steady on every weapon that has it and in every class, Confident Strike on his weapons,
-- Inspiring Barrage on the guns that count a combo (Kickback, Thugshot), and the on-kill blessings of the
-- grenade launchers (Rumbler, Grenadier Gauntlet), whose grenades can kill after the gun was put away.
-- Usage: luajit -joff ogryn_blessings.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1] or (here .. "/../..")
local F = dofile(here .. "/fakes.lua")
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local PREFIX = "weapon_trait_bespoke_"
local MAUL = PREFIX .. "maul_2h_p1_toughness_on_hit_based_on_charge_time"
local HAMMER = PREFIX .. "ogryn_hammer_2h_p1_toughness_on_hit_based_on_charge_time"
local PICKAXE = PREFIX .. "ogryn_pickaxe_2h_p1_toughness_on_hit_based_on_charge_time"
local PICKAXE_CHAINED = PREFIX .. "ogryn_pickaxe_2h_p1_toughness_recovery_on_chained_attacks"

--- What the game's class system does to a deleted object: any access but the raw flag raises an error.
local function delete(instance)
    for key in pairs(instance) do instance[key] = nil end

    instance.__deleted = true
    setmetatable(instance, { __index = function (_, key) error("Cannot access property " .. tostring(key) .. " on destroyed object") end })
end

--- Starts a mission. `blessings` lists template name, template, buff options and slot.
local function world(class, side, blessings, damage)
    local W = dofile(here .. "/env.lua")(root)
    local A = { W = W, mod = W.mod, Stats = W.mod._stats }
    local P = F.make_player(W, class, { max = 100, damage = damage or 0 })

    A.P = P
    HEALTH_ALIVE = HEALTH_ALIVE or {}
    P.components.inventory = { wielded_slot = "slot_primary" }
    P.components.slot_secondary = { last_unwield_t = 0 }
    P.buff._is_server = side == "host"
    Managers.state.game_session = { is_server = function () return side == "host" end }
    W.positions[P.unit] = 0
    A.instances = {}

    for i, blessing in ipairs(blessings) do
        local instance = F.buff_instance(blessing[1], blessing[2], blessing[3])

        instance._ctx.item_slot_name = blessing[4] or "slot_primary"
        instance._ctx.item = { name = "weapon", weapon_template = "weapon" }
        A.instances[i] = P.buff:add(instance, i)
    end

    function A.start()
        W.mod.on_game_state_changed("enter", "StateGameplay")
        A.hud = W.new_hud()
        A.step(5)
    end

    function A.step(n)
        for _ = 1, n or 1 do
            W.t = W.t + 0.25
            A.hud:update(0.25, W.t)
        end
    end

    --- One short frame.
    function A.tick()
        W.t = W.t + 1 / 52
        A.hud:update(1 / 52, W.t)
    end

    --- Sets the round trip a client reads. The modules take it over within a second.
    function A.set_round_trip(seconds)
        Managers.connection = { is_client = function () return side == "client" end, host = function () return "server" end }
        Network = { ping = function () return seconds end }
        A.step(5)
    end

    function A.event(name, params, extension)
        CLASS.PlayerUnitBuffExtension.add_proc_event(extension or P.buff, name, params or {})
    end

    function A.active(index)
        CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, index, W.t, false)
    end

    function A.counted(fn)
        local before = A.Stats.overflowed

        fn()
        A.step(1)

        return A.Stats.overflowed - before
    end

    function A.eq(name, want, fn)
        local got = A.counted(fn)

        check(class .. ", " .. side .. ": " .. name, math.abs(got - want) < 1e-6, got .. ", expected " .. want)
    end

    function A.finish()
        check(class .. ", " .. side .. ": no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))
    end

    return A
end

-- ---------------------------------------------------------------------------- Slow and Steady
local FIVE = { toughness_fixed_percentage = 0.05 }
local EIGHT = { override = { toughness_fixed_percentage = 0.08 } }
local SEVEN = { override = { toughness_fixed_percentage = 0.07 } }
--- The item of every blessing here, as the game passes it with each blow of the weapon.
local OWN = { name = "weapon" }

local function target(breed_type)
    local unit = F.enemy({})

    unit.ext.unit_data_system._breed.breed_type = breed_type or "minion"

    return unit
end

--- The parameters of one hit; the options overwrite what the game passes for a blow with the weapon.
local function hit(options)
    local params = { attack_type = "melee", attacked_unit = target(), attacking_item = OWN, target_index = 1, target_number = 1, is_instakill = false }

    for key, value in pairs(options or {}) do params[key] = value end

    return params
end

for _, side in ipairs({ "client", "host" }) do
    for _, setup in ipairs({
        { "cryptic", HAMMER }, { "veteran", HAMMER }, { "zealot", HAMMER }, { "psyker", HAMMER }, { "dauntless", MAUL },
        { "adamant", HAMMER }, { "broker", HAMMER }, { "ogryn", HAMMER }, { "ogryn", PICKAXE }
    }) do
        local class, blessing = setup[1], setup[2]
        local A = world(class, side, { { blessing, FIVE, EIGHT } })
        local P, event = A.P, A.event

        A.start()

        local function windup(steps, extension)
            for _ = 1, steps do event("on_windup_trigger", nil, extension) end
        end

        --- Winds up, swings and hits. The options are the number the game sends at the end, if not that of the
        -- hits, and whether the hits were only found while re-simulating, when the game queues no event for them.
        local function swing(steps, hits, options)
            options = options or {}
            windup(steps, options.extension)
            event("on_sweep_start", {}, options.extension)

            for i = 1, options.unseen and 0 or hits do event("on_hit", hit({ target_index = i, target_number = i }), options.extension) end

            event("on_sweep_finish", { num_hit_units = options.sent or hits, combo_count = 0 }, options.extension)
        end

        P.buff.sb.toughness_replenish_modifier = 2
        A.eq("two steps, three enemies: 16 once, no stat buffs", 16, function () swing(2, 3) end)
        P.buff.sb.toughness_replenish_modifier = 1
        A.eq("five steps count as three", 24, function () swing(5, 1) end)
        A.eq("no wind-up", 0, function () swing(0, 1) end)
        A.eq("a miss forgets the wind-up", 0, function () swing(2, 0) swing(0, 1) end)
        A.eq("a wind-up without an attack stays for the next one", 16, function () windup(1) windup(1) swing(0, 2) end)
        A.eq("a hit the game forgot after a correction", 8, function () swing(1, 1, { sent = 0 }) end)
        A.eq("its activations count nothing", 0, function () A.active(1) A.active(1) end)
        A.eq("another player's attack", 0, function () swing(2, 1, { extension = F.buff_ext() }) end)

        if side == "client" then
            A.eq("an enemy only found while re-simulating", 16, function () swing(2, 1, { unseen = true }) end)
            A.eq("that wind-up is gone after it", 0, function () swing(2, 0, { unseen = true }) swing(0, 1) end)
            A.eq("one found while re-simulating, one after it: 16 once", 16, function ()
                windup(2)
                event("on_sweep_start", {})
                event("on_hit", hit({ target_index = 2, target_number = 2 }))
                event("on_sweep_finish", { num_hit_units = 2, combo_count = 0 })
            end)
        end

        -- The game asks only for a blow with the weapon. It reports a barrel's hit like an enemy's, but leaves the
        -- barrel out of the number at the end; a crate has no breed, and it reports nothing.
        A.eq("a barrel alone", 16, function ()
            windup(2)
            event("on_sweep_start", {})
            event("on_hit", hit({ attacked_unit = target("prop") }))
            event("on_sweep_finish", { num_hit_units = 0, combo_count = 0 })
        end)
        A.eq("a barrel, then an enemy: 16 once", 16, function ()
            windup(2)
            event("on_sweep_start", {})
            event("on_hit", hit({ attacked_unit = target("prop") }))
            event("on_hit", hit())
            event("on_sweep_finish", { num_hit_units = 1, combo_count = 0 })
        end)
        A.eq("a crate alone", 0, function () swing(2, 0) end)
        A.eq("a lunge or slide into an enemy leaves the wind-up", 0, function ()
            windup(2)

            local lunge = hit({ target_index = 0, target_number = 0 })

            lunge.attacking_item = nil
            event("on_hit", lunge)
        end)
        A.eq("a hit with something else leaves it as well", 0, function ()
            event("on_hit", hit({ attacking_item = { name = "grenade" } }))
            event("on_hit", hit({ attack_type = "push" }))
            event("on_hit", hit({ attack_type = "explosion" }))
            event("on_hit")
        end)
        A.eq("until the next blow", 16, function () swing(0, 1) end)

        P.components.inventory.wielded_slot = "slot_secondary"
        A.eq("another weapon in hand", 0, function () swing(2, 1) end)
        P.components.inventory.wielded_slot = "slot_primary"

        A.eq("kept through the refresh every second", 16, function ()
            event("on_windup_trigger")
            A.step(6)
            swing(1, 1)
        end)

        P.unit.ext.unit_data_system.is_resimulating = true
        A.eq("while re-simulating", 0, function () swing(2, 1) end)
        P.unit.ext.unit_data_system.is_resimulating = false
        A.eq("those wind-ups are not kept", 0, function () swing(0, 1) end)

        -- The Veteran's module keeps weapon changes to itself; none of his weapons has the blessing.
        if class ~= "veteran" then
            A.eq("a weapon change forgets the wind-up", 0, function ()
                event("on_windup_trigger")
                event("on_wield")
                swing(0, 1)
            end)
        end

        P.buff.keywords.prevent_toughness_replenish = true
        A.eq("refused", 0, function () swing(2, 1) end)
        P.buff.keywords.prevent_toughness_replenish = nil

        event("on_windup_trigger")
        P.buff:remove(A.instances[1])
        A.step(5)
        A.eq("the blessing left with its weapon", 0, function () swing(1, 1) end)
        A.instances[1] = P.buff:add(F.buff_instance(blessing, FIVE, EIGHT), 1)
        A.step(5)
        event("on_windup_trigger")
        P.buff:remove(A.instances[1])
        delete(A.instances[1])
        A.eq("a deleted blessing raises no error", 0, function () swing(1, 1) swing(1, 1, { unseen = true }) end)
        A.finish()
    end
end

-- When the module names the restore: at the hit, before the game applies it. Only what the client found while
-- re-simulating comes at the end of the sweep, and is marked as possibly applied.
do
    local W = dofile(here .. "/env.lua")(root)
    local Blessings, buff = W.mod._blessings, F.buff_ext()

    for i, entry in ipairs({ { PICKAXE, EIGHT }, { PICKAXE_CHAINED, SEVEN } }) do
        local instance = F.buff_instance(entry[1], FIVE, entry[2])

        instance._ctx.item_slot_name, instance._ctx.item = "slot_primary", OWN
        buff:add(instance, i)
    end

    Blessings.reset()
    Blessings.refresh(buff, { weapon_toughness_proc_templates = {}, continuous_fire_templates = {} })

    local function returns(name, event, params, fraction, is_late)
        local got, late = Blessings.on_event(buff, event, params)

        check(name, (got == nil and fraction == nil or got and fraction and math.abs(got - fraction) < 1e-9) and (late or false) == is_late, tostring(got) .. " " .. tostring(late))
    end

    for combo_count = 1, 2 do
        local chained = combo_count == 2 and 0.07 or nil

        returns("the wind-up", "on_windup_trigger", {}, nil, false)
        returns("the start", "on_sweep_start", {}, nil, false)
        returns("the first hit restores, before the game does", "on_hit", hit(), 0.08, false)
        returns("the second hit", "on_hit", hit({ target_index = 2, target_number = 2 }), nil, false)
        returns("the end has only Confident Strike's", "on_sweep_finish", { num_hit_units = 2, combo_count = combo_count }, chained, false)
    end

    returns("the wind-up", "on_windup_trigger", {}, nil, false)
    returns("the end after an unseen hit has both", "on_sweep_finish", { num_hit_units = 1, combo_count = 3 }, 0.15, true)
    returns("the wind-up", "on_windup_trigger", {}, nil, false)
    returns("a miss", "on_sweep_finish", { num_hit_units = 0, combo_count = 0 }, nil, false)
    returns("no parameters at the end", "on_sweep_finish", nil, nil, false)

    collectgarbage()
    collectgarbage("stop")

    local params, finish = hit(), { num_hit_units = 1, combo_count = 1 }
    local before = collectgarbage("count")

    for i = 1, 1000 do
        Blessings.on_event(buff, "on_windup_trigger", params)
        Blessings.on_event(buff, "on_sweep_start", params)
        if i % 2 == 0 then Blessings.on_event(buff, "on_hit", params) end
        Blessings.on_event(buff, "on_sweep_finish", finish)
    end

    local grown = collectgarbage("count") - before

    collectgarbage("restart")
    check("1000 wound-up swings allocate nothing (run with -joff)", grown < 0.5, grown .. " KB")
end

-- Long swings beside the game's rule, frame by frame: it restores one frame after the first hit and one after
-- the end, and the bar shows both at once when hosting and up to 0.2 s later on a client. These weapons swing
-- for up to 0.3 s. Of them only the pickaxe can have Confident Strike as well. A client's Ogryn holds these
-- restores, so his bar follows the round trip it reads, two to five frames behind it.
local LENGTHS = { 4, 7, 11, 16 }
local DELAYS = { host = { 0 }, client = { 1, 3, 6, 10 }, held = { 2, 3, 5 } }
local ROUND_TRIPS = { 0, 4, 10, 16 }
local STEPS = 2
local CHARGE, CHAIN = 8, 7

for _, setup in ipairs({ { "dauntless", MAUL }, { "ogryn", HAMMER }, { "ogryn", PICKAXE }, { "ogryn", PICKAXE, PICKAXE_CHAINED } }) do
    for _, side in ipairs({ "client", "host" }) do
        local class, blessing, chained = setup[1], setup[2], setup[3]
        local A = world(class, side, { { blessing, FIVE, EIGHT }, chained and { chained, FIVE, SEVEN } })
        local W, P = A.W, A.P

        --- Runs one swing and returns the game's overflow and the mod's.
        local function long_swing(missing, first_hit, length, delay)
            P.toughness.damage = missing
            A.step(4)

            local before = A.Stats.overflowed
            local damage, overflowed = missing, 0
            local restores, bar = {}, {}

            A.event("on_windup_trigger")
            A.event("on_windup_trigger")
            A.event("on_sweep_start", {})

            for frame = 0, length + delay + 30 do
                local restored = restores[frame] or 0
                local filled = math.min(restored, damage)

                damage = damage - filled
                overflowed = overflowed + restored - filled
                bar[frame + delay] = damage
                W.t = W.t + 1 / 52
                P.toughness.damage = bar[frame] or missing

                if frame == first_hit or frame == first_hit + 2 and frame <= length then
                    A.event("on_hit", hit())
                end

                if frame == first_hit then restores[frame + 1] = CHARGE * STEPS end

                if frame == length then
                    A.event("on_sweep_finish", { num_hit_units = 1, combo_count = 1 })
                    restores[frame + 1] = (restores[frame + 1] or 0) + (chained and CHAIN or 0)
                end

                A.hud:update(1 / 52, W.t)
            end

            A.step(1)

            return overflowed, A.Stats.overflowed - before
        end

        A.start()

        -- The first attack of a chain only starts it.
        A.event("on_sweep_start", {})
        A.event("on_hit", hit())
        A.event("on_sweep_finish", { num_hit_units = 1, combo_count = 1 })
        A.step(1)

        local swings, wrong, first_wrong = 0, 0, nil
        local is_held = side == "client" and class == "ogryn"

        for _, round_trip in ipairs(is_held and ROUND_TRIPS or { 0 }) do
            if is_held then A.set_round_trip(round_trip / 52) end

            for _, length in ipairs(LENGTHS) do
                for _, first_hit in ipairs({ 0, math.floor(length / 2), length }) do
                    for _, extra in ipairs(DELAYS[is_held and "held" or side]) do
                        for _, missing in ipairs({ 40, 24, 20, 16, 8, 3, 0 }) do
                            local delay = round_trip + extra
                            local game, mod_overflow = long_swing(missing, first_hit, length, delay)

                            swings = swings + 1

                            if math.abs(game - mod_overflow) > 1e-6 then
                                wrong = wrong + 1
                                first_wrong = first_wrong or string.format("%d missing, hit in frame %d of %d, bar %d late: %s, the game's %s", missing, first_hit, length, delay, mod_overflow, game)
                            end
                        end
                    end
                end
            end
        end

        check(string.format("%s, %s, %s%s: %d long swings as in the game", class, side, blessing:sub(#PREFIX + 1), chained and " and Confident Strike" or "", swings), wrong == 0, wrong .. " wrong; " .. tostring(first_wrong))
        A.finish()
    end
end

-- The Delver's Pickaxe can have Confident Strike as well.
for _, side in ipairs({ "client", "host" }) do
    local A = world("ogryn", side, { { PICKAXE, FIVE, EIGHT }, { PICKAXE_CHAINED, FIVE, SEVEN } })

    local function swing(steps, combo, unseen)
        for _ = 1, steps do A.event("on_windup_trigger") end

        A.event("on_sweep_start", {})
        if not unseen then A.event("on_hit", hit()) end
        A.event("on_sweep_finish", { num_hit_units = 1, combo_count = combo })
    end

    A.start()
    A.eq("pickaxe with both blessings: the first attack, wound up", 16, function () swing(2, 0) end)
    A.eq("pickaxe with both blessings: the second one, wound up", 8 + 7, function () swing(1, 1) end)
    A.eq("pickaxe with both blessings: the second one, not wound up", 7, function () swing(0, 2) end)

    if side == "client" then
        A.eq("pickaxe with both blessings: an enemy only found while re-simulating", 8 + 7, function () swing(1, 3, true) end)
    end

    A.finish()
end

-- ---------------------------------------------------------------------------- Confident Strike on his weapons
for _, weapon in ipairs({ "ogryn_club_p1", "ogryn_club_p2", "ogryn_combatblade_p1", "ogryn_pickaxe_2h_p1", "ogryn_powermaul_p1", "ogryn_powermaul_slabshield_p1" }) do
    for _, side in ipairs({ "client", "host" }) do
        local A = world("ogryn", side, { { PREFIX .. weapon .. "_toughness_recovery_on_chained_attacks", FIVE, EIGHT } })

        A.start()
        A.eq(weapon .. ": two of three attacks restore", 16, function ()
            for combo = 0, 2 do
                A.event("on_sweep_start", {})
                A.event("on_sweep_finish", { num_hit_units = 1, combo_count = combo })
            end
        end)
        A.eq(weapon .. ": its activations count nothing", 0, function () A.active(1) A.active(1) end)
        A.finish()
    end
end

-- ---------------------------------------------------------------------------- Inspiring Barrage by combo
local HIGHEST_COMBO = 7

for _, weapon in ipairs({ "ogryn_thumper_p1", "ogryn_thumper_p3" }) do
    for _, side in ipairs({ "client", "host" }) do
        local action = { combo_count = 0 }
        local status = { num_shots = 0 }
        local A = world("ogryn", side, { {
            PREFIX .. weapon .. "_toughness_on_continuous_fire",
            { toughness_fixed_percentage = 0.1, use_combo = true },
            { override = { toughness_fixed_percentage = 0.02 }, data = { shooting_status_component = status, weapon_action_component = action } }
        } })

        NetworkConstants = { action_combo_count = { min = 0, max = HIGHEST_COMBO } }

        --- One shot of a gun with a single round: the burst is always one shot long.
        local function shot(combo)
            action.combo_count = combo
            status.num_shots = 1
            A.event("on_ammo_consumed")
            status.num_shots = 0
        end

        A.start()
        A.eq(weapon .. ": shots 1 to 6 of a combo, times at most 5", 2 * (1 + 2 + 3 + 4 + 5 + 5), function () for combo = 1, 6 do shot(combo) end end)
        A.eq(weapon .. ": at the highest count every shot restores", 3 * 10, function () for _ = 1, 3 do shot(HIGHEST_COMBO) end end)
        A.eq(weapon .. ": a new combo starts below the last step", 0, function () shot(1) end)
        A.eq(weapon .. ": and goes on from there", 4, function () shot(2) end)
        A.eq(weapon .. ": the same count twice restores once", 6, function () shot(3) shot(3) end)
        A.eq(weapon .. ": its activations count nothing", 0, function () A.active(1) A.active(1) end)
        A.P.components.inventory.wielded_slot = "slot_secondary"
        A.eq(weapon .. ": not wielded", 0, function () shot(5) end)
        A.P.components.inventory.wielded_slot = "slot_primary"
        A.P.unit.ext.unit_data_system.is_resimulating = true
        A.eq(weapon .. ": while re-simulating", 0, function () shot(5) end)
        A.P.unit.ext.unit_data_system.is_resimulating = false
        A.eq(weapon .. ": the shot after it", 8, function () shot(4) end)
        A.P.toughness.damage = 4
        A.step(4)
        A.eq(weapon .. ": 4 missing, 6 of 10 overflow", 6, function ()
            shot(5)

            -- A client's bar follows after the round trip.
            for _ = 1, side == "client" and 8 or 0 do A.tick() end

            A.P.toughness.damage = 0
            A.tick()
        end)
        NetworkConstants = nil
        A.eq(weapon .. ": without the game's highest count", 10, function () shot(6) shot(6) end)
        A.finish()
    end
end

-- ---------------------------------------------------------------------------- grenade launchers
local ELITE = { elite = true }

for _, setup in ipairs({
    { "ogryn", "ogryn_thumper_p2_toughness_on_elite_kills", "shoot_projectile" },
    { "ogryn", "ogryn_gauntlet_p1_toughness_on_elite_kills", "shoot_projectile" },
    { "ogryn", "ogryn_gauntlet_p1_toughness_on_crit_kills", "shoot_projectile" },
    { "ogryn", "ogryn_heavystubber_p2_toughness_on_elite_kills", "shoot_hit_scan" },
    { "zealot", "stubrevolver_p1_toughness_on_elite_kills", "shoot_hit_scan" }
}) do
    for _, side in ipairs({ "client", "host" }) do
        local class, blessing, kind = setup[1], setup[2], setup[3]
        local is_client, is_launcher = side == "client", kind == "shoot_projectile"
        local A = world(class, side, { { PREFIX .. blessing, FIVE, { override = { toughness_fixed_percentage = 0.3 } }, "slot_secondary" } })
        local W, P = A.W, A.P
        local profiles = {}

        for _, id in ipairs({ "impact", "blast", "bash", "burning", "other_blast" }) do
            profiles[id] = { name = id }
            W.profiles[id] = profiles[id]
        end

        W.modules["scripts/settings/equipment/weapon_templates/weapon_templates"].weapon = { actions = {
            action_shoot = { kind = kind, fire_configuration = { projectile = { damage = { impact = { damage_profile = profiles.impact }, fuse = { explosion_template = { damage_profile = profiles.blast } } } } } },
            action_bash = { kind = "sweep", damage_profile = profiles.bash },
            grenade_ability = { kind = "shoot_projectile", override_origin_slot_func = function () end, damage_profile = profiles.other_blast }
        } }
        P.components.inventory.wielded_slot = "slot_secondary"
        A.start()

        local gun = P.components.slot_secondary

        local function kill(profile, attack_type)
            CLASS.AttackReportManager.add_attack_result({}, profiles[profile], F.enemy(ELITE), P.unit, nil, 5, false, 10, "died", attack_type, 1, true)
        end

        local function put_away(seconds_ago)
            P.components.inventory.wielded_slot = "slot_primary"
            gun.last_unwield_t = W.t - seconds_ago
        end

        local name = blessing .. ": "

        A.eq(name .. "the shot itself", 30, function () kill("impact", "ranged") end)
        A.eq(name .. "its explosion", 30, function () kill("blast", "explosion") end)
        A.eq(name .. "a grenade thrown with the gun in hand", 0, function () kill("other_blast", "explosion") end)
        put_away(0.1)
        A.eq(name .. "explosion, reported just after the swap", is_client and 30 or 0, function () kill("blast", "explosion") end)
        put_away(0.1)
        A.eq(name .. "shot, reported just after the swap", is_client and 30 or 0, function () kill("impact", "ranged") end)
        put_away(1)
        A.eq(name .. "explosion, long after the swap", is_client and not is_launcher and 30 or 0, function () kill("blast", "explosion") end)
        put_away(1)
        A.eq(name .. "shot, long after the swap", is_client and not is_launcher and 30 or 0, function () kill("impact", "ranged") end)
        -- A blow lands at once, so a late report means the gun was in hand. The melee kill itself restores 5.
        put_away(1)
        A.eq(name .. "blow with the gun, long after the swap", (is_client and 30 or 0) + 5, function () kill("bash", "melee") end)
        P.components.inventory.wielded_slot = "slot_secondary"
        A.eq(name .. "back in hand", 30, function () kill("blast", "explosion") end)
        A.finish()
    end
end

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
