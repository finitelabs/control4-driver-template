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
R.current:lost()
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
local leaks = {}
for _, line in ipairs(R.logs) do
  for _, pin in ipairs({ "86420", "97531", "75319" }) do
    if line:find(pin, 1, true) then
      leaks[#leaks + 1] = line
    end
  end
end
for name, value in pairs(Properties) do
  for _, pin in ipairs({ "86420", "97531", "75319" }) do
    if tostring(value):find(pin, 1, true) then
      leaks[#leaks + 1] = "property " .. name
    end
  end
end
T.eq("no PIN anywhere", leaks, {})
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

T.finish()
