-- Vanta Native Probe: exercises natives that no source has validated yet.
--
-- Protocol: one call per run, recorded before and after, so a hard crash is
-- still attributed to the right native on the next launch. See README.md.
--
-- Generated from probes/probe_list.json (tier A: zero argument cells).

local PROBES = {
    { id = 1, name = "PLAYER::_CLEAR_RELATIONSHIP_VALUE_LOWER_BOUND", hash = "0x415CCE4D7FD22084", sig = "->" },
    { id = 2, name = "PLAYER::_CLEAR_RELATIONSHIP_VALUE_UPPER_BOUND", hash = "0x1801667A89FC9FD1", sig = "->" },
    { id = 3, name = "PLAYER::_GET_NET_RELATIONSHIP_SCORE", hash = "0xCE7040474F13BC24", sig = "->i32" },
    { id = 4, name = "PLAYER::_GET_RELATIONSHIP_STATE", hash = "0x079CC8ACD422F8FD", sig = "->i32" },
    { id = 5, name = "PLAYER::_GET_RELATIONSHIP_TIER", hash = "0x1042FF45EADB37E1", sig = "->u32" },
    { id = 6, name = "PLAYER::_GET_RELATIONSHIP_VALUE", hash = "0x90E741FD01D39097", sig = "->f32" },
    { id = 7, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_BELOW_GOOD", hash = "0xBFAB5EA7388E1A98", sig = "->i32" },
    { id = 8, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_GOOD_OR_BETTER", hash = "0x40077D8A2516D4DC", sig = "->i32" },
    { id = 9, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_HIGH", hash = "0x618C23260BB535A9", sig = "->i32" },
    { id = 10, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_LEVEL_LOCKED", hash = "0x7FDE211BF54D8DD8", sig = "->i32" },
    { id = 11, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_LEVEL_LOW", hash = "0x760409C0C75079C0", sig = "->i32" },
    { id = 12, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_LEVEL_MAX", hash = "0x0250A25D02FF11AC", sig = "->i32" },
    { id = 13, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_LEVEL_MEDIUM", hash = "0x2B97DF47AF6EA711", sig = "->i32" },
    { id = 14, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_LEVEL_MIN", hash = "0xA4C7A256FEF781ED", sig = "->i32" },
    { id = 15, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_LEVEL_SUPPRESSED", hash = "0xD91F18C8268DCF73", sig = "->i32" },
    { id = 16, name = "PLAYER::_IS_PROTAGONIST_RELATIONSHIP_VALUE_MAXED", hash = "0x66290311F0CBB909", sig = "->i32" },
    { id = 17, name = "PLAYER::_LOCK_PROTAGONIST_RELATIONSHIP_LEVEL", hash = "0x792FBBF0DA35D0F9", sig = "->" },
    { id = 18, name = "PLAYER::_PERMANENTLY_SUPPRESS_PROTAGONIST_RELATIONSHIP", hash = "0x5D4685E6C5EFEE4F", sig = "->" },
    { id = 19, name = "PLAYER::_SET_PLAYER_STATE_DEAD", hash = "0x307EF1D689D879F5", sig = "->" },
    { id = 20, name = "TASK::_DISABLE_AMBIENT_SCENARIO_MODE", hash = "0x523FF6AA89343261", sig = "->" },
    { id = 21, name = "TASK::_ENABLE_AMBIENT_SCENARIO_MODE", hash = "0x1AAE83F90616AE5E", sig = "->" },
}

local KEY_RUN = "F7"      -- call the next unvalidated native
local KEY_REPORT = "F8"   -- dump everything collected so far to the log
local MAX_RESULTS = 200

local results = vise.storage.get("results")
if type(results) ~= "table" then
    results = {}
end
local cursor = vise.storage.get("cursor")
if type(cursor) ~= "number" then
    cursor = 0
end

local function log(msg: string)
    vise.log("[probe] " .. msg)
end

local function save_results()
    vise.storage.set("results", results)
end

-- A leftover in-flight entry means the previous call took the game down with it.
local inflight = vise.storage.get("inflight")
if type(inflight) == "table" and type(inflight.name) == "string" then
    results[inflight.name] = { status = "crashed", hash = inflight.hash, sig = inflight.sig }
    save_results()
    vise.storage.remove("inflight")
    log("CRASHED on previous launch: " .. inflight.name .. " (" .. tostring(inflight.sig) .. ")")
end

if not vise.native.available() then
    log("native runtime unavailable, probe disabled")
    return
end

local function run_next()
    cursor = cursor + 1
    local p = PROBES[cursor]
    if p == nil then
        log("all " .. tostring(#PROBES) .. " tier-A probes have been run")
        return
    end
    vise.storage.set("cursor", cursor)
    vise.storage.set("inflight", { name = p.name, hash = p.hash, sig = p.sig })
    log("calling " .. p.name .. " (" .. p.sig .. ")")
    local ok, ret = pcall(vise.native.call, p.name, p.sig)
    if ok then
        results[p.name] = { status = "ok", hash = p.hash, sig = p.sig, ret = tostring(ret) }
        log("ok: " .. p.name .. " -> " .. tostring(ret))
    else
        results[p.name] = { status = "error", hash = p.hash, sig = p.sig, err = tostring(ret) }
        log("error: " .. p.name .. " -> " .. tostring(ret))
    end
    save_results()
    vise.storage.remove("inflight")
    if cursor >= #PROBES then
        vise.storage.set("cursor", 0)
        cursor = 0
    end
end

local function report()
    local ok_n, err_n, crash_n = 0, 0, 0
    for _, r in results do
        if r.status == "ok" then
            ok_n = ok_n + 1
        elseif r.status == "error" then
            err_n = err_n + 1
        elseif r.status == "crashed" then
            crash_n = crash_n + 1
        end
    end
    log("report: " .. tostring(ok_n) .. " ok, " .. tostring(err_n) .. " errors, " .. tostring(crash_n) .. " crashed")
    local keys = {}
    for k in results do
        table.insert(keys, k)
    end
    table.sort(keys)
    for _, k in keys do
        local r = results[k]
        log("  " .. k .. " = " .. tostring(r.status) .. " " .. tostring(r.ret or r.err or ""))
    end
end

vise.on_tick(function(_dt: number)
    if vise.input.just_pressed(KEY_RUN) then
        run_next()
    elseif vise.input.just_pressed(KEY_REPORT) then
        report()
    end
end)

vise.on_unload(function()
    save_results()
    log("probe unloaded, progress kept")
end)

log("ready: " .. tostring(#PROBES) .. " tier-A probes, next index " .. tostring(cursor + 1) .. ". Press " .. KEY_RUN)
