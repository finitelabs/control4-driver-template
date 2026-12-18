--- The shared conformance cases: what every lock driver over lib.lock does, proved on the repo's own rigs. Each case
--- judges only what the fake proxy is told and where the rig's device ends.
---
--- test/test_lock_conformance.lua runs C.run over every rig test/lock_rigs.lua gives: a LockRigFile, as
--- test/lock_rig.lua declares it.

local F = require("c4_fixtures")
local P = require("lock_proxy_fake")
local Drivers = require("lock_drivers")
local Lock = require("lib.lock")
local log = require("lib.logging")
local persist = require("lib.persist")
local values = require("lib.values")
local Rig = require("lock_rig")

local C = {}

--- The rig interface's version (test/lock_rig.lua declares the interface).
C.RIG_VERSION = Rig.VERSION

--- The library's persist keys: a fresh load starts without them.
local LIBRARY_KEYS = { "Lock.LowBatteryDay" }

-- What the cases running installed and have not put back.
local open = {}

--- @param rig LockRig
--- @return integer
local function wait(rig)
  return (rig.settleMs or 12000) + 5000
end

--- Load the rig's driver afresh on a new clock behind a new fake proxy, and let it settle.
--- @param rig LockRig
--- @param state LockRigState|nil
--- @return LockRigHarness
local function fresh(rig, state)
  for _, key in ipairs(LIBRARY_KEYS) do
    persist:delete(key)
  end
  local clock = F.virtualClock()
  local xml = Drivers.xml(Drivers.root(), rig.folder) or ""
  local proxy = P.install(Drivers.proxyBinding(xml))
  local errors = {}
  local logError = log.error
  log.error = function(self, fmt, ...)
    errors[#errors + 1] = string.format(tostring(fmt), ...)
    return logError(self, fmt, ...)
  end
  Drivers.seedProperties(xml)
  local restoreConfig = Drivers.answerConfig(xml)
  local function restore()
    log.error = logError
    restoreConfig()
    proxy:restore()
    clock.restore()
  end
  open[#open + 1] = restore
  local h = { clock = clock, proxy = proxy, errors = errors }
  function h.done()
    for i = #open, 1, -1 do
      if open[i] == restore then
        table.remove(open, i)
        restore()
      end
    end
  end
  local before = #Lock.made
  h.device = rig.load(h, state)
  if not h.lock and #Lock.made > before then
    h.lock = Lock.made[#Lock.made]
  end
  clock.run(wait(rig))
  return h
end

--- Run `fn`, putting back whatever it installed even when it raises.
--- @param T table
--- @param name string
--- @param fn function
function C.case(T, name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  for i = #open, 1, -1 do
    open[i]()
    open[i] = nil
  end
  T.check(name .. ": the case ran to its end", ok, not ok and tostring(err) or nil)
end

--- @param T table
--- @param rig LockRig
function C.run(T, rig)
  local name = rig.name or rig.folder
  local ms = wait(rig)

  --- @param h LockRigHarness
  local function finish(h)
    T.eq(name .. ": no callback raised", h.clock.errors, {})
    T.eq(name .. ": no error was logged", h.errors, {})
    for _, n in ipairs(h.proxy.notes) do
      for k, v in pairs(n.params) do
        if type(v) ~= "string" then
          T.check(name .. ": every param is a string", false, n.cmd .. "." .. k .. " is a " .. type(v))
        end
      end
    end
    h.done()
  end

  for _, status in ipairs({ "locked", "unlocked" }) do
    T.section(string.format("%s: a lock that starts %s comes online showing it", name, status))
    C.case(T, name, function()
      local h = fresh(rig, { status = status })
      T.check(name .. ": the driver made a lock", h.lock ~= nil)
      T.eq(name .. ": the proxy shows the device's status", h.proxy.status, status)
      T.eq(name .. ": and online", h.proxy.online, "true")
      T.eq(name .. ": as INITIALIZE, not a change", #h.proxy:told("LOCK_STATUS_CHANGED"), 0)
      local history = h.lock ~= nil and h.lock.adapter.history ~= nil
      T.eq(
        name .. ": the start re-sends has_internal_history",
        h.proxy.caps.has_internal_history,
        history and "True" or "False"
      )
      T.check(name .. ": and max_users", h.proxy.caps.max_users ~= nil)
      finish(h)
    end)
  end

  for _, case in ipairs({
    { from = "unlocked", cmd = "LOCK", to = "locked" },
    { from = "locked", cmd = "UNLOCK", to = "unlocked" },
    { from = "locked", cmd = "TOGGLE", to = "unlocked" },
    { from = "unlocked", cmd = "TOGGLE", to = "locked" },
  }) do
    T.section(
      string.format("%s: %s from %s gets the lock %s, as Control4's change", name, case.cmd, case.from, case.to)
    )
    C.case(T, name, function()
      local h = fresh(rig, { status = case.from })
      h.proxy:clear()
      h.proxy:command(case.cmd)
      h.clock.run(ms)
      T.eq(name .. ": the device is " .. case.to, h.device.state().status, case.to)
      T.eq(name .. ": the proxy shows it", h.proxy.status, case.to)
      local changed = h.proxy:last("LOCK_STATUS_CHANGED") or {}
      T.eq(name .. ": not manual", changed.MANUAL, "false")
      T.eq(name .. ": by Control4", changed.SOURCE, "Control4")
      T.eq(name .. ": the command confirmed", (values:getValue("COMMAND_OUTCOME") or {}).value, "confirmed")
      finish(h)
    end)
  end

  T.section(name .. ": another hand at the door is a manual change")
  C.case(T, name, function()
    local h = fresh(rig, { status = "locked" })
    h.proxy:clear()
    h.device.set({ status = "unlocked" })
    h.clock.run(ms)
    T.eq(name .. ": the proxy shows it", h.proxy.status, "unlocked")
    T.eq(name .. ": manual", (h.proxy:last("LOCK_STATUS_CHANGED") or {}).MANUAL, "true")
    finish(h)
  end)

  T.section(name .. ": Manage Lock answers every screen, and offers only what the adapter serves")
  C.case(T, name, function()
    local h = fresh(rig, { status = "locked" })
    local adapter = h.lock and h.lock.adapter or {}
    h.proxy:clear()
    for _, request in ipairs({
      { "REQUEST_SETTINGS", "SETTINGS" },
      { "REQUEST_CUSTOM_SETTINGS", "CUSTOM_SETTINGS" },
      { "REQUEST_HISTORY", "HISTORY" },
      { "REQUEST_USERS", "USERS" },
    }) do
      h.proxy:command(request[1])
      h.clock.run(ms)
      local answer = h.proxy:last(request[2])
      T.check(name .. ": " .. request[1] .. " is answered", answer ~= nil)
    end
    T.eq(
      name .. ": History is offered with a history hook only",
      h.proxy.caps.has_internal_history,
      adapter.history ~= nil and "True" or "False"
    )
    if adapter.users == nil then
      T.eq(name .. ": no users without a users hook", h.proxy.caps.max_users, "0")
    else
      local users = h.proxy:last("USERS") or {}
      T.check(name .. ": USERS is the users list", tostring(users._):match("^<lock_users>") ~= nil)
    end
    finish(h)
  end)

  T.section(name .. ": a lost connection takes no command, and the lock comes back")
  C.case(T, name, function()
    local h = fresh(rig, { status = "locked" })
    h.device.drop()
    h.clock.run(ms)
    T.eq(name .. ": the proxy shows unknown", h.proxy.status, "unknown")
    T.eq(name .. ": and offline", h.proxy.online, "false")
    h.proxy:command("UNLOCK")
    h.clock.run(ms)
    T.eq(name .. ": the device did not move", h.device.state().status, "locked")
    h.device.back()
    h.clock.run(ms)
    T.eq(name .. ": back online", h.proxy.online, "true")
    T.eq(name .. ": showing the device's status", h.proxy.status, "locked")
    finish(h)
  end)
end

return C
