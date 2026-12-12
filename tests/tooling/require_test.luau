-- Checks the offline require() shim against the VISE 0.4.0 rules it reproduces
-- (tools/luau/require_shim.luau). If this file fails, every other test is suspect.
local t = require("testkit")

t.test("a module is loaded once and cached", function()
	local first = require("fixtures/counter")
	local second = require("fixtures/counter")
	t.truthy(rawequal(first, second), "same table on every require")
end)

t.test("missing modules are rejected with the VISE message", function()
	t.raises("require() rejected invalid or missing module", function()
		require("does_not_exist")
	end)
end)

t.test("invalid names are rejected like resolve_module_path does", function()
	local bad = {
		"", "/fixtures/counter", "fixtures/counter/", "fixtures\\counter", "c:fixtures",
		"../fixtures/counter", "fixtures/../counter", ".fixtures/counter", "fixtures/counter.",
		"a/b/c/d/e", string.rep("a", 65), "fixtures/con", "fixtures/COM1", "fixtures/nul.txt",
		"fixtures/coun ter", "fixtures/counter\0",
	}
	for _, name in bad do
		t.raises("require() rejected invalid or missing module", function()
			require(name)
		end)
	end
end)

t.test("a non-string name is an argument error", function()
	t.raises("string expected", function()
		(require :: any)(42)
	end)
end)

t.test("circular requires are detected", function()
	t.raises("circular require detected: fixtures/cycle_a", function()
		require("fixtures/cycle_a")
	end)
end)

t.test("an error inside a module propagates and is not cached", function()
	t.raises("fixture module failed on purpose", function()
		require("fixtures/broken")
	end)
	t.raises("fixture module failed on purpose", function()
		require("fixtures/broken")
	end)
end)

t.test("errors point at the lib/ chunk name", function()
	local ok, err = pcall(require, "fixtures/broken")
	t.falsy(ok)
	t.truthy(string.find(tostring(err), "broken.luau:2", 1, true), "chunk name and line in " .. tostring(err))
end)

t.test("the global vise mock offers log and storage only", function()
	t.eq(type(vise), "table")
	t.eq(type(vise.log), "function")
	t.eq(type(vise.storage.get), "function")
	t.eq(vise.native, nil)
	vise.log("[test] hello")
	t.eq(vise.logs[#vise.logs], "[test] hello")
end)

t.test("vise mock storage follows the VISE data rules", function()
	local s = vise.storage
	t.eq(s.set("k", { a = 1, b = { 1, 2, 3 } }), true)
	t.eq(s.get("k"), { a = 1, b = { 1, 2, 3 } })
	local copy = s.get("k")
	copy.a = 99
	t.eq(s.get("k").a, 1, "get returns a copy")
	t.raises("storage key must be 1..128 bytes", function()
		s.set("", 1)
	end)
	t.raises("storage key must be 1..128 bytes", function()
		s.set(string.rep("k", 129), 1)
	end)
	t.raises("mix string and numeric keys", function()
		s.set("bad", { 1, x = 2 })
	end)
	t.raises("numbers must be finite", function()
		s.set("bad", 0 / 0)
	end)
	t.raises("string exceeds size limit", function()
		s.set("bad", string.rep("x", 16 * 1024 + 1))
	end)
	t.raises("unsupported value type", function()
		s.set("bad", print)
	end)
	t.eq(s.set("k", nil), true)
	t.eq(s.get("k"), nil)
	vise.storage_frozen = true
	t.eq(s.set("k", 1), false, "frozen storage refuses writes")
	vise.storage_frozen = false
end)

t.test("vise mock storage refuses writes over max_storage_bytes", function()
	local small = require("vise_mock").new({ max_storage_bytes = 4096 })
	t.eq(small.storage.set("a", string.rep("x", 3000)), true)
	t.eq(small.storage.set("b", string.rep("y", 2000)), false)
	t.eq(small.storage.get("b"), nil, "a refused write changes nothing")
end)

return t.finish()
