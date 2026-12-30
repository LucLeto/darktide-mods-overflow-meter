-- Checks the Skitarii source labels and the game-side split of `cryptic_talent` in the solo-play
-- comparison. Usage: luajit cryptic.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local mod = W.mod
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or ""))
    end
end

local P = F.make_player(W, "cryptic", {
    max = 100,
    damage = 0,
    tiers = {
        cryptic_shared_toughness = 1,
        cryptic_weakspot_kills_restore_toughness = 1,
        cryptic_dissector = 1,
        cryptic_discharge_toughness = 1
    },
    rules = {
        cryptic_precision_stance_restores_toughness = true,
        cryptic_discharge_restores_toughness_on_use = true
    }
})
local unit = P.unit

P.buff:add(F.buff_instance("cryptic_precision_stance_one_charge"))
P.buff:add(F.buff_instance("cryptic_toughness_per_charge"))
P.buff:add(F.buff_instance("cryptic_ranged_stacking_toughness_stack", nil, { stacks = 3 }))
P.buff:add(F.buff_instance("cryptic_multi_hits_restore_toughness", { toughness_regen_per_second = 0.02 }, { proc_active = true }))

mod.on_game_state_changed("enter", "StateGameplay")
local hud = W.new_hud()

local function step(n)
    for _ = 1, n or 1 do
        W.t = W.t + 0.25
        hud:update(0.25, W.t)
    end
end

step(4)
check("skitarius supported", hud._supported == true)

-- five more samples at full with every adapter active (nine with the first four)
step(5)

-- discrete restores
local function report(profile, attacked, result, attack_type, weakspot)
    CLASS.AttackReportManager.add_attack_result({}, profile, attacked, unit, nil, nil, weakspot or false, 10, result, attack_type, 1, false)
end

report({ name = "x" }, F.enemy({}), "died", "melee", true)
report({ name = "x" }, F.enemy({ elite = true }), "died", "ranged")
report({ name = "cryptic_discharge_explosion" }, F.enemy({}), "damaged", "ranged")
CLASS.ActionCrypticDischarge.start({ _player_unit = unit, _talent_extension = P.talent, _ability_cost_at_start = 2, _buff_extension = P.buff }, {}, W.t)
step(1)

-- the game's side: restores from buff functions are split by the template that restored
local hook = W.deferred["PlayerUnitToughnessExtension._handle_procs"].handler
local buff_chunk = assert(load([[
    local hook, self = ...

    return function (template_data, template_context, amount, reason)
        hook(self, amount, 0, reason)
    end
]], "@scripts/settings/buff/archetype_buff_templates/fake_cryptic_buff_templates.lua"))
local restore_from_buff = buff_chunk(hook, { _unit = unit })

local function from_template(name, amount, reason)
    restore_from_buff({}, { template = { name = name } }, amount, reason or "cryptic_talent")
end

from_template("cryptic_toughness_per_charge", 4)
from_template("cryptic_ranged_stacking_toughness_stack", 3)
from_template("cryptic_multi_hits_restore_toughness", 1)
from_template("cryptic_redline_toughness", 1)
from_template("cryptic_weakspot_kills_restore_toughness", 5)
from_template("cryptic_dissector", 15)
from_template("cryptic_coherency_toughness_on_ability", 10)
from_template("cryptic_precision_stance_one_charge", 10, "ability_stance")
hook({ _unit = unit }, 7, 0, "cryptic_talent")
hook({ _unit = unit }, 51, 0, "ability_shout")

mod.on_game_state_changed("exit", "StateGameplay")
local text = table.concat(W.infos, "\n")

check("per-charge regeneration side by side", text:find("truth reason=cryptic_talent:cryptic_toughness_per_charge calls=1 wanted=4.0 recovered=0.0 overflowed=4.0 | mod events=10 wanted=10.0 overflowed=10.0", 1, true) ~= nil, text)
check("ranged-kill stacks side by side", text:find("truth reason=cryptic_talent:cryptic_ranged_stacking_toughness_stack calls=1 wanted=3.0 recovered=0.0 overflowed=3.0 | mod events=10 wanted=7.5 overflowed=7.5", 1, true) ~= nil)
check("temporary regeneration talents summed", text:find("truth reason=cryptic_talent:temporary_regeneration calls=2 wanted=2.0 recovered=0.0 overflowed=2.0 | mod events=10 wanted=5.0 overflowed=5.0", 1, true) ~= nil)
check("precision stance under its reason", text:find("truth reason=ability_stance calls=1 wanted=10.0 recovered=0.0 overflowed=10.0 | mod events=10 wanted=25.0 overflowed=25.0", 1, true) ~= nil)
check("weakspot kill side by side", text:find("truth reason=cryptic_talent:cryptic_weakspot_kills_restore_toughness calls=1 wanted=5.0 recovered=0.0 overflowed=5.0 | mod events=1 wanted=5.0 overflowed=5.0", 1, true) ~= nil)
check("Flensing Protocols side by side", text:find("truth reason=cryptic_talent:cryptic_dissector calls=1 wanted=15.0 recovered=0.0 overflowed=15.0 | mod events=1 wanted=15.0 overflowed=15.0", 1, true) ~= nil)
check("a source the mod does not count", text:find("truth reason=cryptic_talent:cryptic_coherency_toughness_on_ability calls=1 wanted=10.0 recovered=0.0 overflowed=10.0 | mod -", 1, true) ~= nil)
check("no template on the stack", text:find("truth reason=cryptic_talent:? calls=1 wanted=7.0", 1, true) ~= nil)
check("Voltaic Overcharge parts", text:find("truth reason=ability_shout calls=1 wanted=51.0 recovered=0.0 overflowed=51.0 | mod events=2 wanted=51.0 overflowed=51.0", 1, true) ~= nil and text:find("ability_shout part: mod source=discharge_use events=1 wanted=50.0", 1, true) ~= nil and text:find("ability_shout part: mod source=discharge_hit events=1 wanted=1.0", 1, true) ~= nil)
check("melee kill labelled", text:find("mod-only source=melee_kill events=1 wanted=5.0", 1, true) ~= nil)
check("every counted amount labelled", text:find("unlabelled=0.0", 1, true) ~= nil or text:find("unlabelled=-0.0", 1, true) ~= nil)
check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
