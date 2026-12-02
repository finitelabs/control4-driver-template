--- The thermostat library: one thermostatV2 thermostat over a driver's adapter. lib.thermostat.types is the
--- contract.
---
--- Each part owns its state and its timers: Display (the display scale), Ledger (reports against commands),
--- Sensors (the outputs and the remote sensor) and ThermostatProxy (what the proxy was told). Thermostat
--- routes each event to its part, then runs the one follow-up: send the commands, record them in the
--- Ledger, tell the proxy what changed.
---
--- A connection's states, and what moves it:
---   made      --start-->                        offline (CONNECTION false, the display scale, the device asked)
---   offline   --a report, after declare-->      online (everything told, then CONNECTION true)
---   online    --lost(), reset-->                offline (the windows end)
---   offline   --declare-->                      offline, with the facts stored for the next report
--- Commands reach the adapter only while online. A report before start, or one made inside send or refresh,
--- waits and is taken in order once the library is free.

local log = require("lib.logging")
local Types = require("lib.thermostat.types")
local Caps = require("lib.thermostat.caps")
local Scale = require("lib.thermostat.scale")
local Holds = require("lib.thermostat.holds")
local Display = require("lib.thermostat.display")
local Ledger = require("lib.thermostat.ledger")
local Sensors = require("lib.thermostat.sensors")
local Extras = require("lib.thermostat.extras")
local ThermostatProxy = require("lib.thermostat.proxy")
local Handlers = require("lib.thermostat.handlers")

local ADAPTER_METHODS = { "send", "refresh" }
local REPORT_KINDS = { push = true, final = true }

--- The report's numbers and the range each must lie in: temperatures in Celsius, humidity in percent.
local NUMBERS = {
  temperature = { Caps.TEMPERATURE_MIN, Caps.TEMPERATURE_MAX },
  outdoor = { Caps.TEMPERATURE_MIN, Caps.TEMPERATURE_MAX },
  heat = { Caps.TEMPERATURE_MIN, Caps.TEMPERATURE_MAX },
  cool = { Caps.TEMPERATURE_MIN, Caps.TEMPERATURE_MAX },
  single = { Caps.TEMPERATURE_MIN, Caps.TEMPERATURE_MAX },
  humidity = { 0, 100 },
  humidify = { 0, 100 },
  dehumidify = { 0, 100 },
}

--- The report's names.
local NAMES = {
  "hvacMode",
  "fanMode",
  "holdMode",
  "humidityMode",
  "hvacState",
  "fanState",
  "humidityState",
}

--- The readings the thermostat shows but never commands.
local READINGS = { "temperature", "outdoor", "humidity", "hvacState", "fanState", "humidityState" }

local HUMIDITY_KINDS = { humidify = true, dehumidify = true }

--- The device list each mode aspect is chosen from.
local MODE_LISTS = {
  hvacMode = "hvacModes",
  fanMode = "fanModes",
  holdMode = "holdModes",
  humidityMode = "humidityModes",
}

--- @class ThermostatReadings
--- @field temperature number|nil The device's own room temperature.
--- @field outdoor number|nil
--- @field humidity number|nil
--- @field hvacState string|nil
--- @field fanState string|nil
--- @field humidityState string|nil

--- @class Thermostat
--- @field adapter ThermostatAdapter
--- @field profile ThermostatProfile Checked, with its defaults filled.
--- @field device ThermostatDevice|nil The facts in force, checked; nil before the first declare.
--- @field started boolean
--- @field online boolean The connection has reported since start or its last loss.
--- @field inside boolean The library is in a follow-up or a refresh: a report made now waits.
--- @field waiting ThermostatReport[] Reports given before start or inside a follow-up, in order.
--- @field nextId integer
--- @field readings ThermostatReadings
--- @field extraState table<string, string> Extras object values by id.
--- @field extraHidden table<string, boolean> Extras objects hidden by id.
--- @field message string|nil
--- @field display ThermostatDisplay
--- @field ledger ThermostatLedger
--- @field sensors ThermostatSensors
--- @field proxy ThermostatProxy
local Thermostat = {}
Thermostat.__index = Thermostat

Thermostat.API = Types.API

--- The thermostats made in this Lua process, in order. The build reads the one a driver's chunk made, and
--- writes driver.xml's thermostat capabilities from its profile.
--- @type Thermostat[]
Thermostat.made = {}

--- Create the thermostat and own its bindings. Call it once, at the driver chunk's top level.
--- @param adapter ThermostatAdapter
--- @param profile ThermostatProfile
--- @return Thermostat
function Thermostat.new(adapter, profile)
  for _, method in ipairs(ADAPTER_METHODS) do
    if type(adapter) ~= "table" or type(adapter[method]) ~= "function" then
      error(string.format("lib.thermostat: Thermostat.new needs an adapter with %s()", method), 2)
    end
  end
  if type(profile) ~= "table" or profile.api ~= Types.API then
    error(
      string.format(
        "lib.thermostat: the profile names API %s and this library is API %d; update the adapter",
        tostring(type(profile) == "table" and profile.api or nil),
        Types.API
      ),
      2
    )
  end
  local checked, errors = Caps.profile(profile)
  if not checked then
    error("lib.thermostat: " .. table.concat(errors, "; "), 2)
  end
  local self = setmetatable({
    adapter = adapter,
    profile = checked,
    started = false,
    online = false,
    inside = false,
    waiting = {},
    nextId = 1,
    readings = {},
    extraState = {},
    extraHidden = {},
  }, Thermostat)
  self.display = Display.new(checked.proxy, function()
    if self.started then
      self:_followUp({})
    end
  end)
  self.ledger = Ledger.new(function()
    self:_followUp({})
  end, function(cmd)
    self:_resend(cmd)
  end)
  self.sensors = Sensors.new(checked, function()
    self:_followUp({})
  end)
  self.proxy = ThermostatProxy.new(checked)
  Handlers.register(self)
  Thermostat.made[#Thermostat.made + 1] = self
  return self
end

-----------------------------------------------------------------------------------------------------
-- The driver's calls
-----------------------------------------------------------------------------------------------------

--- From OnDriverLateInit: tell the proxy the thermostat is not connected and the display scale, and ask the
--- device. Reports given before it are taken then, in order.
function Thermostat:start()
  self.started = true
  self.proxy:offline()
  self.display:start()
  self:_followUp({})
  self:_refresh()
end

--- The facts of the connection: before its first report, and on any change.
--- @param device ThermostatDevice
function Thermostat:declare(device)
  local checked, errors = Caps.device(device, self.profile)
  for _, err in ipairs(errors) do
    log:error("Thermostat:declare: %s", err)
  end
  if not checked or Caps.same(checked, self.device) then
    return
  end
  self.device = checked
  self.ledger:declare(checked)
  if self.online then
    self:_followUp({})
  end
end

--- A report's aspects that pass their checks; each one that fails is dropped with an error.
--- @param report ThermostatReport
--- @return ThermostatReport
local function checked(report)
  local out = { kind = report.kind }
  for key, r in pairs(NUMBERS) do
    local v = report[key]
    if v ~= nil then
      if Scale.finite(v) and v >= r[1] and v <= r[2] then
        out[key] = v
      else
        log:error("Thermostat:report: %s %s is not a number from %s to %s; dropped", key, tostring(v), r[1], r[2])
      end
    end
  end
  for _, key in ipairs(NAMES) do
    local v = report[key]
    if v ~= nil then
      if type(v) == "string" and v ~= "" then
        out[key] = v
      else
        log:error("Thermostat:report: %s %s is not a name; dropped", key, tostring(v))
      end
    end
  end
  if out.holdMode then
    out.holdMode = Holds.name(out.holdMode)
  end
  if report.message ~= nil then
    if type(report.message) == "string" then
      out.message = report.message
    else
      log:error("Thermostat:report: message is not a string; dropped")
    end
  end
  for _, key in ipairs({ "extras", "hidden" }) do
    if report[key] ~= nil then
      if type(report[key]) == "table" then
        out[key] = report[key]
      else
        log:error("Thermostat:report: %s is not a table by object id; dropped", key)
      end
    end
  end
  if report.waits ~= nil then
    if type(report.waits) == "number" and report.waits % 1 == 0 then
      out.waits = report.waits
    else
      log:error("Thermostat:report: waits is not a command id; dropped")
    end
  end
  return out
end

--- One device state.
--- @param report ThermostatReport
function Thermostat:report(report)
  if type(report) ~= "table" or not REPORT_KINDS[report.kind] then
    log:error('Thermostat:report: the report is dropped: kind must be "push" or "final"')
    return
  end
  if not self.started or self.inside then
    self.waiting[#self.waiting + 1] = report
    return
  end
  if not self.device then
    log:error("Thermostat:report: no device declared, so the report is dropped; declare comes first")
    return
  end
  local r = checked(report)
  self.ledger:heard(r)
  for _, key in ipairs(READINGS) do
    if r[key] ~= nil then
      self.readings[key] = r[key]
    end
  end
  for id, v in pairs(r.extras or {}) do
    self.extraState[id] = tostring(v)
  end
  for id, v in pairs(r.hidden or {}) do
    self.extraHidden[id] = v == true
  end
  if r.message ~= nil then
    self.message = r.message
  end
  if not self.online then
    self.online = true
    self.proxy:forget()
    self.display:online()
  end
  self:_followUp({})
end

--- The device refused command id: the proxy is told the device's values.
--- @param id integer
function Thermostat:refused(id)
  if self.ledger:refused(id) then
    self:_followUp({})
  end
end

--- The connection is gone. The proxy is told so and keeps the values it shows. Idempotent.
function Thermostat:lost()
  if not self.online then
    return
  end
  self.online = false
  self.ledger:reset()
  self.sensors:reset()
  self.proxy:offline()
  self.sensors:lost()
end

--- Reset Driver: the windows end, the proxy is told the thermostat is not connected until the next report,
--- and the device is asked.
function Thermostat:reset()
  self.online = false
  self.ledger:reset()
  self.sensors:reset()
  self.proxy:offline()
  self:_refresh()
end

-----------------------------------------------------------------------------------------------------
-- The handlers' entry points
-----------------------------------------------------------------------------------------------------

--- The scale values are told in.
--- @return "C"|"F"
function Thermostat:displayScale()
  return self.display:values()
end

--- SET_SCALE. The proxy hears the scale back even when it is the one already told.
--- @param s string
function Thermostat:scale(s)
  local before = self.display.letter
  if self.display:set(s) and self.display.letter == before then
    self:_followUp({}, { SCALE_CHANGED = true })
  end
end

--- SET_REMOTE_SENSOR.
--- @param inUse boolean
function Thermostat:remote(inUse)
  self.sensors:choose(inUse)
  self:_followUp({})
end

--- A reading from the remote sensor binding; nil when it is unavailable or unbound.
--- @param celsius number|nil
function Thermostat:remoteReading(celsius)
  self.sensors:read(celsius)
  self:_followUp({})
end

--- GET_SENSOR_VALUE on an output.
--- @param binding integer
function Thermostat:asked(binding)
  self.sensors:asked(binding, self.readings.temperature, self.readings.humidity)
end

--- Tell the proxy an aspect again: a command that changed nothing hears the value it changed nothing from.
--- @param aspect string|nil
function Thermostat:retell(aspect)
  local name = aspect and ThermostatProxy.ASPECT_NOTIFY[aspect]
  if name then
    self:_followUp({}, { [name] = true })
  end
end

--- The device's kind a setpoint command names: a single device takes heat and cool as its single setpoint,
--- and a device without a single setpoint takes single as its own kind, or the mode's.
--- @private
--- @param kind ThermostatSetpointKind
--- @return ThermostatSetpointKind|nil
function Thermostat:_kind(kind)
  local d = self.device
  if d.ranges[kind] then
    return kind
  end
  if d.setpoints == "single" then
    return "single"
  end
  if kind == "single" then
    local kinds = Caps.KINDS[d.setpoints]
    if #kinds == 1 then
      return kinds[1]
    end
    local mode = self.ledger:shown("hvacMode")
    if mode == "Heat" then
      return "heat"
    elseif mode == "Cool" then
      return "cool"
    end
  end
  return nil
end

--- A setpoint: on the device's step, in its range, and the other setpoint moved off the deadband.
--- @param kind ThermostatSetpointKind|ThermostatHumidityKind
--- @param value number Celsius, or percent for a humidity setpoint.
function Thermostat:setpoint(kind, value)
  local d = self.device
  if HUMIDITY_KINDS[kind] then
    local r = d.humidityRanges[kind]
    if not r then
      log:debug("the device has no %s setpoint; ignored", kind)
      self:retell(kind)
      return
    end
    local lo, hi = math.ceil(r.min), math.floor(r.max)
    local v = math.max(lo, math.min(hi, math.floor(value + 0.5)))
    local changes = { [kind] = v }
    local other = kind == "humidify" and "dehumidify" or "humidify"
    local o = self.ledger:shown(other)
    local orange = d.humidityRanges[other]
    if orange and type(o) == "number" then
      local db = d.humidity.deadband
      if kind == "humidify" and v > o - db then
        o = math.min(v + db, math.floor(orange.max))
        changes.humidify, changes.dehumidify = math.min(v, o - db), o
      elseif kind == "dehumidify" and v < o + db then
        o = math.max(v - db, math.ceil(orange.min))
        changes.dehumidify, changes.humidify = math.max(v, o + db), o
      end
    end
    self:_change(changes)
    return
  end
  local k = self:_kind(kind)
  if not k then
    log:debug("the device has no %s setpoint; ignored", kind)
    self:retell(kind)
    return
  end
  local c = Scale.clamp(Scale.onStep(value, d.step), d.ranges[k], d.step)
  local changes = { [k] = c }
  if d.setpoints == "dual" and d.deadband then
    local heat, cool = self.ledger:shown("heat"), self.ledger:shown("cool")
    if k == "heat" then
      heat = c
    else
      cool = c
    end
    if type(heat) == "number" and type(cool) == "number" then
      changes.heat, changes.cool = Scale.deadband(heat, cool, d.deadband, k, d.ranges, d.step)
    end
  end
  self:_change(changes)
end

--- One step of a setpoint: the next value on the device's step that the proxy shows differently, so each
--- press moves the shown value by one unit of its resolution and repeated presses do not drift.
--- @param kind ThermostatSetpointKind|ThermostatHumidityKind
--- @param dir integer 1 or -1.
function Thermostat:step(kind, dir)
  local k = HUMIDITY_KINDS[kind] and kind or self:_kind(kind)
  local base = k and self.ledger:shown(k)
  if type(base) ~= "number" then
    log:warn("%s has no value to step from; ignored", kind)
    self:retell(kind)
    return
  end
  if HUMIDITY_KINDS[k] then
    self:setpoint(k, base + dir)
    return
  end
  local d = self.device
  local D = self:displayScale()
  local res = Scale.resolution(d.step)
  local r = d.ranges[k]
  local from = Scale.shown(base, D, res)
  local c = Scale.onStep(base, d.step)
  repeat
    c = c + dir * d.step
  until Scale.shown(c, D, res) ~= from or c < r.min or c > r.max
  self:setpoint(k, c)
end

--- A mode: one the device offers.
--- @param aspect "hvacMode"|"fanMode"|"holdMode"|"humidityMode"
--- @param mode string|nil
function Thermostat:mode(aspect, mode)
  local list = self.device[MODE_LISTS[aspect]]
  local known = false
  for _, m in ipairs(list or {}) do
    if m == mode then
      known = true
    end
  end
  if not known then
    log:warn("%s %s is not one the device offers; refused", aspect, tostring(mode))
    self:retell(aspect)
    return
  end
  self:_change({ [aspect] = mode })
end

--- An action on an Extras object.
--- @param id string
--- @param tParams table<string, string>
function Thermostat:extra(id, tParams)
  if not Extras.object(self.device, id) then
    log:warn("Extras object %s is not declared; dropped", id)
    return
  end
  self:_followUp({ { id = self:_id(), kind = "extra", extra = Extras.action(id, tParams) } })
end

-----------------------------------------------------------------------------------------------------
-- The follow-up
-----------------------------------------------------------------------------------------------------

--- @private
--- @return integer
function Thermostat:_id()
  local id = self.nextId
  self.nextId = id + 1
  return id
end

--- Whether the aspect is one the device has.
--- @private
--- @param aspect ThermostatAspect
--- @return boolean
function Thermostat:_has(aspect)
  local d = self.device
  if MODE_LISTS[aspect] then
    if aspect == "holdMode" then
      return self.profile.holds == "device"
    end
    return aspect == "hvacMode" or #d[MODE_LISTS[aspect]] > 0
  end
  return Caps.hasKind(d, aspect)
end

--- A state command for the changes that differ from what is shown, carrying every aspect the device has; the
--- proxy hears each changed aspect back.
--- @private
--- @param changes table<ThermostatAspect, string|number>
function Thermostat:_change(changes)
  local force = {}
  local cmd = { id = 0, kind = "state", sets = {} }
  for _, aspect in ipairs(Ledger.ASPECTS) do
    if self:_has(aspect) then
      cmd[aspect] = self.ledger:shown(aspect)
    end
  end
  for aspect, v in pairs(changes) do
    force[ThermostatProxy.ASPECT_NOTIFY[aspect]] = true
    if not self.ledger:agrees(aspect, v, self.ledger:shown(aspect)) then
      cmd[aspect] = v
      cmd.sets[aspect] = true
    end
  end
  if next(cmd.sets) == nil then
    self:_followUp({}, force)
    return
  end
  cmd.id = self:_id()
  self:_followUp({ cmd }, force)
end

--- The view the proxy is told.
--- @private
--- @return ThermostatView
function Thermostat:_view()
  local d = self.device
  local values = {}
  for _, aspect in ipairs(Ledger.ASPECTS) do
    values[aspect] = self.ledger:shown(aspect)
  end
  if self.profile.holds == "device" and values.holdMode == nil then
    values.holdMode = Holds.OFF
  end
  local r = self.readings
  return {
    online = self.online,
    scale = self.display:values(),
    tellScale = self.display.letter ~= nil,
    device = d,
    caps = d and Caps.dynamic(d, self.profile),
    holdModes = d and Caps.holdModes(d, self.profile, false),
    values = values,
    temperature = self.sensors:shown(d, r.temperature),
    outdoor = r.outdoor,
    humidity = r.humidity,
    hvacState = r.hvacState,
    fanState = r.fanState,
    humidityState = r.humidityState,
    remoteInUse = self.profile.remoteSensor and self.sensors.inUse or nil,
    extrasSetup = d and Extras.setup(d, self.extraState, self.extraHidden),
    extrasState = d and Extras.state(d, self.extraState, self.extraHidden),
    message = self.message,
  }
end

--- @private
--- @param cmd ThermostatCommand
function Thermostat:_send(cmd)
  local ok, err = pcall(self.adapter.send, self.adapter, cmd)
  if not ok then
    log:error("Thermostat: adapter:send raised: %s", tostring(err))
  end
end

--- The one follow-up, always in this order: each command to the adapter and into the Ledger, the remote
--- reading to a device that takes it, then what changed to the proxy and the outputs. Offline, commands are
--- dropped and the proxy hears only the scale and what `force` names. Reports the adapter makes meanwhile
--- wait until it ends.
--- @private
--- @param cmds ThermostatCommand[]
--- @param force table<string, boolean>|nil Notifies told even unchanged.
function Thermostat:_followUp(cmds, force)
  self.inside = true
  if self.online then
    for _, cmd in ipairs(cmds) do
      self:_send(cmd)
      if cmd.kind == "state" then
        self.ledger:sent(cmd)
      end
    end
    local d = self.device
    local due = self.sensors:due(d)
    if due then
      self:_send({ id = self:_id(), kind = "remote", remote = due })
      self.sensors:sent(d, due)
    end
    self.sensors:arm(d)
  end
  self.proxy:sync(self:_view(), force)
  if self.online then
    self.sensors:outputs(self.readings.temperature, self.readings.humidity)
  end
  self.inside = false
  self:_takeWaiting()
end

--- Resend the newest command while the device has not confirmed it.
--- @private
--- @param cmd ThermostatCommand
function Thermostat:_resend(cmd)
  if not self.online then
    return
  end
  self.inside = true
  self:_send(cmd)
  self.inside = false
  self:_takeWaiting()
end

--- Ask the device for its whole state. Reports it makes meanwhile wait until it returns.
--- @private
function Thermostat:_refresh()
  local was = self.inside
  self.inside = true
  local ok, err = pcall(self.adapter.refresh, self.adapter)
  if not ok then
    log:error("Thermostat: adapter:refresh raised: %s", tostring(err))
  end
  self.inside = was
  if not was then
    self:_takeWaiting()
  end
end

--- Take the reports that waited, in order.
--- @private
function Thermostat:_takeWaiting()
  while self.started and not self.inside and #self.waiting > 0 do
    self:report(table.remove(self.waiting, 1))
  end
end

return Thermostat
