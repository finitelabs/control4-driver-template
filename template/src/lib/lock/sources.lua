--- Who changed a lock: the backend's changed-by, or the user whose code use came just before. One rule for the
--- live SOURCE and for History, so both name a change the same way, with one difference in time: History takes a
--- use up to EARLY_MS after the change, the live SOURCE only one within HOLD_MS, as the proxy is not told of a
--- change any longer than that. A use from HOLD_MS to EARLY_MS after an unnamed change names its History entry
--- but not its SOURCE.

local Sources = {}

--- How long after a code use a change is still taken as its result, ms. A backend may also report the change
--- up to EARLY_MS before the use.
Sources.WINDOW_MS = 15000
Sources.EARLY_MS = 2000

--- How long a change nothing names waits for a code use reported just after it, ms, so the proxy is told once,
--- with the user's name. The longest gap measured between a change and the use a backend reports after it is
--- 750 ms; this leaves room above it.
Sources.HOLD_MS = 1000

--- The longest name a source shows, in bytes.
local MAX = 64

--- Only a settled status is the change a code use made.
--- @type table<string, string>
local MADE_BY = { locked = "lock", unlocked = "unlock" }

--- At most `max` bytes of `text`, not cut in the middle of a UTF-8 character: a cut before a continuation byte
--- moves back to the character's start, at most 3 bytes away.
--- @param text string
--- @param max integer
--- @return string
function Sources.cut(text, max)
  local cut = max
  while cut > max - 3 and text:find("^[\128-\191]", cut + 1) do
    cut = cut - 1
  end
  return text:sub(1, cut)
end

--- Text a backend gives, as Control4 shows it: control characters gone, trimmed, at most MAX bytes, the first
--- letter capitalized. nil when it says nothing, including "unknown".
--- @param value any
--- @return string|nil
function Sources.clean(value)
  if type(value) ~= "string" then
    return nil
  end
  value = value:gsub("%c", " "):match("^%s*(.-)%s*$")
  if value == "" or value:lower() == "unknown" then
    return nil
  end
  value = Sources.cut(value, MAX)
  return value:sub(1, 1):upper() .. value:sub(2)
end

--- Did a code use at `useAt` (`operation` lock, unlock or unknown) make the lock change to `status` at `at`?
--- @param operation string|nil
--- @param useAt number ms
--- @param status string
--- @param at number ms
--- @return boolean
function Sources.made(operation, useAt, status, at)
  local made = MADE_BY[status]
  local fits = made ~= nil and (operation == made or (operation ~= "lock" and operation ~= "unlock"))
  return fits and at >= useAt - Sources.EARLY_MS and at - useAt <= Sources.WINDOW_MS
end

--- Names `entries` (History, any order) by `uses` ({ user, operation, at } in ms), in place: each entry that moved
--- the lock and has no source by the first unspent use that made it, oldest entry first.
--- @param entries LockHistoryEntry[]
--- @param uses { user: string, operation: string, at: number }[]
function Sources.name(entries, uses)
  local order = {}
  for i, entry in ipairs(entries) do
    order[i] = entry
  end
  table.sort(order, function(a, b)
    return a.at < b.at
  end)
  local spent = {}
  for _, entry in ipairs(order) do
    if entry.source == nil and entry.status then
      for i, use in ipairs(uses) do
        if not spent[i] and Sources.made(use.operation, use.at, entry.status, entry.at * 1000) then
          spent[i], entry.source = true, use.user
          break
        end
      end
    end
  end
end

--- The live source for one lock: the last code use, until a change takes it, and the last change made outside
--- Control4, which a use may trail.
--- @class LockSourceTracker
--- @field use { user: string, operation: string, at: number }|nil
--- @field change { status: string, at: number }|nil
--- @field uses { user: string, operation: string, at: number }[] Recent uses, oldest first, for History.
local Tracker = {}
Tracker.__index = Tracker

--- The most code uses kept for History.
local USES_KEPT = 50

--- @return LockSourceTracker
function Sources.tracker()
  return setmetatable({ uses = {} }, Tracker)
end

--- A code use at `now` ms. One that trails the change it made is spent on it, so it names no later change.
--- @param user string
--- @param operation string
--- @param now number
--- @return boolean trailed It named the change just made.
function Tracker:used(user, operation, now)
  self.uses[#self.uses + 1] = { user = user, operation = operation, at = now }
  if #self.uses > USES_KEPT then
    table.remove(self.uses, 1)
  end
  local change = self.change
  if change and Sources.made(operation, now, change.status, change.at) then
    self.use, self.change = nil, nil
    return true
  end
  self.use = { user = user, operation = operation, at = now }
  return false
end

--- Who made the change to `status` at `now`: the user whose code was used just before, once.
--- @param status string
--- @param now number
--- @return string|nil
function Tracker:source(status, now)
  local use = self.use
  self.change = { status = status, at = now }
  if use and Sources.made(use.operation, use.at, status, now) then
    self.use, self.change = nil, nil
    return use.user
  end
  return nil
end

--- Forget the live use and change, as at a loss. The uses kept for History stay.
function Tracker:reset()
  self.use, self.change = nil, nil
end

return Sources
