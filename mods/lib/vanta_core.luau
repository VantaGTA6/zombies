--!strict
-- vanta_core: ownership layer for Vanta survival mods (items, inventories, persistence,
-- events). Pure Luau, no native calls (D-003), so it is tested offline and can later move
-- behind a server. API and example: mods/lib/vanta_core/README.md.
--
--   local core = require("vanta_core")
--   local reg = core.items.new()
--
-- Each VISE script has its own VM: every mod that requires vanta_core gets its own copy of
-- this state. One script should own the inventories and announce changes to the others over
-- vise.events (see the README).

return table.freeze({
	VERSION = "0.1.0",
	items = require("vanta_core/items"),
	inventory = require("vanta_core/inventory"),
	events = require("vanta_core/events"),
	persistence = require("vanta_core/persistence"),
})
