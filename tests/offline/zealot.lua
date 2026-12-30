-- Assertion tests for the generic tracking change (working copy only).
-- Usage: luajit tests.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local root = arg[1]
local W = dofile(here .. "/env.lua")(root)
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local Stats = mod._stats
local Snapshot = mod._snapshot
local Toughness = W.Toughness

local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail and (" :: " .. tostring(detail)) or ""))
    end
end

local function near(a, b, eps)
    return math.abs(a - b) <= (eps or 1e-6)
end

-- ---------------------------------------------------------------------------- hook registration
check("no DMF rehook warnings at load", #W.warnings == 0, table.concat(W.warnings, "; "))
check("lunge hook registered by name", W.deferred["PlayerCharacterStateLunging.on_enter"] ~= nil)
check("replenish hook installed", W.hooks[tostring(Toughness) .. "|replenish_percentage"] == true)
check("zealot registered", mod._sources_by_archetype.zealot ~= nil and mod._pulses_by_archetype.zealot ~= nil)
check("cryptic pulses have no replenish handler", mod._pulses.on_replenish_percentage == nil)
check("veteran pulses have no replenish handler", mod._pulses_veteran.on_replenish_percentage == nil)

-- ---------------------------------------------------------------------------- Zealot scenario
local P = F.make_player(W, "zealot", {
    max = 125,
    damage = 50,
    tiers = {
        zealot_toughness_on_heavy_kills = 1,
        zealot_elite_kills_empowers = 1
    }
})
P.buff.sb.toughness_melee_replenish = 1.75

mod.on_game_state_changed("enter", "StateGameplay")

local settings = mod._settings
settings.show_summary = true
settings.meter_style = "both"
mod._settings_version = mod._settings_version + 1

local hud = W.new_hud()
local unit = P.unit
local toughness = P.toughness
local DT = 0.25
local meter_ever_visible = false

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + DT
        hud:update(DT, W.t)
        if hud._widgets_by_name.meter.content.visible then
            meter_ever_visible = true
        end
    end
end

local function kill(attacked, attack_type, profile)
    CLASS.AttackReportManager.add_attack_result({}, profile or { name = "x" }, attacked, unit, nil, nil, false, 10, "died", attack_type, 1, false)
end

local function lunge(template_name, t)
    W.deferred["PlayerCharacterStateLunging.on_enter"].handler({ _lunge_character_state_component = { lunge_template = template_name } }, unit, 0.016, t or W.t, nil, nil)
end

local function snap()
    return Stats.generated, Stats.replenished, Stats.overflowed
end

step(1)
check("zealot supported", hud._supported == true)
check("zealot not sharing", hud._sharing == false)
check("zealot active pulses", mod._active_pulses == mod._pulses_zealot)
check("zealot has_share_metrics false", Stats.has_share_metrics == false)
check("zealot archetype in stats", Stats.archetype == "zealot")

-- 1. melee kill below full: nothing overflows, the bar gain is replenished
kill(F.enemy({}), "melee")
toughness.damage = 50 - 10.9375
step(1)
local g, r, o = snap()
check("melee kill below full replenished", near(r, 10.9375), r)
check("melee kill below full no overflow", near(o, 0), o)

-- 2. heal to full
toughness.damage = 0
step(1)
g, r, o = snap()
check("heal to full replenished 50", near(r, 50), r)

-- 3. melee kill at full overflows entirely (a moment after the heal, which nothing explains)
W.t = W.t + 0.2
kill(F.enemy({}), "melee")
step(1)
g, r, o = snap()
check("melee kill at full overflow", near(o, 10.9375), o)

-- 4. partial overflow: Chastise with 5 missing
toughness.damage = 5
step(1) -- consume the drop (no gain)
local r_before, o_before = Stats.replenished, Stats.overflowed
lunge("zealot_dash", W.t)
lunge("zealot_dash", W.t) -- prediction re-run, ignored
toughness.damage = 0
step(1)
check("chastise partial replenished 5", near(Stats.replenished - r_before, 5), Stats.replenished - r_before)
check("chastise partial overflow 57.5", near(Stats.overflowed - o_before, 57.5), Stats.overflowed - o_before)

-- 5. second Chastise after the window, at full; a template without restore does nothing
o_before = Stats.overflowed
lunge("zealot_dash", W.t + 1)
lunge("ogryn_charge", W.t + 2)
step(1)
check("chastise at full 62.5 once", near(Stats.overflowed - o_before, 62.5), Stats.overflowed - o_before)

-- 6. capture hook: whitelist only, local unit only
o_before = Stats.overflowed
local calls_before = W.replenish_calls or 0
for _ = 1, 8 do
    Toughness.replenish_percentage(unit, 0.025 * 0.25, false, "talent_toughness_3")
end
Toughness.replenish_percentage(P.ally1, 0.5, false, "talent_toughness_3")
Toughness.replenish_percentage(unit, 0.5, false, nil)
Toughness.replenish_percentage(unit, 0.5, false, "zealot_dodge")
Toughness.replenish_percentage(unit, 0.5, false, "zealot_heavy_kill")
Toughness.replenish_percentage(unit, 0.5, false, "lunging")
step(1)
check("capture in-melee 6.25", near(Stats.overflowed - o_before, 6.25), Stats.overflowed - o_before)
check("original replenish always called", (W.replenish_calls or 0) - calls_before == 13, (W.replenish_calls or 0) - calls_before)

-- 6b. nothing is counted while the client re-simulates the unit after a misprediction
o_before = Stats.overflowed
local unit_data = unit.ext.unit_data_system
unit_data.is_resimulating = true
for _ = 1, 8 do
    Toughness.replenish_percentage(unit, 0.025 * 0.25, false, "talent_toughness_3")
end
Toughness.replenish_percentage(unit, 0.5, false, "zealot_stealth")
lunge("zealot_dash", W.t + 5)
unit_data.is_resimulating = false
step(1)
check("resimulated replenishes ignored", near(Stats.overflowed - o_before, 0), Stats.overflowed - o_before)
o_before = Stats.overflowed
lunge("zealot_dash", W.t + 5)
step(1)
check("lunge after resimulation counted", near(Stats.overflowed - o_before, 62.5), Stats.overflowed - o_before)

-- 7. stealth deduplicated, Momentum scaled by stat buffs
o_before = Stats.overflowed
Toughness.replenish_percentage(unit, 0.5, false, "zealot_stealth")
Toughness.replenish_percentage(unit, 0.5, false, "zealot_stealth")
step(1)
check("stealth counted once", near(Stats.overflowed - o_before, 62.5), Stats.overflowed - o_before)
o_before = Stats.overflowed
P.buff.sb.toughness_replenish_modifier = 1.2
Toughness.replenish_percentage(unit, 0.1, false, "zealot_quickness_active")
Toughness.replenish_percentage(unit, 0.1, true, "fanatic_rage")
step(1)
check("momentum with stat buffs + rage ignoring them", near(Stats.overflowed - o_before, 12.5 * 1.2 + 12.5), Stats.overflowed - o_before)
P.buff.sb.toughness_replenish_modifier = 1

-- 8. stealth again after the window counts
step(4)
o_before = Stats.overflowed
Toughness.replenish_percentage(unit, 0.5, false, "zealot_stealth")
step(1)
check("stealth after window counted", near(Stats.overflowed - o_before, 62.5), Stats.overflowed - o_before)

-- 9. a handler error never blocks the game's replenish
local saved = mod._pulses_zealot.on_replenish_percentage
mod._pulses_zealot.on_replenish_percentage = function () error("boom") end
calls_before = W.replenish_calls or 0
local ok = pcall(Toughness.replenish_percentage, unit, 0.1, false, "talent_toughness_3")
check("handler error contained", ok and (W.replenish_calls or 0) - calls_before == 1)
mod._pulses_zealot.on_replenish_percentage = saved

-- 10. dodge talent proc (stat buffs) and a flamer continuous-fire blessing (no stat buffs)
o_before = Stats.overflowed
P.buff.sb.toughness_replenish_modifier = 1.2
local dodge = P.buff:add(F.buff_instance("zealot_toughness_on_dodge", { toughness_percentage = 0.15 }), 11)
CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 11, W.t, false)
local flamer = P.buff:add(F.buff_instance("weapon_trait_bespoke_flamer_p1_toughness_on_continuous_fire", { toughness_fixed_percentage = 0.1, continuous_fire_step = 1 }, { data = { shooting_status_component = { num_shots = 3 } } }), 12)
mod._blessings.refresh(P.buff, mod._sources_zealot)
CLASS.PlayerUnitBuffExtension.add_proc_event(P.buff, "on_ammo_consumed", {})
CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 12, W.t, false) -- firing stopped: nothing
local other = P.buff:add(F.buff_instance("weapon_trait_bespoke_powermaul_p3_power_bonus", { toughness_fixed_percentage = 0.5 }), 13)
CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 13, W.t, false)
CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.ally1, 11, W.t, false)
step(1)
check("dodge + flamer", near(Stats.overflowed - o_before, 18.75 * 1.2 + 37.5), Stats.overflowed - o_before)
P.buff.sb.toughness_replenish_modifier = 1

-- 10b. multi-hit blessing (Heavy Eviscerator): tier buff_data value, scaled by stat buffs
o_before = Stats.overflowed
P.buff.sb.toughness_replenish_modifier = 1.2
P.buff:add(F.buff_instance("weapon_trait_bespoke_chainsword_2h_p1_toughness_recovery_on_multiple_hits", { buff_data = { replenish_percentage = 0.5, required_num_hits = 3 } }, { override = { buff_data = { replenish_percentage = 0.15, required_num_hits = 3 } } }), 14)
CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 14, W.t, false)
CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 14, W.t, false)
step(1)
check("eviscerator blessing x2 with stat buffs", near(Stats.overflowed - o_before, 2 * 0.15 * 125 * 1.2), Stats.overflowed - o_before)
o_before = Stats.overflowed
P.buff:add(F.buff_instance("weapon_trait_bespoke_thunderhammer_2h_p1_toughness_recovery_on_multiple_hits", { buff_data = { replenish_percentage = 0.13 } }), 15)
CLASS.PlayerUnitBuffExtension._set_proc_active_start_time(P.buff, 15, W.t, false)
step(1)
check("thunder hammer blessing falls back to the template value", near(Stats.overflowed - o_before, 0.13 * 125 * 1.2), Stats.overflowed - o_before)
P.buff.sb.toughness_replenish_modifier = 1

-- 11. heavy melee kill: base melee + heavy talent
o_before = Stats.overflowed
kill(F.enemy({}), "melee", { name = "heavy", melee_attack_strength = "heavy" })
kill(F.enemy({}), "ranged", { name = "light", melee_attack_strength = "light" })
step(1)
check("heavy kill", near(Stats.overflowed - o_before, 10.9375 + 12.5), Stats.overflowed - o_before)

-- 12. a kill by someone else counts nothing
o_before = Stats.overflowed
CLASS.AttackReportManager.add_attack_result({}, { name = "x", melee_attack_strength = "heavy" }, F.enemy({ elite = true }), P.ally1, nil, nil, false, 10, "died", "melee", 1, false)
step(1)
check("foreign kill ignored", near(Stats.overflowed - o_before, 0), Stats.overflowed - o_before)

-- 13. elite kill regeneration while its buff runs, only at full, not while refused
local ELITE_REGEN_BUFF = "zealot_elite_kills_empowers_effect"
o_before = Stats.overflowed
kill(F.enemy({ elite = true }), "ranged")
step(4)
check("an elite kill alone opens no window", near(Stats.overflowed - o_before, 0), Stats.overflowed - o_before)
P.buff.stacks[ELITE_REGEN_BUFF] = 1
o_before = Stats.overflowed
step(20)
check("elite regeneration 18.75 over 5 s of buff", near(Stats.overflowed - o_before, 18.75), Stats.overflowed - o_before)
P.components.disabled_character_state.is_disabled = true
o_before = Stats.overflowed
step(4)
check("elite regeneration runs on while netted, as in game", near(Stats.overflowed - o_before, 3.75), Stats.overflowed - o_before)
P.components.disabled_character_state.is_disabled = false
P.components.character_state.state_name = "knocked_down"
o_before = Stats.overflowed
step(4)
check("elite regeneration refused while knocked down", near(Stats.overflowed - o_before, 0), Stats.overflowed - o_before)
P.components.character_state.state_name = "walking"
toughness.damage = 30
step(1)
o_before = Stats.overflowed
step(2)
check("elite regeneration not counted below full", near(Stats.overflowed - o_before, 0), Stats.overflowed - o_before)
P.buff.stacks[ELITE_REGEN_BUFF] = nil
toughness.damage = 0
step(1)
o_before = Stats.overflowed
step(4)
check("elite regeneration ends with its buff", near(Stats.overflowed - o_before, 0), Stats.overflowed - o_before)

-- 13b. restores the game refuses: knocked down unless force-assisted; in fire only abilities
P.components.character_state.state_name = "knocked_down"
o_before = Stats.overflowed
kill(F.enemy({}), "melee")
step(1)
check("melee kill refused while knocked down", near(Stats.overflowed - o_before, 0), Stats.overflowed - o_before)
P.components.assisted_state_input.force_assist = true
o_before = Stats.overflowed
kill(F.enemy({}), "melee")
step(1)
check("melee kill counted while force-assisted", near(Stats.overflowed - o_before, 10.9375), Stats.overflowed - o_before)
P.components.assisted_state_input.force_assist = false
P.components.character_state.state_name = "walking"
P.buff.keywords.prevent_toughness_replenish_except_abilities = true
o_before = Stats.overflowed
kill(F.enemy({}), "melee")
Toughness.replenish_percentage(unit, 0.01, false, "talent_toughness_3")
lunge("zealot_dash", W.t)
step(1)
check("in fire: kill and regeneration refused, Chastise counted", near(Stats.overflowed - o_before, 62.5), Stats.overflowed - o_before)
P.buff.keywords.prevent_toughness_replenish_except_abilities = nil
P.buff.keywords.prevent_toughness_replenish = true
o_before = Stats.overflowed
Toughness.replenish_percentage(unit, 0.5, false, "zealot_stealth")
step(1)
check("prevented entirely: even Shroudfield refused", near(Stats.overflowed - o_before, 0), Stats.overflowed - o_before)
P.buff.keywords.prevent_toughness_replenish = nil
step(20)

-- 14. temporary max Toughness: a sample where the cap changed is skipped
toughness.damage = 10
step(1)
r_before = Stats.replenished
toughness.max = 150
toughness.damage = 0
step(1)
check("max change sample skipped", near(Stats.replenished - r_before, 0), Stats.replenished - r_before)
o_before = Stats.overflowed
kill(F.enemy({}), "melee")
step(1)
check("overflow uses the current cap", near(Stats.overflowed - o_before, 0.05 * 1.75 * 150), Stats.overflowed - o_before)

-- 15. generated = replenished + overflowed; no share values; meter hidden; summary dashes
check("generated = replenished + overflowed", near(Stats.generated, Stats.replenished + Stats.overflowed, 1e-6))
check("no shared", Stats.shared == 0 and Stats.shared_total == 0 and Stats.shareable == 0)
check("efficiency 0", Stats.efficiency() == 0)
check("meter never visible", meter_ever_visible == false)
local summary = hud._widgets_by_name.summary.content
check("summary shared dash", summary.sum_value_4 == "-", summary.sum_value_4)
check("summary efficiency dash", summary.sum_value_5 == "-", summary.sum_value_5)

-- ---------------------------------------------------------------------------- snapshot + payload
step(4) -- guard tick pushes the scoreboard snapshot
check("summary generated shown", summary.sum_value_1 == "~" .. math.floor(Stats.generated + 0.5), summary.sum_value_1)
local entry = Snapshot.get("acc_local")
check("local entry exists", entry ~= nil)
check("local entry no share metrics", entry and entry.has_share_metrics == false)
check("local entry archetype zealot", entry and entry.archetype == "zealot")
check("local entry share values 0", entry and entry.shared == 0 and entry.shared_total == 0 and entry.shared_display == 0 and entry.efficiency == 0)
check("shared not available", entry and not Snapshot.is_available(entry, Snapshot.METRICS[4]))
check("efficiency not available", entry and not Snapshot.is_available(entry, Snapshot.METRICS[5]))
check("generated available", entry and Snapshot.is_available(entry, Snapshot.METRICS[1]))

mod.update(2)
local key_values = CLASS.PresenceEntryMyself.create_key_values({}, nil)
local raw = key_values.overflow_meter_summary
check("payload published", type(raw) == "string" and raw ~= "", raw)
local decoded = raw and cjson.decode(raw) or {}
check("payload v2", decoded.pv == 2, decoded.pv)
check("payload sh 0", decoded.sh == 0, decoded.sh)
check("payload no share fields", decoded.s == nil and decoded.st == nil and decoded.e == nil)
check("payload generic fields", decoded.g == math.floor(Stats.generated + 0.5) and decoded.r == math.floor(Stats.replenished + 0.5) and decoded.o == math.floor(Stats.overflowed + 0.5))
check("payload archetype", decoded.a == "zealot")
check("payload small", raw and #raw < 250, raw and #raw)
print("payload (no share): " .. tostring(raw) .. " bytes=" .. tostring(raw and #raw))

-- toggle Share mission summary off withdraws the payload
settings.share_mission_summary = false
mod.on_setting_changed("share_mission_summary")
key_values = CLASS.PresenceEntryMyself.create_key_values({}, nil)
check("payload withdrawn when off", key_values.overflow_meter_summary == "", key_values.overflow_meter_summary)
settings.share_mission_summary = true
mod.on_setting_changed("share_mission_summary")

-- ---------------------------------------------------------------------------- peers
local function member(account_id, raw_value)
    local presence = {
        is_myself = function () return false end,
        _key_value_string = function (_, key) return raw_value end
    }
    return {
        account_id = function () return account_id end,
        presence = function () return presence end
    }
end

local v1 = '{"a":"cryptic","e":80,"g":100,"o":40,"pv":1,"r":60,"s":20,"st":40}'
local v2_share = '{"a":"veteran","e":90,"g":200,"o":50,"pv":2,"r":150,"s":30,"sh":1,"st":60}'
local v2_noshare = '{"a":"zealot","g":300,"o":120,"pv":2,"r":180,"sh":0}'
local v2_spoof = '{"a":"zealot","e":99,"g":300,"o":120,"pv":2,"r":180,"s":77,"sh":0,"st":88}'
W.party_members = {
    member("acc_v1", v1),
    member("acc_v2s", v2_share),
    member("acc_v2n", v2_noshare),
    member("acc_spoof", v2_spoof),
    member("acc_bad", "{bad"),
    member("acc_big", string.rep("x", 2000)),
    member("acc_num", 12)
}

-- fake scoreboard hosts, then rerun adapter setup
local sb_rows = {}
local sb_updates = {}
for i = 1, #Snapshot.METRICS do
    sb_rows[Snapshot.METRICS[i].row] = { name = Snapshot.METRICS[i].row, data = {} }
end
W.other_mods.scoreboard = {
    is_enabled = function () return true end,
    update_stat = function (self, row, account_id, value)
        sb_updates[#sb_updates + 1] = { row = row, account_id = account_id, value = value }
        local cell = sb_rows[row].data[account_id] or { value = 0, score = 0 }
        sb_rows[row].data[account_id] = cell
        cell.score = cell.score + math.max(value - cell.value, 0)
        cell.value = value
        cell.text = nil
    end,
    get_scoreboard_row = function (self, name) return sb_rows[name] end,
    registered_scoreboard_rows = {}
}
local as_updates = {}
W.other_mods.AnotherScoreboard = {
    external_stats_api_version = 1,
    is_enabled = function () return true end,
    register_external_group = function () return "grp" end,
    register_external_stat = function (self, m, def) return def.id end,
    set_external_stat_collector = function () end,
    unregister_external_provider = function () end,
    update_external_stat = function (self, key, account_id, value)
        as_updates[#as_updates + 1] = { key = key, account_id = account_id, value = value }
    end
}
Snapshot.setup()

local ok_push = pcall(mod._share.push_peers)
check("push_peers no error", ok_push)

local e_v1 = Snapshot.get("acc_v1")
check("v1 peer has share metrics", e_v1 and e_v1.has_share_metrics == true)
check("v1 peer shared_display total", e_v1 and e_v1.shared_display == 40 and e_v1.efficiency == 80)
local e_v2s = Snapshot.get("acc_v2s")
check("v2 sharing peer", e_v2s and e_v2s.has_share_metrics == true and e_v2s.shared == 30 and e_v2s.shared_total == 60)
local e_v2n = Snapshot.get("acc_v2n")
check("v2 non-sharing peer", e_v2n and e_v2n.has_share_metrics == false and e_v2n.generated == 300 and e_v2n.shared == 0 and e_v2n.efficiency == 0)
local e_spoof = Snapshot.get("acc_spoof")
check("sh 0 forces share values 0", e_spoof and e_spoof.shared == 0 and e_spoof.shared_total == 0 and e_spoof.efficiency == 0)
check("malformed peer ignored", Snapshot.get("acc_bad") == nil)
check("oversized peer ignored", Snapshot.get("acc_big") == nil)
check("non-string peer ignored", Snapshot.get("acc_num") == nil)

local function cell(row, account_id)
    return sb_rows[row].data[account_id]
end

local function count_updates(list, field, row_or_key, account_id)
    local n = 0
    for i = 1, #list do
        if list[i][field] == row_or_key and list[i].account_id == account_id then n = n + 1 end
    end
    return n
end

check("scoreboard: zealot shared marked", cell("overflow_meter_shared", "acc_v2n") and cell("overflow_meter_shared", "acc_v2n").text_data == "-" and cell("overflow_meter_shared", "acc_v2n").score == 0)
check("scoreboard: zealot efficiency marked", cell("overflow_meter_efficiency", "acc_v2n") and cell("overflow_meter_efficiency", "acc_v2n").text_data == "-")
check("scoreboard: zealot shared never pushed", count_updates(sb_updates, "row", "overflow_meter_shared", "acc_v2n") == 0)
check("scoreboard: zealot generated pushed", count_updates(sb_updates, "row", "overflow_meter_generated", "acc_v2n") >= 1)
check("scoreboard: local shared marked", cell("overflow_meter_shared", "acc_local") and cell("overflow_meter_shared", "acc_local").text_data == "-")
check("scoreboard: v1 shared pushed", cell("overflow_meter_shared", "acc_v1") and cell("overflow_meter_shared", "acc_v1").score == 40 and cell("overflow_meter_shared", "acc_v1").text_data == nil)
check("scoreboard: v1 efficiency replaced", cell("overflow_meter_efficiency", "acc_v1") and cell("overflow_meter_efficiency", "acc_v1").score == 80)

check("another: zealot shared skipped", count_updates(as_updates, "key", "4_shared", "acc_v2n") == 0)
check("another: zealot efficiency skipped", count_updates(as_updates, "key", "5_efficiency", "acc_v2n") == 0)
check("another: zealot generated set", count_updates(as_updates, "key", "1_generated", "acc_v2n") >= 1)
check("another: v1 shared set", count_updates(as_updates, "key", "4_shared", "acc_v1") >= 1)

-- a peer whose build later shares clears the mark and accumulates from 0
W.party_members = { member("acc_v2n", '{"a":"zealot","e":50,"g":310,"o":120,"pv":2,"r":190,"s":15,"sh":1,"st":45}') }
mod._share.push_peers()
local c = cell("overflow_meter_shared", "acc_v2n")
check("scoreboard: mark cleared", c and c.text_data == nil and c.text == nil, c and c.text_data)
check("scoreboard: value after clear", c and c.score == 45, c and c.score)

-- ---------------------------------------------------------------------------- chat line + session stats
mod._summary_echoed = false
W.deferred["EndView.on_enter"].handler()
local last_echo = W.echoes[#W.echoes] or ""
check("chat uses no-share line", last_echo:find("<summary_chat_no_share:", 1, true) == 1, last_echo)

W.modules["scripts/ui/view_elements/view_element_session_stats/view_element_session_stats_definitions"] = {
    row_definition = { style = { shade = { default_color = { 255, 0, 0, 0 } } } },
    row_shade_alpha = 64
}
W.modules["scripts/ui/view_elements/view_element_session_stats/view_element_session_stats_settings"] = {
    row_height = 37.5, title_height = 50, num_padding_rows = 2
}
local function padding()
    return { offset = { 0, 100, 0 }, content = { reveal_bottom = 100 }, style = { shade = { color = { 100 }, default_color = { 100 } } } }
end
local element = {
    _widgets_by_name = {
        session_stat_row_1 = { style = { shade = { default_color = { 100 } } } },
        session_stat_padding_1 = padding(),
        session_stat_padding_2 = padding()
    },
    _widgets = {},
    _full_height = 500,
    _create_widget = function (self, name, def)
        local w = { name = name, offset = { 0, 0, 0 }, content = {}, style = { shade = { default_color = { 100, 0, 0, 0 } } } }
        self._widgets_by_name[name] = w
        return w
    end
}
W.deferred["ViewElementSessionStats._populate_rows"].handler(element)
local own = {}
for i = 1, #element._widgets do own[i] = element._widgets[i].content.own end
check("session stats 3 rows", #element._widgets == 3, #element._widgets)
check("session stats generated", own[1] == "~" .. math.floor(Stats.generated + 0.5), own[1])
check("session stats shared dash", own[2] == "-", own[2])
check("session stats efficiency dash", own[3] == "-", own[3])

-- ---------------------------------------------------------------------------- sharing payload (Power Overflow)
Stats.set_context("cryptic", 0.25)
check("archetype change reset totals", Stats.generated == 0)
check("cryptic has share metrics", Stats.has_share_metrics == true)
Stats.add_event(10, 30, 30, 2)
mod.update(2)
raw = CLASS.PresenceEntryMyself.create_key_values({}, nil).overflow_meter_summary
decoded = cjson.decode(raw)
check("sharing payload sh 1", decoded.sh == 1 and decoded.pv == 2)
check("sharing payload share fields", decoded.s == math.floor(7.5 + 0.5) and decoded.st == 15 and decoded.e == 100, raw)
print("payload (share): " .. raw .. " bytes=" .. #raw)
check("sharing chat line", (function ()
    mod._summary_echoed = false
    W.deferred["EndView.on_enter"].handler()
    return (W.echoes[#W.echoes] or ""):find("<summary_chat:", 1, true) == 1
end)())

check("no warnings at end", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
