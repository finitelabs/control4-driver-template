-- The lock library's own test rig: a virtual clock, what each binding was told, the events fired by key, the
-- driver's properties, and a fake adapter that records what it is sent. dofile it from a test in this folder.

require("c4_shim")

local F = require("c4_fixtures")
local Events = require("lib.events")
local persist = require("lib.persist")
local values = require("lib.values")
local Types = require("lib.lock.types")
local Programming = require("lib.lock.programming")

local R = {}

R.PROXY, R.RELAY = 5001, 10

R.clock = F.virtualClock()

--- Every notify, in order: { id, cmd, params, secret }.
R.sent = {}
C4.SendToProxy = function(_, id, cmd, params)
  R.sent[#R.sent + 1] = { id = id, cmd = cmd, params = params }
end

--- The proxy's device and the LockStatus it shows (variable 1000): nil as after a Director restart, kept across a
--- driver update. Each LOCK_STATUS notice sets it, as the proxy does.
R.PROXY_DEVICE, R.shown, R.shownBand = 9001, nil, nil
C4.GetProxyDevices = function()
  return R.PROXY_DEVICE
end
C4.GetDeviceVariable = function(_, device, variable)
  if device == R.PROXY_DEVICE and variable == 1000 then
    return R.shown
  elseif device == R.PROXY_DEVICE and variable == 1001 then
    return R.shownBand
  end
end
local sendToProxy = C4.SendToProxy
C4.SendToProxy = function(self, id, cmd, params, ...)
  if id == R.PROXY and (cmd == "LOCK_STATUS_INITIALIZE" or cmd == "LOCK_STATUS_CHANGED") then
    R.shown = params.LOCK_STATUS
  elseif id == R.PROXY and cmd == "BATTERY_STATUS_CHANGED" then
    R.shownBand = params.BATTERY_STATUS
  end
  return sendToProxy(self, id, cmd, params, ...)
end

-- Director keeps Properties as the driver last set them.
C4.UpdateProperty = function(_, name, value)
  Properties[name] = value
end

--- Every event fired, by its lock key, in order.
R.fired = {}
C4.FireEventByID = function(_, eventId)
  for key, event in pairs(Events:getEvents()[Programming.NAMESPACE] or {}) do
    if event.eventId == eventId then
      R.fired[#R.fired + 1] = key
      return
    end
  end
  R.fired[#R.fired + 1] = "event " .. tostring(eventId)
end

--- Every log line, at every level.
R.logs = {}
local log = require("lib.logging")
for _, level in ipairs({ "fatal", "error", "warn", "info", "debug", "trace", "ultra" }) do
  local original = log[level]
  log[level] = function(self, fmt, ...)
    local ok, line = pcall(string.format, tostring(fmt), ...)
    R.logs[#R.logs + 1] = ok and line or tostring(fmt)
    if original then
      return original(self, fmt, ...)
    end
  end
end

--- The properties a lock driver.xml declares, as Composer holds them.
local function seedProperties()
  for _, name in ipairs({
    "Lock State",
    "Battery",
    "Low Battery",
    "Last Update",
    "Command Outcome",
    "User Codes",
    "Last Command Result",
  }) do
    Properties[name] = ""
  end
  Properties["Lock Code"] = ""
end

--- Forget everything told, fired and logged, and the state libraries keep.
function R.clear()
  for _, list in ipairs({ R.sent, R.fired, R.logs }) do
    for i = #list, 1, -1 do
      list[i] = nil
    end
  end
end

--- A fresh process's worth of state: nothing saved, nothing told.
function R.fresh()
  persist:delete("Lock.LowBatteryDay")
  values:reset()
  Events:reset()
  R.clear()
  R.shown, R.shownBand = nil, nil
  seedProperties()
end

--- A fake adapter that records each command and refresh. `answer` ("accepted" by default, false for none) is given
--- to each command at once, from inside send.
--- @param opts { answer: string|false|nil }|nil
function R.adapter(opts)
  opts = opts or {}
  local a = { sent = {}, refreshes = 0 }
  function a.send(self, cmd)
    self.sent[#self.sent + 1] = cmd
    if opts.answer ~= false and self.lock then
      self.lock:answered(cmd.id, opts.answer or "accepted")
    end
  end
  function a.refresh(self)
    self.refreshes = self.refreshes + 1
  end
  return a
end

--- A lock over a fake adapter, not yet started, in a fresh process's state.
--- @param profile table|nil Fields over { api, backend = "Backend" }.
--- @param adapter table|nil Defaults to R.adapter().
--- @return Lock lock
--- @return table adapter
function R.new(profile, adapter)
  -- The lock before this one stops: its open commands and held change would otherwise end into this one's
  -- events and notifies.
  if R.current then
    R.current:stop()
  end
  R.fresh()
  local Lock = require("lib.lock")
  adapter = adapter or R.adapter()
  local p = { api = Types.API, backend = "Backend" }
  for k, v in pairs(profile or {}) do
    p[k] = v
  end
  local lock = Lock.new(adapter, p)
  adapter.lock = lock
  R.current = lock
  return lock, adapter
end

--- A started lock over a fake adapter.
--- @param profile table|nil Fields over { api, backend = "Backend" }.
--- @param adapter table|nil Defaults to R.adapter().
--- @return Lock lock
--- @return table adapter
function R.lock(profile, adapter)
  local lock
  lock, adapter = R.new(profile, adapter)
  lock:start()
  return lock, adapter
end

--- The notifies to `binding` (the proxy by default) named `cmd`, in order.
function R.told(cmd, binding)
  local out = {}
  for _, s in ipairs(R.sent) do
    if s.id == (binding or R.PROXY) and s.cmd == cmd then
      out[#out + 1] = s.params
    end
  end
  return out
end

--- Let a change nothing names reach the proxy: the hold for a trailing code use ends.
function R.hold()
  R.clock.run(require("lib.lock.sources").HOLD_MS)
end

--- The last notify to the proxy named `cmd`, or nil.
function R.last(cmd, binding)
  local all = R.told(cmd, binding)
  return all[#all]
end

--- The names of the notifies to the proxy, in order.
function R.order(binding)
  local out = {}
  for _, s in ipairs(R.sent) do
    if s.id == (binding or R.PROXY) then
      out[#out + 1] = s.cmd
    end
  end
  return out
end

--- How many times `key` fired.
function R.count(key)
  local n = 0
  for _, k in ipairs(R.fired) do
    if k == key then
      n = n + 1
    end
  end
  return n
end

--- The capabilities the proxy was told, by name, the last value of each.
--- @return table<string, string>
function R.caps()
  local out = {}
  for _, params in ipairs(R.told("CAPABILITY_CHANGED")) do
    out[params.NAME] = params.VALUE
  end
  return out
end

--- Check that no timer callback raised: the virtual clock keeps what one raised rather than failing the test.
--- Call it before T.finish().
--- @param T table testlib
function R.noTimerErrors(T)
  T.eq("no timer callback raised", R.clock.errors, {})
end

--- A command from the proxy.
function R.proxy(cmd, params, binding)
  ReceivedFromProxy(binding or R.PROXY, cmd, params or {})
end

--- A variable's value.
function R.var(name)
  local record = values:getValue(name)
  return record and record.value
end

return R
