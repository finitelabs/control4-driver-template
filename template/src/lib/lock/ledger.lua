--- The lock's commands against its reports. Each command Control4 makes is a request for a status; a change to that
--- status within the window is Control4's, and confirms it. A request moves queued, pending, then confirmed,
--- failed or expired, and each move is told once.
---
--- A request waits for a change only when one is coming: the lock is elsewhere, or another request still moves it.
--- One for where the lock already is confirms on the device's acceptance. A jam ends every request, and so does a
--- movement that settles back where it began.

local log = require("lib.logging")

require("drivers-common-public.global.timer")

local Ledger = {}
Ledger.__index = Ledger

--- @class LockLedger
--- @field windowMs integer
--- @field requests LockRequest[] Open requests, oldest first.
--- @field nextId integer
--- @field moved fun(request: LockRequest, reason: string|nil) Told each time a request's outcome moves.
--- @field status fun(): LockStatus The lock's settled status now.
--- @field timer string The expiry timer's name.

--- The status each op asks for.
local STATUS = { lock = "locked", unlock = "unlocked" }

local made = 0

--- A copy of `list`, to walk while moving requests out of it.
--- @generic T
--- @param list T[]
--- @return T[]
local function copy(list)
  local out = {}
  for i, v in ipairs(list) do
    out[i] = v
  end
  return out
end

--- @param windowMs integer
--- @param status fun(): LockStatus
--- @param moved fun(request: LockRequest, reason: string|nil)
--- @return LockLedger
function Ledger.new(windowMs, status, moved)
  made = made + 1
  return setmetatable({
    windowMs = windowMs,
    requests = {},
    nextId = 1,
    moved = moved,
    status = status,
    timer = "Lock.ledger." .. made,
  }, Ledger)
end

--- @private
--- @param request LockRequest
--- @param outcome LockOutcome
--- @param reason string|nil
function Ledger:_move(request, outcome, reason)
  request.outcome = outcome
  if outcome ~= "queued" and outcome ~= "pending" then
    for i, open in ipairs(self.requests) do
      if open == request then
        table.remove(self.requests, i)
        break
      end
    end
  end
  self.moved(request, reason)
  self:_arm()
end

--- A request for `op`, made now. `moving` is the lock in motion; with no request open, a lock already where it
--- is asked to be waits for no change.
--- @param op LockOp
--- @param moving boolean
--- @return LockRequest
function Ledger:ask(op, moving)
  local status = STATUS[op]
  local now = C4:GetTime()
  local others = false
  for _, open in ipairs(self.requests) do
    others = others or (open.waits and now - open.at <= self.windowMs)
  end
  --- @type LockRequest
  local request = {
    id = self.nextId,
    op = op,
    status = status,
    at = now,
    outcome = "queued",
    waits = self.status() ~= status or moving or others,
  }
  self.nextId = self.nextId + 1
  self.requests[#self.requests + 1] = request
  self.moved(request)
  return request
end

--- The request was refused before it was sent.
--- @param request LockRequest
--- @param reason string
function Ledger:refuse(request, reason)
  self:_move(request, "failed", reason)
end

--- The request went to the adapter.
--- @param request LockRequest
function Ledger:sent(request)
  if request.outcome == "queued" then
    self:_move(request, "pending")
  end
end

--- @param id integer
--- @return LockRequest|nil
function Ledger:find(id)
  for _, open in ipairs(self.requests) do
    if open.id == id then
      return open
    end
  end
  return nil
end

--- The newest open request made within the window, if any.
--- @return LockRequest|nil
function Ledger:latest()
  local now = C4:GetTime()
  for i = #self.requests, 1, -1 do
    local open = self.requests[i]
    if now - open.at <= self.windowMs then
      return open
    end
  end
  return nil
end

--- The device's answer to request `id`. A request for where the lock already is confirms on acceptance.
--- @param id integer
--- @param answer LockAnswer
--- @param reason string|nil
--- @return LockRequest|nil request The open request it named.
function Ledger:answered(id, answer, reason)
  local request = self:find(id)
  if not request then
    log:debug("Lock: an answer to command %s, which is no longer open", tostring(id))
    return nil
  end
  if answer == "accepted" then
    if not request.waits and self.status() == request.status then
      self:_move(request, "confirmed")
    end
  else
    self:_move(request, "failed", reason)
  end
  return request
end

--- The lock settled at `status`. True when the change is Control4's: an open request for it, made within the
--- window, which it confirms. Earlier requests for the other status end failed, as the lock is past them.
--- @param status LockStatus "locked" or "unlocked"
--- @return boolean commanded
function Ledger:settled(status)
  local now, commanded = C4:GetTime(), false
  for _, open in ipairs(copy(self.requests)) do
    if open.status == status and open.waits and now - open.at <= self.windowMs then
      commanded = true
      self:_move(open, "confirmed")
    end
  end
  return commanded
end

--- A jam, or a movement that settled back where it began: every open request ends failed.
--- @param reason string
function Ledger:fail(reason)
  for _, open in ipairs(copy(self.requests)) do
    self:_move(open, "failed", reason)
  end
end

--- Every open request ends failed, quietly as to the lock: at a loss or Reset Driver.
--- @param reason string
function Ledger:reset(reason)
  self:fail(reason)
  CancelTimer(self.timer)
end

--- Arm the expiry for the oldest open request. At its end it is confirmed if the lock is where it asked, else
--- expired.
--- @private
function Ledger:_arm()
  CancelTimer(self.timer)
  local first = self.requests[1]
  if not first then
    return
  end
  -- Director refuses a delay under 1 ms, and a timer it refuses never fires.
  SetTimer(self.timer, math.max(1, first.at + self.windowMs - C4:GetTime()), function()
    local now = C4:GetTime()
    for _, open in ipairs(copy(self.requests)) do
      if now - open.at >= self.windowMs then
        self:_move(open, self.status() == open.status and "confirmed" or "expired")
      end
    end
    self:_arm()
  end)
end

return Ledger
