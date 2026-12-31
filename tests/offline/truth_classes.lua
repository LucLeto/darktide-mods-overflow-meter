-- Checks how the TEMPORARY solo-play comparison tells the restores of the Arbitrator, the Hive Scum and the
-- Ogryn apart: talents that restore without a reason or under a shared one by their buff template, the
-- blessings left under `<nil>`, and the own drone, Canine Morale and stimm kept apart from a teammate's. The
-- game's side restores from buff files on the call stack, as in the game; the labels are those of the real
-- modules. Usage: luajit -joff truth_classes.lua <root>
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

--- Starts a mission as a class at full Toughness (100).
local function world(class, options)
    local W = dofile(here .. "/env.lua")(root)
    local A = { W = W, mod = W.mod, truth = W.mod._debug_truth }

    options = options or {}
    options.max = 100
    A.P = F.make_player(W, class, options)
    A.P.components.inventory = { wielded_slot = "slot_primary" }
    A.P.buff._is_server = true
    HEALTH_ALIVE = HEALTH_ALIVE or {}
    HEALTH_ALIVE[A.P.unit] = true
    Managers.state.game_session = { is_server = function () return true end }

    for _, name in ipairs(options.buffs or {}) do A.P.buff:add(F.buff_instance(name)) end

    W.mod.on_game_state_changed("enter", "StateGameplay")
    A.hud = W.new_hud()
    A.sources = W.mod._sources_by_archetype[class]

    function A.step(n)
        for _ = 1, n or 1 do
            W.t = W.t + 0.25
            A.hud:update(0.25, W.t)
        end
    end

    A.step(5)
    A.truth.reset()
    W.infos = {}

    local game = W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler
    local extension = { _unit = A.P.unit, max_toughness = function () return 100 end }

    -- The hook framework and the Toughness functions lie between the buff's function and the hook.
    local function between(depth, amount, reason)
        if depth > 0 then
            local result = between(depth - 1, amount, reason)

            return result
        end

        game(extension, amount, 0, reason)
    end

    local buff_file = assert(loadstring([[
        local between = ...

        return function (template_data, template_context, depth, amount, reason)
            between(depth, amount, reason)

            return
        end
    ]], "@scripts/settings/buff/archetype_buff_templates/fake_buff_templates.lua"))(between)

    --- The game restores 1 % from a buff's function. The context's unit is the player's unless given.
    function A.restore(template_name, reason, context, depth)
        context = context or {}
        context.unit = context.unit or A.P.unit
        context.template = { name = template_name }
        buff_file({}, context, depth or 6, 1, reason)
    end

    --- The game restores 1 % from something that is no buff.
    function A.plain(reason) between(3, 1, reason) end

    --- Ends the mission; returns the log.
    function A.report()
        A.truth.report()

        return table.concat(W.infos, "\n")
    end

    return A
end

--- Checks that the log has a line for a game key with so many calls, and the mod's events next to it.
local function expect(name, log, key, calls, events, is_ally)
    local line = log:match("truth reason=" .. key:gsub("%p", "%%%0") .. " [^\n]*")
    local wanted_calls = line and line:find("calls=" .. calls .. " ", 1, true) ~= nil
    local wanted_events = line and (events == nil and line:find("mod -", 1, true) or events ~= nil and line:find("mod events=" .. events .. " ", 1, true)) ~= nil
    local ally = line and line:find("(ally)", 1, true) ~= nil

    check(name, line ~= nil and wanted_calls and wanted_events and ally == (is_ally or false), line or log)
end

-- ---------------------------------------------------------------------------- restores without a reason
for _, class in ipairs({ "adamant", "broker", "ogryn" }) do
    local A = world(class)
    local names = {}

    for name in pairs(A.sources.nil_reason_templates or {}) do names[#names + 1] = name end

    check(class .. ": lists its templates without a reason", #names > 0, #names)
    table.sort(names)

    for i, name in ipairs(names) do
        for _ = 1, i do A.restore(name, nil) end

        A.truth.record_mod("<nil>:" .. name, i, i)
    end

    A.restore("weapon_trait_bespoke_autogun_p2_toughness_on_continuous_fire", nil)
    A.plain(nil)
    A.truth.record_mod("blessing", 2, 2)
    A.restore(names[1], nil, { unit = A.P.ally1 })

    local log = A.report()

    for i, name in ipairs(names) do expect(class .. ": " .. name .. " apart", log, "<nil>:" .. name, i, 1) end

    expect(class .. ": blessings and what no buff restored stay together", log, "<nil>", 2, 1)
    expect(class .. ": a teammate's talent is ally support", log, "<nil>:ally_support", 1, nil, true)
    check(class .. ": no label without a partner", log:find("mod-only", 1, true) == nil, log:match("[^\n]*mod%-only[^\n]*"))
    check(class .. ": no warnings", #A.W.warnings == 0, A.W.warnings[1])
end

do
    local A = world("zealot")

    A.restore("ogryn_regen_toughness_on_braced", nil)
    A.restore("anything", nil, { unit = A.P.ally1 })
    A.restore("anything", "talent_toughness_2")

    local log = A.report()

    expect("a class without a list keeps `<nil>` whole", log, "<nil>", 2, nil)
    expect("another class's shared reason stays whole", log, "talent_toughness_2", 1, nil)
end

-- ---------------------------------------------------------------------------- shared reasons
do
    local A = world("ogryn", { tiers = { ogryn_heavy_hits_toughness = 1 }, buffs = { "ogryn_heavy_hits_toughness" } })

    CLASS.PlayerUnitBuffExtension.add_proc_event(A.P.buff, "on_sweep_finish", { num_hit_units = 1, combo_count = 0, is_heavy = false })
    A.restore("ogryn_heavy_hits_toughness", "talent_toughness_2")
    A.restore("ogryn_carapace_armor_explosion_on_zero_stacks_effect", "talent_toughness_2")
    A.restore("ogryn_carapace_armor_explosion_on_zero_stacks_effect", "talent_toughness_2")
    A.plain("talent_toughness_2")
    A.restore("ogryn_multiple_enemy_heavy_hits_restore_toughness", "talent_toughness_3")

    local log = A.report()

    expect("Ogryn: Smash 'Em! with the mod's own label", log, "talent_toughness_2:ogryn_heavy_hits_toughness", 1, 1)
    expect("Ogryn: Pained Outburst", log, "talent_toughness_2:ogryn_carapace_armor_explosion_on_zero_stacks_effect", 2, nil)
    expect("Ogryn: the shared reason without a buff", log, "talent_toughness_2:?", 1, nil)
    expect("Ogryn: The Best Defence has its reason alone", log, "talent_toughness_3", 1, nil)
end

do
    local A = world("broker")
    local unit, ally = A.P.unit, A.P.ally1

    A.restore("broker_syringe_toughness_restore", "broker_syringe", { owner_unit = unit })
    A.restore("broker_syringe_toughness_over_time", "broker_syringe", { owner_unit = unit })
    A.restore("broker_syringe_toughness_over_time", "broker_syringe", { owner_unit = unit })
    A.restore("broker_syringe_toughness_restore", "broker_syringe", { owner_unit = ally })
    A.truth.record_mod("broker_syringe:broker_syringe_toughness_restore", 1, 1)

    local log = A.report()

    expect("Hive Scum: Barrage", log, "broker_syringe:broker_syringe_toughness_restore", 1, 1)
    expect("Hive Scum: Regain", log, "broker_syringe:broker_syringe_toughness_over_time", 2, nil)
    expect("Hive Scum: a teammate's stimm", log, "broker_syringe_ally", 1, nil, true)
    check("Hive Scum: ally support stays out of Overflowed", log:find("game generated=3 replenished=0 overflowed=3 (ally support overflowed=1)", 1, true) ~= nil, log:match("truth mission[^\n]*"))
end

-- ---------------------------------------------------------------------------- the Arbitrator's own support
do
    local A = world("adamant", { buffs = { "adamant_pinning_dog_kills_buff_allies" } })
    local own = { owner_player = A.W.player }
    local mate = { owner_player = {} }

    A.restore("adamant_drone_base_buff", "adamant_buff_drone", own)
    A.restore("adamant_drone_improved_buff", "adamant_buff_drone", own)
    A.restore("adamant_drone_base_buff", "adamant_buff_drone", mate)
    A.restore("adamant_drone_base_buff", "adamant_buff_drone", {})
    A.restore("adamant_pinning_dog_kills_buff_allies_buff", "pinning_dog_kills_buff_allies")
    A.truth.record_mod("adamant_buff_drone_own", 2, 2)
    A.truth.record_mod("pinning_dog_kills_buff_allies_own", 1, 1)

    local log = A.report()

    expect("Arbitrator: the own drone", log, "adamant_buff_drone_own", 2, 1)
    expect("Arbitrator: a teammate's drone", log, "adamant_buff_drone", 2, nil, true)
    expect("Arbitrator: the own Canine Morale", log, "pinning_dog_kills_buff_allies_own", 1, 1)
    check("Arbitrator: only the teammate's drone is ally support", log:find("overflowed=3 (ally support overflowed=2)", 1, true) ~= nil, log:match("truth mission[^\n]*"))
end

for _, class in ipairs({ "adamant", "zealot" }) do
    local A = world(class)

    A.restore("adamant_pinning_dog_kills_buff_allies_buff", "pinning_dog_kills_buff_allies")
    A.restore("adamant_drone_base_buff", "adamant_buff_drone", { owner_player = {} })
    A.restore("broker_syringe_toughness_restore", "broker_syringe", { owner_unit = A.P.ally1 })

    local log = A.report()

    expect(class .. ": a teammate's stimm", log, "broker_syringe_ally", 1, nil, true)
    expect(class .. ": Canine Morale without the talent is a teammate's", log, "pinning_dog_kills_buff_allies", 1, nil, true)
    expect(class .. ": a teammate's drone", log, "adamant_buff_drone", 1, nil, true)
end

-- ---------------------------------------------------------------------------- the in-game runner's view
do
    local A = world("ogryn")
    local found = {}

    for i = 1, 60 do
        local name, value = debug.getupvalue(A.truth.reset, i)

        if not name then break end

        found[name] = value
    end

    check("the runner finds what it reads", type(found.reasons) == "table" and type(found.mod_sources) == "table" and type(found.samples_all) == "table" and type(found.outliers) == "number")
    A.restore("ogryn_regen_toughness_on_braced", nil, nil, 10)
    check("found through many frames of the hook framework", found.reasons["<nil>:ogryn_regen_toughness_on_braced"] ~= nil)
    A.truth.reset()
    check("a new mission starts empty", next(found.reasons) == nil and next(found.mod_sources) == nil)
end

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
