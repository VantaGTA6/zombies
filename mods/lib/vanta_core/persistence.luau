--!strict
-- vanta_core/persistence: versioned, compact inventory records behind a store interface.
-- Pure Luau, no natives (D-003).
--
--   local persistence = require("vanta_core/persistence")
--   local store = persistence.vise_store(vise.storage)      -- in game
--   local store = persistence.memory_store()                -- in tests
--   persistence.save_inventory(store, "player", inv)
--   local ok, code_or_report, detail = persistence.load_inventory(store, "player", inv)
--
-- Record format, schema version 1 (one string per inventory):
--   "vc1|" .. "<slot>=<item>*<count>" joined by ","     e.g. "vc1|1=water_bottle*3,4=bandage*1"
-- Only contents are stored; limits (slots, max_weight) come from the code that builds the
-- inventory, so a config change never needs a data migration. A string keeps a whole inventory
-- in one VISE storage value: VISE 0.4.0 caps a value at 512 nodes and 16 KiB per string and a
-- script's store at 64 KiB (max_storage_bytes) and 256 keys, so a table per stack would hit the
-- node cap long before the byte cap.
--
-- A store is any table with:
--   store:read(key)          -> value | nil (missing)  |  nil, code, detail (failure)
--   store:write(key, string) -> true                   |  false, code, detail
--   store:delete(key)        -> true                   |  false, code, detail
--
-- Failure codes: not_found, corrupt, unsupported_version, too_large, invalid_key,
-- storage_rejected, storage_error, write_failed, plus the inventory load_entries codes
-- (unknown_item, invalid_entries, over_weight).

local persistence = {}

persistence.SCHEMA_VERSION = 1
persistence.MAX_RECORD_BYTES = 16 * 1024 -- VISE 0.4.0 max_data_string_bytes
persistence.MAX_KEY_BYTES = 128 -- VISE 0.4.0 max_storage_key_bytes
persistence.DEFAULT_PREFIX = "vc:"

local ENTRY_PATTERN = "^(%d+)=([a-z0-9][a-z0-9_.%-]*)%*(%d+)$"

export type Entry = { slot: number, item: string, count: number }

-- Codec ------------------------------------------------------------------------------------

-- entries: array of { slot, item, count } (as inventory:list() returns).
-- Returns the record string, or nil, code, detail.
function persistence.encode_entries(entries: { Entry }): (string?, string?, string?)
	local parts = table.create(#entries)
	for index, e in ipairs(entries) do
		if type(e.item) ~= "string" or string.find(e.item, "[^a-z0-9_.%-]") or type(e.slot) ~= "number" or type(e.count) ~= "number" then
			return nil, "invalid_entries", "entry " .. index .. " cannot be encoded"
		end
		parts[index] = string.format("%d=%s*%d", e.slot, e.item, e.count)
	end
	local text = "vc" .. persistence.SCHEMA_VERSION .. "|" .. table.concat(parts, ",")
	if #text > persistence.MAX_RECORD_BYTES then
		return nil, "too_large", string.format("record is %d bytes, the limit is %d", #text, persistence.MAX_RECORD_BYTES)
	end
	return text, nil, nil
end

function persistence.encode_inventory(inv: any): (string?, string?, string?)
	return persistence.encode_entries(inv:list())
end

-- Parses a record. options.migrations[v] = function(text) -> text of version v + 1 upgrades
-- older records step by step. Returns entries, or nil, code, detail.
function persistence.decode(text: any, options: any): ({ Entry }?, string?, string?)
	if type(text) ~= "string" then
		return nil, "corrupt", "record is a " .. typeof(text) .. ", not a string"
	end
	if #text > persistence.MAX_RECORD_BYTES then
		return nil, "corrupt", "record is over " .. persistence.MAX_RECORD_BYTES .. " bytes"
	end
	local migrations = options and options.migrations
	local version_text = string.match(text, "^vc(%d+)|")
	if version_text == nil then
		return nil, "corrupt", "missing vc<version>| header"
	end
	local version = tonumber(version_text) :: number
	local steps = 0
	while version ~= persistence.SCHEMA_VERSION do
		local migrate = version < persistence.SCHEMA_VERSION and migrations and migrations[version]
		if type(migrate) ~= "function" then
			return nil, "unsupported_version", string.format("record version %d, this build reads %d", version, persistence.SCHEMA_VERSION)
		end
		local ok, upgraded = pcall(migrate, text)
		local next_version = ok and type(upgraded) == "string" and tonumber(string.match(upgraded, "^vc(%d+)|"))
		if next_version ~= version + 1 then
			return nil, "corrupt", string.format("migration from version %d failed", version)
		end
		text, version = upgraded, next_version
		steps += 1
		if steps > persistence.SCHEMA_VERSION then
			return nil, "corrupt", "migration loop"
		end
	end
	local header = string.match(text, "^vc%d+|") :: string
	local body = string.sub(text, #header + 1)
	local entries: { Entry } = {}
	if body == "" then
		return entries, nil, nil
	end
	for piece in string.gmatch(body .. ",", "([^,]*),") do
		local slot, item, count = string.match(piece, ENTRY_PATTERN)
		if slot == nil then
			return nil, "corrupt", "malformed entry " .. string.format("%q", string.sub(piece, 1, 80))
		end
		table.insert(entries, { slot = tonumber(slot) :: number, item = item :: string, count = tonumber(count) :: number })
	end
	return entries, nil, nil
end

-- Decodes text and loads it into inv (inventory:load_entries rules, atomic).
function persistence.decode_into(inv: any, text: any, options: any): (boolean, any, string?)
	local entries, code, detail = persistence.decode(text, options)
	if entries == nil then
		return false, code, detail
	end
	return inv:load_entries(entries, options)
end

-- Stores -----------------------------------------------------------------------------------

local function check_key(key: any): (boolean, string?, string?)
	if type(key) ~= "string" or #key == 0 or #key > persistence.MAX_KEY_BYTES or string.find(key, "\0", 1, true) then
		return false, "invalid_key", "storage key must be 1.." .. persistence.MAX_KEY_BYTES .. " bytes without NUL"
	end
	return true, nil, nil
end

-- In-memory store for tests and for state that does not need to survive a reload.
-- store.fail_writes = true makes writes fail with "write_failed" (to test error paths).
function persistence.memory_store()
	local data: { [string]: any } = {}
	local store = { fail_writes = false }
	function store.read(_, key: string): (any, string?, string?)
		local ok, code, detail = check_key(key)
		if not ok then
			return nil, code, detail
		end
		return data[key], nil, nil
	end
	function store.write(self, key: string, value: string): (boolean, string?, string?)
		local ok, code, detail = check_key(key)
		if not ok then
			return false, code, detail
		end
		if self.fail_writes then
			return false, "write_failed", "memory store set to fail writes"
		end
		data[key] = value
		return true, nil, nil
	end
	function store.delete(_, key: string): (boolean, string?, string?)
		local ok, code, detail = check_key(key)
		if not ok then
			return false, code, detail
		end
		data[key] = nil
		return true, nil, nil
	end
	-- Test helper: put any value under a key, bypassing the codec.
	function store.plant(_, key: string, value: any)
		data[key] = value
	end
	return store
end

-- Store over the VISE per-script storage (pass `vise.storage`). Keys are prefixed
-- (default "vc:") so vanta_core shares the script's file with the mod's own keys.
function persistence.vise_store(storage: any, options: any)
	if type(storage) ~= "table" or type(storage.get) ~= "function" or type(storage.set) ~= "function" or type(storage.remove) ~= "function" then
		error("persistence.vise_store: pass vise.storage", 2)
	end
	local prefix = (options and options.prefix) or persistence.DEFAULT_PREFIX
	if type(prefix) ~= "string" then
		error("persistence.vise_store: prefix must be a string", 2)
	end
	local function full_key(key: any): (string?, string?, string?)
		if type(key) ~= "string" or #key == 0 then
			return nil, "invalid_key", "key must be a non-empty string"
		end
		local full = prefix .. key
		local ok, code, detail = check_key(full)
		if not ok then
			return nil, code, detail
		end
		return full, nil, nil
	end
	local store = {}
	function store.read(_, key: string): (any, string?, string?)
		local full, code, detail = full_key(key)
		if full == nil then
			return nil, code, detail
		end
		local called, value = pcall(storage.get, full)
		if not called then
			return nil, "storage_error", tostring(value)
		end
		return value, nil, nil
	end
	function store.write(_, key: string, value: string): (boolean, string?, string?)
		local full, code, detail = full_key(key)
		if full == nil then
			return false, code, detail
		end
		local called, result = pcall(storage.set, full, value)
		if not called then
			return false, "storage_error", tostring(result)
		end
		if result ~= true then
			return false, "storage_rejected", "vise.storage refused the write (store frozen during a reload, over max_storage_bytes, or over 256 keys)"
		end
		return true, nil, nil
	end
	function store.delete(_, key: string): (boolean, string?, string?)
		local full, code, detail = full_key(key)
		if full == nil then
			return false, code, detail
		end
		local called, result = pcall(storage.remove, full)
		if not called then
			return false, "storage_error", tostring(result)
		end
		return true, nil, nil
	end
	return store
end

-- High level -------------------------------------------------------------------------------

-- Saves inv under key. Returns true; or false, code, detail (store unchanged on failure).
function persistence.save_inventory(store: any, key: string, inv: any): (boolean, string?, string?)
	local text, code, detail = persistence.encode_inventory(inv)
	if text == nil then
		return false, code, detail
	end
	return store:write(key, text)
end

-- Loads key into inv, all or nothing. A missing key returns false, "not_found" and leaves inv
-- as it is (a new player, an unopened container). options: { drop_unknown, migrations }.
-- Returns true, report { loaded, dropped }; or false, code, detail.
function persistence.load_inventory(store: any, key: string, inv: any, options: any): (boolean, any, string?)
	local value, code, detail = store:read(key)
	if code ~= nil then
		return false, code, detail
	end
	if value == nil then
		return false, "not_found", "nothing stored under " .. tostring(key)
	end
	return persistence.decode_into(inv, value, options)
end

return table.freeze(persistence)
