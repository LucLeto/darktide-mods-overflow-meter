-- Checks the Veteran's fixed models: the bar before a restore, Target Down!, Confirmed Kill's stacking
-- regeneration, and what being disabled ends. Usage: luajit veteran_fixes.lua <root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local F = dofile(here .. "/fakes.lua")
local mod, Stats = W.mod, W.mod._stats
local Pulses, Sources = mod._pulses_veteran, mod._sources_veteran
local passed, failed = 0, 0

local function check(name, cond, detail)
    if cond then passed = passed + 1 else failed = failed + 1 print("FAIL " .. name .. (detail ~= nil and (" :: " .. tostring(detail)) or "")) end
end

local function near(a, b) return math.abs(a - b) < 1e-6 end

local P, hud
local function build(tiers, rules, damage)
    P = F.make_player(W, "veteran", { max = 100, damage = damage or 0, tiers = tiers, rules = rules })
    mod.on_game_state_changed("enter", "StateGameplay")
    hud = W.new_hud()
    for _ = 1, 5 do W.t = W.t + 0.25 hud:update(0.25, W.t) end
end
local function step(n) for _ = 1, n or 1 do W.t = W.t + 0.25 hud:update(0.25, W.t) end end
local function counted(fn)
    local before = Stats.overflowed
    fn()
    step(1)
    return Stats.overflowed - before
end
local function report(enemy, attacker, attack_type, weakspot)
    CLASS.AttackReportManager.add_attack_result({}, { name = "x" }, enemy, attacker, nil, nil, weakspot or false, 10, "died", attack_type or "ranged", 1, false)
end
local function tag(enemy, stacks, tagger, name)
    P.components.talent_resource.current_resource = stacks
    CLASS.SmartTagSystem._create_tag_locally({}, 1, name or Sources.target_down_tag_name, tagger or P.unit, enemy)
    P.components.talent_resource.current_resource = 1 -- the game takes the stacks in its next buff update
end

-- 1. Hosting, 3 missing: the bar already shows the kill's own restore. 5 + 5 (Out for Blood) - 3.
build({ [Sources.out_for_blood_talent_buff_name] = 1 }, {}, 3)
local got = counted(function()
    P.toughness.damage = 0
    report(F.enemy({}), P.unit, "melee")
end)
check("partly full bar: the kill's own restore is not counted twice", near(got, 7), got)

-- 2. Voice of Command, applied inside the action: 100 asked, 40 missing.
build({}, {}, 40)
got = counted(function()
    P.toughness.damage = 0
    CLASS.ActionVeteranCombatAbility.start({ _player_unit = P.unit, _ability_template_tweak_data = { class_tag = "squad_leader" } }, {}, W.t)
end)
check("Voice of Command: overflow of the whole shout", near(got, 60), got)

-- 3. Target Down! pays for the stacks the tag used up, whoever kills, once.
local TARGET_DOWN = { [Sources.target_down_talent_rule] = true }
build({}, TARGET_DOWN)
local enemy = F.enemy({})
tag(enemy, 4)
got = counted(function() report(enemy, P.unit) end)
check("four stacks at the tag: 20", near(got, 20), got)
check("paid once", near(counted(function() report(enemy, P.unit) end), 0))

enemy = F.enemy({})
tag(enemy, 3)
got = counted(function() report(enemy, { name = "teammate" }) end)
check("a teammate's kill of the tagged enemy: 15", near(got, 15), got)

enemy = F.enemy({})
tag(enemy, 5)
tag(enemy, 2)
got = counted(function() report(enemy, P.unit) end)
check("tagging again with fewer stacks keeps the five", near(got, 25), got)

enemy = F.enemy({})
tag(enemy, 2)
tag(enemy, 4)
got = counted(function() report(enemy, P.unit) end)
check("tagging again with more stacks counts the four", near(got, 20), got)

local other = F.enemy({})
enemy = F.enemy({})
tag(enemy, 5)
tag(other, 1)
check("only the last tagged enemy counts", near(counted(function() report(enemy, P.unit) end), 0))
got = counted(function() report(other, P.unit) end)
check("the last tagged enemy: 5", near(got, 5), got)

enemy = F.enemy({})
tag(enemy, 5)
W.t = W.t + 26
step(1)
check("after 25 s nothing", near(counted(function() report(enemy, P.unit) end), 0))
enemy = F.enemy({})
tag(enemy, 5, { name = "teammate" })
tag(enemy, 5, nil, "enemy_over_here")
check("other tags do not count", near(counted(function() report(enemy, P.unit) end), 0))

-- 4. Confirmed Kill: every kill runs its own regeneration.
build({ [Sources.confirmed_kill_talent_buff_name] = 1 }, {})
local rate, duration = Sources.confirmed_kill_regen_rate, Sources.confirmed_kill_regen_duration
local function kill_elite() report(F.enemy({ elite = true }), P.unit) end
kill_elite()
check("one kill: one regeneration", near(Pulses.active_continuous_fraction(), rate))
W.t = W.t + 4
kill_elite()
kill_elite()
check("three kills: three at once", near(Pulses.active_continuous_fraction(), 3 * rate))
W.t = W.t + duration - 3.9
check("the first one ended", near(Pulses.active_continuous_fraction(), 2 * rate))
W.t = W.t + 4
check("all ended", near(Pulses.active_continuous_fraction(), 0))
kill_elite()
check("a later kill starts again", near(Pulses.active_continuous_fraction(), rate))

-- 5. Being disabled ends the stance for good; the other two run on.
build({ [Sources.stance_augment_buff_name] = 1, [Sources.catch_a_breath_talent_buff_name] = 1, [Sources.confirmed_kill_talent_buff_name] = 1 }, {})
W.t = W.t + 10
CLASS.ActionVeteranCombatAbility.start({ _player_unit = P.unit, _ability_template_tweak_data = { class_tag = "ranger" } }, {}, W.t)
kill_elite()
local others = Sources.catch_a_breath_rate + rate
check("all three run", near(Pulses.active_continuous_fraction(), Sources.stance_regen_rate + others))
P.components.disabled_character_state.is_disabled = true
step(1)
check("disabled: Catch a Breath and Confirmed Kill run on", near(Pulses.active_continuous_fraction(), others), Pulses.active_continuous_fraction())
P.components.disabled_character_state.is_disabled = false
step(1)
check("freed: the stance does not come back", near(Pulses.active_continuous_fraction(), others))

check("no warnings", #W.warnings == 0, table.concat(W.warnings, "; "))
-- A teammate kills the Focus Target after the Veteran's body was removed: the game has deleted the extensions.
build({}, TARGET_DOWN)
enemy = F.enemy({})
tag(enemy, 4)
ALIVE[P.unit] = nil
for _, extension in pairs(P.unit.ext) do
    for key in pairs(extension) do extension[key] = nil end
    setmetatable(extension, { __index = function(_, key) error("Cannot access property " .. tostring(key) .. " on destroyed object") end })
end
W.warnings = {}
report(enemy, { name = "mate" })
check("a teammate's kill after the Veteran's death raises no error", #W.warnings == 0, W.warnings[1])

-- A client has no figures of the game, so its log lists what the mod counted.
build({ [Sources.confirmed_kill_talent_buff_name] = 1 }, {})
W.infos = {}
mod._debug_truth.reset()
report(F.enemy({ elite = true }), P.unit, "ranged")
step(1)
mod._debug_truth.report()
local log = table.concat(W.infos, "\n")
check("a client's log lists the counted sources", log:find("[OFM] client source=talent_toughness_1:veteran_toughness_on_elite_kill events=1 wanted=10.0 overflowed=10.0", 1, true) ~= nil, log)

print(string.format("passed=%d failed=%d", passed, failed))
os.exit(failed == 0 and 0 or 1)
