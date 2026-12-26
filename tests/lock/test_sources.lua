-- lib.lock: who made a manual change (a code use just before, else the backend's changed-by, else the backend's
-- name), and the Code used event. The lock-control spec's attribution and code-use scenarios.

local T = require("testlib")
local R = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "rig.lua")
local Sources = require("lib.lock.sources")

T.section("the timings, as measured and documented")
T.eq("a change waits a second for its code use", Sources.HOLD_MS, 1000)
T.eq("a use names a change up to 15 s after it", Sources.WINDOW_MS, 15000)
T.eq("or one reported up to 2 s before it", Sources.EARLY_MS, 2000)

T.section("cleaning a backend's changed-by")
T.eq("capitalized", Sources.clean("frank"), "Frank")
T.eq("trimmed", Sources.clean("  keypad  "), "Keypad")
T.eq("unknown says nothing", Sources.clean("Unknown"), nil)
T.eq("empty says nothing", Sources.clean("  "), nil)
T.eq("not a string", Sources.clean(42), nil)
T.eq("control characters go", Sources.clean("a\nb"), "A b")
T.eq("at most 64 bytes", #Sources.clean(string.rep("x", 100)), 64)
T.eq("an accented letter is not cut in half", Sources.clean("X" .. string.rep("é", 40)), "X" .. string.rep("é", 31))
T.neq("bytes that are no character keep a name", Sources.clean("x" .. string.rep("\128", 100)), "")
T.eq("one that just fits stays", Sources.clean("Xx" .. string.rep("é", 40)), "Xx" .. string.rep("é", 31))

T.section("a keypad code use names the change it made")
local lock = R.lock()
lock:report({ status = "locked" })
R.clear()
lock:used("frank", "unlock")
T.eq("LAST_CODE_USER", R.var("LAST_CODE_USER"), "Frank")
T.eq("LAST_CODE_ACTION", R.var("LAST_CODE_ACTION"), "Unlocked")
T.eq("Code used fired", R.fired, { "code_used" })
R.clock.run(4000)
lock:report({ status = "unlocked" })
local changed = R.last("LOCK_STATUS_CHANGED")
T.eq("SOURCE Frank", changed.SOURCE, "Frank")
T.eq("LAST_ACTION_DESCRIPTION", changed.LAST_ACTION_DESCRIPTION, "Unlocked by Frank")
T.eq("MANUAL", changed.MANUAL, "true")

T.section("a code use names at most one change")
lock:report({ status = "locked" })
R.hold()
T.eq("the next change is the backend's", R.last("LOCK_STATUS_CHANGED").SOURCE, "Backend")

T.section("a code use the window's length before names the change")
R.clock.run(16000)
lock:used("Ana", "unlock")
T.eq("LAST_CODE_ACTION", R.var("LAST_CODE_ACTION"), "Unlocked")
R.clock.run(15000)
lock:report({ status = "unlocked" })
T.eq("at 15000 ms, Ana's", R.last("LOCK_STATUS_CHANGED").SOURCE, "Ana")

T.section("a code use too long before names nothing")
lock:used("Ana", "lock")
T.eq("LAST_CODE_ACTION", R.var("LAST_CODE_ACTION"), "Locked")
R.clock.run(15001)
lock:report({ status = "locked" })
R.hold()
T.eq("at 15001 ms, the backend's", R.last("LOCK_STATUS_CHANGED").SOURCE, "Backend")

T.section("a code use for the other operation names nothing")
lock:used("Ana", "lock")
R.clear()
lock:report({ status = "unlocked" })
R.hold()
T.eq("told once", #R.told("LOCK_STATUS_CHANGED"), 1)
T.eq("the backend's", R.last("LOCK_STATUS_CHANGED").SOURCE, "Backend")

T.section("an operation the keypad does not say fits either change")
R.clock.run(16000)
lock:used("Ana", "unknown")
T.eq("LAST_CODE_ACTION Used", R.var("LAST_CODE_ACTION"), "Used")
lock:report({ status = "locked" })
T.eq("Ana", R.last("LOCK_STATUS_CHANGED").SOURCE, "Ana")

T.section("a code use reported just after the change names it: the proxy is told once, with the user")
R.clear()
lock:report({ status = "unlocked" })
T.eq("held: nothing told yet", #R.told("LOCK_STATUS_CHANGED"), 0)
T.eq("Lock State shows the change at once", Properties["Lock State"], "Unlocked")
R.clock.run(500)
lock:used("Ana", "unlock")
T.eq("told once", #R.told("LOCK_STATUS_CHANGED"), 1)
T.eq("SOURCE Ana", R.last("LOCK_STATUS_CHANGED").SOURCE, "Ana")
T.eq("described", R.last("LOCK_STATUS_CHANGED").LAST_ACTION_DESCRIPTION, "Unlocked by Ana")
T.eq("still the door's", R.last("LOCK_STATUS_CHANGED").MANUAL, "true")
R.hold()
T.eq("the hold's end tells nothing more", #R.told("LOCK_STATUS_CHANGED"), 1)

T.section("the hold lasts HOLD_MS")
R.clock.run(16000)
R.clear()
lock:report({ status = "locked" })
R.clock.run(Sources.HOLD_MS - 1)
T.eq("still held just before HOLD_MS", #R.told("LOCK_STATUS_CHANGED"), 0)
R.clock.run(1)
T.eq("told at HOLD_MS", #R.told("LOCK_STATUS_CHANGED"), 1)
lock:report({ status = "unlocked" })
R.hold()

T.section("the use is spent on it, and names no later one")
R.clock.run(1000)
lock:report({ status = "locked" })
R.hold()
T.eq("the later change is the backend's", R.last("LOCK_STATUS_CHANGED").SOURCE, "Backend")

T.section("a code use after the hold ends names nothing already told")
R.clock.run(16000)
R.clear()
lock:report({ status = "unlocked" })
R.hold()
lock:used("Ana", "unlock")
T.eq("told once, as the backend's", #R.told("LOCK_STATUS_CHANGED"), 1)
T.eq("the backend's", R.last("LOCK_STATUS_CHANGED").SOURCE, "Backend")

T.section("a held change is told before the next one, and before a loss")
R.clock.run(16000)
R.clear()
lock:report({ status = "locked" })
lock:report({ status = "unlocked" })
local told = R.told("LOCK_STATUS_CHANGED")
T.eq("the first told when the second comes", #told, 1)
T.eq("locked first", told[1].LOCK_STATUS, "locked")
lock:lost()
local order = R.order()
T.eq(
  "the second told before the loss",
  { order[1], order[2], order[3] },
  { "LOCK_STATUS_CHANGED", "LOCK_STATUS_CHANGED", "LOCK_STATUS_INITIALIZE" }
)
lock:report({ status = "locked" })

T.section("changed-by from the report when no code use names the change")
lock:report({ status = "unlocked", by = "thumbturn" })
T.eq("SOURCE", R.last("LOCK_STATUS_CHANGED").SOURCE, "Thumbturn")
T.eq("description", R.last("LOCK_STATUS_CHANGED").LAST_ACTION_DESCRIPTION, "Unlocked by Thumbturn")

T.section("changed-by that says nothing: the backend's name")
lock:report({ status = "locked", by = "unknown" })
R.hold()
T.eq("SOURCE", R.last("LOCK_STATUS_CHANGED").SOURCE, "Backend")
T.eq("description", R.last("LOCK_STATUS_CHANGED").LAST_ACTION_DESCRIPTION, "Locked")

T.section("a code use before a change Control4 made names nothing later")
lock:used("Frank", "unlock")
R.proxy("UNLOCK")
lock:report({ status = "unlocked" })
T.eq("Control4's", R.last("LOCK_STATUS_CHANGED").SOURCE, "Control4")
lock:report({ status = "locked" })
lock:report({ status = "unlocked" })
T.eq("the next manual change is the backend's", R.last("LOCK_STATUS_CHANGED").SOURCE, "Backend")

T.section("the code-use variables exist from the start, empty")
R.lock()
T.eq("LAST_CODE_USER", R.var("LAST_CODE_USER"), "")
T.eq("LAST_CODE_ACTION", R.var("LAST_CODE_ACTION"), "")

T.section("History naming: each moving entry by the first use that made it, once")
local entries = {
  { at = 1000, message = "Unlocked", status = "unlocked" },
  { at = 1100, message = "Locked", status = "locked" },
  { at = 1200, message = "Unlocked", status = "unlocked", source = "Mobile device" },
  { at = 1300, message = "Low battery" },
}
Sources.name(entries, {
  { user = "Frank", operation = "unlock", at = 999000 },
  { user = "Ana", operation = "lock", at = 1099000 },
  { user = "Bo", operation = "unlock", at = 1199000 },
})
T.eq("Frank's unlock", entries[1].source, "Frank")
T.eq("Ana's lock", entries[2].source, "Ana")
T.eq("a source the backend gave stays", entries[3].source, "Mobile device")
T.eq("an entry that moved nothing stays unnamed", entries[4].source, nil)

T.section("History naming: a use reported up to EARLY_MS after the entry names it")
entries = {
  { at = 1000, message = "Unlocked", status = "unlocked" },
  { at = 2000, message = "Unlocked", status = "unlocked" },
}
Sources.name(entries, {
  { user = "Frank", operation = "unlock", at = 1002000 },
  { user = "Ana", operation = "unlock", at = 2002001 },
})
T.eq("2000 ms after: Frank's", entries[1].source, "Frank")
T.eq("2001 ms after: unnamed", entries[2].source, nil)

R.noTimerErrors(T)
T.finish()
