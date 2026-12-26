--- The lock library: one Control4 lock over a driver's adapter. lib.lock.types is the contract.
---
--- Each part owns its state: the Ledger (commands against reports), Sources (who changed the lock), Battery (its
--- band and the daily alert), LockProxy (what the proxy and the relay were told), Surface (the properties and
--- variables) and Programming (the events and conditionals). Lock routes each event to its part.
---
--- A connection's states, and what moves it:
---   made      --start-->                 offline (the proxy is told so, and the device asked)
---   offline   --a report-->              online (LOCK_STATUS_INITIALIZE, ONLINE_CHANGED true)
---   online    --lost(), reset-->         offline (the commands end; the status is unknown)
---   any       --stop-->                  stopped (nothing more is told or fired; the proxy keeps its status)
--- Commands reach the adapter only while online with a known status. A report before start, or one made inside
--- send or refresh, waits and is taken in order once the library is free.

local log = require("lib.logging")
local Types = require("lib.lock.types")
local Ledger = require("lib.lock.ledger")
local Sources = require("lib.lock.sources")
local Battery = require("lib.lock.battery")
local LockProxy = require("lib.lock.proxy")
local Surface = require("lib.lock.surface")
local Programming = require("lib.lock.programming")
local Handlers = require("lib.lock.handlers")

require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")
require("lib.utils")

local ADAPTER_METHODS = { "send", "refresh" }

local STATUSES = { locked = true, unlocked = true, jammed = true, unknown = true }
local MOVING = { locking = true, unlocking = true }
local ANSWERS = { accepted = true, refused = true, invalid_code = true }

--- LAST_CODE_ACTION for each code-use operation.
local CODE_ACTION = { lock = "Locked", unlock = "Unlocked" }

--- LAST_ACTION_DESCRIPTION for a change to `status` that `who` made.
--- @param status LockStatus
--- @param who string
--- @return string
local function madeBy(status, who)
  return Types.LABEL[status] .. " by " .. who
end

--- The Lock Code a command carries: 1 to 64 characters, none of them a control character.
--- @param code any
--- @return string|nil
local function validCode(code)
  if type(code) == "string" and #code > 0 and #code <= 64 and not code:find("%c") then
    return code
  end
  return nil
end

--- Why the lock wanted another code than the Lock Code it was sent, if any was.
--- @param code any
--- @return string
local function codeReason(code)
  if validCode(code) then
    return "the lock refused the code: check Lock Code in Properties"
  elseif type(code) == "string" and code ~= "" then
    return "Lock Code in Properties was not sent: it must be 1 to 64 characters, without control characters"
  end
  return "the lock needs a code: enter Lock Code in Properties"
end

--- @param v any
--- @return boolean
local function positiveInteger(v)
  return type(v) == "number" and v % 1 == 0 and v > 0
end

--- The profile, checked, with its defaults filled.
--- @param profile LockProfile
--- @return table|nil given
--- @return string[] errors
local function given(profile)
  local errors = {}
  local function check(ok, message)
    if not ok then
      errors[#errors + 1] = message
    end
  end
  check(type(profile.backend) == "string" and profile.backend ~= "", "profile.backend must name the lock's backend")
  check(profile.proxy == nil or positiveInteger(profile.proxy), "profile.proxy must be a binding id")
  check(profile.windowMs == nil or positiveInteger(profile.windowMs), "profile.windowMs must be a whole ms above 0")
  check(profile.relay == nil or positiveInteger(profile.relay), "profile.relay must be a binding id")
  check(profile.commandCode == nil or type(profile.commandCode) == "boolean", "profile.commandCode must be a boolean")
  check(
    profile.unexplainedManual == nil or type(profile.unexplainedManual) == "boolean",
    "profile.unexplainedManual must be a boolean"
  )
  local users = profile.users or {}
  check(type(users) == "table", "profile.users must be a table")
  local pin = type(users) == "table" and users.pin or nil
  local pinMin, pinMax = 4, 8
  if pin ~= nil then
    check(
      type(pin) == "table" and positiveInteger(pin.min) and positiveInteger(pin.max) and pin.min <= pin.max,
      "profile.users.pin must be { min, max } digits, min at most max"
    )
    if type(pin) == "table" then
      pinMin, pinMax = pin.min, pin.max
    end
  end
  local nameMax = type(users) == "table" and users.nameMax or nil
  check(nameMax == nil or positiveInteger(nameMax), "profile.users.nameMax must be a whole number above 0")
  if #errors > 0 then
    return nil, errors
  end
  return {
    backend = profile.backend,
    proxy = profile.proxy or 5001,
    windowMs = profile.windowMs or 30000,
    relay = profile.relay,
    commandCode = profile.commandCode == true,
    unexplainedManual = profile.unexplainedManual ~= false,
    pin = { min = pinMin, max = pinMax },
    nameMax = nameMax or 64,
  },
    errors
end

--- One Control4 lock over one adapter.
--- @class Lock
--- @field adapter LockAdapter
--- @field given table The profile, checked, with its defaults.
--- @field started boolean
--- @field stopped boolean|nil The driver is going away: see stop().
--- @field online boolean
--- @field everOnline boolean The lock has been online since start: the next change of it fires an event.
--- @field settled LockStatus The status the proxy shows; kept while the lock moves.
--- @field moving LockMoving|nil
--- @field inside boolean The library is inside send or refresh: a report made now waits.
--- @field waiting LockReport[]
--- @field ledger LockLedger
--- @field sources LockSourceTracker
--- @field held { status: LockStatus, before: LockStatus, params: table, set: boolean|nil }|nil A change the proxy is
---   not yet told of, held for its source; `before` is the status a toggle acts on until then. With `set` it follows an
---   unreadable status, so it only sets the status unless a code use makes it a change.
--- @field holdTimer string
--- @field battery LockBattery
--- @field proxy LockProxy
--- @field manager table Manage Lock: Users and History over the adapter's hooks, and Settings.
local Lock = {}
Lock.__index = Lock

Lock.API = Types.API

--- The locks made in this Lua process, in order.
--- @type Lock[]
Lock.made = {}

--- Create the lock and own its bindings. Call it once, at the driver chunk's top level.
--- @param adapter LockAdapter
--- @param profile LockProfile
--- @return Lock
function Lock.new(adapter, profile)
  for _, method in ipairs(ADAPTER_METHODS) do
    if type(adapter) ~= "table" or type(adapter[method]) ~= "function" then
      error(string.format("lib.lock: Lock.new needs an adapter with %s()", method), 2)
    end
  end
  if type(profile) ~= "table" or profile.api ~= Types.API then
    error(
      string.format(
        "lib.lock: the profile names API %s and this library is API %d",
        tostring(type(profile) == "table" and profile.api or nil),
        Types.API
      ),
      2
    )
  end
  local checked, errors = given(profile)
  if not checked then
    error("lib.lock: " .. table.concat(errors, "; "), 2)
  end
  if adapter.users ~= nil then
    local users = adapter.users
    if type(users) ~= "table" or type(users.read) ~= "function" or type(users.change) ~= "function" then
      error("lib.lock: adapter.users needs read() and change()", 2)
    end
  end
  if adapter.history ~= nil and type(adapter.history) ~= "function" then
    error("lib.lock: adapter.history must be a function", 2)
  end
  local self = setmetatable({
    adapter = adapter,
    given = checked,
    started = false,
    online = false,
    everOnline = false,
    settled = "unknown",
    inside = false,
    waiting = {},
    sources = Sources.tracker(),
  }, Lock)
  self.ledger = Ledger.new(checked.windowMs, function()
    return self.settled
  end, function(request, reason)
    self:_moved(request, reason)
  end)
  self.holdTimer = self.ledger.timer .. ".hold"
  self.battery = Battery.new(function()
    Programming.fire("low_battery")
  end, adapter.lowBattery and function(percent)
    adapter.lowBattery(adapter, percent)
  end or nil)
  self.proxy = LockProxy.new(checked.proxy, checked.relay)
  self.manager = require("lib.lock.manage").new(self)
  Handlers.register(self)
  Lock.made[#Lock.made + 1] = self
  return self
end

-----------------------------------------------------------------------------------------------------
-- The driver's calls
-----------------------------------------------------------------------------------------------------

--- From OnDriverLateInit: make the programming and variables, tell the proxy the lock is offline and what it
--- offers, and ask the device. Reports given before it are taken then, in order.
function Lock:start()
  -- As a fresh load: the proxy, which keeps its capabilities across a driver update, is told everything again,
  -- and the first report after start fires no Online.
  self.stopped = false
  self.proxy.silent = false
  self.proxy:forget()
  self.proxy:readShown()
  self.everOnline = false
  if self.online then
    -- Started again, as Director does on a driver update: the lock is offline until its next report.
    self:_offline("the driver started again")
  end
  self.started = true
  Programming.start(self)
  Surface.start()
  Surface.status("unknown", "Unknown", false)
  -- Battery and Low Battery read Unknown until a report carries a reading, not driver.xml's empty default.
  Surface.battery(self.battery.percent, self.battery.low)
  self.proxy:online(false)
  self.proxy:capability("has_internal_history", self.adapter.history ~= nil)
  self.manager:start()
  self:_refresh()
end

--- One device state.
--- @param report LockReport
function Lock:report(report)
  if type(report) ~= "table" or not STATUSES[report.status] then
    log:error("Lock:report: the report is dropped: status must be locked, unlocked, jammed or unknown")
    return
  elseif report.moving ~= nil and not MOVING[report.moving] then
    log:error("Lock:report: the report is dropped: moving must be locking, unlocking or nil")
    return
  end
  if self.stopped then
    return
  elseif not self.started or self.inside then
    self.waiting[#self.waiting + 1] = report
    return
  end
  Surface.heard()
  local first = not self.online
  if first then
    self.online = true
    self.proxy:online(true)
    if self.everOnline then
      Programming.fire("online")
    end
    self.everOnline = true
  end
  if report.moving then
    if first then
      -- Where it is moving from is where it settled, so its settling reads as the change it is.
      self.settled = report.status
    end
    self:_movement(report.moving, first)
  else
    self:_status(report.status, report.by, first)
  end
  self:_battery(report.battery, report.lowBattery)
  self.manager:reported(first)
  self:_takeWaiting()
end

--- The device's answer to command `id`.
--- @param id integer
--- @param answer LockAnswer
--- @param reason string|nil
function Lock:answered(id, answer, reason)
  if self.stopped then
    return
  elseif not ANSWERS[answer] then
    log:error("Lock:answered: %s is not an answer: accepted, refused or invalid_code", tostring(answer))
    return
  end
  if answer == "invalid_code" and reason == nil then
    reason = codeReason(Properties and Properties["Lock Code"])
  end
  self.ledger:answered(id, answer, reason or (answer == "refused" and "the lock refused it" or nil))
end

--- A code use: `user` used their code at the lock.
--- @param user string
--- @param operation LockCodeOperation
function Lock:used(user, operation)
  user = Sources.clean(user)
  if not user or self.stopped then
    return
  end
  if self.sources:used(user, operation, C4:GetTime()) and self.held then
    -- The change held for its source was this use's.
    self.held.params.SOURCE = user
    self.held.params.LAST_ACTION_DESCRIPTION = madeBy(self.held.status, user)
    self.held.set = nil
    self:_release()
  end
  Surface.code(user, CODE_ACTION[operation] or "Used")
  Programming.fire("code_used")
end

--- The adapter now speaks for another lock. Nothing kept of the last one stays: its status, battery reading and
--- low-battery alert of the day, code uses, users and History. The proxy keeps showing the last battery band until
--- the new lock reports a battery, as it has no band for none. Call it as soon as the adapter's hooks reach the new
--- lock, before its first report.
function Lock:rebound()
  if self.stopped then
    return
  end
  -- A change held for its source, and reports waiting for start, were the last lock's.
  self.held = nil
  self.waiting = {}
  CancelTimer(self.holdTimer)
  if self.online then
    self:_offline("another lock was chosen")
    Programming.fire("offline")
  end
  self.sources = Sources.tracker()
  self.battery:forget()
  self.proxy.told.band = nil
  Surface.battery(nil, nil)
  Surface.code("", "")
  self.manager:forget()
end

--- The backend's users changed outside Control4.
function Lock:usersChanged()
  if self.stopped then
    return
  end
  self.manager:usersChanged()
end

--- The connection is gone. Idempotent.
function Lock:lost()
  if self.stopped then
    return
  elseif not self.online then
    -- What the lost connection reported before the library could take it is not the lock's state.
    self.waiting = {}
    return
  end
  self:_offline("the lock went offline")
  Programming.fire("offline")
end

--- Reset Driver: the commands end, the lock is offline until the next report, and the device is asked.
function Lock:reset()
  if self.stopped then
    return
  elseif self.online then
    self:_offline("the driver was reset")
    Programming.fire("offline")
  end
  self:_refresh()
end

--- From OnDriverDestroyed, before anything that unbinds the device: the driver is going away, as at a driver
--- update, so the library tells the proxy and the relay nothing more and fires nothing. The proxy keeps the status
--- it shows for the next load, where a loss told now would become an unknown status and a History entry.
function Lock:stop()
  self.stopped = true
  self.held = nil
  CancelTimer(self.holdTimer)
  self.proxy.silent = true
  CancelTimer(self.ledger.timer)
end

-----------------------------------------------------------------------------------------------------
-- The handlers' entry points
-----------------------------------------------------------------------------------------------------

--- A lock command from Control4: "lock", "unlock" or "toggle".
--- @param action "lock"|"unlock"|"toggle"
function Lock:command(action)
  local reason
  local op = action
  if self.stopped then
    return
  elseif not self.started or not self.online then
    reason = "the lock is offline"
  elseif action == "toggle" then
    -- The Door Lock sends TOGGLE on every tap, and each acts on the status the app shows: where the lock last
    -- settled, since the proxy is told nothing while the lock moves, or before a change held for its source,
    -- which the proxy is not yet told of. Neither a command still open nor a movement is reversed, as a cloud
    -- backend may carry out the first command and drop a second.
    local shown = self.held and self.held.before or self.settled
    if shown == "locked" then
      op = "unlock"
    elseif shown == "unlocked" or shown == "jammed" then
      op = "lock"
    else
      reason = "the lock's state is unknown"
    end
  elseif self.settled == "unknown" and not self.moving then
    reason = "the lock's state is unknown"
  end
  if reason then
    log:info("Lock: %s refused: %s", action, reason)
    Surface.outcome("failed: " .. reason)
    Programming.fire("failed")
    return
  end
  --- @cast op LockOp
  local request = self.ledger:ask(op, self.moving ~= nil)
  local cmd = { id = request.id, op = op }
  if self.given.commandCode then
    cmd.code = validCode(Properties and Properties["Lock Code"])
  end
  self.ledger:sent(request)
  self:_call("send", cmd)
end

--- A Manage Lock command. Returns what the proxy's request returns.
--- @param command string
--- @param params table
--- @return any
function Lock:manage(command, params)
  if self.stopped then
    return nil
  end
  return self.manager:handle(command, params)
end

-----------------------------------------------------------------------------------------------------
-- The parts' follow-up
-----------------------------------------------------------------------------------------------------

--- The lock moves. The proxy keeps the settled status and names the movement.
--- @private
--- @param moving LockMoving
--- @param first boolean
function Lock:_movement(moving, first)
  if not first and self.moving == moving then
    return
  end
  self.moving = moving
  local label = Types.LABEL[moving]
  -- Only the first report tells the proxy of a movement. A LOCK_STATUS_CHANGED whose status is unchanged adds a
  -- History entry for the status it names, so a lock starting to unlock would read as locked again there; the
  -- proxy keeps where the lock settled until it settles again. Lock State still names the movement.
  if first then
    self.proxy:status(true, { LOCK_STATUS = Types.PROXY_STATUS[self.settled], LAST_ACTION_DESCRIPTION = label })
    self.proxy:relayState(self.settled, false)
  end
  Surface.status(self.settled, label, true)
end

--- The lock settled at `status`.
--- @private
--- @param status LockStatus
--- @param by string|nil
--- @param first boolean
function Lock:_status(status, by, first)
  self:_release()
  local before, wasMoving = self.settled, self.moving
  self.moving = nil
  self.settled = status
  local label = Types.LABEL[status]
  local params = { LOCK_STATUS = Types.PROXY_STATUS[status], LAST_ACTION_DESCRIPTION = label }
  if first then
    -- The first state after start or reconnection sets the status without a change, and fires nothing.
    self.proxy:status(true, params)
    self.proxy:relayState(status, false)
    Surface.status(status, label, true)
    return
  end
  if status == before then
    if wasMoving then
      -- A movement that settled back where it began confirms a request for where it is, sent while it moved, and
      -- ends the rest of what Control4 asked for. The proxy was never told of the movement, so it is told
      -- nothing: an unchanged status would add a History entry.
      self.ledger:settled(status)
      self.ledger:fail("the lock went back to " .. label:lower())
      Surface.status(status, label, true)
    end
    return
  end
  if status == "jammed" then
    self.ledger:fail("the lock jammed")
  elseif status == "locked" or status == "unlocked" then
    local commanded = self.ledger:settled(status)
    params.MANUAL = (commanded or not self.given.unexplainedManual) and "false" or "true"
    if commanded then
      params.SOURCE = "Control4"
      -- A code use the lock reported just before is not this change's, and names no later one.
      self.sources:reset()
    else
      local who = self.sources:source(status, C4:GetTime()) or Sources.clean(by)
      params.SOURCE = who or self.given.backend
      if who then
        params.LAST_ACTION_DESCRIPTION = madeBy(status, who)
      elseif before == "unknown" and not wasMoving then
        -- The lock said nothing usable before this, a movement included, so it may have been here all along: the
        -- status is set, as the first one is, and no manual change is told unless a code use reported just after
        -- shows there was one. The proxy waits for that too: told both, it would add two History entries, and
        -- fire nothing for the change to a status it already shows. A toggle meanwhile acts on the new status,
        -- as the old one says nothing.
        self:_hold({ status = status, before = status, params = params, set = true })
        self.proxy:relayState(status, false)
        Surface.status(status, label, true)
        return
      else
        -- Nothing names it yet: a code use the backend reports just after may. The proxy is told once the use
        -- comes or the hold ends, so History has one entry with the right name; the rest shows the change now.
        self:_hold({ status = status, before = before, params = params })
        self.proxy:relayState(status, true)
        Surface.status(status, label, true)
        return
      end
    end
  end
  self.proxy:status(false, params)
  self.proxy:relayState(status, true)
  Surface.status(status, label, true)
end

--- Hold a change for a code use reported just after it.
--- @private
function Lock:_hold(held)
  self.held = held
  SetTimer(self.holdTimer, Sources.HOLD_MS, function()
    self:_release()
  end)
end

--- Tell the proxy of the change held for its source, if one is.
--- @private
function Lock:_release()
  local held = self.held
  if not held then
    return
  end
  self.held = nil
  CancelTimer(self.holdTimer)
  if held.set then
    local label = Types.LABEL[held.status]
    self.proxy:status(true, { LOCK_STATUS = held.params.LOCK_STATUS, LAST_ACTION_DESCRIPTION = label })
  else
    self.proxy:status(false, held.params)
  end
end

--- @private
--- @param percent number|nil
--- @param low boolean|nil
function Lock:_battery(percent, low)
  self.battery:heard(percent, low)
  if self.battery.band then
    self.proxy:battery(self.battery.band)
  end
  Surface.battery(self.battery.percent, self.battery.low)
end

--- @private
--- @param reason string
function Lock:_offline(reason)
  -- The change held for its source happened: the proxy hears of it before the loss.
  self:_release()
  self.online = false
  self.moving = nil
  self.settled = "unknown"
  self.ledger:fail(reason)
  self.sources:reset()
  -- What the dead connection reported meanwhile is not the lock's state.
  self.waiting = {}
  self.manager:offline()
  self.proxy:status(true, { LOCK_STATUS = "unknown", LAST_ACTION_DESCRIPTION = "Unavailable" })
  self.proxy:online(false)
  Surface.status("unknown", "Unavailable", false)
end

--- A request's outcome moved: the newest one shows, and each end fires its event.
--- @private
--- @param request LockRequest
--- @param reason string|nil
function Lock:_moved(request, reason)
  if request.id == self.ledger.nextId - 1 then
    Surface.outcome(request.outcome .. (reason and (": " .. reason) or ""))
  end
  if request.outcome == "confirmed" then
    Programming.fire("confirmed")
  elseif request.outcome == "failed" or request.outcome == "expired" then
    Programming.fire("failed")
  end
end

--- Call an adapter method. Reports it makes meanwhile wait until it returns.
--- @private
--- @param method "send"|"refresh"
--- @param arg any
function Lock:_call(method, arg)
  local was = self.inside
  self.inside = true
  local ok, err = pcall(self.adapter[method], self.adapter, arg)
  if not ok then
    log:error("Lock: adapter:%s raised: %s", method, tostring(err))
  end
  self.inside = was
  if not was then
    self:_takeWaiting()
  end
end

--- @private
function Lock:_refresh()
  self:_call("refresh")
end

--- Take the reports that waited, in order.
--- @private
function Lock:_takeWaiting()
  while self.started and not self.inside and #self.waiting > 0 do
    self:report(table.remove(self.waiting, 1))
  end
end

return Lock
