-- Stubs the broker modules need beyond env.lua: called with env.lua's module table before the mod loads.
return function (modules, W)
    local templates = modules["scripts/settings/toughness/archetype_toughness_templates"]

    templates.broker = templates.broker or { recovery_percentages = { melee_kill = 0.05 } }
end
