-- Vanta Console - an in-game log page inside vise-menu (F4).
--
-- Copy to <Larp>\bin\scripts\lib\vanta_console.luau, then from any mod:
--
--   local Console = require("vanta_console")
--   Console.log("something happened")
--   -- from the mod's tick handler:
--   Console.tick(dt)
--
-- Every line is mirrored to vise.log as well, so a line is never lost when the menu is
-- closed. The page is pushed on the first tick and then only when the text changes, at
-- most twice a second: the menu is rebuilt from a JSON file, and rewriting it every tick
-- would be a disk write at 60 Hz for no benefit.
--
-- The menu item is a toggle rather than an action on purpose. In vise-menu a page is the
-- *selected* item, so the console shows when the user opens it. An action would fire the
-- moment it was selected, which is the opposite of what a log page is for.
--
-- Keep one owner per install. Two scripts each creating a bridge would both write the
-- menu JSON and the last one would win.

local SYNC_INTERVAL = 0.5
local MAX_LINES = 12
local MAX_CHARS = 78
local PLACEHOLDER = "·"

local MenuBridge = nil
do
    local ok, m = pcall(require, "menu_bridge")
    if ok and type(m) == "table" and type(m.new) == "function" then
        MenuBridge = m
    end
end

local Console = {}

local buffer: { string } = {}
local bridge = nil
local page = nil
local accumulated = 0.0
local dirty = true
local ready = false
local syncs = 0
local failures = 0

local function trim(text: string): string
    local cut = string.sub(text, 1, MAX_CHARS)
    return (string.gsub(cut, "[\r\n\t]", " "))
end

function Console.clear()
    table.clear(buffer)
    dirty = true
end

-- A line that has nothing in it would render as an empty menu row, so the footer carries
-- the sync state instead: it is the only way to tell "menu is closed" from "menu is
-- broken" without a second channel.
local function footer(): string
    if failures > 0 then
        return string.format("sync failed x%d - see vise.log", failures)
    end
    if syncs == 0 then
        return "-- waiting for menu --"
    end
    return string.format("-- live, %d sync(s) --", syncs)
end

function Console.log(text: string)
    local line = trim(tostring(text))
    table.insert(buffer, line)
    while #buffer > MAX_LINES do
        table.remove(buffer, 1)
    end
    dirty = true
    pcall(vise.log, "[console] " .. tostring(text))
end

local function ensure_page()
    if ready then
        return
    end
    if MenuBridge == nil then
        ready = true
        return
    end
    ready = true
    local ok = pcall(function()
        bridge = MenuBridge.new()
        page = bridge:add_menu("vanta_console", "Vanta Console", "Live output from the Vanta mods")
        for i = 1, MAX_LINES do
            page:add_action(string.format("l%02d", i), PLACEHOLDER, "")
        end
        page:add_toggle("live", footer(), "Lines below come from vise.log too", true, nil)
    end)
    if not ok then
        bridge = nil
        page = nil
    end
end

function Console.available(): boolean
    return page ~= nil and vise ~= nil and type(vise.menu) == "table"
end

function Console.tick(dt: number)
    ensure_page()
    if bridge == nil or page == nil then
        return
    end
    pcall(bridge.poll, bridge)
    accumulated += dt
    if syncs > 0 and not dirty then
        return
    end
    if accumulated < SYNC_INTERVAL and (syncs > 0 or failures > 0) then
        return
    end
    accumulated = 0.0
    -- Labels are only marked dirty when they actually change, so set_label alone can
    -- leave nothing to push. The first sync has to be forced or the page is never sent.
    local forced = true
    for i = 1, MAX_LINES do
        local text = buffer[i]
        if text == nil or text == "" then
            text = PLACEHOLDER
        end
        page:set_label(string.format("l%02d", i), text)
    end
    page:set_label("live", footer())
    local ok = false
    local err = nil
    local called, raised = pcall(function()
        ok = bridge:sync(forced) == true
    end)
    if not called then
        err = "bridge:sync raised: " .. tostring(raised)
    elseif not ok then
        err = "vise.menu.sync returned false"
        if type(vise.menu) ~= "table" then
            err = err .. " (vise.menu is " .. type(vise.menu) .. ")"
        elseif type(vise.menu.sync) ~= "function" then
            err = err .. " (vise.menu.sync is " .. type(vise.menu.sync) .. ")"
        end
    end
    if ok then
        failures = 0
        syncs += 1
        dirty = false
        if syncs == 1 then
            local json_len = #bridge:to_json()
            pcall(vise.log, string.format("[console] first sync ok, json %d bytes", json_len))
        end
    else
        failures += 1
        if failures <= 3 and err ~= nil then
            pcall(vise.log, "[console] " .. err)
        end
        dirty = true
    end
end

return Console
