-- lib.lock: battery bands and the daily alert, the standard programming, the properties and variables, and the
-- relay. The lock-control spec's battery, alert, programming, properties and relay scenarios.

local T = require("testlib")
local R = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "rig.lua")
local Battery = require("lib.lock.battery")
local Programming = require("lib.lock.programming")
local Events = require("lib.events")
local Conditionals = require("lib.conditionals")
local Surface = require("lib.lock.surface")
local values = require("lib.values")

T.section("bands")
T.eq("100 normal", Battery.bandOf(100), "normal")
T.eq("51 normal", Battery.bandOf(51), "normal")
T.eq("50 warning", Battery.bandOf(50), "warning")
T.eq("26 warning", Battery.bandOf(26), "warning")
T.eq("25 critical", Battery.bandOf(25), "critical")
T.eq("0 critical", Battery.bandOf(0), "critical")
T.eq("101 none", Battery.bandOf(101), nil)
T.eq("-1 none", Battery.bandOf(-1), nil)
T.eq("NaN none", Battery.bandOf(0 / 0), nil)

T.section("a band change reaches the proxy once")
local lock = R.lock()
lock:report({ status = "locked", battery = 60 })
lock:report({ status = "locked", battery = 58 })
lock:report({ status = "locked", battery = 40 })
T.eq("normal, then warning", R.told("BATTERY_STATUS_CHANGED"), {
  { BATTERY_STATUS = "normal" },
  { BATTERY_STATUS = "warning" },
})
T.eq("Battery", Properties["Battery"], "40%")
T.eq("BATTERY_PERCENT", R.var("BATTERY_PERCENT"), 40)
T.eq("Low Battery", Properties["Low Battery"], "No")

T.section("a report without battery: the last reading stands, and the proxy's band too")
R.clear()
lock:report({ status = "locked" })
T.eq("Battery", Properties["Battery"], "40%")
T.eq("BATTERY_PERCENT", R.var("BATTERY_PERCENT"), 40)
T.eq("nothing told the proxy", #R.told("BATTERY_STATUS_CHANGED"), 0)

T.section("low battery fires once a day")
R.clear()
lock:report({ status = "locked", battery = 20 })
lock:report({ status = "locked", battery = 19 })
lock:report({ status = "locked", battery = 18, lowBattery = true })
T.eq("Low battery fired once", R.count("low_battery"), 1)
T.eq("LOW_BATTERY", R.var("LOW_BATTERY"), true)
T.eq("Low Battery", Properties["Low Battery"], "Yes")
T.eq("critical told", R.last("BATTERY_STATUS_CHANGED"), { BATTERY_STATUS = "critical" })

T.section("the next day it fires again")
R.clock.run(24 * 3600 * 1000)
lock:report({ status = "locked", battery = 18 })
T.eq("Low battery fired again", R.count("low_battery"), 2)

T.section("the device's own flag counts, at any band")
R.clock.run(24 * 3600 * 1000)
R.clear()
lock:report({ status = "locked", battery = 80, lowBattery = true })
T.eq("Low battery fired", R.count("low_battery"), 1)

T.section("the driver's push hook goes with the alert")
local adapter = R.adapter()
local pushed = {}
function adapter.lowBattery(_, percent)
  pushed[#pushed + 1] = percent
end
lock = R.lock(nil, adapter)
lock:report({ status = "locked", battery = 10 })
lock:report({ status = "locked", battery = 9 })
T.eq("pushed once, with the percentage", pushed, { 10 })

T.section("a push hook that raises does not stop the lock")
adapter = R.adapter()
function adapter.lowBattery()
  error("push service down")
end
lock = R.lock(nil, adapter)
lock:report({ status = "locked", battery = 10 })
T.eq("the event still fired", R.count("low_battery"), 1)
T.eq("the status still told", R.last("LOCK_STATUS_INITIALIZE").LOCK_STATUS, "locked")

T.section("the standard events, by their standard names")
R.lock()
local names = {}
for _, event in ipairs(Programming.EVENTS) do
  local saved = Events:getEvents()[Programming.NAMESPACE][event.key]
  names[#names + 1] = saved and saved.name or ("missing " .. event.key)
end
T.eq("every event", names, {
  "Online",
  "Offline",
  "Low battery",
  "Command confirmed",
  "Command failed",
  "Code used",
})

T.section("the standard conditionals follow the lock's state")
lock = R.lock()
local saved = Conditionals:getConditionals()[Programming.NAMESPACE]
local function test(key)
  return TC[saved[key].name]()
end
T.eq("statements", {
  saved.online.condition_statement,
  saved.locked.condition_statement,
  saved.unlocked.condition_statement,
  saved.jammed.condition_statement,
  saved.low_battery.condition_statement,
}, { "is online", "is locked", "is unlocked", "is jammed", "has low battery" })
T.falsy("offline: is online", test("online"))
lock:report({ status = "locked", battery = 10 })
T.truthy("is online", test("online"))
T.truthy("is locked", test("locked"))
T.falsy("is unlocked", test("unlocked"))
T.truthy("has low battery", test("low_battery"))
lock:report({ status = "jammed" })
T.truthy("is jammed", test("jammed"))
lock:lost()
T.falsy("offline, is locked is false", test("locked"))
T.falsy("offline, is jammed is false", test("jammed"))

T.section("properties and variables follow a report")
lock = R.lock()
lock:report({ status = "locked", battery = 80 })
T.eq("Lock State", Properties["Lock State"], "Locked")
T.eq("Battery", Properties["Battery"], "80%")
T.eq("LOCK_STATE", R.var("LOCK_STATE"), "locked")
T.eq("BATTERY_PERCENT", R.var("BATTERY_PERCENT"), 80)
T.eq("ONLINE", R.var("ONLINE"), true)
T.eq("JAMMED", R.var("JAMMED"), false)
local heard = Properties["Last Update"]
T.neq("Last Update is set", heard, "")
R.clock.run(60000)
lock:report({ status = "locked", battery = 80 })
T.neq("and moves with a report of the same state", Properties["Last Update"], heard)

T.section("a variable only a deleted record is left of is made again")
-- lib.values leaves the same record for a variable an older driver made.
lock = R.lock()
values:delete("COMMAND_OUTCOME")
T.truthy("its record is a deleted one", values:getValue("COMMAND_OUTCOME").deleted)
local id = values:getValue("COMMAND_OUTCOME").id
Surface.start()
T.eq("COMMAND_OUTCOME", R.var("COMMAND_OUTCOME"), "none")
T.falsy("its record is live, so a restart restores it", values:getValue("COMMAND_OUTCOME").deleted)
T.eq("under the ID it had", values:getValue("COMMAND_OUTCOME").id, id)
lock:report({ status = "locked", battery = 40 })
Surface.start()
T.eq("a live variable keeps its value", R.var("BATTERY_PERCENT"), 40)

T.section("a command under way when the driver stopped does not stay pending")
Surface.outcome("pending")
Surface.start()
T.eq("COMMAND_OUTCOME", R.var("COMMAND_OUTCOME"), "none")
T.eq("Command Outcome", Properties["Command Outcome"], "none")
Surface.outcome("failed: the lock jammed")
Surface.start()
T.eq("an outcome that ended stays", R.var("COMMAND_OUTCOME"), "failed: the lock jammed")

T.section("a property the driver.xml leaves out is skipped")
Properties["Battery"] = nil
lock:report({ status = "locked", battery = 70 })
T.eq("Battery stays absent", Properties["Battery"], nil)
T.eq("BATTERY_PERCENT still kept", R.var("BATTERY_PERCENT"), 70)

T.section("the relay follows the lock")
lock = R.lock({ relay = R.RELAY })
lock:report({ status = "locked" })
T.eq("set closed at the first report", R.order(R.RELAY), { "STATE_CLOSED" })
R.clear()
lock:report({ status = "unlocked" })
lock:report({ status = "unlocked", moving = "locking" })
lock:report({ status = "locked" })
T.eq("opened, then closed", R.order(R.RELAY), { "OPENED", "CLOSED" })

T.section("relay bound while locked: STATE_CLOSED")
R.clear()
OnBindingChanged(R.RELAY, "RELAY", true)
T.eq("told its state", R.order(R.RELAY), { "STATE_CLOSED" })

T.section("relay commands")
local relayAdapter = R.adapter()
lock = R.lock({ relay = R.RELAY }, relayAdapter)
lock:report({ status = "locked" })
R.proxy("OPEN", {}, R.RELAY)
lock:report({ status = "unlocked" })
R.proxy("CLOSE", {}, R.RELAY)
lock:report({ status = "locked" })
R.proxy("TOGGLE", {}, R.RELAY)
lock:report({ status = "unlocked" })
R.proxy("PULSE", {}, R.RELAY)
lock:report({ status = "locked" })
R.proxy("TRIGGER", {}, R.RELAY)
local sentOps = {}
for _, cmd in ipairs(relayAdapter.sent) do
  sentOps[#sentOps + 1] = cmd.op
end
T.eq(
  "OPEN unlocks, CLOSE locks, TOGGLE, PULSE and TRIGGER toggle",
  sentOps,
  { "unlock", "lock", "unlock", "lock", "unlock" }
)

T.section("no relay: nothing goes to binding 10")
lock = R.lock()
lock:report({ status = "locked" })
T.eq("nothing", R.order(R.RELAY), {})
T.section("a low battery stays low through a report without battery")
lock = R.lock()
lock:report({ status = "locked", battery = 15 })
lock:report({ status = "unlocked" })
T.eq("LOW_BATTERY", R.var("LOW_BATTERY"), true)
T.eq("BATTERY_PERCENT", R.var("BATTERY_PERCENT"), 15)
T.truthy("the conditional's low", lock.battery.low)

T.section("a report carries only some of the battery: the rest stands")
lock = R.lock()
lock:report({ status = "locked", battery = 80 })
lock:report({ status = "locked", lowBattery = false })
T.eq("percent kept", R.var("BATTERY_PERCENT"), 80)
lock:report({ status = "locked", battery = 250, lowBattery = true })
T.eq("an unusable percent keeps the last", R.var("BATTERY_PERCENT"), 80)
T.eq("the flag it carried", R.var("LOW_BATTERY"), true)
lock:report({ status = "locked", battery = 250 })
T.eq("nothing usable: the flag stands", R.var("LOW_BATTERY"), true)

R.noTimerErrors(T)
T.finish()
