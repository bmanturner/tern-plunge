--!strict
--!nolint DeprecatedApi
-- Tiny test kit for plain `luau` test scripts: test(name, fn), assertions, done().
--
-- Bundle guard: the Tern UI bundle VM lacks some builtins the `luau` CLI has (see
-- docs/design/architecture.md). When loaded, the testkit loads the engine kernel and replaces those
-- names, in the environment of every engine module it can reach (the kernel modules, everything
-- reachable from their tables, the registry's features and methods), with stubs that error. So engine
-- code that calls them fails under test as it would in Tern. Each module has its own environment in
-- the CLI, so modules the walk cannot reach (helpers held only as upvalues) are covered by
-- `tools/test.py`'s source check; game tests can add theirs with `testkit.guard(value)`.
-- Require the testkit first in every test file.

local say = print
local fenvOf = getfenv
local withMeta = setmetatable
local info = debug.info

local BANNED_FUNCTIONS = {
	"setmetatable",
	"getmetatable",
	"rawget",
	"rawset",
	"rawequal",
	"xpcall",
	"print",
	"unpack",
	"newproxy",
	"getfenv",
	"loadstring",
	"collectgarbage",
}
local BANNED_VALUES = { "os", "debug", "coroutine", "_G", "vector", "_VERSION" }

local stubs: { [string]: any } = {}
for _, name in BANNED_FUNCTIONS do
	stubs[name] = function(...: any): any
		error(`{name} is not available in the Tern UI bundle`, 2)
	end
end
for _, name in BANNED_VALUES do
	local function refuse(): any
		error(`{name} is not available in the Tern UI bundle`, 3)
	end
	stubs[name] = withMeta({}, { __index = refuse, __newindex = refuse })
end

local guardedEnvs: { [any]: boolean } = {}
local seenValues: { [any]: boolean } = {}

local function guardEnv(env: any)
	if guardedEnvs[env] then
		return
	end
	guardedEnvs[env] = true
	for name, stub in stubs do
		pcall(function()
			env[name] = stub
		end)
	end
end

local function walk(v: any)
	local tv = type(v)
	if (tv ~= "function" and tv ~= "table") or seenValues[v] then
		return
	end
	seenValues[v] = true
	if tv == "function" then
		if (info :: any)(v, "s") ~= "[C]" then
			guardEnv(fenvOf(v))
		end
	else
		for k, x in v do
			walk(k)
			walk(x)
		end
	end
end

local testkit = {}

-- Stubs the bundle-missing builtins in the environment of every Luau function reachable from `v`.
function testkit.guard(v: any)
	walk(v)
end

walk(require("../src/plunge"))
walk(require("../src/game"))
walk(require("../src/clock"))
walk(require("../src/scene"))
walk(require("../src/entity"))
walk(require("../src/input"))
walk(require("../src/hud"))
walk(require("../src/rng"))
walk(require("../src/plaindata"))
walk(require("../src/headless"))
walk(require("../src/registry"))
walk(require("../src/restore"))

local passed = 0
local failed = 0
local failures: { string } = {}

local function show(v: any): string
	if type(v) == "string" then
		return string.format("%q", v)
	elseif type(v) == "table" then
		local parts = {}
		local keys = {}
		for k in pairs(v) do
			table.insert(keys, k)
		end
		table.sort(keys, function(a: any, b: any): boolean
			return tostring(a) < tostring(b)
		end)
		for _, k in ipairs(keys) do
			table.insert(parts, `{tostring(k)}={show(v[k])}`)
			if #parts > 12 then
				table.insert(parts, "…")
				break
			end
		end
		return "{" .. table.concat(parts, ", ") .. "}"
	end
	return tostring(v)
end

local function deepEqual(a: any, b: any, seen: { [any]: any }): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	if seen[a] == b then
		return true
	end
	seen[a] = b
	for k, v in pairs(a) do
		if not deepEqual(v, b[k], seen) then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

local function fail(msg: string?, detail: string)
	local text = if msg then `{msg}: {detail}` else detail
	error(text, 3)
end

-- Runs one named test; an error inside counts as a failure and the run goes on.
function testkit.test(name: string, fn: () -> ())
	local ok, err = pcall(fn)
	if ok then
		passed += 1
	else
		failed += 1
		local line = `FAIL {name}: {tostring(err)}`
		table.insert(failures, line)
		say(line)
	end
end

-- Deep equality (tables compared by contents).
function testkit.eq(actual: any, expected: any, msg: string?)
	if not deepEqual(actual, expected, {}) then
		fail(msg, `expected {show(expected)}, got {show(actual)}`)
	end
end

function testkit.near(actual: number, expected: number, eps: number?, msg: string?)
	local e = eps or 1e-6
	if type(actual) ~= "number" or math.abs(actual - expected) > e then
		fail(msg, `expected {expected} ± {e}, got {tostring(actual)}`)
	end
end

function testkit.truthy(v: any, msg: string?)
	if not v then
		fail(msg, `expected a truthy value, got {tostring(v)}`)
	end
end

-- Asserts that fn errors; with `pattern`, the message must contain it (plain substring).
function testkit.errors(fn: () -> (), pattern: string?)
	local ok, err = pcall(fn)
	if ok then
		fail(nil, "expected an error, none was raised")
	end
	if pattern and not string.find(tostring(err), pattern, 1, true) then
		fail(nil, `error {show(tostring(err))} does not contain {show(pattern)}`)
	end
end

-- Prints a summary; errors (non-zero exit) if any test failed.
function testkit.done()
	say(`{passed} passed, {failed} failed`)
	if failed > 0 then
		error(`{failed} test(s) failed:\n` .. table.concat(failures, "\n"), 0)
	end
end

return testkit
