-- lib.lock: the connection's lifecycle and what the proxy is told of the lock's status, movement and online state.
-- The lock-control spec's status, moving and online scenarios.

local T = require("testlib")
local R = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "rig.lua")

T.section("start: the proxy hears the lock is offline, and the device is asked")
local lock, adapter = R.lock()
T.eq("ONLINE_CHANGED false", R.told("ONLINE_CHANGED"), { { STATE = "false" } })
T.eq("refresh asked once", adapter.refreshes, 1)
T.falsy("offline", lock.online)
T.eq("Lock State", Properties["Lock State"], "Unknown")
T.eq("ONLINE", R.var("ONLINE"), false)
T.eq("no history, no users, no changes offered", R.told("CAPABILITY_CHANGED"), {
  { NAME = "has_internal_history", VALUE = "False" },
  { NAME = "max_users", VALUE = "0" },
  { NAME = "can_add_remove_user", VALUE = "False" },
  { NAME = "can_edit_user", VALUE = "False" },
  { NAME = "can_edit_user_pin", VALUE = "False" },
})

T.section("first report after start: INITIALIZE, online, no Locked event")
R.clear()
lock:report({ status = "locked" })
T.eq("INITIALIZE locked", R.told("LOCK_STATUS_INITIALIZE"), {
  { LOCK_STATUS = "locked", LAST_ACTION_DESCRIPTION = "Locked" },
})
T.eq("no CHANGED", #R.told("LOCK_STATUS_CHANGED"), 0)
T.eq("ONLINE_CHANGED true", R.told("ONLINE_CHANGED"), { { STATE = "true" } })
T.eq("no event fired", R.fired, {})
T.eq("LOCK_STATE", R.var("LOCK_STATE"), "locked")
T.eq("Lock State", Properties["Lock State"], "Locked")

T.section("the same status again tells nothing")
R.clear()
lock:report({ status = "locked" })
R.hold()
T.eq("nothing told", R.order(), {})

T.section("a jam: CHANGED fault, Jammed fires")
lock:report({ status = "unlocked" })
R.clear()
lock:report({ status = "jammed" })
T.eq("CHANGED fault", R.last("LOCK_STATUS_CHANGED"), { LOCK_STATUS = "fault", LAST_ACTION_DESCRIPTION = "Jammed" })
T.eq("no event of the library's: the proxy fires Fault", R.fired, {})
T.eq("JAMMED", R.var("JAMMED"), true)

T.section("a moving lock keeps its settled status, and the proxy is not told: an unchanged status adds History")
lock:report({ status = "locked" })
R.hold()
R.clear()
lock:report({ status = "locked", moving = "unlocking" })
R.hold()
T.eq("nothing to the proxy", R.order(), {})
T.eq("Lock State names the movement", Properties["Lock State"], "Unlocking…")
T.eq("LOCK_STATE stays locked", R.var("LOCK_STATE"), "locked")
R.clear()
lock:report({ status = "unknown", moving = "unlocking" })
R.hold()
T.eq("the same movement again tells nothing", R.order(), {})
lock:report({ status = "unlocked" })
R.hold()
T.eq("then it settles", R.last("LOCK_STATUS_CHANGED").LOCK_STATUS, "unlocked")

T.section("a lost lock: INITIALIZE unknown, offline, Offline fires")
R.clear()
lock:lost()
T.eq("INITIALIZE unknown", R.told("LOCK_STATUS_INITIALIZE"), {
  { LOCK_STATUS = "unknown", LAST_ACTION_DESCRIPTION = "Unavailable" },
})
T.eq("ONLINE_CHANGED false", R.told("ONLINE_CHANGED"), { { STATE = "false" } })
T.eq("Offline fired", R.fired, { "offline" })
T.falsy("offline", lock.online)
T.eq("Lock State", Properties["Lock State"], "Unavailable")
R.clear()
lock:lost()
T.eq("a second loss tells nothing", R.order(), {})

T.section("connection lost and regained: Online fires on the way back")
R.clear()
lock:report({ status = "locked" })
T.eq("INITIALIZE on the way back", #R.told("LOCK_STATUS_INITIALIZE"), 1)
T.eq("ONLINE_CHANGED true", R.told("ONLINE_CHANGED"), { { STATE = "true" } })
T.eq("Online fired", R.fired, { "online" })

T.section("reports before start wait, and are taken in order at start")
local waiting = R.new()
waiting:report({ status = "unlocked" })
waiting:report({ status = "locked" })
T.eq("nothing told before start", #R.told("LOCK_STATUS_INITIALIZE"), 0)
waiting:start()
T.eq("the first waited report initializes", R.told("LOCK_STATUS_INITIALIZE")[1].LOCK_STATUS, "unlocked")
R.hold()
T.eq("the second changes", R.last("LOCK_STATUS_CHANGED").LOCK_STATUS, "locked")

T.section("a driver update: the proxy already shows the status, so no History entry")
local updated = R.lock()
updated:report({ status = "locked" })
R.clear()
local again = R.lock()
R.shown, R.shownBand = "locked", "normal"
again:start()
again:report({ status = "locked", battery = 90 })
T.eq("no battery notice for the band the proxy shows", #R.told("BATTERY_STATUS_CHANGED"), 0)
T.eq("no INITIALIZE for the status the proxy shows", #R.told("LOCK_STATUS_INITIALIZE"), 0)
again:report({ status = "unlocked" })
R.hold()
T.eq("a change is still told", R.last("LOCK_STATUS_CHANGED").LOCK_STATUS, "unlocked")

T.section("a driver update after the lock changed, and a Director restart")
local changed = R.lock()
R.shown = "unlocked"
changed:start()
changed:report({ status = "locked" })
T.eq("INITIALIZE locked over the unlocked the proxy shows", R.told("LOCK_STATUS_INITIALIZE")[1].LOCK_STATUS, "locked")
R.clear()
local restarted = R.lock()
restarted:start()
restarted:report({ status = "locked" })
T.eq("after a restart the proxy shows nothing: INITIALIZE", R.told("LOCK_STATUS_INITIALIZE")[1].LOCK_STATUS, "locked")

T.section("stop: a driver going away tells and fires nothing")
local going = R.lock()
going:report({ status = "locked" })
R.clear()
going:stop()
going:lost()
going:report({ status = "unlocked" })
going:reset()
R.proxy("UNLOCK")
T.eq("nothing told", R.sent, {})
T.eq("nothing fired", R.fired, {})
T.eq("the proxy still shows locked for the next load", R.shown, "locked")

T.section("a report made inside refresh waits until refresh returns")
local inner = R.adapter()
local order = {}
local insideRefresh
function inner.refresh(self)
  self.lock:report({ status = "locked" })
  insideRefresh = #R.told("LOCK_STATUS_INITIALIZE")
  order[#order + 1] = "refresh returned"
end
local nested = R.new(nil, inner)
nested:start()
order[#order + 1] = #R.told("LOCK_STATUS_INITIALIZE") > 0 and "reported" or "not reported"
T.eq("nothing told inside refresh", insideRefresh, 0)
T.eq("refresh returned before the report was taken", order, { "refresh returned", "reported" })

T.section("a report that is no state is dropped")
R.clear()
nested:report({ status = "open" })
nested:report({ status = "locked", moving = "spinning" })
R.hold()
T.eq("nothing told", R.order(), {})

T.section("reset: offline until the next report, and the device is asked")
R.clear()
nested:reset()
T.eq("INITIALIZE unknown, then the refresh's report", R.told("LOCK_STATUS_INITIALIZE"), {
  { LOCK_STATUS = "unknown", LAST_ACTION_DESCRIPTION = "Unavailable" },
  { LOCK_STATUS = "locked", LAST_ACTION_DESCRIPTION = "Locked" },
})
T.eq("Offline, then Online", R.fired, { "offline", "online" })
T.truthy("online again", nested.online)

T.section("a first report while moving: the proxy shows where it moves from, and its settling is a change")
lock = R.lock()
lock:report({ status = "locked", moving = "unlocking" })
T.eq(
  "INITIALIZE locked",
  R.last("LOCK_STATUS_INITIALIZE"),
  { LOCK_STATUS = "locked", LAST_ACTION_DESCRIPTION = "Unlocking…" }
)
R.clear()
lock:report({ status = "unlocked" })
R.hold()
local changed = R.last("LOCK_STATUS_CHANGED") or {}
T.eq("CHANGED unlocked", changed.LOCK_STATUS, "unlocked")
T.eq("as the door's change", changed.MANUAL, "true")
T.eq("told once", #R.told("LOCK_STATUS_CHANGED"), 1)

T.section("a first report while moving back where it was: no change, no event")
lock = R.lock()
lock:report({ status = "locked", moving = "unlocking" })
R.clear()
lock:report({ status = "locked" })
R.hold()
T.eq("no event fired", R.fired, {})
T.eq("no change told", #R.told("LOCK_STATUS_CHANGED"), 0)

T.section("lost() inside send drops what the dead connection reported meanwhile")
local dying = R.adapter({ answer = false })
function dying.send(self)
  self.lock:report({ status = "locked", moving = "unlocking" })
  self.lock:lost()
end
lock = R.lock(nil, dying)
lock:report({ status = "locked" })
R.clear()
R.proxy("UNLOCK")
T.falsy("offline", lock.online)
T.eq("ONLINE_CHANGED false, and no true after it", R.told("ONLINE_CHANGED"), { { STATE = "false" } })
T.eq("the command failed, Offline fired, and no Online", R.fired, { "failed", "offline" })

T.section("start again, as Director does on an update: offline until the next report, which initializes")
lock = R.lock()
lock:report({ status = "locked" })
R.clear()
lock:start()
T.falsy("offline", lock.online)
T.eq("ONLINE_CHANGED false", R.told("ONLINE_CHANGED"), { { STATE = "false" } })
T.eq("the capabilities told again", #R.told("CAPABILITY_CHANGED"), 5)
T.eq("has_internal_history among them", R.caps().has_internal_history, "False")
lock:report({ status = "locked" })
T.eq(
  "INITIALIZE locked",
  R.last("LOCK_STATUS_INITIALIZE"),
  { LOCK_STATUS = "locked", LAST_ACTION_DESCRIPTION = "Locked" }
)
T.eq("no Offline or Online event", R.fired, {})

T.section("stop drops a change held for its source")
local holding = R.lock()
holding:report({ status = "locked" })
holding:report({ status = "unlocked" })
R.clear()
holding:stop()
R.hold()
T.eq("nothing told", R.sent, {})

T.section("start shows the battery as unknown until a report carries one")
R.lock()
T.eq("Battery", Properties["Battery"], "Unknown")
T.eq("Low Battery", Properties["Low Battery"], "Unknown")
T.eq("BATTERY_PERCENT", R.var("BATTERY_PERCENT"), -1)

T.section("a movement seen from an unknown status is a change")
local arriving = R.lock()
arriving:report({ status = "unknown", moving = "locking" })
R.clear()
arriving:report({ status = "locked" })
R.hold()
T.eq("MANUAL true", (R.last("LOCK_STATUS_CHANGED") or {}).MANUAL, "true")

T.section("lost() before start drops the reports that waited for it")
local early = require("lib.lock").new(R.adapter(), { api = 1, backend = "Backend" })
early:report({ status = "locked" })
early:lost()
early:start()
T.falsy("still offline", early.online)

T.section("a lock that reports no battery tells the proxy no band")
local bare = R.lock()
bare:report({ status = "locked" })
T.eq("nothing told", R.last("BATTERY_STATUS_CHANGED"), nil)

T.section("a status after an unreadable one is set, not told as a manual change")
local blind = R.lock()
blind:report({ status = "unlocked" })
blind:report({ status = "unknown" })
R.clear()
blind:report({ status = "unlocked" })
R.hold()
T.eq("no change", R.last("LOCK_STATUS_CHANGED"), nil)
T.eq("INITIALIZE unlocked", R.last("LOCK_STATUS_INITIALIZE").LOCK_STATUS, "unlocked")
T.eq("no manual flag", R.last("LOCK_STATUS_INITIALIZE").MANUAL, nil)
T.eq("Lock State", Properties["Lock State"], "Unlocked")
blind:report({ status = "unknown" })
R.clear()
blind:used("Ana", "lock")
blind:report({ status = "locked" })
T.eq("one a code use names is still a change", (R.last("LOCK_STATUS_CHANGED") or {}).SOURCE, "Ana")
blind:report({ status = "unknown" })
R.clear()
blind:report({ status = "unlocked" })
R.clock.run(500)
blind:used("Ana", "unlock")
R.hold()
T.eq("or by a code use just after, told once", #R.told("LOCK_STATUS_CHANGED"), 1)
T.eq("by name", R.last("LOCK_STATUS_CHANGED").LAST_ACTION_DESCRIPTION, "Unlocked by Ana")
T.eq("as manual", R.last("LOCK_STATUS_CHANGED").MANUAL, "true")

R.noTimerErrors(T)
T.finish()
