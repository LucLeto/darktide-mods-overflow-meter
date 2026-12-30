-- Backward compatibility: a client still on payload version 1 (HEAD) reads version 2 payloads.
-- Usage: luajit compat.lua <head root>
local here = arg[0]:match("^(.*)[/\\]") or "."
local W = dofile(here .. "/env.lua")(arg[1])
local mod = W.mod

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

W.party_members = {
    member("acc_noshare", '{"a":"zealot","g":479,"o":404,"pv":2,"r":75,"sh":0}'),
    member("acc_share", '{"a":"cryptic","e":100,"g":40,"o":30,"pv":2,"r":10,"s":8,"sh":1,"st":15}')
}

local ok, err = pcall(mod._share.push_peers)
local a = mod._snapshot.get("acc_noshare")
local b = mod._snapshot.get("acc_share")

print("v1 reader push_peers ok=" .. tostring(ok) .. " err=" .. tostring(err))
print(string.format("v1 reader, v2 zealot: g=%s r=%s o=%s shared=%s eff=%s", a and a.generated, a and a.replenished, a and a.overflowed, a and a.shared_display, a and a.efficiency))
print(string.format("v1 reader, v2 cryptic: g=%s shared=%s eff=%s", b and b.generated, b and b.shared_display, b and b.efficiency))
print("warnings=" .. #W.warnings)
os.exit((ok and a and a.generated == 479 and a.shared_display == 0 and a.efficiency == 0 and b and b.shared_display == 15 and b.efficiency == 100) and 0 or 1)
