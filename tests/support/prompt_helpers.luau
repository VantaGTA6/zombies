-- Offline stand-in for the VISE 0.4.0 `prompt_helpers` library (scripts/lib/prompt_helpers.luau):
-- same functions and return shapes (Prompt.at, set_text, exists, pressed, remove, remove_all),
-- no natives. Like the real one it refuses non-finite positions and (0, 0, 0), texts over 255
-- bytes or with control characters, and reports a press once per press.
-- Test drivers: Prompt._press(id), Prompt._vanish(id) (what a save load does), Prompt._fail_next
-- (the next Prompt.at returns nil, why), Prompt._reset().

local Prompt = {}
Prompt.MAX_TEXT = 255

local state = { next_id = 100, live = {}, pressed = {}, fail_next = false, made = 0 }
Prompt._state = state

function Prompt._reset()
	state.next_id, state.live, state.pressed, state.fail_next, state.made = 100, {}, {}, false, 0
end

local function finite(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function text_error(text: any): string?
	if type(text) ~= "string" then
		return "text is not a string"
	end
	if #text > Prompt.MAX_TEXT then
		return "text is too long"
	end
	if string.find(text, "%c") then
		return "text has a control character"
	end
	return nil
end

function Prompt.at(x: number, y: number, z: number, text: string?): (number?, string?)
	if not (finite(x) and finite(y) and finite(z)) then
		return nil, "position is not three finite numbers"
	end
	if x == 0 and y == 0 and z == 0 then
		return nil, "the game refuses a prompt at 0, 0, 0"
	end
	local bad = text_error(text or "")
	if bad then
		return nil, bad
	end
	if state.fail_next then
		state.fail_next = false
		return nil, "the game made no interaction"
	end
	state.next_id += 1
	state.made += 1
	state.live[state.next_id] = { x = x, y = y, z = z, text = text or "" }
	return state.next_id, nil
end

function Prompt.set_text(id: number, text: string): (boolean, string?)
	local bad = text_error(text)
	if bad then
		return false, bad
	end
	local p = state.live[id]
	if p == nil then
		return false, "not an interaction id"
	end
	p.text = text
	return true, nil
end

function Prompt.exists(id: number): boolean
	return state.live[id] ~= nil
end

function Prompt.pressed(id: number): boolean
	if state.pressed[id] and state.live[id] then
		state.pressed[id] = nil
		return true
	end
	return false
end

function Prompt.remove(id: number): (boolean, string?)
	if state.live[id] == nil then
		return false, "not a prompt this module made"
	end
	state.live[id] = nil
	state.pressed[id] = nil
	return true, nil
end

function Prompt.remove_all(): (boolean, string?)
	for id in table.clone(state.live) do
		Prompt.remove(id)
	end
	return true, nil
end

function Prompt._press(id: number)
	state.pressed[id] = true
end

function Prompt._vanish(id: number)
	state.live[id] = nil
end

-- Test helper: ids of live prompts, sorted.
function Prompt._live(): { number }
	local ids = {}
	for id in state.live do
		table.insert(ids, id)
	end
	table.sort(ids)
	return ids
end

return Prompt
