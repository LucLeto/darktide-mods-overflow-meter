-- Stubs the adamant modules need beyond env.lua: called with env.lua's module table before the mod loads.
-- The stagger calculation is a stand-in: it staggers when `W.stagger_result` says so and keeps what it was
-- asked with in `W.stagger_args`.
return function (modules, W)
    W.stagger_result = nil
    W.stagger_args = {}

    if not modules["scripts/utilities/attack/stagger_calculation"] then
        modules["scripts/utilities/attack/stagger_calculation"] = {
            calculate = function (...)
                local args = W.stagger_args

                args.n = select("#", ...)

                for i = 1, args.n do
                    args[i] = (select(i, ...))
                end

                W.stagger_calls = (W.stagger_calls or 0) + 1

                if W.stagger_result == "error" then
                    error("the calculation failed")
                end

                return W.stagger_result
            end
        }
    end

    local DamageProfile = modules["scripts/utilities/attack/damage_profile"] or {}

    modules["scripts/utilities/attack/damage_profile"] = DamageProfile
    DamageProfile.target_settings = DamageProfile.target_settings
        or function (damage_profile, target_index)
            local targets = damage_profile.targets

            return targets and (targets[target_index] or targets.default_target)
        end
    DamageProfile.lerp_values = DamageProfile.lerp_values
        or function (damage_profile, unit, target_index)
            return { profile = damage_profile, unit = unit, target_index = target_index }
        end

    local Armor = modules["scripts/utilities/attack/armor"] or {}

    modules["scripts/utilities/attack/armor"] = Armor
    Armor.armor_type = Armor.armor_type
        or function (unit, breed)
            return breed.armor_type or "unarmored"
        end

    local PowerLevelSettings = modules["scripts/settings/damage/power_level_settings"] or {}

    modules["scripts/settings/damage/power_level_settings"] = PowerLevelSettings
    PowerLevelSettings.default_power_level = PowerLevelSettings.default_power_level or 500
end
