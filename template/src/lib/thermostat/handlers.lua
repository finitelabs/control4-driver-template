--- The thermostat's bindings: one RFP function for the proxy binding, one for each output and one for the
--- remote sensor, with the native signature. Each parses a command into one of Thermostat's entry points.
--- No command-keyed RFP is set, so a driver's own one for a command the library does not handle runs first.

local log = require("lib.logging")
local Extras = require("lib.thermostat.extras")
local Holds = require("lib.thermostat.holds")
local Scale = require("lib.thermostat.scale")

require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("lib.utils")

local Handlers = {}

--- The setpoint kind each setpoint command names.
local SETPOINT = {
  SET_SETPOINT_HEAT = "heat",
  SET_SETPOINT_COOL = "cool",
  SET_SETPOINT_SINGLE = "single",
  SET_SETPOINT_HUMIDIFY = "humidify",
  SET_SETPOINT_DEHUMIDIFY = "dehumidify",
}

--- The kind and direction of each step command.
local STEP = {
  INC_SETPOINT_HEAT = { "heat", 1 },
  DEC_SETPOINT_HEAT = { "heat", -1 },
  INC_SETPOINT_COOL = { "cool", 1 },
  DEC_SETPOINT_COOL = { "cool", -1 },
  INC_SETPOINT_SINGLE = { "single", 1 },
  DEC_SETPOINT_SINGLE = { "single", -1 },
  INC_SETPOINT_HUMIDIFY = { "humidify", 1 },
  DEC_SETPOINT_HUMIDIFY = { "humidify", -1 },
  INC_SETPOINT_DEHUMIDIFY = { "dehumidify", 1 },
  DEC_SETPOINT_DEHUMIDIFY = { "dehumidify", -1 },
}

--- The aspect each mode command sets.
local MODE = {
  SET_MODE_HVAC = "hvacMode",
  SET_MODE_FAN = "fanMode",
  SET_MODE_HUMIDITY = "humidityMode",
  SET_MODE_HOLD = "holdMode",
}

--- Commands the thermostat takes whether or not the device is connected.
local SETTINGS = { SET_SCALE = true, SET_REMOTE_SENSOR = true, SET_PRESETS = true, SET_EVENTS = true, SET_EVENT = true }

--- Commands with no support in this API, taken and dropped.
local IGNORED = {
  SET_VACATION_MODE = true,
  SET_VAC_SETPOINT_HEAT = true,
  SET_VAC_SETPOINT_COOL = true,
  SET_BUTTONS_LOCK = true,
  SET_LOCK_SCREEN_MODE = true,
  SET_CALIBRATION = true,
  DELETE_SCHEDULE_ENTRY = true,
  RESTORE_SCHEDULE_ENTRY = true,
  UPDATE_SCHEDULE_ENTRY_NAME = true,
  SET_OUTDOOR_TEMPERATURE = true,
}

--- Every command the library handles on the proxy binding, sorted. A driver's command-keyed RFP for one of
--- these fails conformance. Extras commands are THERMOSTAT_EXTRA_ and the object's id.
--- @type string[]
Handlers.COMMANDS = {}
do
  for _, set in ipairs({ SETPOINT, STEP, MODE, SETTINGS, { SET_PRESET = true }, IGNORED }) do
    for command in pairs(set) do
      Handlers.COMMANDS[#Handlers.COMMANDS + 1] = command
    end
  end
  table.sort(Handlers.COMMANDS)
end

--- A setpoint command's value in Celsius: in a Fahrenheit display FAHRENHEIT, else CELSIUS, else SETPOINT
--- in the display scale, else KELVIN.
--- @param tParams table<string, string>
--- @param D "C"|"F"
--- @return number|nil
function Handlers.celsius(tParams, D)
  local f, c, v, k =
    tonumber(tParams.FAHRENHEIT), tonumber(tParams.CELSIUS), tonumber(tParams.SETPOINT), tonumber(tParams.KELVIN)
  if D == "F" and Scale.finite(f) then
    return Scale.f2c(f)
  elseif Scale.finite(c) then
    return c
  elseif Scale.finite(v) then
    return Scale.fromScale(v, D)
  elseif Scale.finite(k) then
    return k - 273.15
  end
  return nil
end

--- A command on the proxy binding.
--- @param thermostat Thermostat
--- @param strCommand string
--- @param tParams table<string, string>
local function onProxy(thermostat, strCommand, tParams)
  if IGNORED[strCommand] then
    log:debug("%s is not supported; ignored", strCommand)
    return
  elseif strCommand == "SET_SCALE" then
    thermostat:scale(tParams.SCALE)
    return
  elseif strCommand == "SET_REMOTE_SENSOR" then
    thermostat:remote(toboolean(tParams.IN_USE))
    return
  elseif strCommand == "SET_PRESETS" then
    thermostat:presetList(tParams.XML)
    return
  elseif strCommand == "SET_EVENTS" then
    thermostat:eventList(tParams.XML)
    return
  elseif strCommand == "SET_EVENT" then
    thermostat:event(tParams.PRESET)
    return
  elseif strCommand == "SET_PRESET" then
    if thermostat.online then
      thermostat:preset(tParams.NAME)
    else
      log:debug("SET_PRESET refused: the thermostat is not connected")
      thermostat:retell("preset")
    end
    return
  end
  local kind, step, aspect = SETPOINT[strCommand], STEP[strCommand], MODE[strCommand]
  local extra = strCommand:sub(1, #Extras.PREFIX) == Extras.PREFIX and strCommand:sub(#Extras.PREFIX + 1) or nil
  if not (kind or step or aspect or extra) then
    log:trace("%s is not a thermostat command; dropped", strCommand)
    return
  end
  if not thermostat.online then
    log:debug("%s refused: the thermostat is not connected", strCommand)
    thermostat:retell(kind or (step and step[1]) or aspect)
    return
  end
  if kind then
    local value
    if kind == "humidify" or kind == "dehumidify" then
      value = tonumber(tParams.SETPOINT)
      value = Scale.finite(value) and value or nil
    else
      value = Handlers.celsius(tParams, thermostat:displayScale())
    end
    if value == nil then
      log:warn("%s has no setpoint; ignored", strCommand)
      thermostat:retell(kind)
      return
    end
    thermostat:setpoint(kind, value)
  elseif step then
    thermostat:step(step[1], step[2])
  elseif aspect then
    local mode = tParams.MODE
    if aspect == "holdMode" then
      mode = Holds.name(mode)
    end
    thermostat:mode(aspect, mode)
  else
    thermostat:extra(extra, tParams)
  end
end

--- Own the thermostat's proxy binding, its outputs and its remote sensor.
--- @param thermostat Thermostat
function Handlers.register(thermostat)
  local profile = thermostat.profile
  RFP[profile.proxy] = function(idBinding, strCommand, tParams, _args)
    log:trace("RFP[%s] %s %s", idBinding, strCommand, tParams)
    onProxy(thermostat, strCommand, tParams or {})
  end
  for _, id in pairs(profile.outputs or {}) do
    RFP[id] = function(idBinding, strCommand, _tParams, _args)
      log:trace("RFP[%s] %s", idBinding, strCommand)
      if strCommand == "GET_SENSOR_VALUE" then
        thermostat:asked(idBinding)
      end
    end
  end
  local remote = profile.remoteSensor
  if remote then
    RFP[remote] = function(idBinding, strCommand, tParams, _args)
      log:trace("RFP[%s] %s %s", idBinding, strCommand, tParams)
      if strCommand == "VALUE_UNAVAILABLE" then
        thermostat:remoteReading(nil)
      elseif strCommand == "VALUE_INITIALIZE" or strCommand == "VALUE_INITIALIZED" or strCommand == "VALUE_CHANGED" then
        local c = CelsiusFromParams(tParams or {}, "CELSIUS")
        if c ~= nil then
          thermostat:remoteReading(c)
        end
      end
    end
    OBC[remote] = function(_idBinding, _strClass, bIsBound)
      if not bIsBound then
        thermostat:remoteReading(nil)
      end
    end
  end
end

return Handlers
