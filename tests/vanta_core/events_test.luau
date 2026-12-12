-- vanta_core/events: subscription, ordering, isolation and limits.
local t = require("testkit")
local events = require("vanta_core/events")

t.test("on/emit delivers to handlers of that name in subscription order", function()
	local bus = events.new()
	local order = {}
	bus:on("item_added", function(p)
		table.insert(order, "a:" .. p.item)
	end)
	bus:on("item_added", function(p)
		table.insert(order, "b:" .. p.item)
	end)
	bus:on("item_removed", function()
		table.insert(order, "wrong")
	end)
	t.eq(bus:emit("item_added", { item = "x" }), 2)
	t.eq(order, { "a:x", "b:x" })
end)

t.test("emit with no subscribers returns 0", function()
	t.eq(events.new():emit("nothing"), 0)
end)

t.test("off removes a subscription once", function()
	local bus = events.new()
	local calls = 0
	local token = bus:on("e", function()
		calls += 1
	end)
	t.eq(bus:off(token), true)
	t.eq(bus:off(token), false)
	t.eq(bus:off(12345), false)
	bus:emit("e")
	t.eq(calls, 0)
end)

t.test("once fires a single time", function()
	local bus = events.new()
	local calls = 0
	bus:once("e", function()
		calls += 1
	end)
	bus:emit("e")
	bus:emit("e")
	t.eq(calls, 1)
	t.eq(bus:count("e"), 0)
end)

t.test("on_any receives every event with its name", function()
	local bus = events.new()
	local seen = {}
	bus:on_any(function(payload, name)
		table.insert(seen, name .. "=" .. tostring(payload and payload.n))
	end)
	bus:emit("a", { n = 1 })
	bus:emit("b")
	t.eq(seen, { "a=1", "b=nil" })
	t.eq(bus:count("a"), 1, "on_any counts for every name")
end)

t.test("a handler error is reported and the others still run", function()
	local errors = {}
	local bus = events.new({ on_error = function(message, name)
		table.insert(errors, name .. ": " .. message)
	end })
	local ran = false
	bus:on("e", function()
		error("boom")
	end)
	bus:on("e", function()
		ran = true
	end)
	t.eq(bus:emit("e"), 1)
	t.truthy(ran)
	t.eq(#errors, 1)
	t.truthy(string.find(errors[1], "e: ", 1, true) and string.find(errors[1], "boom", 1, true), errors[1])
end)

t.test("a handler error without on_error is swallowed", function()
	local bus = events.new()
	bus:on("e", function()
		error("boom")
	end)
	t.eq(bus:emit("e"), 0)
end)

t.test("subscribing during emit takes effect on the next emit", function()
	local bus = events.new()
	local late = 0
	bus:on("e", function()
		bus:on("e", function()
			late += 1
		end)
	end)
	bus:emit("e")
	t.eq(late, 0)
	bus:emit("e")
	t.eq(late, 1)
end)

t.test("unsubscribing during emit skips a handler that has not run yet", function()
	local bus = events.new()
	local second_ran = false
	local second
	bus:on("e", function()
		bus:off(second)
	end)
	second = bus:on("e", function()
		second_ran = true
	end)
	bus:emit("e")
	t.falsy(second_ran)
end)

t.test("payloads are frozen deeply, cycles included", function()
	local bus = events.new()
	local payload = { list = { 1, 2 } }
	payload.self = payload
	local changed = true
	bus:on("e", function(p)
		changed = pcall(function()
			p.list[1] = 9
		end)
	end)
	bus:emit("e", payload)
	t.falsy(changed)
	t.truthy(table.isfrozen(payload.list))
end)

t.test("nested emits are capped at MAX_DEPTH and reported", function()
	local errors = {}
	local bus = events.new({ on_error = function(message)
		table.insert(errors, message)
	end })
	local depth = 0
	bus:on("loop", function()
		depth += 1
		bus:emit("loop")
	end)
	bus:emit("loop")
	t.eq(depth, events.MAX_DEPTH)
	t.eq(#errors, 1)
	t.truthy(string.find(errors[1], "depth limit", 1, true))
	-- the bus still works after the cap
	local ok = false
	bus:on("after", function()
		ok = true
	end)
	bus:emit("after")
	t.truthy(ok)
end)

t.test("bad arguments are programming errors", function()
	local bus = events.new()
	t.raises("event name", function()
		bus:on("", function() end)
	end)
	t.raises("handler must be a function", function()
		bus:on("e", nil :: any)
	end)
	t.raises("event name", function()
		bus:emit(nil :: any)
	end)
end)

return t.finish()
