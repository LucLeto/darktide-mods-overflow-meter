-- Stubs the Ogryn modules need beyond env.lua: called with env.lua's module table before the mod loads.
-- Everything they read has a fallback, so without these values the modules load as well; the suite ogryn.lua
-- puts its own values in to check that they are read.
return function (modules, W)
    local templates = modules["scripts/settings/toughness/archetype_toughness_templates"]

    templates.ogryn = templates.ogryn or { recovery_percentages = { melee_kill = 0.05 } }
end
