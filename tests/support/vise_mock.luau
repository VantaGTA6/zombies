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

function mock.new(options: { [string]: any }?)
	local opts = options or {}
	local max_bytes = opts.max_storage_bytes or DEFAULT_MAX_STORAGE_BYTES
	-- Shared with another mock through options.storage_box: a reloaded script keeps its file.
	local box = opts.storage_box or { entries = {} }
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
		return deep_copy(box.entries[key])
	end

	function storage.set(key: string, value: any): boolean
		check_key(key)
		if vise.storage_frozen then
			return false
		end
		if value == nil then
			box.entries[key] = nil
			return true
		end
		local converted, err = to_data(value, 0, { n = 0 })
		if err then
			error("invalid argument #2 (" .. err .. ")", 2)
		end
		if box.entries[key] == nil then
			local count = 0
			for _ in box.entries do
				count += 1
			end
			if count >= MAX_KEYS then
				return false
			end
		end
		local candidate = table.clone(box.entries)
		candidate[key] = converted
		if store_bytes(candidate) > max_bytes then
			return false
		end
		box.entries = candidate
		vise.writes += 1
		return true
	end

	function storage.remove(key: string): boolean
		check_key(key)
		if vise.storage_frozen or box.entries[key] == nil then
			return false
		end
		box.entries[key] = nil
		return true
	end

	function storage.clear(): boolean
		if vise.storage_frozen then
			return false
		end
		table.clear(box.entries)
		return true
	end

	function storage.keys(): { string }
		local keys = {}
		for k in box.entries do
			table.insert(keys, k)
		end
		table.sort(keys)
		return keys
	end

	-- Test-only: bytes the store would take on disk (estimate), and raw access to plant
	-- corrupted values the way a hand-edited .data file would.
	function storage._bytes(): number
		return store_bytes(box.entries)
	end
	function storage._plant(key: string, value: any)
		box.entries[key] = value
	end

	vise.storage = storage
	vise._storage_box = box
	if opts.runtime then
		mock.add_runtime(vise, opts)
	end
	return vise
end

-- Opt-in runtime pieces for testing a whole entry script (vise_mock.new({ runtime = true })):
-- on_tick, on_unload, input, events and a scripted native table. Behaviour follows the
-- VISE 0.4.0 Luau README and plugin.cpp:
--   * vise.events: handlers get the payload only; the emitting script receives its own events;
--     payloads are marshaled copies (strings <= 4 KiB); emit returns how many handlers ran.
--     options.event_bus shares one bus between mocks, like two scripts in one VISE.
--   * vise.native.call(name, sig, ...) runs vise.natives[name](sig, ...) and raises
--     "not_found" for anything the test did not script, so an unexpected native fails loudly.
-- Test drivers: vise._press(key) (seen by just_pressed on the next tick), vise._tick(dt),
-- vise._unload(reason).
local MAX_EVENT_STRING_BYTES = 4 * 1024

function mock.new_event_bus()
	return { subs = {}, next_token = 0 }
end

function mock.add_runtime(vise: any, opts: { [string]: any })
	local tick_handlers, unload_handlers = {}, {}
	local pressed, pressed_next = {}, {}
	local bus = opts.event_bus or mock.new_event_bus()
	vise.natives = {}
	vise.native_calls = {}

	function vise.on_tick(fn)
		assert(type(fn) == "function", "vise.on_tick expects a function")
		table.insert(tick_handlers, fn)
	end

	function vise.on_unload(fn)
		assert(type(fn) == "function", "vise.on_unload expects a function")
		assert(#unload_handlers < 8, "vise.on_unload: at most eight handlers")
		table.insert(unload_handlers, fn)
	end

	local pad_pressed, pad_pressed_next, pad_held = {}, {}, {}
	vise.input = {
		just_pressed = function(key: any): boolean
			return pressed[string.upper(tostring(key))] == true
		end,
		is_down = function(key: any): boolean
			return pressed[string.upper(tostring(key))] == true
		end,
		pad_connected = function(): boolean
			return true
		end,
		pad_just_pressed = function(button: any): boolean
			return pad_pressed[string.upper(tostring(button))] == true
		end,
		pad_is_down = function(button: any): boolean
			local b = string.upper(tostring(button))
			return pad_held[b] == true or pad_pressed[b] == true
		end,
		pad_axis = function(_: any): number
			return 0
		end,
	}

	-- vise.ui (the overlay): on_hud handlers are kept and run by vise._hud(); draw calls are
	-- recorded in vise._draws (cleared by each vise._hud). available() follows options.overlay.
	-- draw_image answers options.images ~= false. Registering outside the load raises, as VISE.
	local hud_handlers = {}
	vise._draws = {}
	vise._loading = true
	local function recorder(name: string, result: any)
		return function(...)
			table.insert(vise._draws, { name, ... })
			return result
		end
	end
	vise.ui = {
		available = function(): boolean
			return opts.overlay == true
		end,
		on_hud = function(fn)
			assert(type(fn) == "function", "vise.ui.on_hud expects a function")
			assert(vise._loading, "register UI HUD handlers during initialization")
			table.insert(hud_handlers, fn)
		end,
		on_menu = function(fn)
			assert(vise._loading, "register UI menu handlers during initialization")
		end,
		viewport_size = function(): (number, number)
			if opts.overlay ~= true then
				return 0, 0
			end
			return opts.viewport_w or 1920, opts.viewport_h or 1080
		end,
		draw_rect = recorder("draw_rect", nil),
		draw_rect_outline = recorder("draw_rect_outline", nil),
		draw_text = recorder("draw_text", nil),
		draw_line = recorder("draw_line", nil),
		draw_image = recorder("draw_image", opts.images ~= false),
		measure_text = function(text: string): (number, number)
			return #text * 8, 16
		end,
	}

	-- Runs the HUD handlers once, as VISE does every rendered frame (an error drops the handler).
	function vise._hud()
		table.clear(vise._draws)
		for i = #hud_handlers, 1, -1 do
			local ok = pcall(hud_handlers[i])
			if not ok then
				table.remove(hud_handlers, i)
			end
		end
	end

	function vise._pad_press(button: string)
		pad_pressed_next[string.upper(button)] = true
	end

	function vise._pad_hold(button: string, down: boolean)
		pad_held[string.upper(button)] = down or nil
	end

	-- vise.menu (vise-menu's JSON bridge, no natives): sync keeps the last JSON written,
	-- poll_cmd hands out queued command strings one per call. Tests queue with vise._menu_click.
	vise._menu_json = nil
	vise._menu_syncs = 0
	local menu_cmds, menu_seq = {}, 0
	vise.menu = {
		sync = function(json: string): boolean
			assert(type(json) == "string", "vise.menu.sync expects a string")
			if #json > 256 * 1024 then
				return false
			end
			vise._menu_json = json
			vise._menu_syncs += 1
			return true
		end,
		poll_cmd = function(): string?
			return table.remove(menu_cmds, 1)
		end,
	}
	function vise._menu_click(menu_id: string, item_id: string)
		menu_seq += 1
		table.insert(menu_cmds, string.format('{"seq":%d,"menu_id":"%s","item_id":"%s","type":"action","value":false}',
			menu_seq, menu_id, item_id))
	end

	vise.native = {
		available = function(): boolean
			return opts.natives_available ~= false
		end,
		handle_valid = function(h: any): boolean
			return type(h) == "string" and #h == 16 and h ~= string.rep("\0", 16)
		end,
		call = function(target: string, sig: string, ...: any): ...any
			table.insert(vise.native_calls, target)
			local handler = vise.natives[target]
			if handler == nil then
				error("vise.native.call failed: not_found (" .. tostring(target) .. ")", 2)
			end
			return handler(sig, ...)
		end,
	}

	vise.events = {
		on = function(name: string, fn: (any) -> ()): number
			assert(type(name) == "string" and #name > 0 and #name <= 128, "event name must be 1..128 bytes")
			assert(type(fn) == "function", "event handler must be a function")
			bus.next_token += 1
			table.insert(bus.subs, { token = bus.next_token, name = name, fn = fn, owner = vise })
			return bus.next_token
		end,
		off = function(token: number): boolean
			for i, sub in bus.subs do
				if sub.token == token and sub.owner == vise then
					table.remove(bus.subs, i)
					return true
				end
			end
			return false
		end,
		emit = function(name: string, payload: any?): number
			assert(type(name) == "string" and #name > 0 and #name <= 128, "event name must be 1..128 bytes")
			if payload ~= nil then
				local _, err = to_data(payload, 0, { n = 0 })
				if err then
					error("invalid argument #2 (" .. err .. ")", 2)
				end
				local function check_strings(v: any)
					if type(v) == "string" and #v > MAX_EVENT_STRING_BYTES then
						error("invalid argument #2 (string exceeds size limit)", 4)
					elseif type(v) == "table" then
						for _, x in v do
							check_strings(x)
						end
					end
				end
				check_strings(payload)
			end
			local delivered = 0
			for _, sub in table.clone(bus.subs) do
				if sub.name == name then
					local ok, err = pcall(sub.fn, deep_copy(payload))
					if not ok then
						sub.owner.log("event handler error on " .. name .. ": " .. tostring(err))
					end
					delivered += 1
				end
			end
			return delivered
		end,
	}

	function vise._press(key: string)
		pressed_next[string.upper(key)] = true
	end

	function vise._tick(dt: number?)
		vise._loading = false
		pressed, pressed_next = pressed_next, {}
		pad_pressed, pad_pressed_next = pad_pressed_next, {}
		for _, fn in tick_handlers do
			fn(dt or 1 / 60)
		end
		pressed = {}
		pad_pressed = {}
	end

	function vise._unload(reason: string?)
		for i = #unload_handlers, 1, -1 do
			local ok, err = pcall(unload_handlers[i], reason or "removed")
			if not ok then
				vise.log("unload handler error: " .. tostring(err))
			end
		end
		table.clear(unload_handlers)
		table.clear(tick_handlers)
		for i = #bus.subs, 1, -1 do
			if bus.subs[i].owner == vise then
				table.remove(bus.subs, i)
			end
		end
	end
end

return mock
