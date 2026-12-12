--!strict
-- vanta_core/items: data-driven item registry. Pure Luau, no natives (D-003).
--
--   local items = require("vanta_core/items")
--   local reg = items.new()
--   local ok, code, detail = reg:define({
--       id = "water_bottle", name = "Water bottle", weight = 0.5, max_stack = 5,
--       tags = { "drink", "consumable" },
--   })
--
-- A definition is validated before it is stored; an invalid one is refused with a reason and
-- the registry does not change. Stored definitions are frozen: read them, never edit them.
-- `weight` is a plain number whose unit the content chooses (one unit for every item).

local items = {}

items.MAX_ID_BYTES = 48
items.MAX_NAME_BYTES = 64
items.MAX_TAGS = 16
items.MAX_STACK_LIMIT = 9999
items.MAX_PROPS = 32

-- Ids and tags are lowercase ASCII so they serialize compactly and safely.
local ID_PATTERN = "^[a-z0-9][a-z0-9_.%-]*$"
local KNOWN_FIELDS = { id = true, name = true, weight = true, max_stack = true, tags = true, props = true }

export type ItemDef = {
	id: string,
	name: string,
	weight: number,
	max_stack: number,
	tags: { string },
	tag_set: { [string]: boolean },
	props: { [string]: string | number | boolean },
}

local function is_finite(n: any): boolean
	return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
end

function items.valid_id(id: any): boolean
	return type(id) == "string" and #id >= 1 and #id <= items.MAX_ID_BYTES and string.match(id, ID_PATTERN) ~= nil
end

-- Returns a frozen ItemDef, or nil, code, detail.
function items.validate(def: any): (ItemDef?, string?, string?)
	if type(def) ~= "table" then
		return nil, "invalid_definition", "definition must be a table"
	end
	for key in def do
		if type(key) ~= "string" or not KNOWN_FIELDS[key] then
			return nil, "invalid_definition", "unknown field " .. tostring(key)
		end
	end
	if not items.valid_id(def.id) then
		return nil, "invalid_id", "id must be 1.." .. items.MAX_ID_BYTES .. " chars of [a-z0-9_.-], starting with [a-z0-9]"
	end
	local id = def.id
	if type(def.name) ~= "string" or #def.name == 0 or #def.name > items.MAX_NAME_BYTES then
		return nil, "invalid_name", id .. ": name must be a string of 1.." .. items.MAX_NAME_BYTES .. " bytes"
	end
	if not is_finite(def.weight) or def.weight < 0 then
		return nil, "invalid_weight", id .. ": weight must be a finite number >= 0"
	end
	local max_stack = def.max_stack
	if type(max_stack) ~= "number" or max_stack ~= math.floor(max_stack) or max_stack < 1 or max_stack > items.MAX_STACK_LIMIT then
		return nil, "invalid_max_stack", id .. ": max_stack must be an integer 1.." .. items.MAX_STACK_LIMIT
	end

	local tags: { string } = {}
	local tag_set: { [string]: boolean } = {}
	if def.tags ~= nil then
		if type(def.tags) ~= "table" then
			return nil, "invalid_tags", id .. ": tags must be an array of strings"
		end
		local count = 0
		for _ in def.tags do
			count += 1
		end
		if count ~= #def.tags or count > items.MAX_TAGS then
			return nil, "invalid_tags", id .. ": tags must be an array of at most " .. items.MAX_TAGS .. " strings"
		end
		for _, raw_tag in ipairs(def.tags) do
			if not items.valid_id(raw_tag) then
				return nil, "invalid_tags", id .. ": tag " .. tostring(raw_tag) .. " must use [a-z0-9_.-]"
			end
			local tag = raw_tag :: string
			if tag_set[tag] then
				return nil, "invalid_tags", id .. ": duplicate tag " .. tag
			end
			tag_set[tag] = true
			table.insert(tags, tag)
		end
	end

	local props: { [string]: string | number | boolean } = {}
	if def.props ~= nil then
		if type(def.props) ~= "table" then
			return nil, "invalid_props", id .. ": props must be a table"
		end
		local count = 0
		for key, value in def.props do
			count += 1
			if type(key) ~= "string" or #key == 0 or #key > items.MAX_ID_BYTES then
				return nil, "invalid_props", id .. ": prop keys must be non-empty strings"
			end
			local kind = type(value)
			if not (kind == "string" or kind == "boolean" or (kind == "number" and is_finite(value))) then
				return nil, "invalid_props", id .. ": prop " .. key .. " must be a string, boolean or finite number"
			end
			props[key] = value
		end
		if count > items.MAX_PROPS then
			return nil, "invalid_props", id .. ": at most " .. items.MAX_PROPS .. " props"
		end
	end

	local item: ItemDef = {
		id = id,
		name = def.name,
		weight = def.weight,
		max_stack = max_stack,
		tags = table.freeze(tags),
		tag_set = table.freeze(tag_set),
		props = table.freeze(props),
	}
	return table.freeze(item) :: ItemDef?, nil, nil
end

local Registry = {}
Registry.__index = Registry

export type Registry = typeof(setmetatable({} :: { _defs: { [string]: ItemDef }, _count: number }, Registry))

function items.new(): Registry
	return setmetatable({ _defs = {}, _count = 0 }, Registry)
end

-- Adds one definition. Returns true, def; or false, code, detail (registry unchanged).
function Registry.define(self: Registry, def: any): (boolean, any, string?)
	local item, code, detail = items.validate(def)
	if item == nil then
		return false, code, detail
	end
	if self._defs[item.id] ~= nil then
		return false, "duplicate_id", item.id .. " is already defined"
	end
	self._defs[item.id] = item
	self._count += 1
	return true, item, nil
end

-- Adds a list of definitions, all or nothing. On failure the detail names the bad entry.
function Registry.define_many(self: Registry, defs: any): (boolean, any, string?)
	if type(defs) ~= "table" then
		return false, "invalid_definition", "define_many expects an array of definitions"
	end
	local staged: { ItemDef } = {}
	local seen: { [string]: boolean } = {}
	for index, def in ipairs(defs) do
		local item, code, detail = items.validate(def)
		if item == nil then
			return false, code, "entry " .. index .. ": " .. tostring(detail)
		end
		if self._defs[item.id] ~= nil or seen[item.id] then
			return false, "duplicate_id", "entry " .. index .. ": " .. item.id .. " is already defined"
		end
		seen[item.id] = true
		table.insert(staged, item)
	end
	for _, item in staged do
		self._defs[item.id] = item
		self._count += 1
	end
	return true, #staged, nil
end

function Registry.get(self: Registry, id: string): ItemDef?
	return self._defs[id]
end

function Registry.has(self: Registry, id: string): boolean
	return self._defs[id] ~= nil
end

function Registry.has_tag(self: Registry, id: string, tag: string): boolean
	local item = self._defs[id]
	return item ~= nil and item.tag_set[tag] == true
end

function Registry.count(self: Registry): number
	return self._count
end

-- Sorted ids, optionally only those carrying `tag`.
function Registry.ids(self: Registry, tag: string?): { string }
	local out = {}
	for id, item in self._defs do
		if tag == nil or item.tag_set[tag] then
			table.insert(out, id)
		end
	end
	table.sort(out)
	return out
end

return table.freeze(items)
