-- Fake units and extensions for the Overflow Meter harness.
local F = {}

F.toughness_ext = function (max, damage)
    local e = { max = max, damage = damage }
    function e:max_toughness() return self.max end
    function e:toughness_damage() return self.damage end
    function e:current_toughness_percent() return 1 - self.damage / self.max end
    return e
end

F.buff_instance = function (template_name, template, opts)
    opts = opts or {}
    local b = {
        _name = template_name,
        _template = template or { name = template_name },
        _ctx = { template_override_data = opts.override, owner_unit = opts.owner },
        _stacks = opts.stacks or 1,
        _proc_active = opts.proc_active or false,
        _visual = opts.visual or 1,
        _template_data = opts.data
    }
    b._template.name = b._template.name or template_name
    function b:template_name() return self._name end
    function b:template() return self._template end
    function b:template_context() return self._ctx end
    function b:stack_count() return self._stacks end
    function b:is_proc_active() return self._proc_active end
    function b:visual_stack_count() return self._visual end
    return b
end

F.buff_ext = function ()
    local e = {
        list = {},
        _buffs_by_index = {},
        sb = { toughness_replenish_modifier = 1, toughness_replenish_multiplier = 1, toughness_melee_replenish = 1 },
        keywords = {},
        stacks = {}
    }
    function e:buffs() return self.list end
    function e:stat_buffs() return self.sb end
    function e:has_keyword(k) return self.keywords[k] and true or false end
    function e:current_stacks(name) return self.stacks[name] or 0 end
    function e:has_buff_using_buff_template_with_owner(name, owner)
        for i = 1, #self.list do
            local b = self.list[i]
            if b:template().name == name and b:template_context().owner_unit == owner then return true end
        end
        return false
    end
    function e:has_buff_using_buff_template(name)
        for i = 1, #self.list do
            if self.list[i]:template().name == name then return true end
        end
        return false
    end
    function e:add(instance, index)
        self.list[#self.list + 1] = instance
        if index then self._buffs_by_index[index] = instance end
        return instance
    end
    function e:remove(instance)
        for i = #self.list, 1, -1 do
            if self.list[i] == instance then table.remove(self.list, i) end
        end
    end
    return e
end

F.talent_ext = function (tiers, rules)
    local e = { tiers = tiers or {}, rules = rules or {} }
    function e:buff_template_tier(name) return self.tiers[name] end
    function e:has_special_rule(rule) return self.rules[rule] and true or false end
    return e
end

F.ability_ext = function (charges)
    local e = { charges = charges or 2 }
    function e:remaining_ability_charges() return self.charges end
    function e:max_ability_charges() return 3 end
    function e:ability_charges_used_on_activation() return 1 end
    return e
end

F.unit_data_ext = function (components, breed)
    local e = { components = components or {}, _breed = breed }
    function e:read_component(name) return self.components[name] end
    function e:breed() return self._breed end
    return e
end

F.coherency_ext = function (units)
    local e = { units = units }
    function e:in_coherence_units() return self.units end
    return e
end

F.enemy = function (tags)
    return { ext = { unit_data_system = F.unit_data_ext({}, { tags = tags or {} }) } }
end

--- Builds the local player and two allies in the world and returns the player context.
F.make_player = function (W, archetype, opts)
    opts = opts or {}
    local unit = { name = "local_unit" }
    local toughness = F.toughness_ext(opts.max or 120, opts.damage or 0)
    local buff = F.buff_ext()
    local talent = F.talent_ext(opts.tiers, opts.rules)
    local components = {
        disabled_character_state = { is_disabled = false },
        character_state = { state_name = "walking" },
        assisted_state_input = { force_assist = false },
        talent_resource = { current_resource = 0, max_resource = 25 }
    }
    local unit_data = F.unit_data_ext(components)
    local ally1 = { name = "ally1", ext = { toughness_system = F.toughness_ext(100, 0) } }
    local ally2 = { name = "ally2", ext = { toughness_system = F.toughness_ext(100, 20) } }
    local coherency = F.coherency_ext({ [unit] = true, [ally1] = true, [ally2] = true })

    unit.ext = {
        toughness_system = toughness,
        buff_system = buff,
        talent_system = talent,
        ability_system = F.ability_ext(2),
        coherency_system = coherency,
        unit_data_system = unit_data
    }

    ALIVE[unit] = true
    ALIVE[ally1] = true
    ALIVE[ally2] = true

    W.player = {
        player_unit = unit,
        archetype_name = function () return archetype end,
        profile = function () return { talents = opts.profile_talents or {} } end,
        account_id = function () return "acc_local" end,
        name = function () return "Me" end
    }

    return {
        unit = unit,
        toughness = toughness,
        buff = buff,
        talent = talent,
        components = components,
        coherency = coherency,
        ally1 = ally1,
        ally2 = ally2
    }
end

return F
