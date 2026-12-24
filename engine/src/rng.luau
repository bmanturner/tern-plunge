--!strict
-- Seeded deterministic RNG: xoshiro128** on 32-bit integers through bit32 (exact in doubles, so the
-- sequence is identical under the `luau` CLI and inside Tern). Seeding uses splitmix32.
-- The state is four plain numbers (`a`, `b`, `c`, `d`): `rng:state()` / `rng:restore(state)`.
-- No metatables (the Tern UI bundle has none): a generator carries its methods as function fields.

local TWO32 = 4294967296

export type Rng = {
	a: number,
	b: number,
	c: number,
	d: number,
	seed: (self: Rng, seed: any) -> (),
	next: (self: Rng) -> number,
	float: (self: Rng, a: number?, b: number?) -> number,
	int: (self: Rng, a: number, b: number?) -> number,
	pick: (self: Rng, list: { any }) -> any,
	chance: (self: Rng, p: number) -> boolean,
	shuffle: (self: Rng, list: { any }) -> { any },
	fork: (self: Rng, name: string) -> Rng,
	state: (self: Rng) -> { number },
	restore: (self: Rng, state: { number }) -> (),
}

local rng = {}

local Rng: { [string]: any } = {}

local function make(): any
	local self: any = { a = 0, b = 0, c = 0, d = 0 }
	for k, fn in Rng do
		self[k] = fn
	end
	return self
end

-- (a * b) mod 2^32 without losing bits: split into 16-bit halves so every product stays below 2^53.
local function mul32(a: number, b: number): number
	local al, ah = bit32.band(a, 0xFFFF), bit32.rshift(a, 16)
	local bl, bh = bit32.band(b, 0xFFFF), bit32.rshift(b, 16)
	local mid = (ah * bl + al * bh) % 65536
	return (al * bl + mid * 65536) % TWO32
end
rng.mul32 = mul32

-- FNV-1a over the bytes of a string, 32 bits.
local function hash(s: string): number
	local h = 2166136261
	for i = 1, #s do
		h = mul32(bit32.bxor(h, string.byte(s, i)), 16777619)
	end
	return h
end
rng.hash = hash

local function toSeed(seed: any): number
	if type(seed) == "string" then
		return hash(seed)
	elseif type(seed) == "number" and seed == seed and seed ~= math.huge and seed ~= -math.huge then
		return math.floor(seed) % TWO32
	end
	error(`rng seed must be a finite number or a string, got {tostring(seed)}`, 3)
end

-- splitmix32: returns the next mixed value and the advanced counter.
local function splitmix(x: number): (number, number)
	x = (x + 0x9E3779B9) % TWO32
	local z = x
	z = mul32(bit32.bxor(z, bit32.rshift(z, 16)), 0x85EBCA6B)
	z = mul32(bit32.bxor(z, bit32.rshift(z, 13)), 0xC2B2AE35)
	z = bit32.bxor(z, bit32.rshift(z, 16))
	return z, x
end

local function seedState(self: any, s: number)
	local x = s
	self.a, x = splitmix(x)
	self.b, x = splitmix(x)
	self.c, x = splitmix(x)
	self.d, x = splitmix(x)
	if self.a == 0 and self.b == 0 and self.c == 0 and self.d == 0 then
		self.a = 1
	end
end

-- A new generator from a number or string seed.
function rng.new(seed: any?): Rng
	local self = make()
	seedState(self, toSeed(if seed == nil then 1 else seed))
	return self
end

-- Reseeds in place.
function Rng.seed(self: any, seed: any)
	seedState(self, toSeed(seed))
end

-- Next raw value, an integer in [0, 2^32).
function Rng.next(self: any): number
	local s0, s1, s2, s3 = self.a, self.b, self.c, self.d
	local result = bit32.lrotate((s1 * 5) % TWO32, 7) * 9 % TWO32
	local t = bit32.lshift(s1, 9)
	s2 = bit32.bxor(s2, s0)
	s3 = bit32.bxor(s3, s1)
	s1 = bit32.bxor(s1, s2)
	s0 = bit32.bxor(s0, s3)
	s2 = bit32.bxor(s2, t)
	s3 = bit32.lrotate(s3, 11)
	self.a, self.b, self.c, self.d = s0, s1, s2, s3
	return result
end

-- Uniform float in [a, b) (default [0, 1)).
function Rng.float(self: any, a: number?, b: number?): number
	local u = Rng.next(self) / TWO32
	if a == nil then
		return u
	end
	if b == nil then
		return u * a
	end
	return a + (b - a) * u
end

-- Uniform integer in [a, b] inclusive; `int(n)` is [1, n].
function Rng.int(self: any, a: number, b: number?): number
	local lo: number = math.floor(if b == nil then 1 else a)
	local hi: number = math.floor(if b == nil then a else b)
	if hi < lo then
		error(`rng:int({lo}, {hi}): empty range`, 2)
	end
	return lo + math.floor(Rng.next(self) / TWO32 * (hi - lo + 1))
end

-- A uniformly chosen element of a non-empty list.
function Rng.pick(self: any, list: { any }): any
	local n = #list
	if n == 0 then
		error("rng:pick: empty list", 2)
	end
	return list[Rng.int(self, 1, n)]
end

-- True with probability p.
function Rng.chance(self: any, p: number): boolean
	return Rng.next(self) / TWO32 < p
end

-- Shuffles a list in place (Fisher-Yates) and returns it.
function Rng.shuffle(self: any, list: { any }): { any }
	for i = #list, 2, -1 do
		local j = Rng.int(self, 1, i)
		list[i], list[j] = list[j], list[i]
	end
	return list
end

-- An independent generator derived from this one's current state and a name. Does not advance this
-- generator, so the same name at the same state always yields the same stream.
function Rng.fork(self: any, name: string): Rng
	local x = bit32.bxor(
		hash(name),
		self.a,
		bit32.lrotate(self.b, 8),
		bit32.lrotate(self.c, 16),
		bit32.lrotate(self.d, 24)
	)
	local child = make()
	seedState(child, x)
	return child
end

-- The state as plain data: { a, b, c, d }.
function Rng.state(self: any): { number }
	return { self.a, self.b, self.c, self.d }
end

function Rng.restore(self: any, state: { number })
	self.a, self.b, self.c, self.d = state[1], state[2], state[3], state[4]
end

return rng
