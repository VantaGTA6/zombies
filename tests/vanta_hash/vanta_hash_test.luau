-- mods/lib/vanta_hash.luau: MurmurHash3_x64_128 low 64 bits, seed 0, lower-cased (GTA VI
-- 1.0.2.1 model hashes). Reference values and their sources are in NOTICE.md.
local t = require("testkit")
local Hash = require("vanta_hash")

t.test("reproduces the published object model hashes (ScriptHook VI NativeDB, CC BY 4.0)", function()
	t.eq(Hash.mm3_64("prop_am_laptop_01a"), "0x5541C19936A3746B")
	t.eq(Hash.mm3_64("prop_am_com_cash_clip_pocket_01a"), "0xABBC0CD7075A8806")
end)

t.test("reproduces VISE's verified vehicle and ped model hashes (vise_helpers.luau, MIT)", function()
	t.eq(Hash.mm3_64("banshee"), "0x4892BE1F9E76DE37")
	t.eq(Hash.mm3_64("rhino"), "0x833F7939ECB6A4E3")
	t.eq(Hash.mm3_64("player_zero"), "0xC2EF4E3028B7EF11")
	t.eq(Hash.mm3_64("player_one"), "0x0D55AC9A19F4487A")
	t.eq(Hash.mm3_64("a_c_alligator_01"), "0xE16499EB1B7A6734")
	t.eq(Hash.mm3_64("sandking_4dr"), "0x5414B212485DF7C9")
	t.eq(Hash.mm3_64("trailergooseneck"), "0x524EE43F28963650")
end)

t.test("is case-insensitive", function()
	t.eq(Hash.mm3_64("PROP_AM_LAPTOP_01A"), Hash.mm3_64("prop_am_laptop_01a"))
	t.eq(Hash.mm3_64("Banshee"), "0x4892BE1F9E76DE37")
end)

t.test("block and tail lengths match an independent 64-bit implementation", function()
	-- Values from a separate Python implementation with native 64-bit integers, which also
	-- reproduces every published hash above.
	t.eq(Hash.mm3_64("a"), "0x85555565F6597889") -- tail only, 1 byte
	t.eq(Hash.mm3_64(string.rep("x", 31)), "0x887B5E1ECBC9BA74") -- 1 block + 15-byte tail
	t.eq(Hash.mm3_64(string.rep("y", 32)), "0x5B012E62EF97E5DE") -- 2 blocks, no tail
	t.eq(Hash.mm3_64(string.rep("z", 33)), "0xA120C57173E099D7") -- 2 blocks + 1-byte tail
	t.eq(Hash.mm3_64(string.rep("abcdefghijklmnop", 3) .. "q"), "0x55B676C56D927742")
end)

t.test("matches the MurmurHash3_x64_128 reference for the empty string and a block-and-tail input", function()
	-- seed 0, empty input: the reference implementation gives h1 = h2 = 0
	local h1h, h1l, h2h, h2l = Hash.murmur3_x64_128("")
	t.eq({ h1h, h1l, h2h, h2l }, { 0, 0, 0, 0 })
	-- formatting is always 18 characters
	for _, name in { "a", "prop_am_laptop_01a", string.rep("x", 31), string.rep("y", 32), string.rep("z", 33) } do
		local s = Hash.mm3_64(name)
		t.truthy(string.match(s, "^0x%x+$") ~= nil and #s == 18, s)
	end
end)

return t.finish()
