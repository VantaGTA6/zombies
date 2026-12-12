-- Offline stand-in for the VISE 0.4.0 `require()` (plugins/luau/src/plugin.cpp,
-- Script::require_module, and luau_config.cpp, resolve_module_path). It is
-- embedded by tools/run_luau_tests.py into a generated bootstrap; it is never
-- deployed to the game.
--
-- What it reproduces, so a module that loads here loads the same way in game:
--   * the name is resolved strictly inside lib/: "a/b" means lib/a/b.luau;
--   * at most 128 bytes, at most 4 segments of 1..64 bytes, each made of
--     [A-Za-z0-9_.-], no leading or trailing '.', no "..", no Windows device names;
--   * no '\', ':', NUL, leading or trailing '/';
--   * one cached result per name and per VM (here: per test file);
--   * circular requires and nesting deeper than 16 raise an error;
--   * chunk names are "@lib/<name>.luau", so errors point at the lib path.

local MAX_NAME_BYTES = 128
local MAX_SEGMENT_BYTES = 64
local MAX_SEGMENTS = 4
local MAX_REQUIRE_DEPTH = 16

local RESERVED = { CON = true, PRN = true, AUX = true, NUL = true }

local function is_reserved(segment: string): boolean
	local upper = string.upper(segment)
	-- VISE compares the part before the first '.', as Windows does.
	local stem = string.match(upper, "^([^.]*)") or upper
	if RESERVED[stem] then
		return true
	end
	return #stem == 4 and (string.sub(stem, 1, 3) == "COM" or string.sub(stem, 1, 3) == "LPT")
		and string.match(string.sub(stem, 4, 4), "[1-9]") ~= nil
end

local function valid_segment(segment: string): boolean
	if #segment == 0 or #segment > MAX_SEGMENT_BYTES then
		return false
	end
	if string.sub(segment, 1, 1) == "." or string.sub(segment, -1) == "." then
		return false
	end
	if string.find(segment, "..", 1, true) then
		return false
	end
	if string.find(segment, "[^%w_%.%-]") then
		return false
	end
	return not is_reserved(segment)
end

local function valid_name(name: string): boolean
	if #name == 0 or #name > MAX_NAME_BYTES then
		return false
	end
	if string.find(name, "[\0\\:]") then
		return false
	end
	if string.sub(name, 1, 1) == "/" or string.sub(name, -1) == "/" then
		return false
	end
	local count = 0
	for segment in string.gmatch(name .. "/", "([^/]*)/") do
		count += 1
		if count > MAX_SEGMENTS or not valid_segment(segment) then
			return false
		end
	end
	return count > 0
end

local shim = {}

function shim.install(sources)
	local cache = {}
	local loading = {}

	local function require_module(name)
		if type(name) ~= "string" then
			error("invalid argument #1 to 'require' (string expected, got " .. typeof(name) .. ")", 2)
		end
		local cached = cache[name]
		if cached ~= nil then
			return cached.value
		end
		local entry = valid_name(name) and sources[name] or nil
		if entry == nil then
			error("require() rejected invalid or missing module", 2)
		end
		for _, loading_name in loading do
			if loading_name == name then
				error("circular require detected: " .. name, 2)
			end
		end
		if #loading >= MAX_REQUIRE_DEPTH then
			error("require() nesting depth limit exceeded", 2)
		end
		local chunk, compile_err = loadstring(entry.src, entry.chunk)
		if chunk == nil then
			error("require() failed to compile module: " .. tostring(compile_err), 2)
		end
		table.insert(loading, name)
		local ok, result = pcall(chunk)
		table.remove(loading)
		if not ok then
			error(result, 0)
		end
		cache[name] = { value = result }
		return result
	end

	require = require_module
	return require_module
end

function shim.run_test(test)
	local chunk, compile_err = loadstring(test.src, test.chunk)
	if chunk == nil then
		error("test failed to compile: " .. tostring(compile_err), 0)
	end
	return chunk()
end

-- load_mod_script(name, edits?): compiles and runs a mod entry script afresh, as VISE does on
-- every (re)load, and returns what its chunk returns. Modules stay cached, as they are per VM.
-- `edits` is an optional list of { old, new } plain-text replacements applied to the source
-- first (each `old` must occur exactly once), the way the owner edits a CONFIG line.
function shim.script_loader(scripts)
	return function(name, edits)
		local entry = scripts[name]
		if entry == nil then
			error("load_mod_script: no mods/" .. tostring(name) .. "/" .. tostring(name) .. ".luau", 2)
		end
		local src = entry.src
		for _, e in edits or {} do
			local old, new = e[1], e[2]
			local at = string.find(src, old, 1, true)
			if at == nil or string.find(src, old, at + 1, true) ~= nil then
				error("load_mod_script: edit text must occur exactly once: " .. tostring(old), 2)
			end
			src = string.sub(src, 1, at - 1) .. new .. string.sub(src, at + #old)
		end
		local chunk, compile_err = loadstring(src, entry.chunk)
		if chunk == nil then
			error("script failed to compile: " .. tostring(compile_err), 2)
		end
		return chunk()
	end
end

shim.valid_name = valid_name

return shim
