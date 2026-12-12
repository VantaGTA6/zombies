--!strict
-- vanta_menu: a list menu in the classic script-menu style (banner, subtitle bar with a counter,
-- rows with a highlighted selection, checkbox / value / count on the right, a description box
-- under the rows, submenus with back) drawn on the VISE overlay (T-403). Original code (MIT).
--
-- Pure Luau and testable offline: menus and rows, navigation (with hold-to-repeat), layout,
-- input mapping and drawing, which takes the draw functions as a parameter (vise.ui in game, a
-- recorder in tests). No natives here: the owner script reads input and runs actions on the
-- tick and calls Menu.draw from vise.ui.on_hud (natives are not allowed there).
--
--   local Menu = require("vanta_menu")
--   local root = Menu.new("INVENTORY", "MAIN", { build = function() return { ...rows } end })
--   local ctl = Menu.controller(root)
--   -- tick:  for _, a in Menu.read_actions(vise.input, ctl, Menu.DEFAULT_BINDINGS, dt) do
--   --            Menu.handle(ctl, a) end
--   -- on_hud: Menu.draw(vise.ui, ctl, vw, vh, { scale = 1, side = "left" })

local Menu = {}

export type Row = {
	kind: string, -- "action" | "checkbox" | "list" | "info" | "submenu"
	label: string,
	desc: string?,
	right: string?, -- text on the right (action, info, submenu)
	icon: string?, -- image path for vise.ui.draw_image, drawn left of the label
	checked: boolean?, -- checkbox
	values: { string }?, -- list
	value: number?, -- list: index into values
	on_select: ((Row, any) -> ())?, -- action (row, controller)
	on_change: ((Row, any, any) -> ())?, -- checkbox (row, checked, ctl) / list (row, index, ctl)
	submenu: any?, -- submenu: a menu, or a function returning one (built when entered)
	id: string?,
}

-- Menus ---------------------------------------------------------------------------------------

function Menu.new(title: string, subtitle: string, opts: any?): any
	local o = opts or {}
	return {
		title = title,
		subtitle = subtitle,
		items = o.items or {},
		build = o.build, -- optional: function() -> rows, called by Menu.refresh
		index = 1,
		top = 1,
		max_visible = o.max_visible or 10,
	}
end

local function row(kind: string, label: string, opts: any?): Row
	local o = opts or {}
	return {
		kind = kind,
		label = label,
		desc = o.desc,
		right = o.right,
		icon = o.icon,
		id = o.id,
	}
end

function Menu.action(label: string, on_select: (Row, any) -> (), opts: any?): Row
	local r = row("action", label, opts)
	r.on_select = on_select
	return r
end

function Menu.checkbox(label: string, checked: boolean, on_change: (Row, any, any) -> (), opts: any?): Row
	local r = row("checkbox", label, opts)
	r.checked = checked
	r.on_change = on_change
	return r
end

function Menu.list(label: string, values: { string }, value: number, on_change: (Row, any, any) -> (), opts: any?): Row
	assert(#values >= 1, "vanta_menu.list: at least one value")
	local r = row("list", label, opts)
	r.values = values
	r.value = math.clamp(value, 1, #values)
	r.on_change = on_change
	return r
end

function Menu.info(label: string, right: string?, opts: any?): Row
	local r = row("info", label, opts)
	r.right = right
	return r
end

function Menu.submenu(label: string, submenu: any, opts: any?): Row
	local r = row("submenu", label, opts)
	r.submenu = submenu
	return r
end

local function keep_visible(m: any)
	local n = #m.items
	if n == 0 then
		m.index, m.top = 1, 1
		return
	end
	m.index = math.clamp(m.index, 1, n)
	if m.index < m.top then
		m.top = m.index
	elseif m.index >= m.top + m.max_visible then
		m.top = m.index - m.max_visible + 1
	end
	m.top = math.clamp(m.top, 1, math.max(1, n - m.max_visible + 1))
end

-- Rebuilds a menu's rows (when it has `build`) and keeps the selection in range. The selection
-- follows the selected row's id when the rows move.
function Menu.refresh(m: any)
	if m.build then
		local old = m.items[m.index]
		local old_id = old and old.id
		m.items = (m.build :: any)()
		if old_id then
			for i, r in m.items do
				if r.id == old_id then
					m.index = i
					break
				end
			end
		end
	end
	keep_visible(m)
end

-- Controller: the stack of open menus ---------------------------------------------------------

function Menu.controller(root: any): any
	return {
		root = root,
		stack = { root },
		open = false,
		hold = { up = 0, down = 0, left = 0, right = 0 }, -- seconds each direction is held
	}
end

function Menu.current(ctl: any): any
	return ctl.stack[#ctl.stack]
end

function Menu.push(ctl: any, m: any)
	m.index, m.top = 1, 1
	table.insert(ctl.stack, m)
	Menu.refresh(m)
end

-- Goes back n menus (default 1); never below the root.
function Menu.pop(ctl: any, n: number?)
	for _ = 1, n or 1 do
		if #ctl.stack > 1 then
			table.remove(ctl.stack)
		end
	end
	Menu.refresh(Menu.current(ctl))
end

function Menu.set_open(ctl: any, open: boolean)
	ctl.open = open
	if open then
		ctl.stack = { ctl.root }
		Menu.refresh(ctl.root)
	end
end

-- Applies one action: "toggle", "up", "down", "left", "right", "select", "back". Returns what
-- happened ("opened", "closed", "moved", "changed", "selected", "entered", "back") or nil.
function Menu.handle(ctl: any, action: string): string?
	if action == "toggle" then
		Menu.set_open(ctl, not ctl.open)
		return if ctl.open then "opened" else "closed"
	end
	if not ctl.open then
		return nil
	end
	local m = Menu.current(ctl)
	if action == "back" then
		if #ctl.stack > 1 then
			Menu.pop(ctl)
			return "back"
		end
		ctl.open = false
		return "closed"
	end
	local n = #m.items
	if n == 0 then
		return nil
	end
	if action == "up" or action == "down" then
		m.index = (m.index - 1 + (if action == "up" then -1 else 1)) % n + 1 -- wraps
		keep_visible(m)
		return "moved"
	end
	local r: Row = m.items[m.index]
	if action == "left" or action == "right" then
		if r.kind ~= "list" then
			return nil
		end
		local values = r.values :: { string }
		r.value = ((r.value :: number) - 1 + (if action == "left" then -1 else 1)) % #values + 1
		if r.on_change then
			r.on_change(r, r.value, ctl)
		end
		Menu.refresh(Menu.current(ctl))
		return "changed"
	end
	if action == "select" then
		if r.kind == "action" then
			if r.on_select then
				r.on_select(r, ctl)
			end
			if ctl.open then
				Menu.refresh(Menu.current(ctl))
			end
			return "selected"
		elseif r.kind == "checkbox" then
			r.checked = not r.checked
			if r.on_change then
				r.on_change(r, r.checked, ctl)
			end
			Menu.refresh(Menu.current(ctl))
			return "changed"
		elseif r.kind == "submenu" then
			local sub = r.submenu
			if type(sub) == "function" then
				sub = (sub :: any)()
			end
			if sub == nil then
				return nil
			end
			Menu.push(ctl, sub)
			return "entered"
		end
	end
	return nil
end

-- Input -----------------------------------------------------------------------------------------

-- keys: vise.input names; *_pad: XInput buttons; toggle_pad = { hold, press }. Keys reach the
-- game too (vise.input cannot swallow them).
Menu.DEFAULT_BINDINGS = {
	toggle = { "F6" },
	toggle_pad = { "RB", "DPAD_UP" },
	up = { "UP" },
	down = { "DOWN" },
	left = { "LEFT" },
	right = { "RIGHT" },
	select = { "ENTER" },
	back = { "BACKSPACE" },
	up_pad = { "DPAD_UP" },
	down_pad = { "DPAD_DOWN" },
	left_pad = { "DPAD_LEFT" },
	right_pad = { "DPAD_RIGHT" },
	select_pad = { "A" },
	back_pad = { "B" },
}

Menu.REPEAT_DELAY = 0.4 -- seconds a direction is held before it repeats
Menu.REPEAT_EVERY = 0.08

local ORDER = { "up", "down", "left", "right", "select", "back" }
local REPEATS = { up = true, down = true, left = true, right = true }

-- Actions for this tick, in a fixed order. `input` is vise.input (or a stand-in): just_pressed,
-- is_down, and optionally pad_just_pressed / pad_is_down. Closed, only the toggle is read. A
-- held direction repeats after REPEAT_DELAY.
function Menu.read_actions(input: any, ctl: any, b: any, dt: number): { string }
	local out: { string } = {}
	local pad_just: any = input.pad_just_pressed
	local pad_down: any = input.pad_is_down
	local function any_of(list: { string }?, f: any): boolean
		if f == nil then
			return false
		end
		for _, k in list or {} do
			if (f :: any)(k) then
				return true
			end
		end
		return false
	end
	local tp = b.toggle_pad
	local pad_toggle = tp ~= nil and #tp == 2 and pad_down ~= nil and pad_just ~= nil
		and (pad_down :: any)(tp[1]) and (pad_just :: any)(tp[2])
	if any_of(b.toggle, input.just_pressed) or pad_toggle then
		table.insert(out, "toggle")
		for k in ctl.hold do
			ctl.hold[k] = -math.huge -- a button still held from the toggle does not repeat
		end
		return out -- a toggle tick does nothing else (its pad button is also d-pad up)
	end
	if not ctl.open then
		return out
	end
	local step = if type(dt) == "number" and dt == dt then math.clamp(dt, 0, 1) else 0
	for _, action in ORDER do
		local pressed = any_of(b[action], input.just_pressed) or any_of(b[action .. "_pad"], pad_just)
		if pressed then
			table.insert(out, action)
			if REPEATS[action] then
				ctl.hold[action] = 0
			end
		elseif REPEATS[action] then
			local down = any_of(b[action], input.is_down) or any_of(b[action .. "_pad"], pad_down)
			if down then
				ctl.hold[action] += step
				if ctl.hold[action] >= Menu.REPEAT_DELAY then
					ctl.hold[action] -= Menu.REPEAT_EVERY
					table.insert(out, action)
				end
			else
				ctl.hold[action] = 0
			end
		end
	end
	return out
end

-- Game actions the owner script may disable each tick while the menu is open, with
-- PAD::DISABLE_CONTROL_ACTION "i32,u32,b->" (0, hash, false). The hashes and the call are those
-- of VISE's scripts/lib/ui_kit_game.luau (v0.4.0, MIT, Copyright (c) 2026 letilav0), without its
-- two "move" actions and "sprint", so the player can still walk. Which game action each menu key
-- triggers in GTA VI is not recorded yet (no ledger row): the in-game script checks it.
Menu.BLOCK_ACTIONS = {
	0x4CF871D0, -- phone
	0x0F39B3D4, -- radar mode
	0x972F8D1E, -- character wheel
	0xE8342FF2, -- multiplayer info
	0x580C4473, -- HUD special
	0xF1301666, -- vehicle headlight
	0xAC4BD4F1, -- wheel menu
	0xD9D0E1C0, -- jump
	0xCEFD9220, -- enter
	0x07CE1E61, -- attack
	0xF84FA74F, -- aim
	0xB2F377E8, -- melee
	0xE30CD707, -- reload
	0xDE794E3E, -- cover
	0xDB096B85, -- duck
	0x06052D11, -- dive
	0x7DCA9C75, -- talk
	0xB73BCA77, -- context
	0xF19BE385, -- context secondary
	0x9469BE68, -- draw weapon
	0xCEE12B50, -- special ability
	0xD0842EDF, -- next weapon
	0xF78D7337, -- previous weapon
	0x7F8D09B8, -- next camera
	0x9959A6F0, -- look behind
	0xF8982F00, -- lock-on
	0xF63A17F9, -- lock-on options
	0x26A18F47,
	0x09A92B8B,
	0xF6BB7378, -- interact
	0x424BD2D2,
	0xFEFAB9B4, -- vehicle exit
	0x63A0D258, -- horn
	0x65D24C98, -- handbrake
	0x22E0F7E7, -- radio
	0x9785CE13,
	0x889A626F, -- vehicle weapon
}

-- Calls `call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, hash, false)` for each action;
-- `call` returns pcall-style (ok, err). Like ui_kit_game, a refused hash does not stop the others.
-- Returns how many calls worked and the first error (nil when all worked).
function Menu.block_controls(call: any, actions: { number }?): (number, any)
	local done, first_err = 0, nil
	for _, hash in actions or Menu.BLOCK_ACTIONS do
		local ok, err = call("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, hash, false)
		if ok then
			done += 1
		elseif first_err == nil then
			first_err = err
		end
	end
	return done, first_err
end

-- Layout ----------------------------------------------------------------------------------------

export type Rect = { x: number, y: number, w: number, h: number }

-- Rectangles for a menu with `rows` visible rows on a vw x vh screen. opts.scale (default 1)
-- multiplies the size, which follows the screen height (1080 p = 1); opts.side "left" (default)
-- or "right". desc_lines: lines of the description box (0 = no box).
function Menu.layout(vw: number, vh: number, rows: number, desc_lines: number, opts: any?): any
	local o = opts or {}
	local s = math.max(0.5, (vh / 1080) * (o.scale or 1))
	local w = math.floor(432 * s)
	local margin = math.floor(24 * s)
	local x = if o.side == "right" then vw - w - margin else margin
	local y = margin
	local banner_h = math.floor(96 * s)
	local sub_h = math.floor(34 * s)
	local row_h = math.floor(34 * s)
	local line_h = math.floor(22 * s)
	local out: any = {
		scale = s,
		pad = math.floor(10 * s),
		banner = { x = x, y = y, w = w, h = banner_h },
		subtitle = { x = x, y = y + banner_h, w = w, h = sub_h },
		rows = {},
		row_h = row_h,
		line_h = line_h,
	}
	local ry = y + banner_h + sub_h
	for i = 1, rows do
		out.rows[i] = { x = x, y = ry + (i - 1) * row_h, w = w, h = row_h }
	end
	local bottom = ry + rows * row_h
	if desc_lines > 0 then
		out.desc = { x = x, y = bottom + math.floor(4 * s), w = w, h = desc_lines * line_h + math.floor(12 * s) }
	end
	return out
end

-- Drawing ---------------------------------------------------------------------------------------

local C = {
	banner = { 0.36, 0.16, 0.62, 0.95 },
	title = { 1, 1, 1, 1 },
	subtitle_bg = { 0, 0, 0, 0.92 },
	subtitle = { 0.85, 0.75, 1, 1 },
	row_bg = { 0, 0, 0, 0.62 },
	row_text = { 0.96, 0.96, 0.96, 1 },
	info_text = { 0.7, 0.72, 0.76, 1 },
	sel_bg = { 0.96, 0.96, 0.96, 0.98 },
	sel_text = { 0.05, 0.05, 0.07, 1 },
	desc_bg = { 0, 0, 0, 0.78 },
	desc_edge = { 0.36, 0.16, 0.62, 1 },
	desc_text = { 0.92, 0.92, 0.94, 1 },
}

local function rect(ui: any, r: Rect, c: { number })
	ui.draw_rect(r.x, r.y, r.w, r.h, c[1], c[2], c[3], c[4])
end

local function text(ui: any, x: number, y: number, s: string, c: { number })
	ui.draw_text(x, y, s, c[1], c[2], c[3], c[4])
end

local function measure(ui: any, s: string): (number, number)
	if ui.measure_text then
		local w, h = (ui.measure_text :: any)(s)
		if type(w) == "number" and type(h) == "number" and w >= 0 and h > 0 then
			return w, h
		end
	end
	return #s * 7, 14 -- rough fallback
end

-- Splits `s` into lines no wider than `width` (at most `max_lines`; the last is cut with "...").
function Menu.wrap(ui: any, s: string, width: number, max_lines: number): { string }
	local lines: { string } = {}
	local line = ""
	for word in string.gmatch(s, "%S+") do
		local try = if line == "" then word else line .. " " .. word
		if line ~= "" and measure(ui, try) > width then
			table.insert(lines, line)
			line = word
		else
			line = try
		end
	end
	if line ~= "" then
		table.insert(lines, line)
	end
	if #lines > max_lines then
		local cut = table.move(lines, 1, max_lines, 1, {})
		cut[max_lines] ..= " ..."
		return cut
	end
	return lines
end

local function right_text(ui: any, r: Rect, pad: number, s: string, c: { number }, ty: number): number
	local w = measure(ui, s)
	text(ui, r.x + r.w - pad - w, ty, s, c)
	return w
end

-- Draws the current menu of `ctl` (nothing when closed). opts: scale, side, banner_image (a
-- path for draw_image; the solid banner and the title are drawn when it is nil or fails).
function Menu.draw(ui: any, ctl: any, vw: number, vh: number, opts: any?)
	if not ctl.open then
		return
	end
	local o = opts or {}
	local m = Menu.current(ctl)
	local n = #m.items
	local visible = math.min(n, m.max_visible)
	local sel: Row? = m.items[m.index]
	local probe = Menu.layout(vw, vh, math.max(visible, 1), 0, o)
	local desc_lines = if sel and sel.desc and sel.desc ~= ""
		then Menu.wrap(ui, sel.desc, probe.banner.w - 2 * probe.pad, 3)
		else {}
	local L = Menu.layout(vw, vh, math.max(visible, 1), #desc_lines, o)
	local pad = L.pad
	-- banner
	local drawn = false
	if o.banner_image and ui.draw_image then
		local b = L.banner
		drawn = (ui.draw_image :: any)(o.banner_image, b.x, b.y, b.w, b.h, 1, 1, 1, 1) == true
	end
	if not drawn then
		rect(ui, L.banner, C.banner)
	end
	if not drawn or o.banner_title ~= false then
		local tw, th = measure(ui, m.title)
		text(ui, L.banner.x + math.floor((L.banner.w - tw) / 2), L.banner.y + math.floor((L.banner.h - th) / 2), m.title, C.title)
	end
	-- subtitle bar with the counter
	rect(ui, L.subtitle, C.subtitle_bg)
	local _, sh = measure(ui, "X")
	local sy = L.subtitle.y + math.floor((L.subtitle.h - sh) / 2)
	text(ui, L.subtitle.x + pad, sy, string.upper(m.subtitle), C.subtitle)
	if n > 0 then
		right_text(ui, L.subtitle, pad, string.format("%d / %d", m.index, n), C.subtitle, sy)
	end
	-- rows
	if n == 0 then
		rect(ui, L.rows[1], C.row_bg)
		text(ui, L.rows[1].x + pad, L.rows[1].y + math.floor((L.row_h - sh) / 2), "(empty)", C.info_text)
	end
	for i = 1, visible do
		local idx = m.top + i - 1
		local r: Row = m.items[idx]
		local box = L.rows[i]
		local selected = idx == m.index
		rect(ui, box, if selected then C.sel_bg else C.row_bg)
		local fg = if selected then C.sel_text elseif r.kind == "info" then C.info_text else C.row_text
		local ty = box.y + math.floor((L.row_h - sh) / 2)
		local lx = box.x + pad
		if r.icon and ui.draw_image then
			local size = L.row_h - math.floor(6 * L.scale)
			if (ui.draw_image :: any)(r.icon, lx, box.y + math.floor((L.row_h - size) / 2), size, size, 1, 1, 1, 1) == true then
				lx += size + math.floor(6 * L.scale)
			end
		end
		text(ui, lx, ty, r.label, fg)
		if r.kind == "checkbox" then
			local size = math.floor(L.row_h * 0.5)
			local cb = { x = box.x + box.w - pad - size, y = box.y + math.floor((L.row_h - size) / 2), w = size, h = size }
			if ui.draw_rect_outline then
				(ui.draw_rect_outline :: any)(cb.x, cb.y, cb.w, cb.h, fg[1], fg[2], fg[3], fg[4], 0, math.max(1, math.floor(2 * L.scale)))
			end
			if r.checked then
				local inset = math.max(2, math.floor(size * 0.22))
				rect(ui, { x = cb.x + inset, y = cb.y + inset, w = size - 2 * inset, h = size - 2 * inset }, fg)
			end
		elseif r.kind == "list" then
			local v = (r.values :: { string })[r.value :: number]
			right_text(ui, box, pad, if selected then "< " .. v .. " >" else v, fg, ty)
		elseif r.kind == "submenu" then
			right_text(ui, box, pad, if r.right then r.right .. "  >" else ">", fg, ty)
		elseif r.right then
			right_text(ui, box, pad, r.right, fg, ty)
		end
	end
	-- description box
	if L.desc then
		rect(ui, L.desc, C.desc_bg)
		rect(ui, { x = L.desc.x, y = L.desc.y, w = L.desc.w, h = math.max(2, math.floor(3 * L.scale)) }, C.desc_edge)
		for i, line in desc_lines do
			text(ui, L.desc.x + pad, L.desc.y + math.floor(8 * L.scale) + (i - 1) * L.line_h, line, C.desc_text)
		end
	end
end

-- A short notice centred near the top of the screen.
function Menu.draw_toast(ui: any, vw: number, vh: number, s: string)
	local w, h = measure(ui, s)
	local sc = math.max(0.5, vh / 1080)
	local padx, pady = math.floor(16 * sc), math.floor(8 * sc)
	local x, y = math.floor((vw - w) / 2), math.floor(48 * sc)
	ui.draw_rect(x - padx, y - pady, w + 2 * padx, h + 2 * pady, 0, 0, 0, 0.8)
	ui.draw_text(x, y, s, 0.96, 0.96, 0.96, 1)
end

return Menu
