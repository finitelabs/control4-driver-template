-- lib.lock.manage: Manage Lock's Users, History and Settings, over two fake backends: one with numeric slots that
-- answers {done} (the library re-reads to confirm), one with string keys and revisions that answers {user}.
-- The lock-management spec's scenarios.

local T = require("testlib")
local R = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "rig.lua")

local ENTITIES = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }
--- @param v string|nil
--- @return string|nil
local function decode(v)
  return v and (v:gsub("&(%a+);", ENTITIES))
end

--- The users a USERS or user notification lists, by ID: { name, pin, active }.
--- @param xml string
--- @return table<integer, table>
local function listed(xml)
  local out = {}
  for user in tostring(xml):gmatch("<user>(.-)</user>") do
    out[tonumber(user:match("<user_id>(.-)</user_id>"))] = {
      name = decode(user:match("<user_name>(.-)</user_name>")),
      pin = user:match("<passcode>(.-)</passcode>"),
      active = user:match("<is_active>(.-)</is_active>") == "true",
    }
  end
  return out
end

--- @param xml string
--- @return table[] { id, message, source } in order.
local function history(xml)
  local out = {}
  for item in tostring(xml):gmatch("<history_item>(.-)</history_item>") do
    out[#out + 1] = {
      id = tonumber(item:match("<history_id>(.-)</history_id>")),
      message = decode(item:match("<message>(.-)</message>")),
      source = decode(item:match("<source>(.-)</source>")),
    }
  end
  return out
end

--- @param t table
--- @return integer
local function count(t)
  local n = 0
  for _ in pairs(t) do
    n = n + 1
  end
  return n
end

--- Every value written to the persist store, as "key=value".
local persisted = {}
local persistSet = C4.PersistSetValue
C4.PersistSetValue = function(self, key, value, ...)
  persisted[#persisted + 1] = tostring(key) .. "=" .. tostring(value)
  return persistSet(self, key, value, ...)
end

--- `v` as text, tables' keys and values included.
--- @param v any
--- @return string
local function dump(v)
  if type(v) ~= "table" then
    return tostring(v)
  end
  local parts = {}
  for k, x in pairs(v) do
    parts[#parts + 1] = dump(k) .. "=" .. dump(x)
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

-- The notifies a PIN belongs in.
local CARRY_PINS = { USERS = true, USER_ADDED = true, USER_CHANGED = true }

--- Where any of `pins` shows outside the users list and its change: log lines, properties, variables, the persist
--- store and every other notify.
--- @param pins string[]
--- @return string[]
local function leaksOf(pins)
  local places = {}
  for i, line in ipairs(R.logs) do
    places[#places + 1] = { "log " .. i, line }
  end
  for name, value in pairs(Properties) do
    places[#places + 1] = { "property " .. name, tostring(value) }
  end
  places[#places + 1] = { "variables", dump(require("lib.values"):getValues()) }
  places[#places + 1] = { "persist cache", dump(require("lib.persist")._persist) }
  for i, write in ipairs(persisted) do
    places[#places + 1] = { "persist write " .. i, write }
  end
  for _, s in ipairs(R.sent) do
    if not CARRY_PINS[s.cmd] then
      places[#places + 1] = { "notify " .. tostring(s.cmd), dump(s.params) }
    end
  end
  local out = {}
  for _, place in ipairs(places) do
    for _, pin in ipairs(pins) do
      if place[2]:find(pin, 1, true) then
        out[#out + 1] = place[1] .. " holds " .. pin
      end
    end
  end
  return out
end

--- A backend of numeric slots that answers a change with {done}. `apply` false: it says done but changes nothing.
local function slots(opts)
  opts = opts or {}
  local b = {
    users = opts.users or {
      { key = 3, name = "Frank", pin = "2468", active = true },
      { key = 7, name = "Ana", pin = "0135", active = false },
    },
    changes = {},
    reads = 0,
    available = opts.available ~= false,
    writable = opts.writable ~= false,
    apply = opts.apply ~= false,
  }
  local hooks = {}
  function hooks.read(withPins, done)
    b.reads = b.reads + 1
    if b.failRead then
      return done(nil, "the backend is down")
    end
    if b.hold then
      b.held[#b.held + 1] = { withPins = withPins, done = done }
      return
    end
    local list = {}
    for i, u in ipairs(b.users) do
      list[i] = { key = u.key, name = u.name, active = u.active, pin = withPins and u.pin or nil }
    end
    done({ available = b.available, writable = b.writable, users = list })
  end
  function hooks.change(change, done)
    b.changes[#b.changes + 1] = change
    if b.refuse then
      return done(b.refuse)
    end
    if b.apply then
      if change.action == "add" then
        local slot = 1
        for _, u in ipairs(b.users) do
          slot = math.max(slot, u.key + 1)
        end
        b.users[#b.users + 1] =
          { key = slot, name = change.desired.name, pin = change.desired.pin, active = change.desired.active }
      else
        for i, u in ipairs(b.users) do
          if u.key == change.key then
            if change.action == "delete" then
              table.remove(b.users, i)
            else
              u.name = change.diff.name or u.name
              u.pin = change.diff.pin or u.pin
              if change.diff.active ~= nil then
                u.active = change.diff.active
              end
            end
            break
          end
        end
      end
    end
    done({ done = true })
  end
  b.held = {}
  b.hooks = hooks
  return b
end

--- A backend of string keys with revisions that answers a change with the resulting record.
local function records()
  local b = {
    users = {
      { key = "a-frank", revision = 1, name = "Frank", pin = "2468", active = true, schedule = "weekdays" },
    },
    changes = {},
  }
  local hooks = {}
  function hooks.read(withPins, done)
    local list = {}
    for i, u in ipairs(b.users) do
      list[i] =
        { key = u.key, revision = u.revision, name = u.name, active = u.active, pin = withPins and u.pin or nil }
    end
    done({ available = true, writable = true, users = list })
  end
  function hooks.change(change, done)
    b.changes[#b.changes + 1] = change
    if b.answer then
      return done(b.answer)
    end
    if change.action == "add" then
      local u = { key = "a-" .. change.desired.name:lower(), revision = 1, name = change.desired.name }
      u.pin, u.active = change.desired.pin, change.desired.active
      b.users[#b.users + 1] = u
      return done({ user = u })
    end
    for i, u in ipairs(b.users) do
      if u.key == change.key then
        if u.revision ~= change.revision then
          return done({ refused = "stale" })
        end
        if change.action == "delete" then
          table.remove(b.users, i)
          return done({ user = { key = u.key } })
        end
        u.name = change.diff.name or u.name
        u.pin = change.diff.pin or u.pin
        if change.diff.active ~= nil then
          u.active = change.diff.active
        end
        u.revision = u.revision + 1
        return done({ user = u })
      end
    end
    done({ refused = "no such user" })
  end
  b.hooks = hooks
  return b
end

--- A started, online lock over `backend`, with users read.
local function lockWith(backend, profile, history)
  local adapter = R.adapter()
  adapter.users = backend and backend.hooks
  adapter.history = history
  local lock = R.lock(profile, adapter)
  lock:report({ status = "locked" })
  return lock, adapter
end

--- Open Users, and what USERS listed.
local function openUsers()
  R.proxy("REQUEST_USERS")
  return listed(R.last("USERS"))
end

-----------------------------------------------------------------------------------------------------
T.section("Users are offered only where the backend has them")
local b = slots({ available = false })
lockWith(b)
local caps = {}
for _, c in ipairs(R.told("CAPABILITY_CHANGED")) do
  caps[c.NAME] = c.VALUE
end
T.eq("max_users 0", caps.max_users, "0")
T.eq("User Codes says so", Properties["User Codes"], "Not available for this lock")

b = slots({ writable = false })
lockWith(b)
caps = {}
for _, c in ipairs(R.told("CAPABILITY_CHANGED")) do
  caps[c.NAME] = c.VALUE
end
T.eq("read-only: max_users 250", caps.max_users, "250")
T.eq("read-only: no add", caps.can_add_remove_user, "False")
T.eq("read-only: no edit", caps.can_edit_user, "False")
T.eq("read-only: no PIN edit", caps.can_edit_user_pin, "False")
T.eq("User Codes says read only", Properties["User Codes"], "2 users (read only)")

b = slots()
lockWith(b)
caps = {}
for _, c in ipairs(R.told("CAPABILITY_CHANGED")) do
  caps[c.NAME] = c.VALUE
end
T.eq("writable: max_users 250", caps.max_users, "250")
T.eq("writable: add", caps.can_add_remove_user, "True")
T.eq("the first read asks no PINs", b.reads, 1)

-----------------------------------------------------------------------------------------------------
T.section("Users list: each user with their PIN, active state and the every-day schedule")
local users = openUsers()
T.eq("Frank by his slot", users[3], { name = "Frank", pin = "2468", active = true })
T.eq("Ana inactive, leading zero kept", users[7], { name = "Ana", pin = "0135", active = false })
local xml = R.last("USERS")
T.truthy(
  "the schedule's days",
  xml:find("<scheduled_days>true,true,true,true,true,true,true</scheduled_days>", 1, true)
)
T.truthy("all day", xml:find("<end_time>1439</end_time>", 1, true))

T.section("a failed users read: USERS empty, and User Codes says why")
b.failRead = true
users = openUsers()
T.eq("empty", count(users), 0)
T.eq("User Codes", Properties["User Codes"], "Could not read users: the backend is down")
b.failRead = false

-----------------------------------------------------------------------------------------------------
T.section("Adding a user: confirmed by a re-read, then USER_ADDED and Users again")
lockWith(b)
openUsers()
R.clear()
R.proxy("ADD_USER", { USER_NAME = "Mia", PASSCODE = "0246", IS_ACTIVE = "true" })
T.eq("the backend got the add", b.changes[#b.changes].desired, { name = "Mia", pin = "0246", active = true })
local added = R.last("USER_ADDED") or {}
T.eq("USER_ADDED in Mia's slot", added.USER_ID, "8")
T.eq("with her PIN, leading zero kept", added.PASSCODE, "0246")
T.eq("and the schedule", added.SCHEDULED_DAYS, "true,true,true,true,true,true,true")
T.eq("Last Command Result", Properties["Last Command Result"], "Added user 8 (Mia)")
T.eq("Users sent again", listed(R.last("USERS"))[8], { name = "Mia", pin = "0246", active = true })

T.section("an add without a PIN goes nowhere, and names the PIN rule")
local changesBefore = #b.changes
R.clear()
R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "" })
T.eq("nothing sent to the backend", #b.changes, changesBefore)
T.eq("Last Command Result", Properties["Last Command Result"], "Adding Leo failed: enter a PIN of 4 to 8 digits")
T.eq("no USER_ADDED", #R.told("USER_ADDED"), 0)
T.eq("Users and History sent again", { #R.told("USERS"), #R.told("HISTORY") }, { 1, 1 })

T.section("a name with a link is refused with the name rule")
R.proxy("ADD_USER", { USER_NAME = "see example.com", PASSCODE = "1234" })
T.eq("nothing sent", #b.changes, changesBefore)
T.eq(
  "the name rule",
  Properties["Last Command Result"],
  "Adding a user failed: enter a name of 1 to 64 characters, without a link or web address"
)

T.section("the profile's limits")
local limited = slots()
lockWith(limited, { users = { pin = { min = 6, max = 6 }, nameMax = 5 } })
openUsers()
R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "1234" })
T.eq("a 6-digit lock", Properties["Last Command Result"], "Adding Leo failed: enter a PIN of 6 digits")
R.proxy("ADD_USER", { USER_NAME = "Leonardo", PASSCODE = "123456" })
T.eq("a 5-character name", Properties["Last Command Result"]:match("1 to 5 characters") ~= nil, true)

-----------------------------------------------------------------------------------------------------
T.section("Editing: a rename only, with the existing PIN, sends only the rename")
lockWith(b)
openUsers()
R.clear()
R.proxy("EDIT_USER", { USER_ID = "3", USER_NAME = "Francis", PASSCODE = "2468", IS_ACTIVE = "true" })
local change = b.changes[#b.changes]
T.eq("edit of slot 3", { change.action, change.key }, { "edit", 3 })
T.eq("the diff is the rename", change.diff, { name = "Francis" })
T.eq("desired keeps the PIN", change.desired, { name = "Francis", pin = "2468", active = true })
local changedUser = R.last("USER_CHANGED") or {}
T.eq("USER_CHANGED for 3", { changedUser.USER_ID, changedUser.USER_NAME }, { "3", "Francis" })
T.eq("Last Command Result", Properties["Last Command Result"], "Saved user 3 (Francis)")

T.section("an edit the re-read doesn't show is not confirmed, and nothing is resent")
b.apply = false
local sent = #b.changes
R.clear()
R.proxy("EDIT_USER", { USER_ID = "3", USER_NAME = "Francis", PASSCODE = "9999", IS_ACTIVE = "true" })
T.eq("one change sent", #b.changes, sent + 1)
T.eq("only the PIN", b.changes[#b.changes].diff, { pin = "9999" })
T.eq("no USER_CHANGED", #R.told("USER_CHANGED"), 0)
T.eq(
  "not confirmed",
  Properties["Last Command Result"],
  "Saving Francis not confirmed: the lock's users did not show it. Open Users to check before trying again"
)
local h = history(R.last("HISTORY"))
T.eq("History shows why", h[1] and h[1].message, Properties["Last Command Result"])
T.eq("as a refusal", h[1] and h[1].id, 1000001)
b.apply = true

T.section("a change naming a user not listed is refused")
R.proxy("EDIT_USER", { USER_ID = "42", USER_NAME = "Who", PASSCODE = "", IS_ACTIVE = "true" })
T.eq(
  "refused",
  Properties["Last Command Result"],
  "Saving a user failed: that user is no longer on this lock. Open Users again"
)

-----------------------------------------------------------------------------------------------------
T.section("Deleting: confirmed by a re-read, then USER_DELETED and Users again")
openUsers()
R.clear()
R.proxy("DELETE_USER", { USER_ID = "7" })
T.eq("USER_DELETED 7", R.last("USER_DELETED"), { USER_ID = "7" })
T.eq("Ana gone from Users", listed(R.last("USERS"))[7], nil)
T.eq("Last Command Result", Properties["Last Command Result"], "Deleted user 7 (Ana)")

-----------------------------------------------------------------------------------------------------
T.section("string keys with revisions: stable IDs, the record confirms without a re-read")
local rb = records()
lockWith(rb)
users = openUsers()
T.eq("Frank has ID 1", users[1] and users[1].name, "Frank")
users = openUsers()
T.eq("the same ID while his record is unchanged", users[1] and users[1].name, "Frank")
R.clear()
R.proxy("EDIT_USER", { USER_ID = "1", USER_NAME = "Frank", PASSCODE = "2468", IS_ACTIVE = "false" })
T.eq("only active", rb.changes[#rb.changes].diff, { active = false })
T.eq("under the listed revision", rb.changes[#rb.changes].revision, 1)
changedUser = R.last("USER_CHANGED") or {}
T.eq("USER_CHANGED under the ID Navigator knows", changedUser.USER_ID, "1")
T.eq("inactive", changedUser.IS_ACTIVE, "false")
T.eq("the schedule left alone", rb.users[1].schedule, "weekdays")
users = listed(R.last("USERS"))
T.eq("a new revision gives a new ID", { users[1], users[2] and users[2].name }, { nil, "Frank" })

T.section("a record changed elsewhere after Users was read is refused")
openUsers()
rb.users[1].revision = rb.users[1].revision + 1
sent = #rb.changes
R.proxy("EDIT_USER", { USER_ID = "2", USER_NAME = "Francis", PASSCODE = "", IS_ACTIVE = "true" })
T.eq("nothing sent", #rb.changes, sent)
T.eq(
  "asks to reopen Users",
  Properties["Last Command Result"],
  "Saving Frank failed: that user changed elsewhere since Users was opened. Open Users again"
)

T.section("an add confirmed by the record")
openUsers()
R.clear()
R.proxy("ADD_USER", { USER_NAME = "Mia", PASSCODE = "1357", IS_ACTIVE = "true" })
added = R.last("USER_ADDED") or {}
T.eq("USER_ADDED with Mia", { added.USER_NAME, added.PASSCODE }, { "Mia", "1357" })

T.section("a refusal: History says why, among the lock's changes")
rb.answer = { refused = "another user on this lock already has that PIN" }
R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "1357", IS_ACTIVE = "true" })
T.eq(
  "Last Command Result",
  Properties["Last Command Result"],
  "Adding Leo failed: another user on this lock already has that PIN"
)

T.section("a forbidden change turns the write capabilities off, until the lock goes offline")
rb.answer = { forbidden = true }
R.clear()
R.proxy("DELETE_USER", { USER_ID = "4" })
caps = {}
for _, c in ipairs(R.told("CAPABILITY_CHANGED")) do
  caps[c.NAME] = c.VALUE
end
T.eq("can_add_remove_user False", caps.can_add_remove_user, "False")
rb.answer = nil
R.current:report({ status = "unlocked" })
caps = {}
for _, c in ipairs(R.told("CAPABILITY_CHANGED")) do
  caps[c.NAME] = c.VALUE
end
T.eq("a read doesn't lift it", caps.can_add_remove_user, "False")
T.eq("User Codes says read only", Properties["User Codes"], "2 users (read only)")
R.current:lost()
T.eq("the loss lifts it in User Codes too", Properties["User Codes"], "2 users")
R.current:report({ status = "locked" })
caps = {}
for _, c in ipairs(R.told("CAPABILITY_CHANGED")) do
  caps[c.NAME] = c.VALUE
end
T.eq("a lost connection does", caps.can_add_remove_user, "True")

T.section("a start again, as on a driver update, offers no users until a read says so")
local again = lockWith(slots())
R.clear()
again:start()
caps = {}
for _, c in ipairs(R.told("CAPABILITY_CHANGED")) do
  caps[c.NAME] = c.VALUE
end
T.eq("max_users 0", caps.max_users, "0")
T.eq("no add", caps.can_add_remove_user, "False")
again:report({ status = "locked" })
caps = {}
for _, c in ipairs(R.told("CAPABILITY_CHANGED")) do
  caps[c.NAME] = c.VALUE
end
T.eq("the next report's read offers them", caps.max_users, "250")

-----------------------------------------------------------------------------------------------------
T.section("Overlapping reads: only the newest answer counts, and every caller gets it")
local ob = slots()
lockWith(ob)
ob.hold = true
R.clear()
R.proxy("REQUEST_USERS")
R.proxy("REQUEST_USERS")
T.eq("two reads asked", #ob.held, 2)
ob.users[1].name = "Newer"
local second = ob.held[2]
second.done({ available = true, writable = true, users = { { key = 3, name = "Newer", pin = "2468", active = true } } })
ob.held[1].done({
  available = true,
  writable = true,
  users = { { key = 3, name = "Older", pin = "2468", active = true } },
})
local all = R.told("USERS")
T.eq("both callers answered", #all, 2)
T.eq("each with the newest read", { listed(all[1])[3].name, listed(all[2])[3].name }, { "Newer", "Newer" })

T.section("a read without PINs that takes over a read with them still reads PINs, for every caller")
local mb = slots()
lockWith(mb)
local anaId
for id, user in pairs(openUsers()) do
  if user.name == "Ana" then
    anaId = id
  end
end
mb.hold = true
R.clear()
R.proxy("REQUEST_USERS")
R.proxy("DELETE_USER", { USER_ID = tostring(anaId) })
T.eq("the delete reads while Users' read is out", #mb.held, 2)
T.eq("Users' read asks for PINs", mb.held[1].withPins, true)
T.eq("and the delete's read, taking it over, does too", mb.held[2].withPins, true)
mb.held[2].done({
  available = true,
  writable = true,
  users = {
    { key = 3, name = "Frank", pin = "2468", active = true },
    { key = 7, name = "Ana", pin = "0135", active = false },
  },
})
local merged = listed(R.last("USERS"))
local frank
for _, user in pairs(merged) do
  if user.name == "Frank" then
    frank = user
  end
end
T.eq("Users lists each PIN", frank and frank.pin, "2468")
mb.hold = false

T.section("a read the lock went offline during is abandoned, and the next report reads again")
local hb = slots()
hb.hold = true
local held = lockWith(hb)
T.eq("the first report's read is out", #hb.held, 1)
held:lost()
T.eq("User Codes says why", Properties["User Codes"], "Could not read users: the lock went offline")
held:report({ status = "locked" })
T.eq("read again", #hb.held, 2)
hb.held[1].done({ available = true, writable = true, users = { { key = 3, name = "Late", active = true } } })
T.eq("the abandoned answer is dropped", Properties["User Codes"], "Could not read users: the lock went offline")
hb.held[2].done({ available = true, writable = true, users = { { key = 3, name = "Now", active = true } } })
T.eq("the new read's answer counts", Properties["User Codes"], "1 user")

T.section("any key a backend gives: 0 or a fraction gets an ID, and a bad entry is passed over")
local kb = { hooks = {
  change = function(_, done)
    done({ refused = "no" })
  end,
} }
function kb.hooks.read(_, done)
  done({
    available = true,
    writable = true,
    users = { 7, { key = 0, name = "Zero", active = true }, { key = 2.5, name = "Half", active = false } },
  })
end
lockWith(kb)
users = openUsers()
local names = {}
for _, u in pairs(users) do
  names[#names + 1] = u.name
end
table.sort(names)
T.eq("both listed", names, { "Half", "Zero" })

T.section("an error after the hook answered is logged, and the read still counts")
local eb = { hooks = {
  change = function(_, done)
    done({ refused = "no" })
  end,
} }
function eb.hooks.read(_, done)
  done({ available = true, writable = true, users = {} })
  error("after the answer")
end
lockWith(eb)
T.eq("the answer counts", Properties["User Codes"], "0 users")

T.section("a note from the read follows the count in User Codes")
local nb = { hooks = {
  change = function(_, done)
    done({ refused = "no" })
  end,
} }
function nb.hooks.read(_, done)
  done({ available = nb.available, writable = true, users = {}, note = "managed by\nthe backend" })
end
nb.available = true
lockWith(nb)
T.eq("after the count", Properties["User Codes"], "0 users; managed by the backend")
nb.available = false
lockWith(nb)
T.eq("after not available", Properties["User Codes"], "Not available for this lock; managed by the backend")
function nb.hooks.read(_, done)
  done({ available = true, writable = true, users = {}, note = "a" .. string.rep("é", 150) })
end
lockWith(nb)
T.eq("a long one is cut whole", Properties["User Codes"], "0 users; a" .. string.rep("é", 99))

-----------------------------------------------------------------------------------------------------
T.section("History: the last week, newest first, a code use naming its change")
local since
local lock = lockWith(slots(), nil, function(from, done)
  since = from
  done({
    { at = 1000, message = "Locked", status = "locked" },
    { at = 3000, message = "Forced entry detected", source = "Lock" },
    { at = 2000, message = "Unlocked", status = "unlocked" },
  })
end)
T.eq("History offered", R.told("CAPABILITY_CHANGED")[1], { NAME = "has_internal_history", VALUE = "True" })
lock.sources:used("Frank", "unlock", 2000 * 1000 - 500)
R.proxy("REQUEST_HISTORY")
h = history(R.last("HISTORY"))
T.eq("newest first", { h[1].message, h[2].message, h[3].message }, { "Forced entry detected", "Unlocked", "Locked" })
T.eq("the backend's attribution", h[1].source, "Lock")
T.eq("a code use names the unlock", h[2].source, "Frank")
T.eq("else the backend's name", h[3].source, "Backend")
T.eq("seven days back", math.floor(C4:GetTime() / 1000) - since, 7 * 86400)

T.section("a failed history read: one entry says so, and the wait ends")
lockWith(slots(), nil, function(_, done)
  done(nil, "timed out")
end)
R.proxy("REQUEST_HISTORY")
h = history(R.last("HISTORY"))
T.eq("one entry", #h, 1)
T.eq("saying why", h[1].message, "Could not read this lock's history: timed out")

T.section("without revisions, a user is checked against what Users showed")
for _, case in ipairs({
  { "a slot given to someone else", { name = "Dana" } },
  { "a user turned off", { active = false } },
}) do
  for _, change in ipairs({
    { "DELETE_USER", "Deleting" },
    { "EDIT_USER", "Saving" },
  }) do
    local sb = slots()
    lockWith(sb)
    openUsers()
    for field, value in pairs(case[2]) do
      sb.users[1][field] = value
    end
    R.proxy(change[1], { USER_ID = "3", USER_NAME = "Frank", PASSCODE = "2468", IS_ACTIVE = "true" })
    T.eq(case[1] .. ", " .. change[1] .. ": nothing sent", #sb.changes, 0)
    T.eq(
      "and the result says why",
      Properties["Last Command Result"],
      change[2] .. " Frank failed: that user changed elsewhere since Users was opened. Open Users again"
    )
  end
end

T.section("a change sent before Users is read again after another is checked against what the app shows")
for _, backend in ipairs({ slots, records }) do
  for _, change in ipairs({
    { "EDIT_USER", "Saved" },
    { "DELETE_USER", "Deleted" },
  }) do
    local fb = backend()
    lockWith(fb)
    local id
    for listedId, user in pairs(openUsers()) do
      id = user.name == "Frank" and listedId or id
    end
    -- The read that sends Users again after a change, held so that the next change comes first.
    local read, late = fb.hooks.read, nil
    local told = #R.told("USER_CHANGED")
    fb.hooks.read = function(withPins, done)
      if not late and #R.told("USER_CHANGED") > told then
        late = function()
          read(withPins, done)
        end
        return
      end
      read(withPins, done)
    end
    local edit = { USER_ID = tostring(id), USER_NAME = "Francis", PASSCODE = "2468", IS_ACTIVE = "true" }
    R.proxy("EDIT_USER", edit)
    T.eq("Users is not read again yet", type(late), "function")
    edit.PASSCODE = "9753"
    R.proxy(change[1], edit)
    T.eq(
      change[1] .. " is made",
      Properties["Last Command Result"],
      string.format("%s user %d (%s)", change[2], id, "Francis")
    )
  end
end

T.section("a PIN changed elsewhere since Users was opened stays, unless the edit sets another")
local OLD, NEW, TYPED = "7351948260", "6048291537", "9162837405"
local pb = slots({ users = { { key = 3, name = "Frank", pin = OLD, active = true } } })
lock = lockWith(pb, { users = { pin = { min = 4, max = 10 }, nameMax = 32 } })
T.eq("Users shows the PIN", openUsers()[3].pin, OLD)
T.eq("and keeps no copy of it", dump(lock.manager.listed):find(OLD, 1, true), nil)
pb.users[1].pin = NEW
R.proxy("EDIT_USER", { USER_ID = "3", USER_NAME = "Francis", PASSCODE = OLD, IS_ACTIVE = "true" })
T.eq("a rename is only a rename", pb.changes[1].diff, { name = "Francis" })
T.eq("the new PIN stays", pb.users[1].pin, NEW)
T.eq("and the app is told it", listed(R.last("USERS"))[3].pin, NEW)
pb.users[1].pin = OLD
R.proxy("EDIT_USER", { USER_ID = "3", USER_NAME = "Francis", PASSCODE = NEW, IS_ACTIVE = "true" })
T.eq("saving it as shown changes nothing", { #pb.changes, pb.users[1].pin }, { 1, OLD })
R.proxy("EDIT_USER", { USER_ID = "3", USER_NAME = "Francis", PASSCODE = TYPED, IS_ACTIVE = "true" })
T.eq("another PIN is set", { pb.changes[2].diff.pin, pb.users[1].pin }, { TYPED, TYPED })
pb.users[1].pin = "123"
openUsers()
R.proxy("EDIT_USER", { USER_ID = "3", USER_NAME = "Francis", PASSCODE = "123", IS_ACTIVE = "false" })
T.eq("one the PIN rule would refuse can stay", pb.changes[3].diff, { active = false })
local hash = C4.Hash
C4.Hash = function() end
openUsers()
R.proxy("EDIT_USER", { USER_ID = "3", USER_NAME = "Francis", PASSCODE = TYPED, IS_ACTIVE = "false" })
C4.Hash = hash
T.eq("without a hash, a typed PIN is still set", pb.users[1].pin, TYPED)

T.section("rebound before the new lock reports: Users open on the last lock reaches nothing")
for _, command in ipairs({ "ADD_USER", "EDIT_USER", "DELETE_USER" }) do
  local moved = slots()
  lock = lockWith(moved)
  openUsers()
  lock:rebound()
  R.proxy(command, { USER_ID = "3", USER_NAME = "Leo", PASSCODE = "1357", IS_ACTIVE = "true" })
  T.eq(command .. ": nothing sent", #moved.changes, 0)
end

T.section("rebound: another lock shows nothing of the last one")
local entries = {}
local rebound = slots()
lock = lockWith(rebound, nil, function(_, done)
  done(entries)
end)
openUsers()
lock:used("Frank", "unlock")
T.eq("the last lock's code use", R.var("LAST_CODE_USER"), "Frank")
lock:report({ status = "locked", battery = 10 })
T.eq("its low battery alerted", R.count("low_battery"), 1)
rebound.refuse = { refused = "the backend is busy" }
R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "1357", IS_ACTIVE = "true" })
rebound.refuse = nil
R.proxy("REQUEST_HISTORY")
T.eq("the last lock's History has its refusal", #history(R.last("HISTORY")), 1)
R.clear()
lock:rebound()
T.eq("its status goes: INITIALIZE unknown", R.last("LOCK_STATUS_INITIALIZE").LOCK_STATUS, "unknown")
T.eq("Offline fires", R.fired, { "offline" })
T.eq("its battery goes", { R.var("BATTERY_PERCENT"), R.var("LOW_BATTERY") }, { -1, false })
T.eq("its last code use goes", R.var("LAST_CODE_USER"), "")
rebound.users = { { key = 1, name = "Zoe", pin = "1111", active = true } }
entries = { { at = math.floor(C4:GetTime() / 1000), message = "Unlocked", status = "unlocked" } }
lock:report({ status = "unlocked", battery = 10 })
T.eq("the new lock's status initializes", R.last("LOCK_STATUS_INITIALIZE").LOCK_STATUS, "unlocked")
T.eq("the new lock's battery band is told", (R.last("BATTERY_STATUS_CHANGED") or {}).BATTERY_STATUS, "critical")
T.eq("and its low battery alerts the same day", R.count("low_battery"), 1)
local users = openUsers()
T.eq("only the new lock's users", { count(users), users[1] and users[1].name }, { 1, "Zoe" })
R.proxy("REQUEST_HISTORY")
h = history(R.last("HISTORY"))
T.eq("History: no refusal of the last lock's", #h, 1)
T.eq("and no code use of the last lock's names a change", h[1].source, "Backend")

T.section("rebound: an ID from the last lock's Users names no user of the new one")
local other = records()
lock = lockWith(other)
openUsers()
lock:rebound()
other.users = { { key = "b-bob", revision = 1, name = "Bob", pin = "8642", active = true } }
lock:report({ status = "locked" })
openUsers()
R.proxy("DELETE_USER", { USER_ID = "1" })
T.eq("nothing sent", #other.changes, 0)
T.eq("Bob stays", #other.users, 1)

T.section("a name with markup leaves Users well formed")
lockWith(slots({ users = { { key = 3, name = "Tom & <Ann>", pin = "2468", active = true } } }))
openUsers()
T.contains("escaped", R.last("USERS"), "<user_name>Tom &amp; &lt;Ann&gt;</user_name>")

T.section("an edit that does not say whether the user is active leaves it")
local quiet = slots()
lockWith(quiet)
openUsers()
R.proxy("EDIT_USER", { USER_ID = "7", USER_NAME = "Ana", PASSCODE = "9753" })
T.eq("only the PIN", quiet.changes[1] and quiet.changes[1].diff, { pin = "9753" })
T.eq("still inactive", quiet.users[2].active, false)

T.section("a name the backend holds that the rule would refuse can stay on an edit")
local dotted = slots({ users = { { key = 3, name = "J.Smith", pin = "2468", active = true } } })
lockWith(dotted)
openUsers()
R.proxy("EDIT_USER", { USER_ID = "3", USER_NAME = "J.Smith", PASSCODE = "2468", IS_ACTIVE = "false" })
T.eq("only active", dotted.changes[1] and dotted.changes[1].diff, { active = false })

T.section("a refusal the adapter is unsure of reads as not confirmed")
local unsure = slots()
lockWith(unsure)
openUsers()
unsure.refuse = { refused = "the backend did not answer", unsure = true }
R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "1357", IS_ACTIVE = "true" })
T.eq("Last Command Result", Properties["Last Command Result"], "Adding Leo not confirmed: the backend did not answer")

T.section("without a history hook History is empty, and Settings answer at once")
lockWith(slots())
R.clear()
R.proxy("REQUEST_HISTORY")
T.eq("HISTORY empty", R.last("HISTORY"), "<lock_history></lock_history>")
R.proxy("REQUEST_SETTINGS")
T.eq("SETTINGS empty", R.last("SETTINGS"), "<lock_settings></lock_settings>")
R.proxy("REQUEST_CUSTOM_SETTINGS")
T.eq("CUSTOM_SETTINGS empty", R.last("CUSTOM_SETTINGS"), "<lock_custom_settings></lock_custom_settings>")

T.section("without any hook, Settings and History still answer")
lockWith(nil)
R.clear()
R.proxy("REQUEST_SETTINGS")
R.proxy("REQUEST_HISTORY")
T.eq("both answered", R.order(), { "SETTINGS", "HISTORY" })
T.eq("User Codes", Properties["User Codes"], "Not offered by this driver")

-----------------------------------------------------------------------------------------------------
T.section("PINs stay secret: no log line, property or saved value holds one")
local sb = slots({ users = { { key = 1, name = "Pat", pin = "86420", active = true } } })
lockWith(sb)
R.clear()
openUsers()
R.proxy("ADD_USER", { USER_NAME = "Kim", PASSCODE = "97531", IS_ACTIVE = "true" })
R.proxy("EDIT_USER", { USER_ID = "1", USER_NAME = "Pat", PASSCODE = "75319", IS_ACTIVE = "true" })
T.eq("no PIN anywhere", leaksOf({ "86420", "97531", "75319" }), {})
T.truthy(
  "the debug log named the command",
  (function()
    for _, line in ipairs(R.logs) do
      if line:find("Manage Lock ADD_USER", 1, true) then
        return true
      end
    end
  end)()
)
T.truthy("Manage Lock commands' params are not traced", RFP.suppressDebug[R.PROXY].ADD_USER)

T.section("a PIN in the adapter's text is masked before it is logged or shown")
local pb = slots({ users = { { key = 1, name = "Pat", pin = "86420", active = true } } })
lockWith(pb)
openUsers()
R.clear()
pb.refuse = { refused = "code 740913 already in use" }
R.proxy("ADD_USER", { USER_NAME = "Kim", PASSCODE = "740913", IS_ACTIVE = "true" })
T.eq("the refusal says why, masked", Properties["Last Command Result"], "Adding Kim failed: code **** already in use")
pb.refuse = { forbidden = true, refused = "740913 is not allowed" }
R.proxy("ADD_USER", { USER_NAME = "Kim", PASSCODE = "740913", IS_ACTIVE = "true" })
pb.refuse = nil
R.current:lost()
R.current:report({ status = "locked" })
openUsers()
local change = pb.hooks.change
pb.hooks.change = function()
  error("PIN 615284 rejected")
end
R.proxy("ADD_USER", { USER_NAME = "Kim", PASSCODE = "615284", IS_ACTIVE = "true" })
T.eq("a hook that raised: the driver failed", Properties["Last Command Result"], "Adding Kim failed: the driver failed")
pb.hooks.change = change
local read = pb.hooks.read
pb.hooks.read = function(withPins, done)
  done(nil, "no user has 381726")
end
R.proxy("EDIT_USER", { USER_ID = "1", USER_NAME = "Pat", PASSCODE = "381726", IS_ACTIVE = "true" })
T.eq("a read's reason, masked", Properties["User Codes"], "Could not read users: no user has ****")
pb.hooks.read = read
R.proxy("REQUEST_HISTORY")
T.eq("no PIN anywhere", leaksOf({ "740913", "615284", "381726" }), {})

T.section("a delete is checked against the user as the backend has them now")
local db = records()
lockWith(db)
openUsers()
db.users[1].revision = db.users[1].revision + 1
local sent = #db.changes
R.clear()
R.proxy("DELETE_USER", { USER_ID = "1" })
T.eq("a record changed elsewhere: nothing sent", #db.changes, sent)
T.eq(
  "asks to reopen Users",
  Properties["Last Command Result"],
  "Deleting Frank failed: that user changed elsewhere since Users was opened. Open Users again"
)
T.eq("no USER_DELETED", #R.told("USER_DELETED"), 0)
openUsers()
local frankId = next(listed(R.last("USERS")))
db.users = {}
R.proxy("DELETE_USER", { USER_ID = tostring(frankId) })
T.eq("one gone elsewhere: nothing sent", #db.changes, sent)
T.eq(
  "says so",
  Properties["Last Command Result"],
  "Deleting Frank failed: that user is no longer on this lock. Open Users again"
)

T.section("an answer to a change or a history read made before rebound is dropped")
local gb = slots()
local heldChange, heldHistory
gb.hooks.change = function(_, done)
  heldChange = done
end
local glock = lockWith(gb, nil, function(_, done)
  heldHistory = done
end)
openUsers()
R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "1357", IS_ACTIVE = "true" })
R.proxy("REQUEST_HISTORY")
T.truthy("both held", heldChange and heldHistory)
glock:rebound()
R.clear()
heldChange({ user = { key = 9, name = "Leo", active = true } })
heldHistory({ { at = 1000, message = "Unlocked by the last lock" } })
T.eq("no USER_ADDED, USERS or HISTORY", { #R.told("USER_ADDED"), #R.told("USERS"), #R.told("HISTORY") }, { 0, 0, 0 })
T.eq("Last Command Result untouched", Properties["Last Command Result"], "")

T.section("control characters from the backend leave USERS and HISTORY well formed")
local cb = slots({ users = { { key = 1, name = "Bad\1Name", pin = "1234", active = true } } })
lockWith(cb, nil, function(_, done)
  done({ { at = 1000, message = "Jam\0med", source = "Key\npad" } })
end)
users = openUsers()
T.eq("the name, control character a space", users[1] and users[1].name, "Bad Name")
T.eq("no control character in USERS", R.last("USERS"):find("%c"), nil)
R.proxy("REQUEST_HISTORY")
T.eq("none in HISTORY", R.last("HISTORY"):find("%c"), nil)
h = history(R.last("HISTORY"))
T.eq("message and source", { h[1].message, h[1].source }, { "Jam med", "Key pad" })

T.section("History's sources: empty or unknown names no one, so a code use can")
local at = math.floor(C4:GetTime() / 1000)
lock = lockWith(slots(), nil, function(_, done)
  done({
    { at = at - 30, message = "Unlocked", status = "unlocked", source = "unknown" },
    { at = at - 20, message = "Locked", status = "locked", source = "" },
    { at = at - 10, message = "Jammed", source = "keypad" },
  })
end)
lock.sources:used("Frank", "unlock", (at - 30) * 1000 - 500)
R.proxy("REQUEST_HISTORY")
h = history(R.last("HISTORY"))
T.eq("cleaned, named, else the backend", { h[1].source, h[2].source, h[3].source }, { "Keypad", "Backend", "Frank" })

T.section("history entries History can't show are dropped, and the list is capped")
lockWith(slots(), nil, function(_, done)
  done({
    { at = 0 / 0, message = "NaN" },
    { at = math.huge, message = "Forever" },
    { at = 1e300, message = "Too late" },
    { at = 1000, message = "Locked" },
  })
end)
R.clear()
R.proxy("REQUEST_HISTORY")
h = history(R.last("HISTORY"))
T.eq("only the one with a time", { #h, h[1] and h[1].message }, { 1, "Locked" })
local Manage = require("lib.lock.manage")
local many = {}
for i = 1, Manage.HISTORY_KEPT + 20 do
  many[i] = { at = 1000 + i, message = "Entry " .. i }
end
lockWith(slots(), nil, function(_, done)
  done(many)
end)
R.proxy("REQUEST_HISTORY")
h = history(R.last("HISTORY"))
T.eq("the newest HISTORY_KEPT", { #h, h[1].message }, { Manage.HISTORY_KEPT, "Entry " .. (Manage.HISTORY_KEPT + 20) })

T.section("an add is not confirmed by a user the backend already had")
local ab = slots({ apply = false })
lockWith(ab)
openUsers()
R.clear()
R.proxy("ADD_USER", { USER_NAME = "Frank", PASSCODE = "2468", IS_ACTIVE = "true" })
T.eq("no USER_ADDED", #R.told("USER_ADDED"), 0)
T.eq(
  "not confirmed",
  Properties["Last Command Result"],
  "Adding Frank not confirmed: the lock's users did not show it. Open Users to check before trying again"
)

T.section("refusals: History keeps the last REFUSALS_KEPT, for REFUSAL_SECONDS")
lockWith(slots())
openUsers()
for i = 1, Manage.REFUSALS_KEPT + 2 do
  R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "x" .. i })
end
R.proxy("REQUEST_HISTORY")
h = history(R.last("HISTORY"))
T.eq("REFUSALS_KEPT of them", #h, Manage.REFUSALS_KEPT)
T.eq("the newest", { h[1].id, h[#h].id }, { Manage.REFUSAL_IDS + Manage.REFUSALS_KEPT + 2, Manage.REFUSAL_IDS + 3 })
R.clock.run(Manage.REFUSAL_SECONDS * 1000)
R.proxy("REQUEST_HISTORY")
T.eq("still there at REFUSAL_SECONDS", #history(R.last("HISTORY")), Manage.REFUSALS_KEPT)
R.clock.run(1000)
R.proxy("REQUEST_HISTORY")
T.eq("gone after it", #history(R.last("HISTORY")), 0)

T.section("a hook that raises before answering: each screen still gets its answer")
local rb2 = slots()
lockWith(rb2, nil, function()
  error("history down")
end)
rb2.hooks.read = function()
  error("read down")
end
R.clear()
R.proxy("REQUEST_USERS")
T.eq("USERS, empty", R.told("USERS"), { "<lock_users></lock_users>" })
T.eq("User Codes says why", Properties["User Codes"], "Could not read users: the driver failed")
R.proxy("REQUEST_HISTORY")
h = history(R.last("HISTORY"))
T.eq("HISTORY says why", h[1] and h[1].message, "Could not read this lock's history: the driver failed")
local xb = slots()
xb.hooks.change = function()
  error("change down")
end
lockWith(xb)
openUsers()
R.clear()
R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "1357", IS_ACTIVE = "true" })
T.eq("the change: refused", Properties["Last Command Result"], "Adding Leo failed: the driver failed")
T.eq("Users and History sent again", { #R.told("USERS"), #R.told("HISTORY") }, { 1, 1 })

T.section("a hook that answers twice: the second answer is dropped")
local twice = slots()
local readOnce = twice.hooks.read
twice.hooks.read = function(withPins, done)
  readOnce(withPins, done)
  readOnce(withPins, done)
end
local changeOnce = twice.hooks.change
twice.hooks.change = function(c, done)
  changeOnce(c, done)
  done({ done = true })
end
lockWith(twice, nil, function(_, done)
  done({ { at = 1000, message = "Locked" } })
  done({ { at = 2000, message = "Unlocked" } })
end)
R.clear()
R.proxy("REQUEST_USERS")
T.eq("one USERS", #R.told("USERS"), 1)
R.clear()
R.proxy("ADD_USER", { USER_NAME = "Mia", PASSCODE = "0246", IS_ACTIVE = "true" })
T.eq("one USER_ADDED", #R.told("USER_ADDED"), 1)
T.eq("one user added", #twice.users, 3)
R.clear()
R.proxy("REQUEST_HISTORY")
T.eq("one HISTORY, the first answer", { #R.told("HISTORY"), history(R.last("HISTORY"))[1].message }, { 1, "Locked" })

T.section("PIN and name limits at their edges")
local eb2 = slots()
lockWith(eb2)
openUsers()
sent = #eb2.changes
R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "12a4" })
T.eq("a PIN with a letter", Properties["Last Command Result"], "Adding Leo failed: enter a PIN of 4 to 8 digits")
R.proxy("ADD_USER", { USER_NAME = "Leo", PASSCODE = "123456789" })
T.eq("a PIN of max + 1 digits", Properties["Last Command Result"], "Adding Leo failed: enter a PIN of 4 to 8 digits")
R.proxy("ADD_USER", { USER_NAME = string.rep("N", 65), PASSCODE = "1234" })
T.eq(
  "a name of 65",
  Properties["Last Command Result"],
  "Adding a user failed: enter a name of 1 to 64 characters, without a link or web address"
)
T.eq("none sent", #eb2.changes, sent)
R.proxy("ADD_USER", { USER_NAME = string.rep("N", 64), PASSCODE = "12345678" })
T.eq("a name of 64 and a PIN of max digits", eb2.changes[#eb2.changes].desired.name, string.rep("N", 64))
R.proxy("ADD_USER", { USER_NAME = "Mi\tla", PASSCODE = "1234" })
T.eq("a control character becomes a space", eb2.changes[#eb2.changes].desired.name, "Mi la")

T.finish()
