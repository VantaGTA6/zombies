-- Offline mock of the parts of the VISE 0.4.0 `vise` global the offline tests need:
-- vise.log and vise.storage. Nothing else exists here on purpose: code under test that
-- reaches for another vise API fails loudly instead of passing by accident.
--
-- vise.storage follows plugins/luau/src/plugin.cpp (Script::storage_*) and storage.cpp
-- (ScriptStorage) of VISE v0.4.0:
--   * keys are strings of 1..128 bytes without NUL, otherwise an argument error is raised;
--   * values are nil/boolean/finite number/string (<= 16 KiB)/table; tables are arrays
--     (contiguous 1..N) or string-keyed objects, never mixed; at most 512 nodes and depth 8;
--     an invalid value raises an argument error;
--   * set(key, nil) removes the key; at most 256 keys;
--   * the whole store serializes to compact JSON of at most max_storage_bytes (64 KiB by
--     default); a write that would exceed it returns false and changes nothing;
--   * get returns a fresh copy (values are marshaled, never shared).
-- The JSON size is an estimate (number formatting may differ by a few bytes from the C++
-- serializer); tests near the limit should leave a margin.

local MAX_KEY_BYTES = 128
local MAX_KEYS = 256
local MAX_DEPTH = 8
local MAX_NODES = 512
local MAX_STRING_BYTES = 16 * 1024
local DEFAULT_MAX_STORAGE_BYTES = 64 * 1024

local mock = {}

local function check_key(key: any)
	if type(key) ~= "string" then
		error("invalid argument #1 (string expected, got " .. typeof(key) .. ")", 3)
	end
	if #key == 0 or #key > MAX_KEY_BYTES or string.find(key, "\0", 1, true) then
		error("invalid argument #1 (storage key must be 1..128 bytes without NUL)", 3)
	end
end

-- Converts a Luau value to a detached copy, applying VISE's data rules.
local function to_data(value: any, depth: number, counter: { n: number }): (any, string?)
	if depth > MAX_DEPTH then
		return nil, "table nesting depth limit exceeded"
	end
	counter.n += 1
	if counter.n > MAX_NODES then
		return nil, "value exceeds node limit"
	end
	local kind = type(value)
	if kind == "nil" or kind == "boolean" then
		return value
	elseif kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			return nil, "numbers must be finite"
		end
		return value
	elseif kind == "string" then
		if #value > MAX_STRING_BYTES then
			return nil, "string exceeds size limit"
		end
		return value
	elseif kind == "table" then
		local saw_string, saw_int, int_count, max_int = false, false, 0, 0
		for k in value do
			if type(k) == "string" then
				saw_string = true
			elseif type(k) == "number" and k == math.floor(k) and k >= 1 and k <= MAX_NODES then
				saw_int = true
				int_count += 1
				max_int = math.max(max_int, k)
			else
				return nil, "table keys must be strings or 1..N array indices"
			end
			if saw_string and saw_int then
				return nil, "table cannot mix string and numeric keys"
			end
		end
		if saw_int and max_int ~= int_count then
			return nil, "array table indices must be contiguous 1..N"
		end
		local copy = {}
		for k, v in value do
			local converted, err = to_data(v, depth + 1, counter)
			if err then
				return nil, err
			end
			copy[k] = converted
		end
		return copy
	end
	return nil, "unsupported value type " .. kind
end

local function json_string_bytes(s: string): number
	local n = 2
	for i = 1, #s do
		local b = string.byte(s, i)
		if b == 34 or b == 92 or b == 8 or b == 9 or b == 10 or b == 12 or b == 13 then
			n += 2
		elseif b < 32 then
			n += 6
		else
			n += 1
		end
	end
	return n
end

local function json_bytes(value: any): number
	local kind = type(value)
	if kind == "nil" then
		return 4
	elseif kind == "boolean" then
		return value and 4 or 5
	elseif kind == "number" then
		if value == math.floor(value) and math.abs(value) < 2 ^ 53 then
			return #string.format("%d", value)
		end
		return #string.format("%.17g", value)
	elseif kind == "string" then
		return json_string_bytes(value)
	end
	-- table: array if it has [1] or is empty-with-no-keys (VISE stores {} as an object)
	local n = 2
	local count = 0
	if value[1] ~= nil then
		for _, v in ipairs(value) do
			n += json_bytes(v)
			count += 1
		end
	else
		for k, v in value do
			n += json_string_bytes(k) + 1 + json_bytes(v)
			count += 1
		end
	end
	return n + math.max(count - 1, 0)
end

local function deep_copy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in value do
		copy[k] = deep_copy(v)
	end
	return copy
end

function mock.new(options: { max_storage_bytes: number?, echo: boolean? }?)
	local opts = options or {}
	local max_bytes = opts.max_storage_bytes or DEFAULT_MAX_STORAGE_BYTES
	local entries: { [string]: any } = {}
	local vise = { logs = {}, storage_frozen = false, writes = 0 }

	local function store_bytes(candidate: { [string]: any }): number
		local n, count = 2, 0
		for k, v in candidate do
			n += json_string_bytes(k) + 1 + json_bytes(v)
			count += 1
		end
		return n + math.max(count - 1, 0)
	end

	function vise.log(message: string)
		table.insert(vise.logs, tostring(message))
		if opts.echo then
			print(message)
		end
	end

	local storage = {}

	function storage.get(key: string): any
		check_key(key)
		return deep_copy(entries[key])
	end

	function storage.set(key: string, value: any): boolean
		check_key(key)
		if vise.storage_frozen then
			return false
		end
		if value == nil then
			entries[key] = nil
			return true
		end
		local converted, err = to_data(value, 0, { n = 0 })
		if err then
			error("invalid argument #2 (" .. err .. ")", 2)
		end
		if entries[key] == nil then
			local count = 0
			for _ in entries do
				count += 1
			end
			if count >= MAX_KEYS then
				return false
			end
		end
		local candidate = table.clone(entries)
		candidate[key] = converted
		if store_bytes(candidate) > max_bytes then
			return false
		end
		entries = candidate
		vise.writes += 1
		return true
	end

	function storage.remove(key: string): boolean
		check_key(key)
		if vise.storage_frozen or entries[key] == nil then
			return false
		end
		entries[key] = nil
		return true
	end

	function storage.clear(): boolean
		if vise.storage_frozen then
			return false
		end
		table.clear(entries)
		return true
	end

	function storage.keys(): { string }
		local keys = {}
		for k in entries do
			table.insert(keys, k)
		end
		table.sort(keys)
		return keys
	end

	-- Test-only: bytes the store would take on disk (estimate), and raw access to plant
	-- corrupted values the way a hand-edited .data file would.
	function storage._bytes(): number
		return store_bytes(entries)
	end
	function storage._plant(key: string, value: any)
		entries[key] = value
	end

	vise.storage = storage
	return vise
end

return mock
