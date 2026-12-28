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

T.section("each connection has the proxy write its variables again, after every value and before CONNECTION true")
do
  local t = fresh()
  t:start()
  t:declare(dual())
  T.eq("none offline", #told("FORCE_INFO"), 0)
  sent = {}
  t:report({ kind = "push", temperature = 21, heat = 20, cool = 25, hvacMode = "Heat", hvacState = "Heat" })
  local o = order()
  T.eq("just before CONNECTION", { o[#o - 1], o[#o] }, { "FORCE_INFO", "CONNECTION" })
  T.check("after the state", indexOf(o, "HVAC_STATE_CHANGED") < indexOf(o, "FORCE_INFO"))
  T.eq("once", #told("FORCE_INFO"), 1)
  t:report({ kind = "push", hvacState = "Off" })
  T.eq("not at a change", #told("FORCE_INFO"), 1)
  t:lost()
  t:report({ kind = "push", hvacState = "Off" })
  T.eq("again at the next connection", #told("FORCE_INFO"), 2)
end

T.section("with no temperature reported, the proxy is not asked to write one, until the first arrives")
do
  local t = fresh()
  t:start()
  t:declare(dual())
  t:report({ kind = "push", heat = 20, cool = 25, hvacMode = "Heat", hvacState = "Heat" })
  T.eq("connected", last("CONNECTION"), { CONNECTED = "true" })
  T.eq("not asked", #told("FORCE_INFO"), 0)
  t:report({ kind = "push", temperature = 21 })
  T.eq("asked once it is told", #told("FORCE_INFO"), 1)
  t:report({ kind = "push", temperature = 22 })
  T.eq("and not at the next", #told("FORCE_INFO"), 1)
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

T.section("SCALE added back is listened to again, and the F it starts with is no choice")
do
  online("C")
  local listen, again = C4.RegisterVariableListener, 0
  function C4:RegisterVariableListener(deviceId, variableId)
    again = again + 1
    OnWatchedVariableChanged(deviceId, variableId, "F")
    return true
  end
  OnSystemEvent(
    string.format(
      '<c4soap async="1" name="OnVariableAdded" result="0"><param name="iddevice" type="ulong">%d</param>'
        .. '<param name="idvariable" type="ulong">1100</param></c4soap>',
      PROXY_DEVICE
    )
  )
  C4.RegisterVariableListener = listen
  T.eq("listened to again", again, 1)
  T.eq("the scale stays", { #told("SCALE_CHANGED"), persist:get("thermostat_scale").letter }, { 0, "C" })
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
  T.eq("not in use told", last("REMOTE_SENSOR_CHANGED"), { IN_USE = "false" })
  T.eq("not in use: the device's reading", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "21", SCALE = "C" })
  T.eq("the device takes its own sensor back", adapter.sent[#adapter.sent].remote, { inUse = false })
end

T.section("a remote sensor that wavers is told and saved when it moves a quarter degree, or its reading is 5 min old")
do
  online("C", dual({ remote = { timeoutS = 900 }, temperatureStep = 0.1 }))
  local realTime, now = os.time, 5000000
  os.time = function(when)
    return when and realTime(when) or now
  end
  ReceivedFromProxy(PROXY, "SET_REMOTE_SENSOR", { IN_USE = "true" })
  ReceivedFromProxy(REMOTE, "VALUE_CHANGED", { CELSIUS = "18", TIMESTAMP = tostring(now) })
  local n = #told("TEMPERATURE_CHANGED")
  for _, c in ipairs({ "18.1", "17.9", "18.2", "17.8", "18" }) do
    now = now + 10
    ReceivedFromProxy(REMOTE, "VALUE_CHANGED", { CELSIUS = c, TIMESTAMP = tostring(now) })
  end
  T.eq("a tenth or two either way is not told", #told("TEMPERATURE_CHANGED"), n)
  T.eq("nor saved", persist:get("RemoteReading"), { celsius = 18, at = 5000000 })
  now = now + 10
  ReceivedFromProxy(REMOTE, "VALUE_CHANGED", { CELSIUS = "18.3", TIMESTAMP = tostring(now) })
  T.eq("a quarter degree is", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "18.3", SCALE = "C" })
  now = now + 300
  ReceivedFromProxy(REMOTE, "VALUE_CHANGED", { CELSIUS = "18.2", TIMESTAMP = tostring(now) })
  T.eq("and a tenth once the last is 5 min old", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "18.2", SCALE = "C" })
  T.eq("saved", persist:get("RemoteReading"), { celsius = 18.2, at = now })
  now = now + 200
  ReceivedFromProxy(REMOTE, "VALUE_CHANGED", { CELSIUS = "18.1", TIMESTAMP = tostring(now) })
  T.eq("but not sooner", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "18.2", SCALE = "C" })
  os.time = realTime
end

T.section("a device that takes no remote reading has the setting turned back off")
do
  online("C", dual())
  ReceivedFromProxy(PROXY, "SET_REMOTE_SENSOR", { IN_USE = "true" })
  T.eq("told off", last("REMOTE_SENSOR_CHANGED"), { IN_USE = "false" })
  ReceivedFromProxy(REMOTE, "VALUE_CHANGED", { CELSIUS = "18", TIMESTAMP = tostring(os.time()) })
  T.check("its reading is not shown", (last("TEMPERATURE_CHANGED") or {}).TEMPERATURE ~= "18")
  local before = #sent
  ReceivedFromProxy(PROXY, "SET_REMOTE_SENSOR", { IN_USE = "true" })
  T.check("and told again each time", #sent > before)
end

T.section("selected before the device is known, the setting is off once it turns out to take no remote reading")
do
  local t = fresh({ record = { letter = "C", chosen = true } })
  t:start()
  ReceivedFromProxy(PROXY, "SET_REMOTE_SENSOR", { IN_USE = "true" })
  t:declare(dual())
  t:report({ kind = "push", temperature = 21, heat = 20, cool = 25, hvacMode = "Heat", fanMode = "Auto" })
  ReceivedFromProxy(REMOTE, "VALUE_CHANGED", { CELSIUS = "18", TIMESTAMP = tostring(os.time()) })
  T.eq("told off", last("REMOTE_SENSOR_CHANGED"), { IN_USE = "false" })
  T.eq("the device's reading is shown", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "21", SCALE = "C" })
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
    extras = {
      { label = "Swing", objects = { { type = "list", id = "swing", label = "Swing", items = { "Off" } } } },
    },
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

T.section("GET_SENSOR_VALUE tells the output its reading again, while connected")
do
  local t = online("C")
  ReceivedFromProxy(OUTPUT, "GET_SENSOR_VALUE", {})
  T.eq("told", last("VALUE_CHANGED", OUTPUT).CELSIUS, 21)
  t:lost()
  T.eq("a lost connection makes it unavailable", #told("VALUE_UNAVAILABLE", OUTPUT), 1)
  sent = {}
  ReceivedFromProxy(OUTPUT, "GET_SENSOR_VALUE", {})
  T.eq("and it stays so when asked", #sent, 0)
end

T.section("another device bound: nothing the last one reported is told as its own")
do
  local t, adapter = online("C")
  t:show({ message = "Link the account" })
  t:report({ kind = "push", hvacState = "Heat", fanState = "On" })
  t:bound()
  T.eq("not connected, and the device asked", { last("CONNECTION"), adapter.refreshes }, { { CONNECTED = "false" }, 2 })
  sent = {}
  ReceivedFromProxy(OUTPUT, "GET_SENSOR_VALUE", {})
  T.eq("a sensor asked before it reports tells nothing", #sent, 0)
  t:report({ kind = "push" })
  T.eq("connected by a report with no readings", last("CONNECTION"), { CONNECTED = "true" })
  for _, name in ipairs({
    "TEMPERATURE_CHANGED",
    "HEAT_SETPOINT_CHANGED",
    "COOL_SETPOINT_CHANGED",
    "HVAC_MODE_CHANGED",
    "HVAC_STATE_CHANGED",
    "FAN_MODE_CHANGED",
    "FAN_STATE_CHANGED",
  }) do
    T.eq("no " .. name, told(name), {})
  end
  T.eq("nor a reading on the output", told("VALUE_CHANGED", OUTPUT), {})
  T.eq("what the driver shows stays", last("MESSAGE_CHANGED"), { MESSAGE = "Link the account" })
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { SETPOINT = "20", SCALE = "CELSIUS" })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("and the last one's setpoint is sent to this one", cmd and { cmd.heat, cmd.cool }, { 20 })
end

T.section("reset keeps what the device reported, since it is the same one")
do
  local t = online("C")
  t:reset()
  t:report({ kind = "push" })
  T.eq("its temperature", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "21", SCALE = "C" })
  T.eq("and its setpoint", last("HEAT_SETPOINT_CHANGED"), { SETPOINT = "20", SCALE = "C" })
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

T.section("humidity.step: a setpoint lands on the step from the range's min, and INC and DEC move one step")
do
  local _, adapter = online(
    "C",
    dual({
      humidity = { current = true, setpoints = "humidify", step = 5 },
      humidityRanges = { humidify = { min = 10, max = 60 } },
    })
  )
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HUMIDIFY", { SETPOINT = "43" })
  T.eq("on the step", adapter.sent[#adapter.sent].humidify, 45)
  T.eq("told", last("HUMIDIFY_SETPOINT_CHANGED"), { SETPOINT = "45" })
  ReceivedFromProxy(PROXY, "INC_SETPOINT_HUMIDIFY", {})
  T.eq("up one step", adapter.sent[#adapter.sent].humidify, 50)
  ReceivedFromProxy(PROXY, "DEC_SETPOINT_HUMIDIFY", {})
  ReceivedFromProxy(PROXY, "DEC_SETPOINT_HUMIDIFY", {})
  T.eq("down two", adapter.sent[#adapter.sent].humidify, 40)
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HUMIDIFY", { SETPOINT = "75" })
  T.eq("held in the range", adapter.sent[#adapter.sent].humidify, 60)
  ReceivedFromProxy(PROXY, "INC_SETPOINT_HUMIDIFY", {})
  T.eq("and stepping past it holds it there", last("HUMIDIFY_SETPOINT_CHANGED"), { SETPOINT = "60" })
end

T.section("a whole-percent step from a range whose min is not whole lands where it did before steps")
do
  local _, adapter = online(
    "C",
    dual({
      humidity = { current = true, setpoints = "humidify" },
      humidityRanges = { humidify = { min = 30.5, max = 60 } },
    })
  )
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HUMIDIFY", { SETPOINT = "40" })
  T.eq("the percent asked", adapter.sent[#adapter.sent].humidify, 40)
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HUMIDIFY", { SETPOINT = "20" })
  T.eq("the least whole percent in the range", adapter.sent[#adapter.sent].humidify, 31)
end

T.section("with customHumidityModes, a device's own humidity mode, beyond driver.xml's, is offered and taken")
do
  local open = {}
  for k, v in pairs(PROFILE) do
    open[k] = v
  end
  open.customHumidityModes = true
  local t, adapter = fresh({ profile = open, record = { letter = "C", chosen = true } })
  t:start()
  t:declare(dual({ humidity = { current = true }, humidityModes = { "Off", "Sleep" } }))
  t:report({ kind = "push", temperature = 21, heat = 20, cool = 25, hvacMode = "Heat", humidityMode = "Off" })
  T.eq("offered", last("ALLOWED_HUMIDITY_MODES_CHANGED"), { MODES = "Off,Sleep" })
  ReceivedFromProxy(PROXY, "SET_MODE_HUMIDITY", { MODE = "Sleep" })
  T.eq("taken", adapter.sent[#adapter.sent].humidityMode, "Sleep")
  T.eq("told", last("HUMIDITY_MODE_CHANGED"), { MODE = "Sleep" })
end

T.section("a thermostat with temperature: its room on the dial, its scale and lists, and offline tells no capabilities")
do
  local t = fresh({ record = { letter = "C", chosen = true } })
  t:start()
  T.eq("no capabilities while it starts", #told("DYNAMIC_CAPABILITIES_CHANGED"), 0)
  T.eq("its scale", last("SCALE_CHANGED"), { SCALE = "C" })
  t:declare(dual({ humidity = { current = true } }))
  t:report({ kind = "push", temperature = 21, heat = 20, cool = 25, hvacMode = "Heat", humidity = 40 })
  T.eq("the room on the dial", told("TEMPERATURE_CHANGED"), { { TEMPERATURE = "21", SCALE = "C" } })
  T.eq("the humidity", last("HUMIDITY_CHANGED"), { HUMIDITY = "40" })
  T.eq("its HVAC modes", last("ALLOWED_HVAC_MODES_CHANGED").MODES, "Off,Heat,Cool,Auto")
  T.eq("its hold modes", last("ALLOWED_HOLD_MODES_CHANGED"), { MODES = "Off,Permanent" })
  local caps = last("DYNAMIC_CAPABILITIES_CHANGED")
  T.eq("scale and temperature", { caps.CAN_CHANGE_SCALE, caps.HAS_TEMPERATURE }, { "true", "true" })
  sent = {}
  t:lost()
  T.eq("offline tells only CONNECTION", order(), { "CONNECTION" })
end

--- A humidifier: driver.xml says has_temperature False with has_humidity True.
local HUMIDIFIER = {
  api = Types.API,
  proxy = PROXY,
  setpoints = { "none" },
  humidity = true,
  humidityOnly = true,
  humidityModes = { "Off", "Auto" },
  humidityStates = { "Off", "Humidifying" },
  customHumidityModes = true,
}

--- HUMIDIFIER with its humidity on the temperature dial.
local DIAL = { misreportHumidityAsTemperature = true }
for k, v in pairs(HUMIDIFIER) do
  DIAL[k] = v
end

local function humidifier()
  return {
    humidity = { current = true, setpoints = "humidify", step = 5 },
    humidityRanges = { humidify = { min = 10, max = 90 } },
    humidityModes = { "Off", "Auto", "Sleep" },
  }
end

T.section("a humidity-only proxy starts with no scale and its humidity controls withdrawn")
do
  local t = fresh({ profile = DIAL, record = { letter = "C", chosen = true }, var = "CELSIUS" })
  t:start()
  T.eq("CONNECTION false first", sent[1] and sent[1].params, { CONNECTED = "false" })
  T.eq(
    "its humidity controls withdrawn",
    last("DYNAMIC_CAPABILITIES_CHANGED"),
    { CAN_HUMIDIFY = "false", CAN_DEHUMIDIFY = "false", HAS_HUMIDITY = "false", HAS_TEMPERATURE = "false" }
  )
  T.eq("no scale told", #told("SCALE_CHANGED"), 0)
  T.eq("no temperature told", #told("TEMPERATURE_CHANGED"), 0)
end

T.section("without misreportHumidityAsTemperature, a humidity-only proxy holds no temperature and hears no scale")
do
  local t = fresh({ profile = HUMIDIFIER })
  t:start()
  t:declare(humidifier())
  t:report({ kind = "push", humidity = 41.6, humidify = 40, humidityMode = "Auto" })
  T.eq("connected", last("CONNECTION"), { CONNECTED = "true" })
  T.eq("the humidity", last("HUMIDITY_CHANGED"), { HUMIDITY = "42" })
  local caps = last("DYNAMIC_CAPABILITIES_CHANGED")
  T.eq("no temperature, no scale control", { caps.HAS_TEMPERATURE, caps.CAN_CHANGE_SCALE }, { "false", "false" })
  T.eq("humidity controls", { caps.HAS_HUMIDITY, caps.CAN_HUMIDIFY }, { "true", "true" })
  T.eq("nor does it show one of its own", #told("FORCE_INFO"), 0)
  t:report({ kind = "push", humidity = 50, temperature = 21 })
  T.eq("no temperature told", #told("TEMPERATURE_CHANGED"), 0)
  T.eq("no scale told", #told("SCALE_CHANGED"), 0)
end

T.section("online, a humidity-only proxy hears no HVAC or hold list, and its humidity on the temperature dial")
do
  local t, adapter = fresh({ profile = DIAL })
  t:start()
  t:declare(humidifier())
  sent = {}
  t:report({ kind = "push", humidity = 41.6, humidify = 40, humidityMode = "Auto", humidityState = "Humidifying" })
  local o = order()
  T.eq("CONNECTION true last", { o[#o], last("CONNECTION") }, { "CONNECTION", { CONNECTED = "true" } })
  for _, name in ipairs({
    "ALLOWED_HVAC_MODES_CHANGED",
    "ALLOWED_HOLD_MODES_CHANGED",
    "HVAC_MODE_CHANGED",
    "HOLD_MODE_CHANGED",
  }) do
    T.eq("no " .. name, #told(name), 0)
  end
  T.eq("the scale the humidity is told in, once", told("SCALE_CHANGED"), { { SCALE = "F" } })
  T.eq("its own humidity modes", last("ALLOWED_HUMIDITY_MODES_CHANGED"), { MODES = "Off,Auto,Sleep" })
  T.eq("the humidity", last("HUMIDITY_CHANGED"), { HUMIDITY = "42" })
  T.eq(
    "the same number on the temperature dial, in the project's scale",
    told("TEMPERATURE_CHANGED"),
    { { TEMPERATURE = "42", SCALE = "F" } }
  )
  local caps = last("DYNAMIC_CAPABILITIES_CHANGED")
  T.eq(
    "capabilities",
    { caps.CAN_CHANGE_SCALE, caps.HAS_TEMPERATURE, caps.HAS_HUMIDITY, caps.CAN_HUMIDIFY, caps.CAN_HEAT },
    { "false", "true", "true", "true", "false" }
  )
  T.eq("the humidity step is the setpoint's resolution", caps.HUMIDIFY_SETPOINT_RESOLUTION, "5")
  t:report({ kind = "push", humidity = 50 })
  T.eq("a new humidity moves the dial", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "50", SCALE = "F" })
  ReceivedFromProxy(PROXY, "INC_SETPOINT_HUMIDIFY", {})
  T.eq("its setpoint steps by its step", adapter.sent[#adapter.sent].humidify, 45)
  ReceivedFromProxy(PROXY, "SET_MODE_HUMIDITY", { MODE = "Sleep" })
  T.eq("its own mode is taken", adapter.sent[#adapter.sent].humidityMode, "Sleep")
  T.eq("and carries no hold", adapter.sent[#adapter.sent].holdMode, nil)
  sent = {}
  ReceivedFromProxy(PROXY, "SET_SCALE", { SCALE = "CELSIUS" })
  OnWatchedVariableChanged(PROXY_DEVICE, 1100, "CELSIUS")
  T.eq("a scale is not taken", { #told("SCALE_CHANGED"), #told("TEMPERATURE_CHANGED") }, { 0, 0 })
  T.eq("nor persisted", persist:get("thermostat_scale"), nil)
  sent = {}
  t:lost()
  T.eq("lost: CONNECTION false", last("CONNECTION"), { CONNECTED = "false" })
  T.eq(
    "and the humidity controls withdrawn",
    last("DYNAMIC_CAPABILITIES_CHANGED"),
    { CAN_HUMIDIFY = "false", CAN_DEHUMIDIFY = "false", HAS_HUMIDITY = "false", HAS_TEMPERATURE = "false" }
  )
  t:report({ kind = "push", humidity = 55 })
  T.eq("a report reconnects", last("CONNECTION"), { CONNECTED = "true" })
  T.eq("and tells the controls again", last("DYNAMIC_CAPABILITIES_CHANGED").CAN_HUMIDIFY, "true")
  T.eq("and the dial again", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "55", SCALE = "F" })
end

T.section("on a Celsius project, a humidity-only proxy that holds F is told C, the scale of its humidity")
do
  local t = fresh({ profile = DIAL, scale = "CELSIUS", var = "FAHRENHEIT" })
  t:start()
  t:declare(humidifier())
  t:report({ kind = "push", humidity = 40 })
  T.eq("the scale", told("SCALE_CHANGED"), { { SCALE = "C" } })
  T.eq("the humidity in it", last("TEMPERATURE_CHANGED"), { TEMPERATURE = "40", SCALE = "C" })
  T.eq("as the proxy shows it", last("DYNAMIC_CAPABILITIES_CHANGED").CAN_CHANGE_SCALE, "false")
end

T.section("a humidity-only device that reports a temperature: the dial shows only its humidity")
do
  local t = fresh({ profile = DIAL })
  t:start()
  t:declare(humidifier())
  t:report({ kind = "push", temperature = 21, humidity = 40, humidify = 40 })
  t:report({ kind = "push", temperature = 22, humidity = 40 })
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HUMIDIFY", { SETPOINT = "50" })
  T.eq("the humidity, told once", told("TEMPERATURE_CHANGED"), { { TEMPERATURE = "40", SCALE = "F" } })
end

T.section("a humidity-only proxy with library holds is told no hold")
do
  local whole = {}
  for k, v in pairs(HUMIDIFIER) do
    whole[k] = v
  end
  whole.presets, whole.schedule, whole.holds = true, "presets", "library"
  local t = fresh({ profile = whole })
  t:start()
  t:declare(humidifier())
  t:report({ kind = "push", humidity = 40, humidify = 40 })
  T.eq("connected", last("CONNECTION"), { CONNECTED = "true" })
  T.eq("no hold", { #told("HOLD_MODE_CHANGED"), #told("ALLOWED_HOLD_MODES_CHANGED") }, { 0, 0 })
end

T.section("INC on a humidity setpoint the device lacks changes nothing")
do
  local errors = {}
  local log = require("lib.logging")
  local logError = log.error
  log.error = function(self, fmt, ...)
    errors[#errors + 1] = string.format(tostring(fmt), ...)
    return logError(self, fmt, ...)
  end
  local t, adapter = online("C", dual({ humidity = { current = true } }))
  t:report({ kind = "push", humidify = 40 })
  local n = #adapter.sent
  local ok, err = pcall(ReceivedFromProxy, PROXY, "INC_SETPOINT_HUMIDIFY", {})
  log.error = logError
  T.check("no raise", ok, err)
  T.eq("nothing logged as an error", errors, {})
  T.eq("nothing sent", #adapter.sent, n)
end

T.section("offline, a humidity-only proxy's humidity is not mirrored onto the temperature dial")
do
  local t = fresh({ profile = DIAL })
  t:start()
  t:declare(humidifier())
  t:report({ kind = "push", humidity = 40, humidify = 40 })
  t:lost()
  sent = {}
  t:_followUp({}, { HUMIDITY_CHANGED = true, TEMPERATURE_CHANGED = true })
  T.eq("the humidity told again offline", told("HUMIDITY_CHANGED"), { { HUMIDITY = "40" } })
  T.eq("is not mirrored", #told("TEMPERATURE_CHANGED"), 0)
end

clock.restore()
T.finish()
