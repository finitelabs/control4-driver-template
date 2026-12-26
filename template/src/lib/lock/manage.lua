--- Manage Lock: the lock's Users, History and Settings screens, over the adapter's users and history hooks.
---
--- Users are read from the backend each time the screen opens, and each change is confirmed before Control4 is
--- told it was made: by the record the backend returns, or by a fresh read showing the name, PIN and active state
--- asked for. A change is never resent. A user's PIN is read only for Users and for a change that compares or
--- confirms one, used for that reply and dropped: never kept, persisted, logged or shown. Only a salted hash of
--- the PIN Users last showed is kept, in memory, to tell an edit that leaves it from one that sets it.
---
--- Each user has a numeric ID for the session: a backend's numeric key is the ID itself; any other key gets one
--- that holds while the backend's revision of the record does. A change is checked against the users as Users last
--- listed them, so one naming a user no longer listed, or whose record changed since, is refused.
---
--- A refused change says why in Last Command Result, and History shows it for a day among the lock's changes.

local log = require("lib.logging")
local Sources = require("lib.lock.sources")
local Surface = require("lib.lock.surface")

require("drivers-common-public.global.lib")
require("lib.utils")

local Manage = {}
Manage.__index = Manage

--- The room for users Control4 is offered while the backend has them: backends place users themselves.
Manage.USER_LIMIT = 250
--- How far back History reads.
Manage.HISTORY_DAYS = 7
--- How many refused changes History shows, and for how long.
Manage.REFUSALS_KEPT = 10
Manage.REFUSAL_SECONDS = 86400
--- Refusals' History IDs, clear of the backend's entries.
Manage.REFUSAL_IDS = 1000000
--- The most entries HISTORY carries, newest first: a week of a busy lock, without a list Navigator chokes on.
Manage.HISTORY_KEPT = 500

--- What a PIN in adapter text becomes before it is logged or shown.
local MASK = "****"
--- The latest time History shows: 31 December 9999, as os.date can format it on every controller.
local LATEST = 253402300799

--- What Navigator's user notifications carry besides the user: every day, all day, from 1 January of year 0 to
--- 31 December 9999. Navigator waits for all of them after an add or an edit.
local SCHEDULE = {
  { "IS_RESTRICTED_SCHEDULE", "false" },
  { "START_TIME", "0" },
  { "END_TIME", "1439" },
  { "SCHEDULE_TYPE", "daily" },
  { "START_DAY", "1" },
  { "START_MONTH", "1" },
  { "START_YEAR", "0" },
  { "END_DAY", "31" },
  { "END_MONTH", "12" },
  { "END_YEAR", "9999" },
  { "SCHEDULED_DAYS", "true,true,true,true,true,true,true" },
}

local WRITE_CAPABILITIES = { "can_add_remove_user", "can_edit_user", "can_edit_user_pin" }

local DONE = { add = "Added", edit = "Saved", delete = "Deleted" }
local REPLY = { add = "USER_ADDED", edit = "USER_CHANGED", delete = "USER_DELETED" }

-- A change the backend may have made but nothing showed: History says it was not confirmed rather than that it
-- failed.
local UNCONFIRMED = "the lock's users did not show it. Open Users to check before trying again"
local UNREAD = "the lock's users could not be read. Open Users again"
local GONE = "that user is no longer on this lock. Open Users again"
local STALE = "that user changed elsewhere since Users was opened. Open Users again"
local UNAVAILABLE = "this lock's users can't be changed from Control4"
local FORBIDDEN = "the backend does not allow changing this lock's users"

-----------------------------------------------------------------------------------------------------
-- XML
-----------------------------------------------------------------------------------------------------

--- @param tag string
--- @param inner string
--- @return string
local function node(tag, inner)
  return "<" .. tag .. ">" .. inner .. "</" .. tag .. ">"
end

--- @param tag string
--- @param value any
--- @return string
local function text(tag, value)
  -- XML 1.0 has no escape for most control characters: one from the backend would leave the list unreadable.
  return node(tag, XMLEncode((tostring(value == nil and "" or value):gsub("%c", " "))))
end

--- A user's notification fields.
--- @param id integer
--- @param user { name: string, active: boolean }
--- @param pin string|nil
--- @return table<string, string>
local function fields(id, user, pin)
  local f = { USER_ID = tostring(id), USER_NAME = user.name, PASSCODE = pin or "", IS_ACTIVE = tostring(user.active) }
  for _, field in ipairs(SCHEDULE) do
    f[field[1]] = field[2]
  end
  return f
end

--- A user in the USERS list.
--- @param id integer
--- @param user { name: string, active: boolean }
--- @param pin string|nil
--- @return string
local function userXml(id, user, pin)
  local parts = {
    text("user_id", id),
    text("user_name", user.name),
    text("passcode", pin or ""),
    text("is_active", tostring(user.active)),
  }
  for _, field in ipairs(SCHEDULE) do
    parts[#parts + 1] = text(field[1]:lower(), field[2])
  end
  return node("user", table.concat(parts))
end

-----------------------------------------------------------------------------------------------------
-- Names and PINs
-----------------------------------------------------------------------------------------------------

--- @return number seconds since the epoch, from the controller's clock.
local function now()
  return math.floor(C4:GetTime() / 1000)
end

--- Whether the app asked for the user to be active: anything but false is. `default` when it does not say.
--- @param params table
--- @param default boolean
--- @return boolean
local function activeOf(params, default)
  if params.IS_ACTIVE == nil or params.IS_ACTIVE == "" then
    return default
  end
  local v = tostring(params.IS_ACTIVE):lower()
  return v ~= "false" and v ~= "0"
end

--- @param key any
--- @return boolean
local function numericKey(key)
  return type(key) == "number" and key >= 1 and key % 1 == 0
end

--- A backend key: a string, or a finite number. Any other number gets an ID as a string key does.
--- @param key any
--- @return boolean
local function validKey(key)
  return type(key) == "string" or (type(key) == "number" and key == key and key ~= math.huge and key ~= -math.huge)
end

--- `value` with each of `pins` masked: adapter text may echo the PIN a change carries, and the PIN never reaches a
--- log line, property or History.
--- @param value any
--- @param pins (string|nil)[]
--- @return string
local function scrub(value, pins)
  local out = tostring(value)
  for _, pin in pairs(pins) do
    if type(pin) == "string" and pin ~= "" then
      out = out:gsub(pin:gsub("%p", "%%%0"), MASK)
    end
  end
  return out
end

--- The PINs a change carries.
--- @param change LockUserChange
--- @return (string|nil)[]
local function pinsOf(change)
  return { change.desired and change.desired.pin, change.diff and change.diff.pin }
end

--- A time History can show.
--- @param at any
--- @return boolean
local function showable(at)
  return type(at) == "number" and at >= 0 and at <= LATEST
end

--- Create a Manage Lock for `lock`. Without the adapter's users hook Users is not offered, and without its
--- history hook History holds only refused changes.
--- @param lock Lock
--- @return table
function Manage.new(lock)
  local self = setmetatable({
    lock = lock,
    hooks = lock.adapter.users,
    historyHook = lock.adapter.history,
    pinMin = lock.given.pin.min,
    pinMax = lock.given.pin.max,
    nameMax = lock.given.nameMax,
    -- The users as the last read found them, without PINs, and as Users last listed them, by ID.
    users = {},
    listed = {},
    salt = C4:UUID("Random"),
    -- The IDs of keys that are not numbers: key -> { id, revision }.
    ids = {},
    nextId = 0,
    known = false,
    unread = false,
    available = false,
    writable = false,
    forbidden = false,
    reading = nil,
    refusals = {},
    refusalCount = 0,
    -- Bumped at each start: an answer to a request made before it belongs to a lock no longer shown.
    generation = 0,
  }, Manage)
  return self
end

--- The name rule, as the installer reads it.
--- @return string
function Manage:nameRule()
  return string.format("enter a name of 1 to %d characters, without a link or web address", self.nameMax)
end

--- The PIN rule, as the installer reads it.
--- @return string
function Manage:pinRule()
  if self.pinMin == self.pinMax then
    return string.format("enter a PIN of %d digits", self.pinMin)
  end
  return string.format("enter a PIN of %d to %d digits", self.pinMin, self.pinMax)
end

--- A name the backend can take, or nil.
--- @param value any
--- @return string|nil
function Manage:name(value)
  if type(value) ~= "string" then
    return nil
  end
  local name = value:gsub("%c", " "):match("^%s*(.-)%s*$")
  if name == "" or #name > self.nameMax then
    return nil
  end
  local lower = name:lower()
  if lower:find("://", 1, true) or lower:find("www.", 1, true) or lower:match("[%w-]+%.[%a][%a]+%f[^%w]") then
    return nil
  end
  return name
end

--- A PIN the backend can take: digits within the limits, leading zeros kept. nil: none or not one.
--- @param value any
--- @return string|nil
function Manage:pin(value)
  if type(value) ~= "string" or not value:match("^%d+$") or #value < self.pinMin or #value > self.pinMax then
    return nil
  end
  return value
end

-----------------------------------------------------------------------------------------------------
-- Lifecycle, from lib.lock
-----------------------------------------------------------------------------------------------------

--- From lock:start(): Users is off until a read says the backend has them. A start again, as on a driver update,
--- forgets what the last run read.
function Manage:start()
  self.generation = self.generation + 1
  self.users, self.listed = {}, {}
  self.known, self.unread, self.unreadReason = false, false, nil
  self.available, self.writable, self.forbidden = false, false, false
  self.reading, self.note = nil, nil
  self.limit, self.controls = nil, nil
  self:_capabilities()
  self:_status()
end

--- From lock:rebound(): another lock is bound, so nothing read of the last one is shown or kept: its users, the
--- IDs given its keys, and its refusals in History. The next ID stays: a Users screen still open on the last lock
--- names its users by ID, and must not reach one of this lock's.
function Manage:forget()
  self.ids = {}
  self.refusals = {}
  self:start()
end

--- From each report: the first one after start or a loss reads the users, as does the next after a failed read,
--- so Control4 knows whether to offer Users before Manage Lock opens.
--- @param first boolean
function Manage:reported(first)
  if first or self.unread then
    self:_read(false)
  end
end

--- The lock went offline: a backend that forbade changes may allow the next lock.
function Manage:offline()
  if self.reading then
    -- A read the backend will not answer now: its waiters hear it failed, and a late answer is dropped.
    self:_answered(self.reading, nil, "the lock went offline")
  end
  if self.forbidden then
    self.forbidden = false
    self:_capabilities()
    self:_status()
  end
end

--- The backend's users changed outside Control4.
function Manage:usersChanged()
  self:_read(false)
end

--- A Manage Lock command from the proxy. True when it was one.
--- @param command string
--- @param params table
--- @return boolean
function Manage:handle(command, params)
  params = type(params) == "table" and params or {}
  local handler = Manage.COMMANDS[command]
  -- The command and the user, never the PIN.
  log:debug(
    "Lock: Manage Lock %s%s: user %s (%s)",
    tostring(command),
    handler and "" or " (not handled)",
    tostring(params.USER_ID),
    tostring(params.USER_NAME)
  )
  if not handler then
    return false
  end
  handler(self, params)
  return true
end

-----------------------------------------------------------------------------------------------------
-- What the proxy offers, and the status
-----------------------------------------------------------------------------------------------------

--- @private
--- @param name string
--- @param value any
function Manage:_tell(name, value)
  if self.lock.stopped then
    return
  end
  C4:SendToProxy(self.lock.given.proxy, name, value, "NOTIFY")
end

--- A notification that may hold a PIN: never traced.
--- @private
--- @param name string
--- @param value any
function Manage:_secret(name, value)
  if self.lock.stopped then
    return
  end
  -- Navigator waits for every field of a user, so an empty PASSCODE still goes.
  SendSecretToProxy(self.lock.given.proxy, name, value, "NOTIFY", true)
end

--- Whether a change can go to the backend now.
--- @private
--- @return boolean
function Manage:_writable()
  return self.hooks ~= nil and self.available and self.writable and not self.forbidden
end

--- Tell the proxy what Users offers, when that changed.
--- @private
function Manage:_capabilities()
  local limit = (self.hooks and self.available) and Manage.USER_LIMIT or 0
  if limit ~= self.limit then
    self.limit = limit
    self.lock.proxy:capability("max_users", limit)
  end
  local controls = self:_writable()
  if controls ~= self.controls then
    self.controls = controls
    for _, name in ipairs(WRITE_CAPABILITIES) do
      self.lock.proxy:capability(name, controls)
    end
  end
end

--- The User Codes property.
--- @private
function Manage:_status()
  local value
  if not self.hooks then
    value = "Not offered by this driver"
  elseif self.unread then
    value = "Could not read users" .. (self.unreadReason and (": " .. self.unreadReason) or "")
  elseif not self.known then
    value = "Checking"
  elseif not self.available then
    value = "Not available for this lock"
  else
    value = string.format("%d user%s", #self.users, #self.users == 1 and "" or "s")
    if not self:_writable() then
      value = value .. " (read only)"
    end
  end
  if self.note and self.note ~= "" and self.known and not self.unread then
    value = value .. "; " .. self.note
  end
  Surface.property("User Codes", value)
end

--- Last Command Result.
--- @private
--- @param value string
function Manage:_result(value)
  Surface.property("Last Command Result", value)
end

-----------------------------------------------------------------------------------------------------
-- Users
-----------------------------------------------------------------------------------------------------

--- The ID for a backend key under `revision`.
--- @private
--- @param key string|integer
--- @param revision any
--- @param taken table<integer, boolean>
--- @return integer
function Manage:_id(key, revision, taken)
  if numericKey(key) then
    return key --[[@as integer]]
  end
  local entry = self.ids[key]
  if entry and entry.revision == revision then
    return entry.id
  end
  repeat
    self.nextId = self.nextId + 1
  until not taken[self.nextId]
  self.ids[key] = { id = self.nextId, revision = revision }
  return self.nextId
end

--- Read the users, with their PINs when `withPins`. `done(ok, pins)` once they are in, `pins` by ID. A background
--- read (no `done`, no PINs) joins one already under way; any other starts afresh, and the callers waiting on the
--- read it replaces wait on it: only the newest read's answer counts.
--- @private
--- @param withPins boolean
--- @param done fun(ok: boolean, pins: table<integer, string>|nil)|nil
--- @param secrets (string|nil)[]|nil PINs the caller holds, masked in the read's reason.
function Manage:_read(withPins, done, secrets)
  if not self.hooks then
    if done then
      done(false, nil)
    end
    return
  end
  if self.reading and not done and not withPins then
    return
  end
  -- A read under way hands its callers on to this one, so this one reads PINs if any of them asked.
  withPins = withPins or (self.reading ~= nil and self.reading.withPins) or false
  local read = {
    waiting = self.reading and self.reading.waiting or {},
    secrets = self.reading and self.reading.secrets or {},
    withPins = withPins,
  }
  if done then
    read.waiting[#read.waiting + 1] = done
  end
  for _, pin in pairs(secrets or {}) do
    read.secrets[#read.secrets + 1] = pin
  end
  self.reading = read
  local answered = false
  local ok, err = pcall(self.hooks.read, withPins, function(found, reason)
    if answered then
      return
    end
    answered = true
    self:_answered(read, found, reason)
  end)
  if not ok then
    log:error("Lock: the users read raised: %s", scrub(err, read.secrets))
    if not answered then
      answered = true
      self:_answered(read, nil, "the driver failed")
    end
  end
end

--- @private
--- @param read table
--- @param found LockUsers|nil
--- @param reason string|nil
function Manage:_answered(read, found, reason)
  if self.reading ~= read then
    return
  end
  self.reading = nil
  local ok = type(found) == "table" and (found.available ~= true or type(found.users) == "table")
  local pins
  if ok then
    local users, taken, seen = {}, {}, {}
    for _, user in ipairs(found.users or {}) do
      if type(user) == "table" and numericKey(user.key) then
        taken[user.key] = true
      end
    end
    pins = {}
    for _, user in ipairs(found.users or {}) do
      local key = type(user) == "table" and user.key
      if validKey(key) and not seen[key] and type(user.name) == "string" and type(user.active) == "boolean" then
        seen[key] = true
        local id = self:_id(key, user.revision, taken)
        taken[id] = true
        users[#users + 1] = { id = id, key = key, revision = user.revision, name = user.name, active = user.active }
        if read.withPins and type(user.pin) == "string" and user.pin:match("^%d+$") then
          pins[id] = user.pin
        end
      else
        log:warn("Lock: a user the backend read is dropped: it needs a key, a name and active")
      end
    end
    self.available = found.available == true
    self.writable = found.writable == true
    self.note = type(found.note) == "string" and Sources.cut(found.note:gsub("%c", " "), 200) or nil
    self.users = self.available and users or {}
    self.known, self.unread, self.unreadReason = true, false, nil
    self:_capabilities()
  else
    -- What the app offers stays until a read answers; nothing from an earlier read stands in for the users now.
    reason = reason ~= nil and scrub(reason, read.secrets) or nil
    self.users = {}
    self.unread, self.unreadReason = true, reason
    log:warn("Lock: the users could not be read%s", reason and (": " .. reason) or "")
  end
  self:_status()
  for _, done in ipairs(read.waiting) do
    done(ok, pins)
  end
end

--- @private
--- @param key string|integer
--- @return table|nil
function Manage:_byKey(key)
  for _, user in ipairs(self.users) do
    if user.key == key then
      return user
    end
  end
  return nil
end

--- Read the users with their PINs and send USERS.
--- @private
--- @param secrets (string|nil)[]|nil PINs of the change that led here, masked in the read's reason.
function Manage:_sendUsers(secrets)
  self:_read(true, function(ok, pins)
    local list, listed = {}, {}
    for _, user in ipairs(ok and self.users or {}) do
      list[#list + 1] = userXml(user.id, user, pins and pins[user.id])
      user.shown = self:_mark(pins and pins[user.id])
      listed[user.id] = user
    end
    self.listed = listed
    self:_secret("USERS", node("lock_users", table.concat(list)))
  end, secrets)
end

--- What is kept of a PIN Users showed: enough to tell it from another.
--- @private
--- @param pin string|nil
--- @return string|nil
function Manage:_mark(pin)
  return pin and C4:Hash("SHA256", self.salt .. pin) or nil
end

--- A change was refused, or not confirmed: Last Command Result and History say why, and Users and History are
--- sent again, as the backend now has them.
--- @private
--- @param reason string
--- @param what string As "Adding Frank".
--- @param unsure boolean|nil The backend may have made it.
--- @param secrets (string|nil)[]|nil The change's PINs, masked in the users read that follows.
function Manage:_refuse(reason, what, unsure, secrets)
  local message = what .. (unsure and " not confirmed: " or " failed: ") .. reason
  log:warn("Lock: %s", message)
  self:_result(message)
  self.refusalCount = self.refusalCount + 1
  self.refusals[#self.refusals + 1] = { id = self.refusalCount, at = now(), message = message }
  if #self.refusals > Manage.REFUSALS_KEPT then
    table.remove(self.refusals, 1)
  end
  self:_sendUsers(secrets)
  self:_sendHistory()
end

--- Send `change` to the backend; `confirmed(user, pins)` once it is confirmed: the record it returned, or the user
--- a fresh read shows as asked. `user` is nil for a delete.
--- @private
--- @param change LockUserChange
--- @param what string
--- @param confirmed fun(user: table|nil, pin: string|nil)
--- @param before table<any, boolean>|nil For an add: the keys the backend had before it.
function Manage:_change(change, what, confirmed, before)
  local answered = false
  local generation = self.generation
  local pins = pinsOf(change)
  local function answer(a)
    if answered then
      return
    end
    answered = true
    if generation ~= self.generation then
      log:debug("Lock: an answer to a users change made before the lock started again is dropped")
      return
    end
    a = type(a) == "table" and a or {}
    if a.forbidden then
      self.forbidden = true
      self:_capabilities()
      self:_status()
      return self:_refuse(type(a.refused) == "string" and scrub(a.refused, pins) or FORBIDDEN, what, false, pins)
    end
    if type(a.refused) == "string" then
      return self:_refuse(scrub(a.refused, pins), what, a.unsure == true, pins)
    end
    local record = a.user
    if type(record) == "table" and validKey(record.key) then
      if change.action == "delete" then
        return confirmed(nil, nil)
      end
      if type(record.name) ~= "string" or type(record.active) ~= "boolean" then
        return self:_refuse(UNCONFIRMED, what, true, pins)
      end
      return confirmed(record, type(record.pin) == "string" and record.pin or (change.desired and change.desired.pin))
    end
    if a.done then
      return self:_confirm(change, what, confirmed, before)
    end
    self:_refuse("the backend refused it", what, false, pins)
  end
  local ok, err = pcall(self.hooks.change, change, answer)
  if not ok then
    log:error("Lock: the users change raised: %s", scrub(err, pins))
    if not answered then
      answer({ refused = "the driver failed" })
    end
  end
end

--- Confirm a change the backend says it made, by reading the users again with their PINs.
--- @private
--- @param change LockUserChange
--- @param what string
--- @param confirmed fun(user: table|nil, pin: string|nil)
--- @param before table<any, boolean>|nil
function Manage:_confirm(change, what, confirmed, before)
  self:_read(true, function(ok, pins)
    if not ok then
      return self:_refuse(UNCONFIRMED, what, true, pinsOf(change))
    end
    if change.action == "delete" then
      if self:_byKey(change.key) then
        return self:_refuse(UNCONFIRMED, what, true, pinsOf(change))
      end
      return confirmed(nil, nil)
    end
    local desired = change.desired
    local user
    if change.action == "add" then
      -- Only a user the backend did not have before: one already there with this name and PIN is not the add.
      for _, candidate in ipairs(self.users) do
        if
          not (before and before[candidate.key])
          and candidate.name == desired.name
          and (desired.pin == nil or pins[candidate.id] == desired.pin)
        then
          user = candidate
        end
      end
    else
      user = self:_byKey(change.key)
    end
    local pin = user and pins[user.id]
    local diff = change.diff or {}
    if
      not user
      or user.name ~= desired.name
      or (diff.pin ~= nil and pin ~= diff.pin)
      or (change.action == "add" and desired.pin ~= nil and pin ~= desired.pin)
      or user.active ~= desired.active
    then
      return self:_refuse(UNCONFIRMED, what, true, pinsOf(change))
    end
    confirmed(user, pin)
  end, pinsOf(change))
end

--- The change is made: Navigator hears it, Last Command Result says so, and Users is sent again.
--- @private
--- @param action "add"|"edit"|"delete"
--- @param id integer The user's ID as Navigator knows it.
--- @param user table The user as they are now, or were before a delete.
--- @param pin string|nil
function Manage:_made(action, id, user, pin)
  self:_result(string.format("%s user %d (%s)", DONE[action], id, user.name))
  log:info("Lock: %s user %d (%s)", DONE[action]:lower(), id, user.name)
  if action == "delete" then
    self.listed[id] = nil
    self:_secret(REPLY[action], { USER_ID = tostring(id) })
  else
    -- What the app shows now: its next change may come before the read below answers.
    self.listed[id] = {
      id = id,
      key = user.key,
      revision = user.revision,
      name = user.name,
      active = user.active,
      shown = self:_mark(pin),
    }
    self:_secret(REPLY[action], fields(id, user, pin))
  end
  self:_sendUsers({ pin })
end

--- The ID a confirmed record has now.
--- @private
--- @param record table
--- @return integer
function Manage:_idOf(record)
  local listed = self:_byKey(record.key)
  if listed and listed.revision == record.revision then
    return listed.id
  end
  local taken = {}
  for _, user in ipairs(self.users) do
    taken[user.id] = true
  end
  return self:_id(record.key, record.revision, taken)
end

--- @private
--- @param params table
function Manage:_add(params)
  if not self:_writable() then
    return self:_refuse(self.unread and UNREAD or UNAVAILABLE, "Adding a user")
  end
  local name = self:name(params.USER_NAME)
  if not name then
    return self:_refuse(self:nameRule(), "Adding a user")
  end
  local what = "Adding " .. name
  local pin = self:pin(params.PASSCODE)
  if not pin then
    return self:_refuse(self:pinRule(), what)
  end
  local desired = { name = name, pin = pin, active = activeOf(params, true) }
  local before = {}
  for _, user in ipairs(self.users) do
    before[user.key] = true
  end
  self:_change(
    { action = "add", desired = desired, diff = { name = name, pin = pin, active = desired.active } },
    what,
    function(user, held)
      self:_made("add", self:_idOf(user), user, held)
    end,
    before
  )
end

--- Whether the backend's user is no longer the one Users listed: by its revision or, from a backend that gives
--- none, by the name and active state Users showed.
--- @param current table
--- @param listed table
--- @return boolean
local function changedElsewhere(current, listed)
  if current.revision == nil and listed.revision == nil then
    return current.name ~= listed.name or current.active ~= listed.active
  end
  return current.revision ~= listed.revision
end

--- @private
--- @param params table
function Manage:_edit(params)
  local id = tonumber(params.USER_ID)
  local listed = id and self.listed[id]
  if not self:_writable() then
    return self:_refuse(self.unread and UNREAD or UNAVAILABLE, "Saving " .. (listed and listed.name or "a user"))
  end
  if not listed then
    return self:_refuse(GONE, "Saving a user")
  end
  local what = "Saving " .. listed.name
  -- A name left as it is needs no check: the backend already holds it.
  local name = params.USER_NAME == listed.name and listed.name or self:name(params.USER_NAME)
  if not name then
    return self:_refuse(self:nameRule(), what)
  end
  -- The app sends a PIN with every edit: the one Users showed asks for no change, even if the user has another now,
  -- and needs no check.
  local sent = params.PASSCODE
  local left = listed.shown ~= nil and type(sent) == "string" and self:_mark(sent) == listed.shown
  local pin
  if sent ~= nil and sent ~= "" and not left then
    pin = self:pin(sent)
    if not pin then
      return self:_refuse(self:pinRule(), what)
    end
  end
  -- Against the users as the backend has them now, with the PIN each holds: read fresh, never kept.
  self:_read(true, function(ok, pins)
    if not ok then
      return self:_refuse(UNREAD, what, false, { sent })
    end
    local current = self:_byKey(listed.key)
    if not current then
      return self:_refuse(GONE, what, false, { sent })
    end
    if changedElsewhere(current, listed) then
      return self:_refuse(STALE, what, false, { sent })
    end
    local held = pins[current.id]
    local active = activeOf(params, current.active)
    local diff = {}
    if name ~= current.name then
      diff.name = name
    end
    if pin and pin ~= held then
      diff.pin = pin
    end
    if active ~= current.active then
      diff.active = active
    end
    if next(diff) == nil then
      return self:_made("edit", id, current, held)
    end
    self:_change(
      {
        action = "edit",
        key = current.key,
        revision = current.revision,
        desired = { name = name, pin = pin or held, active = active },
        diff = diff,
      },
      what,
      function(user, confirmedPin)
        self:_made("edit", id, user, confirmedPin or held)
      end
    )
  end, { sent })
end

--- @private
--- @param params table
function Manage:_delete(params)
  local id = tonumber(params.USER_ID)
  local listed = id and self.listed[id]
  if not self:_writable() then
    return self:_refuse(self.unread and UNREAD or UNAVAILABLE, "Deleting " .. (listed and listed.name or "a user"))
  end
  if not listed then
    return self:_refuse(GONE, "Deleting a user")
  end
  local what = "Deleting " .. listed.name
  -- As an edit: against the user as the backend has them now, so a record changed elsewhere is not deleted.
  self:_read(false, function(ok)
    if not ok then
      return self:_refuse(UNREAD, what)
    end
    local current = self:_byKey(listed.key)
    if not current then
      return self:_refuse(GONE, what)
    end
    if changedElsewhere(current, listed) then
      return self:_refuse(STALE, what)
    end
    self:_change({ action = "delete", key = current.key, revision = current.revision }, what, function()
      self:_made("delete", id, listed, nil)
    end)
  end)
end

-----------------------------------------------------------------------------------------------------
-- History
-----------------------------------------------------------------------------------------------------

--- The refusals of the last day, oldest first.
--- @private
--- @return table[]
function Manage:_recentRefusals()
  local out, at = {}, now()
  for _, refusal in ipairs(self.refusals) do
    if at - refusal.at <= Manage.REFUSAL_SECONDS then
      out[#out + 1] = refusal
    end
  end
  return out
end

--- Send HISTORY: `entries` newest first, the refusals of the last day in among them by time.
--- @private
--- @param entries table[]
function Manage:_historyXml(entries)
  local list = {}
  for i, entry in ipairs(entries) do
    list[i] = { id = i, at = entry.at, message = entry.message, source = entry.source }
  end
  for _, refusal in ipairs(self:_recentRefusals()) do
    list[#list + 1] = {
      id = Manage.REFUSAL_IDS + refusal.id,
      at = refusal.at,
      message = refusal.message,
      source = "Control4 app",
    }
  end
  table.sort(list, function(a, b)
    if a.at == b.at then
      return a.id > b.id
    end
    return a.at > b.at
  end)
  local items = {}
  for i = 1, math.min(#list, Manage.HISTORY_KEPT) do
    local entry = list[i]
    local at = math.floor(entry.at)
    items[i] = node(
      "history_item",
      text("history_id", entry.id)
        .. text("date", os.date("%m/%d/%Y", at))
        .. text("time", os.date("%I:%M:%S %p", at))
        .. text("message", entry.message)
        .. text("source", entry.source)
    )
  end
  self:_tell("HISTORY", node("lock_history", table.concat(items)))
end

--- Read the last week's history and send it. Without a history hook, History holds only the refusals.
--- @private
function Manage:_sendHistory()
  local hook = self.historyHook
  if not hook then
    return self:_historyXml({})
  end
  local answered = false
  local generation = self.generation
  local function done(entries, reason)
    if answered then
      return
    end
    answered = true
    if generation ~= self.generation then
      log:debug("Lock: a history answer from before the lock started again is dropped")
      return
    end
    local backend = self.lock.given.backend
    if type(entries) ~= "table" then
      log:warn("Lock: the history could not be read%s", reason and (": " .. reason) or "")
      return self:_historyXml({
        {
          at = now(),
          message = "Could not read this lock's history" .. (reason and (": " .. reason) or ""),
          source = "Control4",
        },
      })
    end
    local kept = {}
    for _, entry in ipairs(entries) do
      -- A time that is not a number History can show (NaN, infinite, past year 9999) would stop the sort or
      -- os.date inside the adapter's callback, and History would not answer.
      if type(entry) == "table" and showable(entry.at) and type(entry.message) == "string" then
        kept[#kept + 1] = {
          at = entry.at,
          message = entry.message,
          -- "" or "unknown" names no one, so a code use can.
          source = Sources.clean(entry.source),
          status = entry.status,
        }
      end
    end
    Sources.name(kept, self.lock.sources.uses)
    for _, entry in ipairs(kept) do
      entry.source = entry.source or backend
    end
    self:_historyXml(kept)
  end
  local ok, err = pcall(hook, now() - Manage.HISTORY_DAYS * 86400, done)
  if not ok then
    log:error("Lock: the history read raised: %s", tostring(err))
    if not answered then
      done(nil, "the driver failed")
    end
  end
end

-----------------------------------------------------------------------------------------------------
-- The commands
-----------------------------------------------------------------------------------------------------

Manage.COMMANDS = {
  REQUEST_USERS = function(self)
    self:_sendUsers()
  end,
  ADD_USER = Manage._add,
  EDIT_USER = Manage._edit,
  DELETE_USER = Manage._delete,
  REQUEST_HISTORY = function(self)
    self:_sendHistory()
  end,
  REQUEST_SETTINGS = function(self)
    self:_tell("SETTINGS", node("lock_settings", ""))
  end,
  REQUEST_CUSTOM_SETTINGS = function(self)
    self:_tell("CUSTOM_SETTINGS", node("lock_custom_settings", ""))
  end,
}

return Manage
