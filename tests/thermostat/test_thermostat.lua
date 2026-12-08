-- lib.thermostat: the facade end to end, over the proxy binding, a fake adapter and a virtual clock. What the
-- proxy is told, what the adapter is sent, the display scale, the windows, the remote sensor and Extras.

local T = require("testlib")

require("c4_shim")

local F = require("c4_fixtures")
local persist = require("lib.persist")
local values = require("lib.values")

local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
local Scale = require("lib.thermostat.scale")
local Types = require("lib.thermostat.types")

local PROXY, PROXY_DEVICE, OUTPUT, REMOTE = 5001, 900, 5010, 7100

local clock = F.virtualClock()

-- What went to each binding, in order.
local sent = {}
C4.SendToProxy = function(_, id, cmd, params)
  sent[#sent + 1] = { id = id, cmd = cmd, params = params }
end

-- The proxy's variables, and its device on the binding.
local vars = {}
C4.GetDeviceVariable = function(_, _, variable)
  return vars[variable]
end
local bound = true
C4.GetBoundConsumerDevices = function(_, _, binding)
  if binding == PROXY and bound then
    return { [PROXY_DEVICE] = "Thermostat" }
  end
  return {}
end

--- The notifies to the proxy named `name`, in order.
local function told(name, id)
  local out = {}
  for _, s in ipairs(sent) do
    if s.id == (id or PROXY) and s.cmd == name then
      out[#out + 1] = s.params
    end
  end
  return out
end

--- The last params told for `name`, or nil.
local function last(name, id)
  local all = told(name, id)
  return all[#all]
end

--- The order of the notifies to the proxy.
local function order()
  local out = {}
  for _, s in ipairs(sent) do
    if s.id == PROXY then
      out[#out + 1] = s.cmd
    end
  end
  return out
end

local function indexOf(list, name)
  for i, v in ipairs(list) do
    if v == name then
      return i
    end
  end
  return nil
end

local PROFILE = {
  api = Types.API,
  proxy = PROXY,
  outputs = { temperature = OUTPUT },
  remoteSensor = REMOTE,
  setpoints = { "dual", "single", "heat" },
  hvacModes = { "Off", "Heat", "Cool", "Auto" },
  hvacStates = { "Off", "Heat", "Cool" },
  fanModes = { "Auto", "On" },
  fanStates = { "Off", "On" },
  holdModes = { "Off", "Permanent" },
  humidity = true,
  extras = true,
}

local function dual(extra)
  local d = {
    setpoints = "dual",
    ranges = { heat = { min = 5, max = 30 }, cool = { min = 10, max = 35 } },
    deadband = 2,
    hvacModes = { "Off", "Heat", "Cool", "Auto" },
    fanModes = { "Auto", "On" },
    holdModes = { "Off", "Permanent" },
  }
  for k, v in pairs(extra or {}) do
    d[k] = v
  end
  return d
end

--- A fresh thermostat: persist cleared, the proxy told nothing yet.
--- @param opts table|nil { scale = "C"|"F", var = string|nil, record = table|nil, profile = table|nil }
local function fresh(opts)
  opts = opts or {}
  for _, key in ipairs({ "thermostat_scale", "RemoteReading", "RemoteSensorInUse" }) do
    persist:delete(key)
  end
  if opts.record then
    persist:set("thermostat_scale", opts.record)
  end
  ShimSetTemperatureScale(opts.scale or "FAHRENHEIT")
  vars = { [1100] = opts.var }
  bound = true
  sent = {}
  local adapter = { sent = {}, refreshes = 0 }
  function adapter:send(cmd)
    self.sent[#self.sent + 1] = cmd
    if self.onSend then
      self.onSend(cmd)
    end
  end
  function adapter:refresh()
    self.refreshes = self.refreshes + 1
  end
  local t = Fixture.new(adapter, opts.profile or PROFILE)
  return t, adapter
end

--- A thermostat started and online with a dual device at 20/25, Heat, in the given display scale.
local function online(scale, device)
  local t, adapter = fresh({ record = { letter = scale or "C", chosen = true } })
  t:start()
  t:declare(device or dual())
  t:report({ kind = "push", temperature = 21, heat = 20, cool = 25, hvacMode = "Heat", fanMode = "Auto" })
  sent = {}
  return t, adapter
end

T.section("start tells CONNECTION false, then the persisted display scale, and asks the device")
do
  local t, adapter = fresh({ record = { letter = "C", chosen = true } })
  t:start()
  T.eq("connection first", sent[1] and sent[1].cmd, "CONNECTION")
  T.eq("false", sent[1].params.CONNECTED, "false")
  T.eq("the chosen scale, though the project is F", last("SCALE_CHANGED"), { SCALE = "C" })
  T.eq("refresh asked once", adapter.refreshes, 1)
  T.eq("Connected variable", values:getValue("Connected").value, false)
end

T.section("with no record, a whole word in SCALE is a choice and a bare letter is none")
do
  local t = fresh({ scale = "CELSIUS", var = "FAHRENHEIT" })
  t:start()
  T.eq("the word", last("SCALE_CHANGED"), { SCALE = "F" })
  T.eq("persisted as chosen", persist:get("thermostat_scale"), { letter = "F", chosen = true })
  t = fresh({ scale = "CELSIUS", var = "F" })
  t:start()
  T.eq("a letter follows the project", last("SCALE_CHANGED"), { SCALE = "C" })
  T.eq("persisted as not chosen", persist:get("thermostat_scale"), { letter = "C", chosen = false })
end

T.section("an unreadable SCALE tells no scale, and is read again until it can be")
do
  local t = fresh({ scale = "CELSIUS" })
  vars = {}
  t:start()
  T.eq("nothing told", #told("SCALE_CHANGED"), 0)
  T.eq("nothing persisted", persist:get("thermostat_scale"), nil)
  vars[1100] = "FAHRENHEIT"
  clock.run(2000)
  T.eq("told once readable", last("SCALE_CHANGED"), { SCALE = "F" })
end

T.section("a record that follows the project follows a project change")
do
  local t = fresh({ scale = "CELSIUS", record = { letter = "F", chosen = false } })
  t:start()
  T.eq("the project's", last("SCALE_CHANGED"), { SCALE = "C" })
end

T.section("the first report tells everything, and CONNECTION true last")
do
  local t = fresh({ record = { letter = "F", chosen = true } })
  t:start()
  t:declare(dual())
  sent = {}
  t:report({ kind = "push", temperature = 21.3, heat = 20.3, cool = 25, hvacMode = "Heat", hvacState = "Heat" })
  local o = order()
  T.eq("CONNECTION last", o[#o], "CONNECTION")
  T.eq("true", last("CONNECTION"), { CONNECTED = "true" })
  T.check("caps before values", indexOf(o, "DYNAMIC_CAPABILITIES_CHANGED") < indexOf(o, "HEAT_SETPOINT_CHANGED"))
  T.check("allowed holds before the hold", indexOf(o, "ALLOWED_HOLD_MODES_CHANGED") < indexOf(o, "HOLD_MODE_CHANGED"))
  T.eq("allowed hvac modes", last("ALLOWED_HVAC_MODES_CHANGED").MODES, "Off,Heat,Cool,Auto")
  T.eq("allowed holds", last("ALLOWED_HOLD_MODES_CHANGED"), { MODES = "Off,Permanent" })
  T.eq("hold Off when the device reports none", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
  T.eq("temperature in F on its resolution", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "70", SCALE = "F" })
  T.eq("heat in F", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "69", SCALE = "F" })
  T.eq("cool in F", last("COOL_SETPOINT_CHANGED"), { SETPOINT = "77", SCALE = "F" })
  T.eq("caps are strings", last("DYNAMIC_CAPABILITIES_CHANGED").CAN_HEAT, "true")
  T.eq("output", last("VALUE_CHANGED", OUTPUT).CELSIUS, 21.3)
  T.eq("Connected variable", values:getValue("Connected").value, true)
  sent = {}
  t:report({ kind = "push", temperature = 21.3, heat = 20.3, cool = 25, hvacMode = "Heat", hvacState = "Heat" })
  T.eq("the same report tells nothing", #sent, 0)
end

T.section("a report before declare is dropped; one before start waits for it")
do
  local t = fresh({ record = { letter = "C", chosen = true } })
  t:declare(dual())
  t:report({ kind = "push", temperature = 20, hvacMode = "Heat" })
  T.eq("nothing told before start", #sent, 0)
  t:start()
  T.eq("taken at start", last("CONNECTION"), { CONNECTED = "true" })
end

T.section("a report is taken aspect by aspect: a bad reading drops alone")
do
  local t = online("C")
  t:report({ kind = "push", temperature = 0 / 0, hvacMode = "Cool" })
  T.eq("the mode still applies", last("HVAC_MODE_CHANGED"), { MODE = "Cool" })
  T.eq("no temperature told", #told("TEMPERATURE_CHANGED"), 0)
  t:report({ kind = "push", hvacState = "Heating", hvacMode = "Heat" })
  T.eq("a state the profile lacks is not told", #told("HVAC_STATE_CHANGED"), 0)
  T.eq("and the mode still applies", last("HVAC_MODE_CHANGED"), { MODE = "Heat" })
  t:report({ kind = "push", hvacState = "Heat" })
  T.eq("a state it has is told", last("HVAC_STATE_CHANGED"), { STATE = "Heat" })
end

T.section("SET_SETPOINT_HEAT in F reads FAHRENHEIT, lands on the step and is told back")
do
  local t, adapter = online("F")
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { FAHRENHEIT = "72", CELSIUS = "22", KELVIN = "2952" })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("a state command", cmd.kind, "state")
  T.eq("heat on the 0.5 step", cmd.heat, 22)
  T.eq("sets heat only", cmd.sets, { heat = true })
  T.eq("carries the rest", { cmd.cool, cmd.hvacMode, cmd.fanMode }, { 25, "Heat", "Auto" })
  T.eq("told at once", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "72", SCALE = "F" })
end

T.section("the deadband moves the other setpoint, and both are told")
do
  local t, adapter = online("C")
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "24.5" })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("both", { cmd.heat, cmd.cool }, { 24.5, 26.5 })
  T.eq("both set", cmd.sets, { heat = true, cool = true })
  T.eq("cool told", last("COOL_SETPOINT_CHANGED"), { SETPOINT = "26.5", SCALE = "C" })
end

T.section("a setpoint past the range is held in it; the same value sends nothing and is told back")
do
  local t, adapter = online("C")
  ReceivedFromProxy(PROXY, "SET_SETPOINT_COOL", { CELSIUS = "40" })
  T.eq("held at the max", adapter.sent[#adapter.sent].cool, 35)
  local n = #adapter.sent
  sent = {}
  ReceivedFromProxy(PROXY, "SET_SETPOINT_COOL", { CELSIUS = "35" })
  T.eq("nothing sent", #adapter.sent, n)
  T.eq("told back", last("COOL_SETPOINT_CHANGED"), { SETPOINT = "35", SCALE = "C" })
end

T.section("INC and DEC move the shown value one unit, on the device's step, and never stick in F")
do
  local t, adapter = online("F")
  local seen = {}
  for _ = 1, 4 do
    ReceivedFromProxy(PROXY, "INC_SETPOINT_HEAT", {})
    seen[#seen + 1] = last("HEAT_SETPOINT_CHANGED").SETPOINT
  end
  T.eq("each press moves one degree", seen, { "69", "70", "71", "72" })
  T.eq("on the device's step", adapter.sent[#adapter.sent].heat, 22)
  ReceivedFromProxy(PROXY, "DEC_SETPOINT_HEAT", {})
  T.eq("down", last("HEAT_SETPOINT_CHANGED").SETPOINT, "71")
  local c = online("C")
  ReceivedFromProxy(PROXY, "INC_SETPOINT_HEAT", {})
  T.eq("C steps 0.5", last("HEAT_SETPOINT_CHANGED").SETPOINT, "20.5")
end

T.section("a window shows the command until the device agrees; a stale push does not undo it")
do
  local t = online("C")
  ReceivedFromProxy(PROXY, "SET_MODE_HVAC", { MODE = "Cool" })
  T.eq("shown at once", last("HVAC_MODE_CHANGED"), { MODE = "Cool" })
  sent = {}
  t:report({ kind = "push", hvacMode = "Heat" })
  T.eq("a stale push tells nothing", #told("HVAC_MODE_CHANGED"), 0)
  t:report({ kind = "push", hvacMode = "Cool" })
  t:report({ kind = "push", hvacMode = "Heat" })
  T.eq("after agreement, a push is the device's", last("HVAC_MODE_CHANGED"), { MODE = "Heat" })
end

T.section("a final report ends the window; so does its time")
do
  local t = online("C")
  ReceivedFromProxy(PROXY, "SET_MODE_HVAC", { MODE = "Cool" })
  t:report({ kind = "final", hvacMode = "Heat" })
  T.eq("final", last("HVAC_MODE_CHANGED"), { MODE = "Heat" })
  ReceivedFromProxy(PROXY, "SET_MODE_HVAC", { MODE = "Auto" })
  t:report({ kind = "push", hvacMode = "Heat" })
  clock.run(5000)
  T.eq("expired", last("HVAC_MODE_CHANGED"), { MODE = "Heat" })
end

T.section("refused ends the command's window at once")
do
  local t, adapter = online("C")
  ReceivedFromProxy(PROXY, "SET_MODE_FAN", { MODE = "On" })
  t:refused(adapter.sent[#adapter.sent].id)
  T.eq("the device's mode", last("FAN_MODE_CHANGED"), { MODE = "Auto" })
end

T.section("waits holds a window open past its time; retryMs resends the newest command")
do
  local t, adapter = online("C", dual({ feedback = { waitMs = 1000, retryMs = 400 } }))
  ReceivedFromProxy(PROXY, "SET_MODE_HVAC", { MODE = "Cool" })
  local id = adapter.sent[#adapter.sent].id
  local n = #adapter.sent
  clock.run(450)
  T.eq("resent", #adapter.sent, n + 1)
  T.eq("the same command", adapter.sent[#adapter.sent].id, id)
  t:report({ kind = "push", hvacMode = "Heat", waits = id })
  clock.run(3000)
  T.eq("still shown while the device waits", last("HVAC_MODE_CHANGED"), { MODE = "Cool" })
  t:report({ kind = "push", hvacMode = "Cool" })
  local m = #adapter.sent
  clock.run(3000)
  T.eq("no resend once agreed", #adapter.sent, m)
end

T.section("a refusal made inside send shows the device's value at once")
do
  local t, adapter = online("C")
  adapter.onSend = function(cmd)
    t:refused(cmd.id)
  end
  ReceivedFromProxy(PROXY, "SET_MODE_FAN", { MODE = "On" })
  adapter.onSend = nil
  T.eq("sent", adapter.sent[#adapter.sent].fanMode, "On")
  T.eq("its window closed", t.ledger:open(), false)
  T.eq("the device's mode", last("FAN_MODE_CHANGED"), { MODE = "Auto" })
  sent = {}
  clock.run(5000)
  T.eq("nothing more when the window would have ended", #told("FAN_MODE_CHANGED"), 0)
end

T.section("a mode the device does not offer is refused and told back")
do
  local _, adapter = online("C")
  local n = #adapter.sent
  ReceivedFromProxy(PROXY, "SET_MODE_HVAC", { MODE = "Dry" })
  T.eq("nothing sent", #adapter.sent, n)
  T.eq("told back", last("HVAC_MODE_CHANGED"), { MODE = "Heat" })
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "permanent" })
  T.eq("a hold by any name", adapter.sent[#adapter.sent].holdMode, "Permanent")
end

T.section("offline, device commands are refused and the value told back")
do
  local t, adapter = online("C")
  t:lost()
  T.eq("CONNECTION false", last("CONNECTION"), { CONNECTED = "false" })
  T.eq("the output unavailable", last("VALUE_UNAVAILABLE", OUTPUT), { STATUS = "offline" })
  local n = #adapter.sent
  sent = {}
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "22" })
  T.eq("nothing sent", #adapter.sent, n)
  T.eq("told back", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "20", SCALE = "C" })
  T.eq("nothing else", #sent, 1)
  t:lost()
  T.eq("lost is idempotent", #told("CONNECTION"), 0)
end

T.section("SET_SCALE is a choice: persisted, and every temperature told again in it")
do
  local t = online("C")
  ReceivedFromProxy(PROXY, "SET_SCALE", { SCALE = "FAHRENHEIT" })
  T.eq("scale", last("SCALE_CHANGED"), { SCALE = "F" })
  T.eq("heat again", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "68", SCALE = "F" })
  T.eq("room again", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "70", SCALE = "F" })
  T.eq("persisted", persist:get("thermostat_scale"), { letter = "F", chosen = true })
  sent = {}
  ReceivedFromProxy(PROXY, "SET_SCALE", { SCALE = "F" })
  T.eq("the same scale is told back", told("SCALE_CHANGED"), { { SCALE = "F" } })
  ReceivedFromProxy(PROXY, "SET_SCALE", { SCALE = "K" })
  T.eq("not a scale", #told("SCALE_CHANGED"), 1)
end

T.section("a word in SCALE other than the one told is the user's choice; our own echo is not")
do
  local t = online("C")
  OnWatchedVariableChanged(PROXY_DEVICE, 1100, "CELSIUS")
  T.eq("the echo changes nothing", #told("SCALE_CHANGED"), 0)
  OnWatchedVariableChanged(PROXY_DEVICE, 1100, "FAHRENHEIT")
  T.eq("adopted", last("SCALE_CHANGED"), { SCALE = "F" })
  T.eq("persisted", persist:get("thermostat_scale"), { letter = "F", chosen = true })
end

--- A device whose own unit is Fahrenheit: whole-degree setpoints, handed to the library in Celsius.
--- @param reportScale "C"|"F"|nil
local function fahrenheitDevice(reportScale)
  return dual({ step = 5 / 9, outdoor = true, reportScale = reportScale })
end

--- A thermostat with an outdoor reading, started in `scale` and online with a Fahrenheit device.
local function fahrenheitOnline(scale, reportScale)
  local profile = {}
  for k, v in pairs(PROFILE) do
    profile[k] = v
  end
  profile.outdoor = true
  local t, adapter = fresh({ record = { letter = scale, chosen = true }, profile = profile })
  t:start()
  t:declare(fahrenheitDevice(reportScale))
  sent = {}
  t:report({
    kind = "push",
    temperature = Scale.f2c(71.63),
    outdoor = Scale.f2c(40.1),
    heat = Scale.f2c(72),
    cool = Scale.f2c(76),
    hvacMode = "Heat",
  })
  return t, adapter
end

T.section("reportScale F: the proxy is told the device's own Fahrenheit numbers, not rounded to what it displays")
do
  for _, D in ipairs({ "C", "F" }) do
    fahrenheitOnline(D, "F")
    T.eq(D .. ": the room", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "71.63", SCALE = "F" })
    T.eq(D .. ": outdoors", last("OUTDOOR_TEMPERATURE_CHANGED"), { TEMPERATURE = "40.1", SCALE = "F" })
    T.eq(D .. ": heat", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "72", SCALE = "F" })
    T.eq(D .. ": cool", last("COOL_SETPOINT_CHANGED"), { SETPOINT = "76", SCALE = "F" })
  end
  local _, adapter = fahrenheitOnline("C", "F")
  ReceivedFromProxy(PROXY, "INC_SETPOINT_HEAT", {})
  T.eq("a step lands on the device's next degree", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "73", SCALE = "F" })
  T.eq("and goes to the device in Celsius", Scale.format(adapter.sent[#adapter.sent].heat), Scale.format(Scale.f2c(73)))
end

T.section("reportScale F: a change of display scale tells every temperature again, though its numbers are the same")
do
  local t = fahrenheitOnline("C", "F")
  sent = {}
  ReceivedFromProxy(PROXY, "SET_SCALE", { SCALE = "FAHRENHEIT" })
  T.eq("the scale", last("SCALE_CHANGED"), { SCALE = "F" })
  T.eq("the room again", told("TEMPERATURE_CHANGED"), { { TEMPERATURE = "71.63", SCALE = "F" } })
  T.eq("outdoors again", told("OUTDOOR_TEMPERATURE_CHANGED"), { { TEMPERATURE = "40.1", SCALE = "F" } })
  T.eq("heat again", told("HEAT_SETPOINT_CHANGED"), { { SETPOINT = "72", SCALE = "F" } })
  T.eq("cool again", told("COOL_SETPOINT_CHANGED"), { { SETPOINT = "76", SCALE = "F" } })
  sent = {}
  t:report({ kind = "push", temperature = Scale.f2c(71.63) })
  T.eq("an unchanged report still tells nothing", #sent, 0)
end

T.section("reportScale C: the device's Celsius numbers, not rounded to the display, though the proxy displays F")
do
  local t = online("F", dual({ reportScale = "C" }))
  t:report({ kind = "push", temperature = 21.37, heat = 20.3 })
  T.eq("the room", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "21.37", SCALE = "C" })
  T.eq("heat", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "20.3", SCALE = "C" })
end

T.section("no reportScale: values are told rounded in the display scale, as before")
do
  fahrenheitOnline("C", nil)
  T.eq("C: the room", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "22", SCALE = "C" })
  T.eq("C: outdoors", last("OUTDOOR_TEMPERATURE_CHANGED"), { TEMPERATURE = "4.5", SCALE = "C" })
  T.eq("C: heat", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "22", SCALE = "C" })
  T.eq("C: cool", last("COOL_SETPOINT_CHANGED"), { SETPOINT = "24.5", SCALE = "C" })
  local temperatures, heats = #told("TEMPERATURE_CHANGED"), #told("HEAT_SETPOINT_CHANGED")
  ReceivedFromProxy(PROXY, "SET_SCALE", { SCALE = "CELSIUS" })
  T.eq(
    "C: the same scale again re-tells no value",
    { #told("TEMPERATURE_CHANGED"), #told("HEAT_SETPOINT_CHANGED") },
    { temperatures, heats }
  )
  fahrenheitOnline("F", nil)
  T.eq("F: the room", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "72", SCALE = "F" })
  T.eq("F: heat", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "72", SCALE = "F" })
end

T.section("a single device takes heat and cool as its single setpoint")
do
  local _, adapter =
    online("C", { setpoints = "single", ranges = { single = { min = 30, max = 60 } }, hvacModes = { "Off", "Heat" } })
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "50" })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("single", cmd.single, 50)
  T.eq("no heat", cmd.heat, nil)
  T.eq("told as single", last("SINGLE_SETPOINT_CHANGED"), { SETPOINT = "50", SCALE = "C" })
end

T.section("the remote sensor: shown while in use and fresh, sent to the device, resent, and stale at its timeout")
do
  local t, adapter = online("C", dual({ remote = { timeoutS = 900, resendS = 60 } }))
  ReceivedFromProxy(PROXY, "SET_REMOTE_SENSOR", { IN_USE = "true" })
  T.eq("in use told", last("REMOTE_SENSOR_CHANGED"), { IN_USE = "true" })
  ReceivedFromProxy(REMOTE, "VALUE_CHANGED", { CELSIUS = "18", TIMESTAMP = tostring(os.time()) })
  T.eq("shown", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "18", SCALE = "C" })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("sent to the device", { cmd.kind, cmd.remote }, { "remote", { inUse = true, celsius = 18 } })
  T.eq("persisted", persist:get("RemoteReading").celsius, 18)
  local n = #adapter.sent
  clock.run(60000)
  T.eq("resent", #adapter.sent, n + 1)
  t:report({ kind = "push", temperature = 21 })
  T.eq("the device's own reading is not shown", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "18", SCALE = "C" })
  ReceivedFromProxy(PROXY, "SET_REMOTE_SENSOR", { IN_USE = "false" })
  T.eq("not in use: the device's reading", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "21", SCALE = "C" })
  T.eq("the device takes its own sensor back", adapter.sent[#adapter.sent].remote, { inUse = false })
end

T.section("after a reconnect, a device last sent a reading is handed its own sensor back")
do
  local t, adapter = online("C", dual({ remote = { timeoutS = 900 } }))
  ReceivedFromProxy(PROXY, "SET_REMOTE_SENSOR", { IN_USE = "true" })
  ReceivedFromProxy(REMOTE, "VALUE_CHANGED", { CELSIUS = "18", TIMESTAMP = tostring(os.time()) })
  T.eq("the reading went out", adapter.sent[#adapter.sent].remote, { inUse = true, celsius = 18 })
  t:lost()
  ReceivedFromProxy(PROXY, "SET_REMOTE_SENSOR", { IN_USE = "false" })
  local n = #adapter.sent
  t:report({ kind = "push", temperature = 21 })
  T.eq("one command at the reconnect", #adapter.sent, n + 1)
  T.eq("its own sensor", adapter.sent[#adapter.sent].remote, { inUse = false })
  t:report({ kind = "push", temperature = 21 })
  T.eq("and only once", #adapter.sent, n + 1)
end

T.section("Extras: composed with one command per object, and an action becomes an extra command")
do
  local t, adapter = online("C")
  t:declare(dual({
    extras = {
      {
        label = "Swing",
        objects = { { type = "list", id = "swing", label = "Swing", items = { "Off", "Both" } } },
      },
    },
  }))
  local xml = last("EXTRAS_SETUP_CHANGED").XML
  T.check("command per object", xml:find('command="THERMOSTAT_EXTRA_swing"', 1, true) ~= nil, xml)
  T.check("items", xml:find('<item text="Both" value="Both"/>', 1, true) ~= nil, xml)
  T.eq("HAS_EXTRAS", last("DYNAMIC_CAPABILITIES_CHANGED").HAS_EXTRAS, "true")
  t:report({ kind = "push", extras = { swing = "Both" }, message = "Filter due" })
  T.eq(
    "state",
    last("EXTRAS_STATE_CHANGED").XML,
    '<extras_state><extra><object id="swing" value="Both"/></extra></extras_state>'
  )
  T.eq("message", last("MESSAGE_CHANGED"), { MESSAGE = "Filter due" })
  ReceivedFromProxy(PROXY, "THERMOSTAT_EXTRA_swing", { value = "Off" })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("extra", { cmd.kind, cmd.extra.id, cmd.extra.value }, { "extra", "swing", "Off" })
end

T.section("the profile's own Extras: told from start, connected or not, and an action goes out offline too")
do
  local profile = {}
  for k, v in pairs(PROFILE) do
    profile[k] = v
  end
  profile.extras = {
    {
      label = "Account",
      objects = {
        { type = "text", id = "status", label = "Status" },
        { type = "button", id = "link", label = "Link", buttontext = "Get Link" },
      },
    },
  }
  local t, adapter = fresh({ record = { letter = "C", chosen = true }, profile = profile })
  t:show({ extras = { status = "Not linked" }, message = "Link the account" })
  T.eq("nothing told before start", #sent, 0)
  t:start()
  local xml = last("EXTRAS_SETUP_CHANGED").XML
  T.check("its section, before any device", xml:find('<section label="Account">', 1, true) ~= nil, xml)
  T.check("with the value shown before start", xml:find('value="Not linked"', 1, true) ~= nil, xml)
  T.eq("the banner", last("MESSAGE_CHANGED"), { MESSAGE = "Link the account" })
  T.eq("not connected", { t.online, last("CONNECTION") }, { false, { CONNECTED = "false" } })
  ReceivedFromProxy(PROXY, "THERMOSTAT_EXTRA_link", {})
  local cmd = adapter.sent[#adapter.sent]
  T.eq("the action reaches the adapter offline", { cmd.kind, cmd.extra.id }, { "extra", "link" })
  sent = {}
  t:show({ extras = { status = "Waiting" }, hidden = { link = true } })
  T.eq(
    "shown offline",
    last("EXTRAS_STATE_CHANGED").XML,
    '<extras_state><extra><object id="status" value="Waiting"/><object id="link" hidden="True"/></extra></extras_state>'
  )
  T.eq("and still not connected", { t.online, #told("CONNECTION") }, { false, 0 })
  t:show({ extras = { nope = "x" } })
  T.check("an id of no profile section is dropped", not last("EXTRAS_STATE_CHANGED").XML:find("nope", 1, true))
  t:declare(dual({
    extras = { { label = "Swing", objects = { { type = "list", id = "swing", label = "Swing", items = { "Off" } } } } },
  }))
  t:report({ kind = "push", temperature = 21, heat = 20, cool = 25, hvacMode = "Heat", fanMode = "Auto" })
  xml = last("EXTRAS_SETUP_CHANGED").XML
  T.check(
    "the profile's section first, then the device's",
    (xml:find('label="Account"', 1, true) or 0) < (xml:find('label="Swing"', 1, true) or 0),
    xml
  )
  t:lost()
  local n = #adapter.sent
  ReceivedFromProxy(PROXY, "THERMOSTAT_EXTRA_swing", { value = "Off" })
  T.eq("offline, a device object's action is refused", #adapter.sent, n)
  ReceivedFromProxy(PROXY, "THERMOSTAT_EXTRA_link", {})
  T.eq("and the profile's still goes out", adapter.sent[#adapter.sent].extra.id, "link")
  sent = {}
  t:show({ message = "" })
  T.eq("lost keeps the banner told", last("MESSAGE_CHANGED"), { MESSAGE = "" })
end

T.section("a show made inside send is told once the follow-up ends")
do
  local profile = {}
  for k, v in pairs(PROFILE) do
    profile[k] = v
  end
  profile.extras = { { label = "Account", objects = { { type = "button", id = "link", label = "Link" } } } }
  local t, adapter = fresh({ record = { letter = "C", chosen = true }, profile = profile })
  t:start()
  adapter.onSend = function()
    t:show({ message = "Open the link" })
  end
  sent = {}
  ReceivedFromProxy(PROXY, "THERMOSTAT_EXTRA_link", {})
  adapter.onSend = nil
  T.eq("told", told("MESSAGE_CHANGED"), { { MESSAGE = "Open the link" } })
end

T.section("a report made inside send waits until the follow-up ends")
do
  local t, adapter = online("C")
  adapter.onSend = function()
    t:report({ kind = "final", hvacMode = "Cool" })
  end
  ReceivedFromProxy(PROXY, "SET_MODE_HVAC", { MODE = "Cool" })
  adapter.onSend = nil
  T.eq("taken after", last("HVAC_MODE_CHANGED"), { MODE = "Cool" })
  T.eq("its window closed", t.ledger:open(), false)
end

T.section("GET_SENSOR_VALUE tells the output its reading again")
do
  online("C")
  ReceivedFromProxy(OUTPUT, "GET_SENSOR_VALUE", {})
  T.eq("told", last("VALUE_CHANGED", OUTPUT).CELSIUS, 21)
end

T.section("humidity: a setpoint held in its range, a step of one percent")
do
  local _, adapter = online(
    "C",
    dual({
      humidity = { current = true, setpoints = "humidify" },
      humidityRanges = { humidify = { min = 30, max = 60 } },
    })
  )
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HUMIDIFY", { SETPOINT = "75" })
  T.eq("held", adapter.sent[#adapter.sent].humidify, 60)
  ReceivedFromProxy(PROXY, "DEC_SETPOINT_HUMIDIFY", {})
  T.eq("stepped", adapter.sent[#adapter.sent].humidify, 59)
  T.eq("told", last("HUMIDIFY_SETPOINT_CHANGED"), { SETPOINT = "59" })
end

clock.restore()
T.finish()
