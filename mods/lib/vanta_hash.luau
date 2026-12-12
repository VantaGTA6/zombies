-- vanta_hash — GTA VI 1.0.2.1 model hashes in pure Luau (T-601).
--
-- Model names hash to the low 64 bits of MurmurHash3_x64_128 (seed 0) of the name in lower
-- case, written "0x%016X". VISE 0.4.0 documents the same scheme for its own `vise.mm3_64`
-- (sdk/luau/vise.d.luau). This module computes it without the game, so a model name with a
-- source can be checked offline against a published hash, and no hash is ever typed by hand.
-- Reference values (tests/vanta_hash): see NOTICE.md for their sources.
--
-- Copy to <LarpRoot>\bin\scripts\lib\vanta_hash.luau, then:
--   local Hash = require("vanta_hash")
--   Hash.mm3_64("prop_am_laptop_01a") --> "0x5541C19936A3746B"
--
-- Original implementation of the public MurmurHash3 algorithm (Austin Appleby, public domain).
-- The scheme was checked against VISE's `model_hash64` (plugins/vise-menu/src/natives.hpp, MIT).
-- 64-bit values are pairs of unsigned 32-bit halves (hi, lo), so every intermediate result stays
-- exact in a double.

local Hash = {}

local TWO32 = 4294967296
local TWO16 = 65536

-- Low 32 bits of a * b, for unsigned 32-bit a and b (16-bit limbs keep it exact).
local function mul32(a: number, b: number): number
	local a0, a1 = a % TWO16, a // TWO16
	local b0, b1 = b % TWO16, b // TWO16
	return (a0 * b0 + ((a1 * b0 + a0 * b1) % TWO16) * TWO16) % TWO32
end

-- Full 64-bit product of two unsigned 32-bit numbers, as (hi, lo).
local function mul32x32(a: number, b: number): (number, number)
	local a0, a1 = a % TWO16, a // TWO16
	local b0, b1 = b % TWO16, b // TWO16
	local mid = a0 * b1 + a1 * b0 -- < 2^33
	local lo = a0 * b0 + (mid % TWO16) * TWO16 -- < 2^33
	local hi = a1 * b1 + mid // TWO16 + lo // TWO32
	return hi % TWO32, lo % TWO32
end

-- Low 64 bits of (ah, al) * (bh, bl).
local function mul64(ah: number, al: number, bh: number, bl: number): (number, number)
	local hi, lo = mul32x32(al, bl)
	hi = (hi + mul32(ah, bl) + mul32(al, bh)) % TWO32
	return hi, lo
end

local function add64(ah: number, al: number, bh: number, bl: number): (number, number)
	local lo = al + bl
	return (ah + bh + lo // TWO32) % TWO32, lo % TWO32
end

local function xor64(ah: number, al: number, bh: number, bl: number): (number, number)
	return bit32.bxor(ah, bh), bit32.bxor(al, bl)
end

local function rotl64(h: number, l: number, r: number): (number, number)
	if r == 32 then
		return l, h
	elseif r > 32 then
		h, l = l, h
		r -= 32
	end
	return bit32.bor(bit32.lshift(h, r), bit32.rshift(l, 32 - r)),
		bit32.bor(bit32.lshift(l, r), bit32.rshift(h, 32 - r))
end

-- (h, l) >> 33, logical.
local function shr33(h: number, _l: number): (number, number)
	return 0, bit32.rshift(h, 1)
end

local C1H, C1L = 0x87C37B91, 0x114253D5
local C2H, C2L = 0x4CF5AD43, 0x2745937F

local function fmix64(h: number, l: number): (number, number)
	h, l = xor64(h, l, shr33(h, l))
	h, l = mul64(h, l, 0xFF51AFD7, 0xED558CCD)
	h, l = xor64(h, l, shr33(h, l))
	h, l = mul64(h, l, 0xC4CEB9FE, 0x1A85EC53)
	h, l = xor64(h, l, shr33(h, l))
	return h, l
end

-- Little-endian 64-bit word from bytes i..i+7 of s, as (hi, lo).
local function word(s: string, i: number): (number, number)
	local b1, b2, b3, b4, b5, b6, b7, b8 = string.byte(s, i, i + 7)
	return b5 + b6 * 0x100 + b7 * 0x10000 + b8 * 0x1000000, b1 + b2 * 0x100 + b3 * 0x10000 + b4 * 0x1000000
end

local function mix_k1(h: number, l: number): (number, number)
	h, l = mul64(h, l, C1H, C1L)
	h, l = rotl64(h, l, 31)
	return mul64(h, l, C2H, C2L)
end

local function mix_k2(h: number, l: number): (number, number)
	h, l = mul64(h, l, C2H, C2L)
	h, l = rotl64(h, l, 33)
	return mul64(h, l, C1H, C1L)
end

-- MurmurHash3_x64_128 of the bytes of `data` with seed 0; returns h1 and h2 as (hi, lo) pairs.
function Hash.murmur3_x64_128(data: string): (number, number, number, number)
	local len = #data
	local h1h, h1l, h2h, h2l = 0, 0, 0, 0
	local blocks = len // 16
	for b = 0, blocks - 1 do
		local i = b * 16 + 1
		local k1h, k1l = word(data, i)
		local k2h, k2l = word(data, i + 8)
		h1h, h1l = xor64(h1h, h1l, mix_k1(k1h, k1l))
		h1h, h1l = rotl64(h1h, h1l, 27)
		h1h, h1l = add64(h1h, h1l, h2h, h2l)
		h1h, h1l = mul64(h1h, h1l, 0, 5)
		h1h, h1l = add64(h1h, h1l, 0, 0x52DCE729)
		h2h, h2l = xor64(h2h, h2l, mix_k2(k2h, k2l))
		h2h, h2l = rotl64(h2h, h2l, 31)
		h2h, h2l = add64(h2h, h2l, h1h, h1l)
		h2h, h2l = mul64(h2h, h2l, 0, 5)
		h2h, h2l = add64(h2h, h2l, 0, 0x38495AB5)
	end
	-- Tail: up to 15 bytes, zero-padded into two little-endian words.
	local rest = len % 16
	if rest > 0 then
		local tail = string.sub(data, blocks * 16 + 1) .. string.rep("\0", 16 - rest)
		if rest > 8 then
			local k2h, k2l = word(tail, 9)
			h2h, h2l = xor64(h2h, h2l, mix_k2(k2h, k2l))
		end
		local k1h, k1l = word(tail, 1)
		h1h, h1l = xor64(h1h, h1l, mix_k1(k1h, k1l))
	end
	-- Finalization (len < 2^32 here).
	h1h, h1l = xor64(h1h, h1l, 0, len)
	h2h, h2l = xor64(h2h, h2l, 0, len)
	h1h, h1l = add64(h1h, h1l, h2h, h2l)
	h2h, h2l = add64(h2h, h2l, h1h, h1l)
	h1h, h1l = fmix64(h1h, h1l)
	h2h, h2l = fmix64(h2h, h2l)
	h1h, h1l = add64(h1h, h1l, h2h, h2l)
	h2h, h2l = add64(h2h, h2l, h1h, h1l)
	return h1h, h1l, h2h, h2l
end

-- The model hash of `name`: low 64 bits (h1) of MurmurHash3_x64_128 of the ASCII-lowercased
-- name, seed 0, as "0x%016X".
function Hash.mm3_64(name: string): string
	local h, l = Hash.murmur3_x64_128(string.lower(name))
	return string.format("0x%08X%08X", h, l)
end

return Hash
