-- vanta_menu: rows, navigation, submenus, hold-to-repeat input, layout, control blocking and
-- drawing through a recording stand-in for vise.ui. Pure Luau, no vise needed.
local t = require("testkit")
local Menu = require("vanta_menu")

local function sample()
	local log = {}
	local sub = Menu.new("INVENTORY", "SETTINGS", { items = {
		Menu.checkbox("Block controls", true, function(_, v)
			table.insert(log, "block=" .. tostring(v))
		end, { desc = "Disable game actions." }),
		Menu.list("Scale", { "0.75x", "1.00x", "1.25x" }, 2, function(_, i)
			table.insert(log, "scale=" .. i)
		end),
	} })
	local root = Menu.new("INVENTORY", "MAIN", { items = {
		Menu.info("Weight", "3.0 / 25"),
		Menu.action("Use", function(_, ctl)
			table.insert(log, "use")
		end, { desc = "Use one." }),
		Menu.submenu("Settings", sub),
	} })
	return root, sub, log
end

-- Rows and navigation -----------------------------------------------------------------------

t.test("handle: closed does nothing but toggle; open starts at the root", function()
	local root = sample()
	local ctl = Menu.controller(root)
	t.eq(Menu.handle(ctl, "down"), nil)
	t.eq(Menu.handle(ctl, "toggle"), "opened")
	t.eq(Menu.current(ctl), root)
	t.eq(Menu.handle(ctl, "toggle"), "closed")
	t.eq(ctl.open, false)
end)

t.test("handle: up/down wrap; select runs actions; info does nothing", function()
	local root, _, log = sample()
	local ctl = Menu.controller(root)
	Menu.set_open(ctl, true)
	t.eq(Menu.handle(ctl, "up"), "moved")
	t.eq(root.index, 3, "wraps to the last row")
	t.eq(Menu.handle(ctl, "down"), "moved")
	t.eq(root.index, 1, "wraps to the first")
	t.eq(Menu.handle(ctl, "select"), nil, "info row")
	Menu.handle(ctl, "down")
	t.eq(Menu.handle(ctl, "select"), "selected")
	t.eq(log, { "use" })
	t.eq(Menu.handle(ctl, "left"), nil, "left on an action")
end)

t.test("handle: submenus, checkbox, list values and back", function()
	local root, sub, log = sample()
	local ctl = Menu.controller(root)
	Menu.set_open(ctl, true)
	root.index = 3
	t.eq(Menu.handle(ctl, "select"), "entered")
	t.eq(Menu.current(ctl), sub)
	t.eq(Menu.handle(ctl, "select"), "changed")
	t.eq(sub.items[1].checked, false)
	Menu.handle(ctl, "down")
	t.eq(Menu.handle(ctl, "right"), "changed")
	t.eq(sub.items[2].value, 3)
	Menu.handle(ctl, "right")
	t.eq(sub.items[2].value, 1, "list wraps")
	Menu.handle(ctl, "left")
	t.eq(log, { "block=false", "scale=3", "scale=1", "scale=3" })
	t.eq(Menu.handle(ctl, "back"), "back")
	t.eq(Menu.current(ctl), root)
	t.eq(root.index, 3, "the parent keeps its selection")
	t.eq(Menu.handle(ctl, "back"), "closed")
	t.eq(ctl.open, false)
end)

t.test("built menus: rebuilt on open and after actions; selection follows the row id", function()
	local items = { "a", "b", "c" }
	local root = Menu.new("T", "S", { build = function()
		local rows = {}
		for _, id in items do
			table.insert(rows, Menu.action(id, function(_, _)
				table.remove(items, table.find(items, id))
			end, { id = id }))
		end
		return rows
	end })
	local ctl = Menu.controller(root)
	Menu.set_open(ctl, true)
	t.eq(#root.items, 3)
	root.index = 3
	table.remove(items, 1) -- "a" goes away elsewhere
	Menu.refresh(root)
	t.eq(root.items[root.index].id, "c", "still on c")
	Menu.handle(ctl, "select") -- removes c
	t.eq(#root.items, 1)
	t.eq(root.index, 1, "clamped")
	Menu.handle(ctl, "select")
	t.eq(#root.items, 0)
	t.eq(Menu.handle(ctl, "down"), nil, "empty menu")
end)

t.test("submenu built on entry; push and pop several levels (confirm dialogs)", function()
	local root = Menu.new("T", "S")
	local confirmed = false
	root.items = {
		Menu.submenu("Item", function()
			local item = Menu.new("T", "ITEM")
			item.items = {
				Menu.action("Discard", function(_, ctl)
					local confirm = Menu.new("T", "DISCARD?")
					confirm.items = {
						Menu.action("Yes", function(_, c)
							confirmed = true
							Menu.pop(c, 2)
						end),
						Menu.action("No", function(_, c)
							Menu.pop(c)
						end),
					}
					Menu.push(ctl, confirm)
				end),
			}
			return item
		end),
	}
	local ctl = Menu.controller(root)
	Menu.set_open(ctl, true)
	Menu.handle(ctl, "select")
	Menu.handle(ctl, "select")
	t.eq(Menu.current(ctl).subtitle, "DISCARD?")
	t.eq(#ctl.stack, 3)
	Menu.handle(ctl, "select")
	t.eq(confirmed, true)
	t.eq(Menu.current(ctl), root)
	Menu.pop(ctl, 5)
	t.eq(Menu.current(ctl), root, "never below the root")
end)

t.test("scrolling keeps the selection visible", function()
	local root = Menu.new("T", "S", { max_visible = 4 })
	for i = 1, 10 do
		table.insert(root.items, Menu.info("row " .. i))
	end
	local ctl = Menu.controller(root)
	Menu.set_open(ctl, true)
	for _ = 1, 5 do
		Menu.handle(ctl, "down")
	end
	t.eq({ root.index, root.top }, { 6, 3 })
	Menu.handle(ctl, "up")
	Menu.handle(ctl, "up")
	Menu.handle(ctl, "up")
	t.eq({ root.index, root.top }, { 3, 3 })
	Menu.handle(ctl, "up")
	t.eq({ root.index, root.top }, { 2, 2 })
	root.index = 1
	Menu.handle(ctl, "up") -- wraps to 10
	t.eq({ root.index, root.top }, { 10, 7 })
end)

-- Input -------------------------------------------------------------------------------------

local function fake_input()
	local state = { just = {}, down = {}, pjust = {}, pdown = {} }
	local function check(set)
		return function(name)
			return set[name] == true
		end
	end
	return {
		just_pressed = check(state.just),
		is_down = check(state.down),
		pad_just_pressed = check(state.pjust),
		pad_is_down = check(state.pdown),
	}, state
end

t.test("read_actions: closed reads the toggle only; keys and pad map to actions", function()
	local B = Menu.DEFAULT_BINDINGS
	local input, s = fake_input()
	local ctl = Menu.controller(Menu.new("T", "S"))
	s.just.DOWN = true
	t.eq(Menu.read_actions(input, ctl, B, 0), {}, "closed")
	s.just.F6 = true
	t.eq(Menu.read_actions(input, ctl, B, 0), { "toggle" })
	s.just.F6 = nil
	s.pjust.DPAD_UP = true
	t.eq(Menu.read_actions(input, ctl, B, 0), {}, "d-pad up alone does not open")
	s.pdown.RB = true
	t.eq(Menu.read_actions(input, ctl, B, 0), { "toggle" }, "RB + d-pad up")
	s.pdown.RB, s.pjust.DPAD_UP = nil, nil
	ctl.open = true
	s.just.ENTER = true
	t.eq(Menu.read_actions(input, ctl, B, 0), { "down", "select" })
	s.just.DOWN, s.just.ENTER = nil, nil
	s.pjust.A, s.pjust.B, s.pjust.DPAD_LEFT = true, true, true
	t.eq(Menu.read_actions(input, ctl, B, 0), { "left", "select", "back" })
	local keyboard_only = { just_pressed = input.just_pressed, is_down = input.is_down }
	t.eq(Menu.read_actions(keyboard_only, ctl, B, 0), {}, "no pad functions")
end)

t.test("read_actions: a held direction repeats after the delay", function()
	local B = Menu.DEFAULT_BINDINGS
	local input, s = fake_input()
	local ctl = Menu.controller(Menu.new("T", "S"))
	ctl.open = true
	s.just.DOWN, s.down.DOWN = true, true
	t.eq(Menu.read_actions(input, ctl, B, 0.1), { "down" })
	s.just.DOWN = nil
	t.eq(Menu.read_actions(input, ctl, B, 0.2), {}, "0.2 s held")
	t.eq(Menu.read_actions(input, ctl, B, 0.2), { "down" }, "0.4 s: repeat")
	t.eq(Menu.read_actions(input, ctl, B, 0.1), { "down" }, "then every 0.08 s")
	s.down.DOWN = nil
	t.eq(Menu.read_actions(input, ctl, B, 0.5), {})
	t.eq(ctl.hold.down, 0, "released")
	s.pdown.DPAD_UP = true
	Menu.read_actions(input, ctl, B, 0.5)
	t.eq(Menu.read_actions(input, ctl, B, 0), { "up" }, "pad d-pad repeats too")
	-- the toggle's d-pad up, still held after opening, does not repeat
	s.pdown.RB, s.pjust.DPAD_UP = true, true
	t.eq(Menu.read_actions(input, ctl, B, 0), { "toggle" })
	s.pdown.RB, s.pjust.DPAD_UP = nil, nil
	t.eq(Menu.read_actions(input, ctl, B, 1), {})
	t.eq(Menu.read_actions(input, ctl, B, 1), {}, "no repeat until released")
end)

-- Control block ------------------------------------------------------------------------------

t.test("block_controls: one call per action, a refusal does not stop the rest; walking stays", function()
	local calls = {}
	local done, err0 = Menu.block_controls(function(name, sig, pad, hash, flag)
		table.insert(calls, { name, sig, pad, hash, flag })
		return true
	end)
	t.eq({ done, err0 }, { #Menu.BLOCK_ACTIONS, nil })
	t.eq(#calls, #Menu.BLOCK_ACTIONS)
	t.eq(calls[1], { "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, 0x4CF871D0, false })
	for _, hash in Menu.BLOCK_ACTIONS do
		t.truthy(hash ~= 0x4D8FB4C1 and hash ~= 0xFDA83190 and hash ~= 0x8FFC75D6, "move/sprint not blocked")
	end
	local n = 0
	local done2, err = Menu.block_controls(function(_, _, _, hash)
		n += 1
		if hash == 0x0F39B3D4 then
			return false, "refused"
		end
		return true
	end)
	t.eq({ done2, err, n }, { #Menu.BLOCK_ACTIONS - 1, "refused", #Menu.BLOCK_ACTIONS })
end)

-- Layout and drawing -------------------------------------------------------------------------

t.test("layout: scales with the screen and the scale option; right side; description box", function()
	local L = Menu.layout(1920, 1080, 5, 0)
	t.eq({ L.banner.x, L.banner.w, L.row_h }, { 24, 432, 34 })
	t.eq(L.rows[1].y, L.subtitle.y + L.subtitle.h)
	t.eq(L.rows[5].y, L.rows[1].y + 4 * 34)
	t.eq(L.desc, nil)
	local big = Menu.layout(3840, 2160, 5, 2, { scale = 1.25, side = "right" })
	t.eq(big.banner.w, 1080)
	t.eq(big.banner.x + big.banner.w, 3840 - 60, "right margin: 24 px at scale 2.5")
	t.truthy(big.desc.y > big.rows[5].y + big.row_h - 1 and big.desc.h > 2 * big.line_h)
end)

local function recorder(images_ok: boolean)
	local calls = {}
	local ui = {}
	for _, name in { "draw_rect", "draw_text", "draw_rect_outline" } do
		ui[name] = function(...)
			table.insert(calls, { name, ... })
		end
	end
	ui.draw_image = function(...)
		table.insert(calls, { "draw_image", ... })
		return images_ok
	end
	ui.measure_text = function(s)
		return #s * 8, 16
	end
	return ui, calls
end

local function texts(calls): { [string]: any }
	local out = {}
	for _, c in calls do
		if c[1] == "draw_text" then
			out[c[4]] = c
		end
	end
	return out
end

t.test("draw: banner, subtitle and counter, selected row colours, right side values, description", function()
	local root, sub = sample()
	local ctl = Menu.controller(root)
	local ui, calls = recorder(true)
	Menu.draw(ui, ctl, 1920, 1080)
	t.eq(#calls, 0, "closed: nothing")
	Menu.set_open(ctl, true)
	root.index = 2
	Menu.draw(ui, ctl, 1920, 1080, { banner_image = "vanta_menu/banner.png" })
	local tx = texts(calls)
	t.truthy(tx["INVENTORY"] and tx["MAIN"] and tx["2 / 3"], "title, subtitle, counter")
	t.truthy(tx["3.0 / 25"], "info value on the right")
	t.truthy(tx[">"], "submenu arrow")
	t.eq(tx["Use"][5], 0.05, "selected row: dark text")
	t.eq(tx["Weight"][5], 0.7, "info row: grey text")
	t.truthy(tx["Use one."], "description of the selected row")
	t.eq(calls[1][1], "draw_image", "banner image first")
	-- submenu: checkbox and list value
	Menu.push(ctl, sub)
	sub.index = 2
	table.clear(calls)
	Menu.draw(ui, ctl, 1920, 1080)
	tx = texts(calls)
	t.truthy(tx["< 1.00x >"], "selected list row shows arrows")
	local outlines = 0
	for _, c in calls do
		if c[1] == "draw_rect_outline" then
			outlines += 1
		end
	end
	t.eq(outlines, 1, "one checkbox")
end)

t.test("draw: a failed banner image falls back to a solid banner; empty menu; long text wraps", function()
	local ctl = Menu.controller(Menu.new("EMPTY", "NONE"))
	Menu.set_open(ctl, true)
	local ui, calls = recorder(false)
	Menu.draw(ui, ctl, 1280, 720, { banner_image = "x.png" })
	local tx = texts(calls)
	t.truthy(tx["(empty)"] and tx["EMPTY"])
	t.eq(tx["0 / 0"], nil, "no counter")
	t.eq(calls[2][1], "draw_rect", "solid banner after the failed image")
	local lines = Menu.wrap(ui, string.rep("word ", 40), 200, 3)
	t.eq(#lines, 3)
	t.truthy(string.sub(lines[3], -3) == "...", "cut")
	for i = 1, 2 do
		t.truthy(#lines[i] * 8 <= 200)
	end
	t.eq(Menu.wrap(ui, "short", 200, 3), { "short" })
end)

return t.finish()
