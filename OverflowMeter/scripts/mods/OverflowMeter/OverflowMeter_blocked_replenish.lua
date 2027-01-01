--- When the game refuses a Toughness replenish, mirrored on the client.
-- The server's Toughness extension restores nothing while the player is dead, knocked down (unless being
-- force-assisted) or carries a keyword that prevents replenishing, such as standing in fire or gas.
-- Two of those keywords still let ability restores through. Pulses inferred from client-side
-- events do not pass through that check, so the pulse modules ask this module before counting one.
-- The reason lists mirror `PlayerUnitToughnessExtension._toughness_regen_disabled` (1.14); restores
-- the game gives without a reason, such as kills and blessings, are blocked by all three keywords.
-- The module also knows the melee kills that restore nothing, because the target was no enemy.
--
-- Explicit module loaded by `OverflowMeter.lua` and stored as `mod._blocked_replenish`.
-- module: OverflowMeter_blocked_replenish
-- alias: Blocked
-- author: LucLeto
local BuffSettings = require("scripts/settings/buff/buff_settings")

local buff_keywords = BuffSettings.keywords or {}

local DEAD_STATE_NAME = "dead"
local KNOCKED_DOWN_STATE_NAME = "knocked_down"
local KEYWORD_PREVENT = buff_keywords.prevent_toughness_replenish or "prevent_toughness_replenish"
local KEYWORD_PREVENT_EXCEPT_ABILITIES = buff_keywords.prevent_toughness_replenish_except_abilities or "prevent_toughness_replenish_except_abilities"
local KEYWORD_PREVENT_EXCEPT_COMBAT_ABILITIES = buff_keywords.prevent_toughness_replenish_except_all_combat_abilities or "prevent_toughness_replenish_except_all_combat_abilities"

--- Replenish reasons of abilities that still restore under the "except abilities" keyword.
local ABILITY_REASONS = {
    ability_shout = true,
    ability_stance = true,
    adamant_buff_drone = true,
    adamant_charge = true,
    bull_rush_toughness_talent = true,
    cryptic_precision_stance = true,
    dauntless_banner = true,
    dauntless_whip = true,
    lunging = true,
    ogryn_ranged_stance_reload = true,
    ogryn_ranged_stance_shoot = true,
    ogryn_taunt_restore_toughness = true,
    ogryn_taunt_restore_toughness_over_time = true,
    overcharge_stance = true,
    psyker_sphere = true,
    veteran_ranged_stance = true,
    zealot_channel = true,
    zealot_stealth = true
}

--- Replenish reasons that still restore under the "except all combat abilities" keyword.
local COMBAT_ABILITY_REASONS = {
    ability_shout = true,
    ability_stance = true,
    adamant_buff_drone = true,
    adamant_charge = true,
    bull_rush_toughness_talent = true,
    cryptic_precision_stance = true,
    dauntless_banner = true,
    dauntless_whip = true,
    lunging = true,
    ogryn_ranged_stance_reload = true,
    ogryn_taunt_restore_toughness = true,
    ogryn_taunt_restore_toughness_over_time = true,
    overcharge_stance = true,
    psyker_sphere = true,
    veteran_ranged_stance = true,
    zealot_channel = true,
    zealot_stealth = true
}

--- Breed types of mission props. Of these only corruptor growths, which are living props, are reported as
-- killed; barrels and machines only as damaged. The others are listed in case that changes.
local PROP_BREED_TYPES = {
    living_prop = true,
    objective_prop = true,
    prop = true
}

local Blocked = {}

--- Returns whether the game would refuse a replenish for a player, the local one or an ally, right now.
-- ?tab: character_state_component the player's `character_state` component
-- ?tab: assisted_state_input_component the player's `assisted_state_input` component
-- ?tab: buff_extension the player's buff extension
-- ?string: reason replenish reason; nil for restores the game gives without one
-- treturn: bool
Blocked.is_blocked = function (character_state_component, assisted_state_input_component, buff_extension, reason)
    local state_name = character_state_component and character_state_component.state_name

    if state_name == DEAD_STATE_NAME or state_name == KNOCKED_DOWN_STATE_NAME and not (assisted_state_input_component and assisted_state_input_component.force_assist) then
        return true
    end

    if not buff_extension or not buff_extension.has_keyword then
        return false
    end

    if buff_extension:has_keyword(KEYWORD_PREVENT) then
        return true
    end

    if buff_extension:has_keyword(KEYWORD_PREVENT_EXCEPT_COMBAT_ABILITIES) and not COMBAT_ABILITY_REASONS[reason] then
        return true
    end

    if buff_extension:has_keyword(KEYWORD_PREVENT_EXCEPT_ABILITIES) and not ABILITY_REASONS[reason] then
        return true
    end

    return false
end

--- Returns whether a kill of the local player was an enemy, as the base melee-kill restore asks.
-- The game reports a destroyed corruptor growth like a kill, but this restore is only for enemies. Kill
-- talents and blessings ask no such question and do restore for a growth. The side is only asked about a
-- prop: a dead enemy loses its side when it becomes a ragdoll. A target the client can no longer find
-- counts as an enemy, because its body may be gone before the report comes.
-- param: unit local player's unit
-- ?param: attacked_unit unit that was killed
-- treturn: bool
Blocked.is_enemy_kill = function (unit, attacked_unit)
    local unit_data_extension = attacked_unit and ScriptUnit.has_extension(attacked_unit, "unit_data_system")
    local breed = unit_data_extension and unit_data_extension.breed and unit_data_extension:breed()

    if not breed or not PROP_BREED_TYPES[breed.breed_type] then
        return true
    end

    local side_system = Managers.state.extension:system("side_system")

    return side_system and side_system:is_enemy(unit, attacked_unit) or false
end

return Blocked
