-- Stand-in for VISE 0.4.0 scripts/lib/menu_bridge.luau (MIT, not copied here): the API the
-- mods use, over the mock's vise.menu (sync / poll_cmd). Same id and label rules as the real
-- module (ids: [A-Za-z0-9_.-], up to 64; labels: no control characters, up to 80 bytes), and the
-- same seq de-duplication. Test drivers: vise._menu_click(menu_id, item_id) in the mock,
-- MenuBridge._last (the newest bridge), MenuBridge._reset().
local MenuBridge = {}

local function clean_id(raw: string): string
	return string.sub((string.gsub(raw, "[^%w_%.%-]", "")), 1, 64)
end

local function clean_text(raw: string, cap: number): string
	local s = string.gsub(raw, "%c", "")
	s = string.gsub(s, "^%s+", "")
	s = string.gsub(s, "%s+$", "")
	return string.sub(s, 1, cap)
end

local Page = {}
Page.__index = Page

local function add(self, kind: string, id: string, label: string, description: string?, value: boolean, fn: any)
	local cid, clabel = clean_id(id), clean_text(label, 80)
	if cid == "" or clabel == "" then
		error("menu_bridge: " .. kind .. " requires non-empty id and label")
	end
	local item = { id = cid, label = clabel, description = clean_text(description or "", 240), kind = kind, value = value, fn = fn }
	table.insert(self._items, item)
	self._by_id[cid] = item
	self._bridge._dirty = true
	return self
end

function Page:add_action(id: string, label: string, description: string?, callback: (() -> ())?)
	return add(self, "action", id, label, description, false, callback)
end

function Page:add_toggle(id: string, label: string, description: string?, initial: boolean?, callback: ((boolean) -> ())?)
	return add(self, "toggle", id, label, description, initial == true, callback)
end

function Page:set_label(id: string, label: string): boolean
	local item, clabel = self._by_id[clean_id(id)], clean_text(label, 80)
	if item == nil or clabel == "" then
		return false
	end
	if item.label ~= clabel then
		item.label = clabel
		self._bridge._dirty = true
	end
	return true
end

-- Test helper: the labels in order.
function Page:_labels(): { string }
	local out = {}
	for _, item in self._items do
		table.insert(out, item.label)
	end
	return out
end

local Bridge = {}
Bridge.__index = Bridge

function Bridge:add_menu(id: string, title: string, description: string?)
	local page = setmetatable({ id = clean_id(id), title = clean_text(title, 80), description = description,
		_items = {}, _by_id = {}, _bridge = self }, Page)
	table.insert(self._menus, page)
	self._by_id[page.id] = page
	self._dirty = true
	return page
end

function Bridge:is_dirty(): boolean
	return self._dirty == true
end

function Bridge:to_json(): string
	local menus = {}
	for _, page in self._menus do
		local items = {}
		for _, item in page._items do
			table.insert(items, string.format('{"id":"%s","label":"%s","type":"%s"}', item.id, item.label, item.kind))
		end
		table.insert(menus, string.format('{"id":"%s","title":"%s","items":[%s]}', page.id, page.title, table.concat(items, ",")))
	end
	return '{"menus":[' .. table.concat(menus, ",") .. "]}"
end

function Bridge:sync(force: boolean?): boolean
	if not force and not self._dirty then
		return true
	end
	if not vise or not vise.menu or not vise.menu.sync then
		return false
	end
	local ok = vise.menu.sync(self:to_json())
	if ok then
		self._dirty = false
	end
	return ok == true
end

function Bridge:poll(): any
	if not vise or not vise.menu or not vise.menu.poll_cmd then
		return nil
	end
	local got = vise.menu.poll_cmd()
	if type(got) ~= "string" or #got == 0 then
		return nil
	end
	local raw: string = got
	local seq = tonumber(string.match(raw, '"seq":(%d+)'))
	local menu_id = string.match(raw, '"menu_id":"([^"]*)"')
	local item_id = string.match(raw, '"item_id":"([^"]*)"')
	local kind = string.match(raw, '"type":"([^"]*)"')
	if seq == nil or menu_id == nil or item_id == nil or kind == nil or seq <= self._last_seq then
		return nil
	end
	self._last_seq = seq
	local page = self._by_id[menu_id]
	local item = page and page._by_id[item_id]
	if item and kind == "action" and item.kind == "action" and item.fn then
		pcall(item.fn)
	end
	return { seq = seq, menu_id = menu_id, item_id = item_id, type = kind }
end

function MenuBridge.new()
	local b = setmetatable({ _menus = {}, _by_id = {}, _dirty = true, _last_seq = 0 }, Bridge)
	MenuBridge._last = b
	return b
end

function MenuBridge._reset()
	MenuBridge._last = nil
end

return MenuBridge
