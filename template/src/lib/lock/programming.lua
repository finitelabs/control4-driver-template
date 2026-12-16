--- The lock's programming: the same events and conditionals, under the same names, in every lock driver. They are
--- made at start through lib.events and lib.conditionals, so a driver.xml declares none.

local Events = require("lib.events")
local Conditionals = require("lib.conditionals")

local Programming = {}

--- The namespace every lock's events and conditionals live in.
Programming.NAMESPACE = "lock"

--- The events, in the order Composer lists them. Locked and Unlocked are the proxy's: every LOCK_STATUS_CHANGED to
--- a new status fires its Locked or Unlocked, and LockedManually or LockedProxy (UnlockedManually, UnlockedProxy) as
--- MANUAL says. Jammed is the proxy's Fault, which fires on the change to fault.
--- @type { key: string, name: string, description: string }[]
Programming.EVENTS = {
  { key = "online", name = "Online", description = "When NAME comes online" },
  { key = "offline", name = "Offline", description = "When NAME goes offline" },
  { key = "low_battery", name = "Low battery", description = "When NAME's battery is low, at most once a day" },
  { key = "confirmed", name = "Command confirmed", description = "When NAME gets where Control4 asked" },
  { key = "failed", name = "Command failed", description = "When NAME does not get where Control4 asked" },
  {
    key = "code_used",
    name = "Code used",
    description = "When someone uses their code at NAME. LAST_CODE_USER and LAST_CODE_ACTION say who, and what it did",
  },
}

--- The conditionals: each statement, and what it tests in the lock's state.
--- @type { key: string, statement: string, test: fun(lock: Lock): boolean }[]
Programming.CONDITIONALS = {
  {
    key = "online",
    statement = "is online",
    test = function(lock)
      return lock.online
    end,
  },
  {
    key = "locked",
    statement = "is locked",
    test = function(lock)
      return lock.online and lock.settled == "locked"
    end,
  },
  {
    key = "unlocked",
    statement = "is unlocked",
    test = function(lock)
      return lock.online and lock.settled == "unlocked"
    end,
  },
  {
    key = "jammed",
    statement = "is jammed",
    test = function(lock)
      return lock.online and lock.settled == "jammed"
    end,
  },
  {
    key = "low_battery",
    statement = "has low battery",
    test = function(lock)
      return lock.online and lock.battery.low == true
    end,
  },
}

--- Events an earlier version made, which the proxy now fires instead.
Programming.RETIRED = { "locked", "unlocked", "jammed" }

--- From OnDriverLateInit: restore the events saved before, drop the retired ones, then make or update each.
--- @param lock Lock
function Programming.start(lock)
  Events:restoreEvents()
  for _, key in ipairs(Programming.RETIRED) do
    Events:deleteEvent(Programming.NAMESPACE, key)
  end
  for _, event in ipairs(Programming.EVENTS) do
    Events:getOrAddEvent(Programming.NAMESPACE, event.key, event.name, event.description)
  end
  for _, c in ipairs(Programming.CONDITIONALS) do
    Conditionals:upsertConditional(Programming.NAMESPACE, c.key, {
      type = "SIMPLE",
      condition_statement = c.statement,
      description = "NAME " .. c.statement,
    }, function()
      return c.test(lock)
    end)
  end
end

--- Fire the event `key`.
--- @param key string
function Programming.fire(key)
  Events:fire(Programming.NAMESPACE, key)
end

return Programming
