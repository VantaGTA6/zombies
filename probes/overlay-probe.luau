-- overlay-probe.luau — T-403: does the VISE overlay draw on this install?
-- Keyless. For 60 s of script time after load it draws, every HUD frame, a panel (draw_rect),
-- an outline, two lines of text (draw_text) and one 64x64 PNG (draw_image of an original
-- vanta-inventory icon), top-left. Then it stops drawing and logs a summary. No natives.
--
-- Needs: vise.ini enable_overlay=true (L-103: with it off draw_text rendered nothing), and the
-- icon at <scripts>/vanta_icons/water_bottle.png (tools/runtime-map.json deploys it).
-- Expected in vise.log (prefix [overlay-probe]):
--   ready: ui.available=true, viewport WxH
--   t=10s: hud frames N (last image drawn: true), ... every 10 s
--   done after 60 s: hud frames N, image drawn in N frames, failed in N, measure_text WxH
-- On screen (the owner checks, logs can't): the panel, the text and the icon, until "done".

local TAG = "[overlay-probe]"
local DURATION = 60
local ICON = "vanta_icons/water_bottle.png"

local function log(message: string)
	vise.log(TAG .. " " .. message)
end

local elapsed = 0 -- script seconds, from the tick
local frames, image_ok, image_failed = 0, 0, 0
local last_image: boolean? = nil
local measured: string? = nil
local hud_error: string? = nil
local done = false
local next_report = 10

local available = vise.ui ~= nil and vise.ui.available ~= nil and vise.ui.available()
local vw, vh = 0, 0
if vise.ui and vise.ui.viewport_size then
	vw, vh = vise.ui.viewport_size()
end
log(string.format("ready: ui.available=%s, viewport %dx%d (drawing for %d s)", tostring(available), vw, vh, DURATION))

local function draw()
	local ui = vise.ui
	ui.draw_rect(40, 40, 360, 140, 0.06, 0.07, 0.09, 0.85, 6)
	ui.draw_rect_outline(40, 40, 360, 140, 0.95, 0.75, 0.25, 1, 6, 2)
	ui.draw_text(56, 52, "Vanta overlay probe", 1, 1, 1, 1)
	ui.draw_text(56, 76, string.format("frame %d, %.0f s left", frames, math.max(0, DURATION - elapsed)), 0.8, 0.85, 0.9, 1)
	local ok = ui.draw_image(ICON, 316, 100, 64, 64, 1, 1, 1, 1)
	last_image = ok == true
	if ok == true then
		image_ok += 1
	else
		image_failed += 1
	end
	if measured == nil and ui.measure_text then
		local w, h = ui.measure_text("Vanta overlay probe")
		measured = string.format("%dx%d", w, h)
	end
end

if vise.ui and vise.ui.on_hud then
	-- An error inside a HUD callback makes VISE drop the callback for good: keep it in pcall.
	vise.ui.on_hud(function()
		if done then
			return
		end
		frames += 1
		local ok, err = pcall(draw)
		if not ok and hud_error == nil then
			hud_error = tostring(err)
		end
	end)
else
	log("vise.ui.on_hud missing: nothing to probe")
end

vise.on_tick(function(dt: number)
	if done then
		return
	end
	elapsed += math.clamp(if type(dt) == "number" and dt == dt then dt else 0, 0, 1)
	if hud_error then
		log("hud error: " .. hud_error)
		hud_error = nil
	end
	if elapsed >= next_report and elapsed < DURATION then
		next_report += 10
		log(string.format("t=%ds: hud frames %d (last image drawn: %s)", math.floor(elapsed), frames, tostring(last_image)))
	end
	if elapsed >= DURATION then
		done = true
		log(string.format("done after %d s: hud frames %d, image drawn in %d frames, failed in %d, measure_text %s",
			DURATION, frames, image_ok, image_failed, tostring(measured)))
	end
end)

vise.on_unload(function(reason: string)
	log(string.format("unloaded (%s): hud frames %d", tostring(reason), frames))
end)
