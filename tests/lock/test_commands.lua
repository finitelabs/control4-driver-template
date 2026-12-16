-- lib.lock: commands from Control4, the toggle rule, the ledger's window, MANUAL and SOURCE, and command outcomes.
-- The lock-control spec's command, outcome and commanded-versus-manual scenarios.

local T = require("testlib")
local R = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "rig.lua")

--- The ops the adapter was sent.
local function ops(adapter)
  local out = {}
  for _, cmd in ipairs(adapter.sent) do
    out[#out + 1] = cmd.op
  end
  return out
end

T.section("offline: nothing is sent, and the outcome says why")
local lock, adapter = R.lock()
R.proxy("UNLOCK")
T.eq("nothing sent", adapter.sent, {})
T.eq("Command Outcome", Properties["Command Outcome"], "failed: the lock is offline")
T.eq("COMMAND_OUTCOME", R.var("COMMAND_OUTCOME"), "failed: the lock is offline")
T.eq("Command failed fired", R.count("failed"), 1)

T.section("unknown: nothing is sent")
lock:report({ status = "unknown" })
R.clear()
R.proxy("LOCK")
R.proxy("TOGGLE")
T.eq("nothing sent", adapter.sent, {})
T.eq("Command Outcome", Properties["Command Outcome"], "failed: the lock's state is unknown")

T.section("the toggle rule")
lock:report({ status = "locked" })
R.proxy("TOGGLE")
T.eq("locked toggles to unlock", ops(adapter), { "unlock" })
lock:report({ status = "unlocked" })
R.proxy("TOGGLE")
T.eq("unlocked toggles to lock", ops(adapter)[2], "lock")
lock:report({ status = "jammed" })
R.proxy("TOGGLE")
T.eq("jammed toggles to lock, the safe reading", ops(adapter)[3], "lock")
lock:report({ status = "locked" })
lock:report({ status = "locked", moving = "unlocking" })
R.proxy("TOGGLE")
T.eq("unlocking toggles to lock", ops(adapter)[4], "lock")
lock:report({ status = "unlocked", moving = "locking" })
R.proxy("TOGGLE")
T.eq("locking toggles to unlock", ops(adapter)[5], "unlock")

T.section("a second tap while the first is on its way reverses it")
lock, adapter = R.lock()
lock:report({ status = "locked" })
R.proxy("TOGGLE")
R.clock.run(2000)
R.proxy("TOGGLE")
T.eq("unlock, then lock again", ops(adapter), { "unlock", "lock" })
R.proxy("TOGGLE")
T.eq("a third tap unlocks", ops(adapter)[3], "unlock")
R.clock.run(31000)
R.proxy("TOGGLE")
T.eq("once the window is over, the settled state decides", ops(adapter)[4], "unlock")

T.section("a change from Control4: MANUAL false, SOURCE Control4, confirmed")
lock, adapter = R.lock()
lock:report({ status = "locked" })
R.clear()
R.proxy("UNLOCK")
T.eq("pending while it moves", Properties["Command Outcome"], "pending")
R.clock.run(3000)
lock:report({ status = "unlocked" })
local changed = R.last("LOCK_STATUS_CHANGED")
T.eq("MANUAL false", changed.MANUAL, "false")
T.eq("SOURCE Control4", changed.SOURCE, "Control4")
T.eq("confirmed", Properties["Command Outcome"], "confirmed")
T.eq("Command confirmed, then Unlocked", R.fired, { "confirmed", "unlocked" })

T.section("a change at the door: MANUAL true, the backend named")
R.clear()
lock:report({ status = "locked" })
changed = R.last("LOCK_STATUS_CHANGED")
T.eq("MANUAL true", changed.MANUAL, "true")
T.eq("SOURCE is the backend", changed.SOURCE, "Backend")
T.eq("Locked fired", R.fired, { "locked" })

T.section("a change after the window is not Control4's, and the command expired")
lock, adapter = R.lock()
lock:report({ status = "locked" })
R.proxy("UNLOCK")
R.clear()
R.clock.run(30001)
T.eq("expired", Properties["Command Outcome"], "expired")
T.eq("Command failed fired", R.fired, { "failed" })
lock:report({ status = "unlocked" })
T.eq("MANUAL true", R.last("LOCK_STATUS_CHANGED").MANUAL, "true")

T.section("a command for where the lock already is confirms on acceptance")
lock, adapter = R.lock()
lock:report({ status = "locked" })
R.clear()
R.proxy("LOCK")
T.eq("sent", ops(adapter), { "lock" })
T.eq("confirmed at once", Properties["Command Outcome"], "confirmed")
T.eq("Command confirmed", R.fired, { "confirmed" })

T.section("one the adapter has not answered confirms at the window's end if the lock is there")
lock, adapter = R.lock(nil, R.adapter({ answer = false }))
lock:report({ status = "locked" })
R.proxy("LOCK")
T.eq("pending", Properties["Command Outcome"], "pending")
R.clock.run(30001)
T.eq("confirmed", Properties["Command Outcome"], "confirmed")

T.section("a refusal fails the command")
lock, adapter = R.lock(nil, R.adapter({ answer = "refused" }))
lock:report({ status = "locked" })
R.clear()
R.proxy("UNLOCK")
T.eq("failed with the reason", Properties["Command Outcome"], "failed: the lock refused it")
T.eq("Command failed", R.fired, { "failed" })

T.section("a wrong code fails the command and names the Lock Code property")
lock, adapter = R.lock({ commandCode = true }, R.adapter({ answer = "invalid_code" }))
lock:report({ status = "locked" })
R.proxy("UNLOCK")
T.eq("no code set", Properties["Command Outcome"], "failed: the lock needs a code: enter Lock Code in Properties")
Properties["Lock Code"] = "2468"
R.proxy("UNLOCK")
T.eq("a code set", Properties["Command Outcome"], "failed: the lock refused the code: check Lock Code in Properties")

T.section("two requests while moving: each settles as Control4's")
lock, adapter = R.lock()
lock:report({ status = "locked" })
R.proxy("UNLOCK")
lock:report({ status = "locked", moving = "unlocking" })
R.proxy("TOGGLE")
T.eq("unlock, then lock", ops(adapter), { "unlock", "lock" })
R.clear()
lock:report({ status = "unlocked" })
T.eq("the unlock is Control4's", R.last("LOCK_STATUS_CHANGED").MANUAL, "false")
lock:report({ status = "locked" })
T.eq("the lock is Control4's", R.last("LOCK_STATUS_CHANGED").MANUAL, "false")
T.eq("both confirmed", R.count("confirmed"), 2)

T.section("a jam ends pending requests")
lock, adapter = R.lock()
lock:report({ status = "unlocked" })
R.proxy("LOCK")
R.clear()
lock:report({ status = "jammed" })
T.eq("failed: jammed", Properties["Command Outcome"], "failed: the lock jammed")
T.eq("Command failed, then Jammed", R.fired, { "failed", "jammed" })
lock:report({ status = "locked" })
T.eq("the later lock by hand is manual", R.last("LOCK_STATUS_CHANGED").MANUAL, "true")

T.section("a movement that settles back ends what Control4 asked")
lock, adapter = R.lock()
lock:report({ status = "unlocked" })
R.proxy("LOCK")
lock:report({ status = "unlocked", moving = "locking" })
R.clear()
lock:report({ status = "unlocked" })
T.eq("failed", Properties["Command Outcome"], "failed: the lock went back to unlocked")
T.eq("the status is told settled", R.last("LOCK_STATUS_CHANGED"), {
  LOCK_STATUS = "unlocked",
  LAST_ACTION_DESCRIPTION = "Unlocked",
})
T.eq("no Unlocked event", R.count("unlocked"), 0)

T.section("the window comes from the profile")
lock, adapter = R.lock({ windowMs = 5000 })
lock:report({ status = "locked" })
R.proxy("UNLOCK")
R.clock.run(5001)
T.eq("expired after 5 s", Properties["Command Outcome"], "expired")

T.section("the Lock Code goes with each command and into no log")
lock, adapter = R.lock({ commandCode = true })
Properties["Lock Code"] = "135790"
lock:report({ status = "locked" })
R.clear()
R.proxy("UNLOCK")
T.eq("the code is sent", adapter.sent[1].code, "135790")
local leaked = false
for _, line in ipairs(R.logs) do
  leaked = leaked or line:find("135790", 1, true) ~= nil
end
T.falsy("no log line holds it", leaked)
Properties["Lock Code"] = "bad\ncode"
R.proxy("LOCK")
T.eq("a code with a control character is not sent", adapter.sent[2].code, nil)

T.section("without commandCode no code is sent")
lock, adapter = R.lock()
Properties["Lock Code"] = "135790"
lock:report({ status = "locked" })
R.proxy("UNLOCK")
T.eq("no code", adapter.sent[1].code, nil)
T.finish()
