--- What the local player's weapon blessings restore, for every pulse module.
-- The server reports to the client when a blessing's buff activated, not what it restored, and it does
-- not report every blessing. Five kinds are followed without their activations:
--
-- * Continuous fire (Inspiring Barrage) restores each time the shots of a burst reach the next step,
--   times that step (at most 5). The buff also activates when firing stops, which restores nothing. So its
--   activations are ignored and the steps are followed from the ammunition events, which the client
--   queues itself, with the game's own rule. The Kickback and the Thugshot, which reload after every shot,
--   count the shots of a combo instead, and at its highest count every shot restores.
-- * On-kill blessings (Gloryhunter, Reassuringly Accurate, Born in Blood) restore once per kill. A
--   client never hears of the first two, and one activation of the third can stand for several kills.
--   They are counted from the attack reports, which reach every client.
-- * Syphon (Relic Blade) restores once per powered sweep, on the third enemy it hits. A client never hears
--   of it. It is followed from the sweeps and hits, which the client queues itself.
-- * Slow and Steady (two-handed mauls and the Ogryn's hammers and pickaxes) restores on the first hit after
--   a wind-up, times the wind-up steps (at most 3). Its buff activates on much more than that hit, so it is
--   followed from the wind-ups, hits and sweeps.
-- * Chained hits (Confident Strike) are followed from the sweeps by `OverflowMeter_chained_hits.lua`.
--
-- Every other blessing restores once per activation: a fixed percentage from the tier's override data
-- or the template, which ignores Toughness stat buffs, or for the multi-hit blessings the tier's
-- `buff_data.replenish_percentage`, which does not.
--
-- The game gives an on-kill restore when the kill was made with the blessing's own weapon and that
-- weapon is in hand. An attack report names no weapon, only the damage profile. Every profile with which
-- one of these guns (they are all ranged weapons) deals damage belongs to that gun and to no melee
-- weapon, grenade, ability or companion, so the profile tells who made the kill. The profiles are read
-- once from the gun's own weapon template. Bleeding and burning share one profile between all their
-- sources: they count only for a gun that causes them itself.
--
-- `OverflowMeter_sweeps.lua` counts the enemies of each sweep from the same events, for the blessings here and
-- for the pulse modules.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._blessings`. The active pulse module
-- passes it the buff instances, events and kills, and records the restores it returns.
-- module: OverflowMeter_blessings
-- alias: Blessings
-- author: LucLeto
local mod = get_mod("OverflowMeter")
local AttackSettings = require("scripts/settings/damage/attack_settings")
local BuffSettings = require("scripts/settings/buff/buff_settings")
local DamageProfileTemplates = require("scripts/settings/damage/damage_profile_templates")
local DamageSettings = require("scripts/settings/damage/damage_settings")
local WeaponTemplates = require("scripts/settings/equipment/weapon_templates/weapon_templates")
local ChainedHits = mod._chained_hits
local Sweeps = mod._sweeps

local Managers = Managers
local ScriptUnit = ScriptUnit
local math_floor = math.floor
local math_max = math.max
local math_min = math.min
local next = next
local pairs = pairs
local rawget = rawget
local string_find = string.find
local table_clear = table.clear
    or function (t)
        for k in pairs(t) do
            t[k] = nil
        end
    end
local type = type

local ATTACK_TYPE_MELEE = AttackSettings.attack_types.melee
local ATTACK_TYPE_RANGED = AttackSettings.attack_types.ranged
local ATTACK_TYPE_BUFF = AttackSettings.attack_types.buff or "buff"
local proc_events = BuffSettings.proc_events or {}
local PROC_EVENT_AMMO_CONSUMED = proc_events.on_ammo_consumed or "on_ammo_consumed"
local PROC_EVENT_HIT = proc_events.on_hit or "on_hit"
local PROC_EVENT_SWEEP_START = proc_events.on_sweep_start or "on_sweep_start"
local PROC_EVENT_SWEEP_FINISH = proc_events.on_sweep_finish or "on_sweep_finish"
local PROC_EVENT_WINDUP = proc_events.on_windup_trigger or "on_windup_trigger"
local PROC_EVENT_WIELD = proc_events.on_wield or "on_wield"
--- Squared distance within which a ranged kill counts as close for Born in Blood (12.5 m).
local CLOSE_RANGE_SQUARED = DamageSettings.ranged_close_squared or 156.25
--- Steps of continuous fire that raise the restore further.
local MAX_FIRE_STEPS = 5
--- Wind-up steps of Slow and Steady that raise the restore further.
local MAX_CHARGE_STEPS = 3
--- How long after the gun was put away a client still hears of enemies that bled or burned to death, or that
-- a grenade killed, with it in hand, in seconds: the round trip to the server and a few frames.
local REPORT_DELAY = 0.2
--- The kind of the shooting actions that fire a real projectile. Of all guns only the grenade launchers
-- (Rumbler, Grenadier Gauntlet) have one; the others hit at once.
local ACTION_KIND_PROJECTILE = "shoot_projectile"

--- The on-kill blessings' kinds, by the end of their template names.
local KILL_KINDS = {
    toughness_on_elite_kills = "elite",
    toughness_on_crit_kills = "crit",
    toughness_on_close_range_kills = "close"
}

--- The damage profiles of the damage over time these guns can cause, by the enemy buff that deals it. The
-- game passes the gun along with each of them. It does not for the Needle Pistol's toxin, whose kills
-- restore nothing.
local DAMAGE_OVER_TIME_PROFILES = {
    bleed = "bleeding",
    flamer_assault = "burning",
    phosphor_burn = "phosphor_burning"
}

--- The Slow and Steady blessings. No class lists them among its Toughness blessings, so their activations never
-- come here.
local CHARGE_TIME_TEMPLATES = {
    weapon_trait_bespoke_maul_2h_p1_toughness_on_hit_based_on_charge_time = true,
    weapon_trait_bespoke_ogryn_hammer_2h_p1_toughness_on_hit_based_on_charge_time = true,
    weapon_trait_bespoke_ogryn_pickaxe_2h_p1_toughness_on_hit_based_on_charge_time = true
}

--- Which kind of followed blessing a template is, filled as templates are met: one of the on-kill kinds,
-- `special` for Syphon, or false.
local kind_by_template = {}

--- The continuous-fire blessing of the equipped weapon, if any, and the step its burst last reached.
local fire_instance = nil
local fire_step = 0

--- How the names of Syphon's templates end (one for each power sword), the enemies such a sweep must hit
-- when the template does not say, the equipped one's buff, and whether the running sweep can still
-- restore.
local SPECIAL_ATTACK_SUFFIX = "regain_toughness_on_multiple_hits_by_weapon_special"
local SPECIAL_ATTACK_HITS = 3
local special_instance = nil
local special_ready = false

--- The equipped weapon's Slow and Steady, and the wind-up steps since the last hit, sweep or weapon change.
local charge_instance = nil
local charge_steps = 0

--- The on-kill blessings of the equipped gun, one buff instance per kind.
local elite_instance, crit_instance, close_instance = nil, nil, nil

--- That gun: its slot, the slot's component, which knows when the gun was last put away, and the names
-- of the damage profiles it kills with, as keys. `knows_gun` is false when its template is unknown,
-- `is_launcher` true when its shots can kill long after they were fired.
local gun_slot_name = nil
local gun_component = nil
local gun_profiles = {}
local knows_gun = false
local is_launcher = false

--- The local player's `inventory` component, and whether this machine is the server.
local inventory = nil
local is_host = false

local Blessings = {}

--- Returns the current gameplay time, or 0 before the gameplay timer exists.
-- treturn: number
local function _now()
    local time_manager = Managers.time

    if time_manager and time_manager.has_timer and time_manager:has_timer("gameplay") then
        return time_manager:time("gameplay")
    end

    return 0
end

--- Returns whether the game has deleted a buff kept since the last refresh, for example because the
-- weapon was exchanged. Reading anything else from it would raise an error.
-- tab: instance buff instance
-- treturn: bool
local function _is_gone(instance)
    return rawget(instance, "__deleted") and true or false
end

--- Returns which kind of followed blessing a template is.
-- string: template_name buff template name
-- treturn: ?string kind, or false
local function _followed_kind(template_name)
    local kind = kind_by_template[template_name]

    if kind == nil then
        kind = string_find(template_name, SPECIAL_ATTACK_SUFFIX, 1, true) and "special" or false

        for suffix, name in pairs(KILL_KINDS) do
            if string_find(template_name, suffix, 1, true) then
                kind = name
            end
        end

        kind_by_template[template_name] = kind
    end

    return kind
end

--- Forgets the running burst and the equipped blessings, when a context starts or ends.
Blessings.reset = function()
    fire_instance = nil
    fire_step = 0
    special_instance = nil
    special_ready = false
    charge_instance = nil
    charge_steps = 0

    elite_instance, crit_instance, close_instance = nil, nil, nil
    gun_slot_name = nil
    gun_component = nil
    knows_gun = false
    is_launcher = false
    inventory = nil
    is_host = false

    table_clear(gun_profiles)

    ChainedHits.reset()
    Sweeps.reset()
end

-- ----------------------------------------------------------------------------
-- The gun with the on-kill blessings
-- ----------------------------------------------------------------------------

--- Adds the damage profiles below one table of a weapon template: shots, explosions, melee strikes, and
-- the damage over time an explosion leaves behind.
-- tab: part table of the weapon template
-- tab: visited tables already seen, as keys; templates share tables
local function _add_profiles(part, visited)
    if visited[part] then
        return
    end

    visited[part] = true

    local name = rawget(part, "name")

    if type(name) == "string" and rawget(DamageProfileTemplates, name) == part then
        gun_profiles[name] = true

        return
    end

    for _, value in pairs(part) do
        local value_type = type(value)

        if value_type == "table" then
            _add_profiles(value, visited)
        elseif value_type == "string" then
            local profile_name = DAMAGE_OVER_TIME_PROFILES[value]

            if profile_name then
                gun_profiles[profile_name] = true
            end
        end
    end
end

--- Reads what the gun of an on-kill blessing kills with. It walks a few hundred tables (0.1 ms), so it
-- only runs when the blessing changed.
-- Every weapon also has the actions for throwing knives or a flash grenade with the weapon in hand.
-- The game counts those for the ability's item, not for the gun, so they are left out. They are the
-- actions that name another slot as the origin.
-- tab: context the blessing's template context, whose `item` is the equipped gun
local function _learn_gun(context)
    table_clear(gun_profiles)

    is_launcher = false

    local item = context and context.item
    local template_name = item and (item.weapon_progression_template or item.weapon_template)
    local template = template_name and rawget(WeaponTemplates, template_name)
    local actions = template and template.actions

    if actions then
        local visited = {}

        for _, action in pairs(actions) do
            if not action.override_origin_slot_func then
                _add_profiles(action, visited)

                if action.kind == ACTION_KIND_PROJECTILE then
                    is_launcher = true
                end
            end
        end
    end

    knows_gun = next(gun_profiles) ~= nil
end

--- Adds the damage over time that the gun's other blessing causes, such as bleeding on critical hits.
-- tab: buffs local player's buff instances
local function _add_blessing_profiles(buffs)
    for i = 1, #buffs do
        local instance = buffs[i]
        local context = instance.template_context and instance:template_context()

        if context and context.item_slot_name == gun_slot_name then
            local template = instance.template and instance:template()
            local target_buff_data = template and template.target_buff_data
            local profile_name = target_buff_data and DAMAGE_OVER_TIME_PROFILES[target_buff_data.internal_buff_name]

            if profile_name then
                gun_profiles[profile_name] = true
            end
        end
    end
end

--- Looks up the equipped blessings that need following; the pulse modules call it with their context,
-- once a second, so a weapon swapped in the Psykhanium is picked up.
-- tab: buff_extension local player's buff extension
-- tab: sources the archetype's source tables
-- ?tab: unit_data_extension local player's unit data extension
Blessings.refresh = function(buff_extension, sources, unit_data_extension)
    local buffs = buff_extension.buffs and buff_extension:buffs()
    local found_fire, found_special, found_charge, found_elite, found_crit, found_close = nil, nil, nil, nil, nil, nil

    if buffs then
        local templates = sources.weapon_toughness_proc_templates
        local continuous_fire_templates = sources.continuous_fire_templates

        for i = 1, #buffs do
            local instance = buffs[i]
            local template_name = instance.template_name and instance:template_name()

            if template_name and CHARGE_TIME_TEMPLATES[template_name] then
                found_charge = instance
            elseif template_name and templates[template_name] then
                if continuous_fire_templates[template_name] then
                    found_fire = instance
                else
                    local kind = _followed_kind(template_name)

                    if kind == "elite" then
                        found_elite = instance
                    elseif kind == "close" then
                        found_close = instance
                    elseif kind == "crit" then
                        found_crit = instance
                    elseif kind == "special" then
                        found_special = instance
                    end
                end
            end
        end
    end

    if found_fire ~= fire_instance then
        fire_instance = found_fire
        fire_step = 0
    end

    if found_special ~= special_instance then
        special_instance = found_special
        special_ready = false
    end

    if found_charge ~= charge_instance then
        charge_instance = found_charge
        charge_steps = 0
    end

    local kill_instance = found_elite or found_close or found_crit

    if found_elite ~= elite_instance or found_crit ~= crit_instance or found_close ~= close_instance then
        elite_instance, crit_instance, close_instance = found_elite, found_crit, found_close

        local context = kill_instance and kill_instance.template_context and kill_instance:template_context()

        gun_slot_name = context and context.item_slot_name

        _learn_gun(context)
    end

    if not kill_instance then
        return
    end

    if gun_slot_name then
        _add_blessing_profiles(buffs)
    end

    local can_read = unit_data_extension and unit_data_extension.read_component

    inventory = can_read and unit_data_extension:read_component("inventory") or nil
    gun_component = can_read and gun_slot_name and unit_data_extension:read_component(gun_slot_name) or nil
    is_host = buff_extension._is_server and true or false
end

--- Returns the fixed percentage a blessing restores at its tier.
-- tab: instance buff instance
-- treturn: ?number fraction of maximum Toughness
local function _fixed_percentage(instance)
    local context = instance.template_context and instance:template_context()
    local override_data = context and context.template_override_data
    local template = instance.template and instance:template()

    return override_data and override_data.toughness_fixed_percentage or template and template.toughness_fixed_percentage
end

-- ----------------------------------------------------------------------------
-- Continuous fire
-- ----------------------------------------------------------------------------

--- Returns the step the running burst has reached, without the cap, as the game counts it. For the guns that
-- reload after every shot (`use_combo`) that is the count of their combo; at the highest one the game can
-- count to, every shot restores.
-- tab: instance the continuous-fire blessing's buff instance
-- treturn: number
-- treturn: ?bool true when the shot restores although the step is no higher than before
local function _reached_step(instance)
    local data = instance._template_data
    local template = instance:template()

    if template.use_combo then
        local weapon_action = data and data.weapon_action_component
        local combo_count = weapon_action and weapon_action.combo_count or 0
        local network_constants = rawget(_G, "NetworkConstants")
        local combo_constant = network_constants and network_constants.action_combo_count

        return combo_count, combo_constant ~= nil and combo_count == combo_constant.max
    end

    local status = data and data.shooting_status_component

    if not status then
        return 0
    end

    local step_func = template.continuous_fire_step_func
    local shots_per_step = step_func and step_func(data, instance:template_context()) or template.continuous_fire_step or 1

    if shots_per_step <= 0 then
        return 0
    end

    return math_floor(status.num_shots / shots_per_step)
end

--- Returns whether the weapon of a blessing is in hand.
-- tab: instance the blessing's buff instance
-- ?tab: inventory_component local player's `inventory` component
-- treturn: bool
local function _is_wielded(instance, inventory_component)
    local context = instance.template_context and instance:template_context()
    local item_slot_name = context and context.item_slot_name

    return not item_slot_name or not inventory_component or inventory_component.wielded_slot == item_slot_name
end

--- Follows one ammunition event and returns what continuous fire restores for it.
-- ?tab: inventory_component local player's `inventory` component
-- treturn: ?number fraction of maximum Toughness
local function _on_ammo_consumed(inventory_component)
    local instance = fire_instance

    if not instance then
        return nil
    end

    if _is_gone(instance) then
        fire_instance = nil
        fire_step = 0

        return nil
    end

    if not _is_wielded(instance, inventory_component) then
        return nil
    end

    local previous_step = fire_step
    local step, is_highest_combo = _reached_step(instance)

    fire_step = step

    if step <= previous_step and not is_highest_combo then
        return nil
    end

    local fixed_percentage = _fixed_percentage(instance)

    return fixed_percentage and fixed_percentage * math_min(step, MAX_FIRE_STEPS)
end

-- ----------------------------------------------------------------------------
-- Syphon
-- ----------------------------------------------------------------------------

--- Returns whether a hit was a melee blow with the weapon of a blessing. A lunge or slide into enemies names no
-- weapon.
-- tab: params hit event parameters
-- ?tab: context the blessing's template context
-- treturn: bool
local function _is_own_blow(params, context)
    if params.attack_type ~= ATTACK_TYPE_MELEE then
        return false
    end

    local item = context and context.item
    local attacking_item = params.attacking_item

    return not item or attacking_item ~= nil and attacking_item.name == item.name
end

--- Notes the start of a sweep: only a powered one can restore.
-- ?tab: params sweep-start event parameters
-- ?tab: inventory_component local player's `inventory` component
local function _on_sweep_start(params, inventory_component)
    local instance = special_instance

    if instance and _is_gone(instance) then
        special_instance = nil
        instance = nil
    end

    special_ready = instance ~= nil and params ~= nil and params.is_weapon_special_active and _is_wielded(instance, inventory_component) or false
end

--- Returns what the powered sweep restores for one hit: once, on the enemy that completes the number the
-- blessing asks for. Only called while such a sweep runs.
-- ?tab: params hit event parameters
-- number: num_hit_units enemies the sweep has hit so far by the own count
-- treturn: ?number fraction of maximum Toughness
local function _on_special_hit(params, num_hit_units)
    local instance = special_instance

    if not instance or _is_gone(instance) or not params then
        return nil
    end

    local context = instance.template_context and instance:template_context()

    if not _is_own_blow(params, context) then
        return nil
    end

    local override_data = context and context.template_override_data
    local template = instance.template and instance:template()
    local buff_data = override_data and override_data.buff_data or template and template.buff_data
    local required_num_hits = buff_data and buff_data.required_num_hits or SPECIAL_ATTACK_HITS

    if math_max(params.target_number or 0, num_hit_units) < required_num_hits then
        return nil
    end

    special_ready = false

    return _fixed_percentage(instance)
end

-- ----------------------------------------------------------------------------
-- Slow and Steady
-- ----------------------------------------------------------------------------

--- Counts a wind-up step of the weapon with the blessing.
-- ?tab: inventory_component local player's `inventory` component
local function _on_windup(inventory_component)
    local instance = charge_instance

    if instance and not _is_gone(instance) and _is_wielded(instance, inventory_component) then
        charge_steps = charge_steps + 1
    end
end

--- Returns what the wind-up gives and forgets it.
-- tab: instance the blessing's buff instance
-- treturn: ?number fraction of maximum Toughness
local function _spend_charge(instance)
    local fixed_percentage = _fixed_percentage(instance)
    local steps = math_min(charge_steps, MAX_CHARGE_STEPS)

    charge_steps = 0

    return fixed_percentage and fixed_percentage * steps
end

--- Returns what one hit restores after a wind-up. Only called while there is one.
-- The first blow with the weapon takes the whole wind-up, whatever it hits: a barrel or another prop the game
-- reports a hit for counts like an enemy, and leaves nothing for the enemies after it.
-- ?tab: params hit event parameters
-- treturn: ?number fraction of maximum Toughness
local function _on_charged_hit(params)
    local instance = charge_instance

    if not instance or _is_gone(instance) or not params or not _is_own_blow(params, instance.template_context and instance:template_context()) then
        return nil
    end

    return _spend_charge(instance)
end

--- Returns what a finished sweep restored whose hits no event told of, and forgets the wind-up, as the game does.
-- The game queues no hit event while it re-simulates the unit, but the number of enemies it sends at the
-- end includes those it hit then.
-- ?tab: params sweep-finish event parameters
-- ?tab: inventory_component local player's `inventory` component
-- treturn: ?number fraction of maximum Toughness
local function _finish_charge(params, inventory_component)
    local instance = charge_instance

    if charge_steps > 0 and instance and not _is_gone(instance) and params and (params.num_hit_units or 0) > 0 and _is_wielded(instance, inventory_component) then
        return _spend_charge(instance)
    end

    charge_steps = 0

    return nil
end

-- ----------------------------------------------------------------------------
-- Events
-- ----------------------------------------------------------------------------

--- Returns what the blessings restore for one finished sweep. The Delver's Pickaxe can have both of them.
-- tab: buff_extension local player's buff extension
-- ?tab: params sweep-finish event parameters
-- ?tab: inventory_component local player's `inventory` component
-- treturn: ?number fraction of maximum Toughness
-- treturn: ?bool true when Slow and Steady is part of it, which the game restored at the hit
local function _on_sweep_finish(buff_extension, params, inventory_component)
    special_ready = false

    Sweeps.on_sweep_finish()

    local chained_fraction = ChainedHits.on_sweep_finish(buff_extension, params, inventory_component)
    local charge_fraction = _finish_charge(params, inventory_component)

    if charge_fraction then
        return charge_fraction + (chained_fraction or 0), true
    end

    return chained_fraction
end

--- Returns what a blessing restores for one buff event the local player's own actions queued.
-- All these restores ignore the Toughness stat buffs and come after their event. The exception is Slow and
-- Steady for a hit the client only found while re-simulating the unit: it is known at the end of the sweep, when
-- the game may have applied it already. The caller skips events while the unit re-simulates, as they were
-- followed the first time.
-- tab: buff_extension local player's buff extension
-- string: event proc event name
-- ?tab: params event parameters
-- ?tab: inventory_component local player's `inventory` component
-- treturn: ?number fraction of maximum Toughness
-- treturn: ?bool true when the game may have applied the restore before this event
Blessings.on_event = function(buff_extension, event, params, inventory_component)
    if event == PROC_EVENT_HIT then
        local num_hit_units = Sweeps.on_hit(params)

        if special_ready then
            return _on_special_hit(params, num_hit_units)
        elseif charge_steps > 0 then
            return _on_charged_hit(params)
        end
    elseif event == PROC_EVENT_AMMO_CONSUMED then
        return _on_ammo_consumed(inventory_component)
    elseif event == PROC_EVENT_SWEEP_START then
        Sweeps.on_sweep_start()
        _on_sweep_start(params, inventory_component)
    elseif event == PROC_EVENT_SWEEP_FINISH then
        return _on_sweep_finish(buff_extension, params, inventory_component)
    elseif event == PROC_EVENT_WINDUP then
        _on_windup(inventory_component)
    elseif event == PROC_EVENT_WIELD then
        charge_steps = 0
    end

    return nil
end

-- ----------------------------------------------------------------------------
-- Kills
-- ----------------------------------------------------------------------------

--- Returns whether the gun was in hand when the server handled a kill reported now.
-- When hosting that is now. A client hears of the kill later and may have put the gun away since. For a
-- shot or a blow that is no matter, as the gun must have been in hand to deal it. Bleeding and burning
-- go on afterwards, and a grenade can kill long after it was fired, so for those the time since then decides.
-- string: attack_type attack type of the kill
-- treturn: bool
local function _was_in_hand(attack_type)
    if not gun_slot_name or not inventory or inventory.wielded_slot == gun_slot_name then
        return true
    end

    if is_host then
        return false
    end

    if knows_gun and (attack_type == ATTACK_TYPE_MELEE or attack_type ~= ATTACK_TYPE_BUFF and not is_launcher) then
        return true
    end

    return gun_component ~= nil and _now() - (gun_component.last_unwield_t or 0) <= REPORT_DELAY
end

--- Forgets the on-kill blessings when the game has deleted one of their buffs; the next refresh finds
-- the new gun's.
local function _drop_deleted_kill_blessings()
    if elite_instance and _is_gone(elite_instance) or close_instance and _is_gone(close_instance) or crit_instance and _is_gone(crit_instance) then
        elite_instance, crit_instance, close_instance = nil, nil, nil
    end
end

--- Returns whether an enemy is an Elite. Specialists, Monstrosities and captains are not.
-- param: attacked_unit enemy unit, nil when the server no longer had it when it sent the report
-- treturn: bool
local function _is_elite(attacked_unit)
    local unit_data_extension = attacked_unit and ScriptUnit.has_extension(attacked_unit, "unit_data_system")
    local breed = unit_data_extension and unit_data_extension.breed and unit_data_extension:breed()
    local tags = breed and breed.tags

    return tags and tags.elite and true or false
end

--- Returns what the on-kill blessings restore for one of the local player's kills.
-- The report comes before the game applies the restore when hosting, and on a client before the bar
-- shows it or with it, like the reports behind the kill talents.
-- param: attacked_unit unit that was killed, nil when unknown
-- param: attacking_unit local player's unit
-- ?tab: damage_profile damage profile of the attack
-- param: hit_world_position where it was hit, nil when unknown
-- string: attack_type such as `melee` or `ranged`
-- bool: is_critical_strike whether the attack was a critical hit
-- treturn: ?number fraction of maximum Toughness, without stat buffs; the sum when two blessings restore
Blessings.on_kill = function(attacked_unit, attacking_unit, damage_profile, hit_world_position, attack_type, is_critical_strike)
    _drop_deleted_kill_blessings()

    if not elite_instance and not close_instance and not crit_instance or not damage_profile then
        return nil
    end

    local is_ranged = attack_type == ATTACK_TYPE_RANGED or damage_profile.count_as_ranged_attack

    -- The shots of a gun without a known template are the only kills taken for its own.
    if knows_gun and not gun_profiles[damage_profile.name] or not knows_gun and not is_ranged or not _was_in_hand(attack_type) then
        return nil
    end

    local fraction = 0

    if elite_instance and _is_elite(attacked_unit) then
        fraction = _fixed_percentage(elite_instance) or 0
    end

    if close_instance and is_ranged and hit_world_position then
        -- Not from `POSITION_LOOKUP`: a client handles the report before the game refills that table, and
        -- last frame's vectors are no longer valid by then.
        local position = Unit.world_position(attacking_unit, 1)

        if Vector3.distance_squared(hit_world_position, position) <= CLOSE_RANGE_SQUARED then
            fraction = fraction + (_fixed_percentage(close_instance) or 0)
        end
    end

    if crit_instance and is_critical_strike then
        fraction = fraction + (_fixed_percentage(crit_instance) or 0)
    end

    return fraction > 0 and fraction or nil
end

-- ----------------------------------------------------------------------------
-- Activations
-- ----------------------------------------------------------------------------

--- Returns what an activated blessing restored.
-- Continuous fire, chained hits, Syphon and the on-kill blessings are counted from other events, also when
-- hosting, where the game reports their activations too.
-- tab: instance buff instance that activated
-- string: template_name its template name, one of the archetype's Toughness blessings
-- tab: sources the archetype's source tables
-- treturn: ?number fraction of maximum Toughness, nil when the activation is not to be counted
-- treturn: ?bool whether Toughness stat buffs scale it
Blessings.on_proc_active = function(instance, template_name, sources)
    if ChainedHits.templates[template_name] or sources.continuous_fire_templates[template_name] or _followed_kind(template_name) then
        return nil
    end

    local multiple_hits_templates = sources.multiple_hits_templates

    if multiple_hits_templates and multiple_hits_templates[template_name] then
        local context = instance.template_context and instance:template_context()
        local override_data = context and context.template_override_data
        local template = instance.template and instance:template()
        local buff_data = override_data and override_data.buff_data or template and template.buff_data

        return buff_data and buff_data.replenish_percentage, true
    end

    return _fixed_percentage(instance), false
end

return Blessings
