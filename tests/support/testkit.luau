-- Minimal test helper for the offline Luau tests (tools/run_luau_tests.py).
--
--   local t = require("testkit")
--   t.test("adds two", function() t.eq(1 + 1, 2) end)
--   return t.finish()
--
-- finish() prints the line the runner looks for and raises if anything failed.

local testkit = {}

local cases = {}

local function describe(value: any): string
	if type(value) == "string" then
		return string.format("%q", value)
	end
	if type(value) ~= "table" then
		return tostring(value)
	end
	local keys = {}
	for k in value do
		table.insert(keys, k)
	end
	table.sort(keys, function(a, b)
		return tostring(a) < tostring(b)
	end)
	local parts = {}
	for _, k in keys do
		table.insert(parts, tostring(k) .. "=" .. describe(value[k]))
	end
	return "{" .. table.concat(parts, ", ") .. "}"
end
testkit.describe = describe

local function deep_equal(a: any, b: any): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	for k, v in a do
		if not deep_equal(v, b[k]) then
			return false
		end
	end
	for k in b do
		if a[k] == nil then
			return false
		end
	end
	return true
end
testkit.deep_equal = deep_equal

local function fail(message: string, level: number?)
	error(message, (level or 1) + 1)
end

function testkit.test(name: string, fn: () -> ())
	table.insert(cases, { name = name, fn = fn })
end

function testkit.eq(actual: any, expected: any, label: string?)
	if not deep_equal(actual, expected) then
		fail(string.format("%sexpected %s, got %s", label and (label .. ": ") or "", describe(expected), describe(actual)), 2)
	end
end

function testkit.truthy(value: any, label: string?)
	if not value then
		fail((label or "expected a truthy value") .. ", got " .. describe(value), 2)
	end
end

function testkit.falsy(value: any, label: string?)
	if value then
		fail((label or "expected a falsy value") .. ", got " .. describe(value), 2)
	end
end

function testkit.near(actual: number, expected: number, tolerance: number?, label: string?)
	if type(actual) ~= "number" or math.abs(actual - expected) > (tolerance or 1e-9) then
		fail(string.format("%sexpected %s (+/- %s), got %s", label and (label .. ": ") or "", tostring(expected),
			tostring(tolerance or 1e-9), describe(actual)), 2)
	end
end

-- Asserts a `false, code, ...` failure result and returns the extra values.
function testkit.fails_with(code: string, ok: any, actual_code: any, ...: any): ...any
	if ok ~= false or actual_code ~= code then
		fail(string.format("expected failure %q, got %s, %s", code, describe(ok), describe(actual_code)), 2)
	end
	return ...
end

-- Asserts that fn raises an error whose message contains `fragment`.
function testkit.raises(fragment: string, fn: () -> ())
	local ok, err = pcall(fn)
	if ok then
		fail("expected an error containing " .. string.format("%q", fragment), 2)
	end
	if not string.find(tostring(err), fragment, 1, true) then
		fail(string.format("expected an error containing %q, got %q", fragment, tostring(err)), 2)
	end
end

function testkit.finish()
	local passed, failed = 0, 0
	for _, case in cases do
		local ok, err = pcall(case.fn)
		if ok then
			passed += 1
			print("  ok   " .. case.name)
		else
			failed += 1
			print("  FAIL " .. case.name .. "\n       " .. tostring(err))
		end
	end
	table.clear(cases)
	print(string.format("VANTA_TEST_RESULT passed=%d failed=%d", passed, failed))
	if failed > 0 then
		error(string.format("%d test(s) failed", failed), 0)
	end
	return passed
end

return testkit
