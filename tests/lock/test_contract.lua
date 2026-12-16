-- lib.lock's contract: types.lua's text above "The library's own shapes" is pinned, and Lock.new holds the adapter
-- and profile to it.

local T = require("testlib")
local R = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "rig.lua")
local Types = require("lib.lock.types")
local Lock = require("lib.lock")

local CONTRACT = { api = 1, hash = 1493113678 }

--- @return string
local function source()
  local path = assert(package.searchpath("lib.lock.types", package.path))
  local f = assert(io.open(path, "rb"))
  local text = f:read("*a")
  f:close()
  return text
end

--- A 31-bit polynomial hash, which every Lua the template tests on computes alike.
local function hash(text)
  local h = 0
  for i = 1, #text do
    h = (h * 31 + text:byte(i)) % 2147483647
  end
  return h
end

T.section("the contract is pinned")
local text = source()
local cut = text:find("\n%-+\n%-%- The library's own shapes")
T.check("types.lua marks where the library's own shapes begin", cut ~= nil)
T.eq("the contract's version", Types.API, CONTRACT.api)
T.eq("the contract's text, as pinned", hash(text:sub(1, cut or #text)), CONTRACT.hash)

T.section("Lock.new holds the adapter to the contract")
local PROFILE = { api = Types.API, backend = "Backend" }
T.raises("no adapter", function()
  Lock.new(nil, PROFILE)
end, "adapter with send")
T.raises("no refresh", function()
  Lock.new({ send = function() end }, PROFILE)
end, "adapter with refresh")
T.raises("users without change", function()
  Lock.new({ send = function() end, refresh = function() end, users = { read = function() end } }, PROFILE)
end, "adapter.users needs read() and change()")
T.raises("history not a function", function()
  Lock.new({ send = function() end, refresh = function() end, history = {} }, PROFILE)
end, "adapter.history must be a function")
-- lib.lock.manage, which serves users and history, comes in a later release: until then they fail at Lock.new.
T.raises("users, until they are served", function()
  Lock.new({
    send = function() end,
    refresh = function() end,
    users = { read = function() end, change = function() end },
  }, PROFILE)
end, "not served yet")
T.raises("history, until it is served", function()
  Lock.new({ send = function() end, refresh = function() end, history = function() end }, PROFILE)
end, "not served yet")

T.section("Lock.new holds the profile to the contract")
local adapter = { send = function() end, refresh = function() end }
T.raises("no profile", function()
  Lock.new(adapter, nil)
end, "this library is API 1")
T.raises("another API", function()
  Lock.new(adapter, { api = 99, backend = "Backend" })
end, "the profile names API 99")
T.raises("no backend", function()
  Lock.new(adapter, { api = Types.API })
end, "profile.backend")
T.raises("a window that is no whole ms", function()
  Lock.new(adapter, { api = Types.API, backend = "Backend", windowMs = 0.5 })
end, "profile.windowMs")
T.raises("PIN limits upside down", function()
  Lock.new(adapter, { api = Types.API, backend = "Backend", users = { pin = { min = 8, max = 4 } } })
end, "profile.users.pin")
T.raises("commandCode not a boolean", function()
  Lock.new(adapter, { api = Types.API, backend = "Backend", commandCode = "yes" })
end, "profile.commandCode")

T.section("a good profile gets its defaults")
local lock = Lock.new(adapter, PROFILE)
T.eq("the proxy binding", lock.given.proxy, 5001)
T.eq("the window", lock.given.windowMs, 30000)
T.eq("PIN limits", lock.given.pin, { min = 4, max = 8 })
T.eq("name limit", lock.given.nameMax, 64)
T.falsy("no command code", lock.given.commandCode)
T.eq("the rig's proxy is the default", R.PROXY, lock.given.proxy)
T.finish()
