-- Offline stand-in for the VISE 0.4.0 `ui_kit` library (scripts/lib/ui_kit.luau), only the
-- part Vanta mods use: UI.menu / action / info / header rows, menu:set_rows, on_open,
-- UI.register, UI.open_with, UI.notify, UI.tick. Row tables have the same fields as the real
-- kit (kind, label, text, on_select, plus the opts). It draws nothing; it records what a test
-- needs to check. UI._reset() clears it between tests (the real kit is one copy per script).

local UI = {}

local state = { registered = {}, bindings = {}, notices = {}, ticks = 0, menus = {} }
UI._state = state

function UI._reset()
	state.registered, state.bindings, state.notices, state.ticks, state.menus = {}, {}, {}, 0, {}
end

local function row(kind: string, label: string, opts: { [string]: any }?): { [string]: any }
	assert(type(label) == "string", "ui_kit: a row label must be a string")
	local r = table.clone(opts or {})
	r.kind, r.label = kind, label
	return r
end

function UI.header(label: string)
	return row("header", label)
end

function UI.info(label: string, text: string?, opts: { [string]: any }?)
	local r = row("info", label, opts)
	r.text = text
	return r
end

function UI.action(label: string, fn: any, opts: { [string]: any }?)
	local r = row("action", label, opts)
	r.on_select = fn
	return r
end

local Menu = {}
Menu.__index = Menu

function UI.menu(title: string, rows: { any }?, opts: { [string]: any }?)
	local m = setmetatable({ title = title, rows = {}, opts = opts or {}, is_open = false, kit = UI }, Menu)
	m.on_open = m.opts.on_open
	m:set_rows(rows or {})
	table.insert(state.menus, m)
	return m
end

function Menu.set_rows(self, rows: { any })
	self.rows = {}
	for _, r in ipairs(rows) do
		assert(type(r) == "table" and type(r.kind) == "string", "ui_kit: rows must come from UI.action/info/header")
		table.insert(self.rows, r)
	end
end

function Menu.open(self)
	self.is_open = true
	if self.on_open then
		self.on_open(self)
	end
end

function Menu.close(self)
	self.is_open = false
end

-- Test driver: picks the row whose label starts with `prefix`, as Enter / A would.
function Menu._pick(self, prefix: string)
	for _, r in self.rows do
		if r.kind == "action" and string.sub(r.label, 1, #prefix) == prefix then
			if r.on_select then
				r.on_select(self, r)
			end
			return r
		end
	end
	error("ui_kit stub: no action row starting with " .. prefix)
end

-- Test driver: the sprites the rows would cost (one per visible character), as the kit counts.
function Menu._sprites(self): number
	local n = #self.title
	for _, r in self.rows do
		n += #string.gsub(r.label, "%s", "") + #string.gsub(tostring(r.text or ""), "%s", "")
	end
	return n
end

function UI.is_open(target: any): boolean
	return type(target) == "table" and target.is_open == true
end

function UI.register(name: string, target: any, opts: { [string]: any }?)
	state.registered[name] = { target = target, desc = opts and opts.desc }
end

function UI.open_with(target: any, opts: { [string]: any })
	table.insert(state.bindings, { target = target, key = opts.key, pad = opts.pad })
end

function UI.notify(text: string, opts: { [string]: any }?): (boolean, string?)
	assert(type(text) == "string", "ui_kit: notify text must be a string")
	table.insert(state.notices, text)
	return true, nil
end

function UI.tick(_dt: number?)
	state.ticks += 1
end

return UI
