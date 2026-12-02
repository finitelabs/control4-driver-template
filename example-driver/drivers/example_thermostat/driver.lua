require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local values = require("lib.values")
local Thermostat = require("lib.thermostat")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local updateSettings = require("lib.update-settings")
--#endif

-- The thermostat this driver drives, in memory so the example needs no device: a heat pump with a heat and a
-- cool setpoint that takes each command at once and pushes its state a moment later. The adapter holds it, as
-- an adapter holds its transport.

-- A report comes this long after a command, as one over a network does.
local REPORT_MS = 40

-- What the heat pump is.
--- @type ThermostatDevice
local DEVICE = {
  setpoints = "dual",
  ranges = { heat = { min = 7, max = 30 }, cool = { min = 16, max = 32 } },
  step = 0.5,
  deadband = 1,
  hvacModes = { "Off", "Heat", "Cool", "Auto" },
  fanModes = { "Auto", "On" },
}

--- The heat pump's state.
--- @class ExampleHeatPump : ThermostatValues
--- @field temperature number

--- example_thermostat's adapter, whose transport is the heat pump.
--- @class ExampleThermostatAdapter : ThermostatAdapter
--- @field unit ExampleHeatPump
local Adapter = {}
Adapter.__index = Adapter

--- @type Thermostat
local thermostat

--- What the heat pump is doing, from its mode and setpoints.
--- @param unit ExampleHeatPump
--- @return string
local function hvacState(unit)
  local t = unit.temperature
  if (unit.hvacMode == "Heat" or unit.hvacMode == "Auto") and t < unit.heat then
    return "Heat"
  end
  if (unit.hvacMode == "Cool" or unit.hvacMode == "Auto") and t > unit.cool then
    return "Cool"
  end
  return "Off"
end

--- Hand the thermostat the heat pump's state.
function Adapter:report()
  local unit = self.unit
  thermostat:report({
    kind = "final",
    temperature = unit.temperature,
    heat = unit.heat,
    cool = unit.cool,
    hvacMode = unit.hvacMode,
    fanMode = unit.fanMode,
    hvacState = hvacState(unit),
    fanState = (unit.fanMode == "On" or hvacState(unit) ~= "Off") and "On" or "Off",
  })
end

--- Put a command on the heat pump: it takes every aspect the command sets.
--- @param cmd ThermostatCommand
function Adapter:send(cmd)
  if cmd.kind ~= "state" then
    return
  end
  for aspect in pairs(cmd.sets) do
    self.unit[aspect] = cmd[aspect]
  end
  SetTimer("ExampleThermostat.Pushed", REPORT_MS, function()
    self:report()
  end)
end

--- Ask the heat pump for its whole state.
function Adapter:refresh()
  SetTimer("ExampleThermostat.Answer", REPORT_MS, function()
    self:report()
  end)
end

-- The heat pump is the only device this driver drives, so the profile is known.
thermostat = Thermostat.new(
  setmetatable({
    unit = { temperature = 21, heat = 20, cool = 24, hvacMode = "Heat", fanMode = "Auto" },
  }, Adapter),
  {
    api = 1,
    setpoints = { "dual" },
    hvacModes = { "Off", "Heat", "Cool", "Auto" },
    hvacStates = { "Off", "Heat", "Cool" },
    fanModes = { "Auto", "On" },
    fanStates = { "Off", "On" },
  }
)

function OnDriverInit()
  --#ifdef DRIVERCENTRAL
  drivercentral:startClient()
  --#else
  C4:AllowExecute(true)
  --#endif
  gInitialized = false
  log:setLogName(C4:GetDeviceData(C4:GetDeviceID(), "name"))
  log:setLogLevel(Properties["Log Level"])
  log:setLogMode(Properties["Log Mode"])
  log:trace("OnDriverInit()")
  values:restoreValues()
end

function OnDriverLateInit()
  log:trace("OnDriverLateInit()")
  if not CheckMinimumVersion("Driver Status") then
    return
  end

  -- Fire OnPropertyChanged once per property to set initial globals. The router runs each
  -- handler in its own xpcall and reports a failure itself, so one property's error doesn't
  -- stop the rest.
  for p, _ in pairs(Properties) do
    OnPropertyChanged(p)
  end
  gInitialized = true
  -- The heat pump is always there: declared before the start, its first report connects the thermostat.
  thermostat:declare(DEVICE)
  thermostat:start()
  UpdateProperty("Driver Status", "Online")
  --#ifdef DRIVERCENTRAL
  drivercentral:startGate(function(licensed)
    UpdateProperty("Driver Status", licensed and "Online" or drivercentral.UNLICENSED_STATUS)
  end)
  --#endif
end

function OPC.Driver_Status(propertyValue)
  log:trace("OPC.Driver_Status('%s')", propertyValue)
  if not gInitialized then
    UpdateProperty("Driver Status", "Initializing", false)
    return
  end
end

function OPC.Driver_Version(propertyValue)
  log:trace("OPC.Driver_Version('%s')", propertyValue)
  C4:UpdateProperty("Driver Version", C4:GetDriverConfigInfo("version"))
end

--#ifdef DRIVERCENTRAL
function OPC.Automatic_Updates(propertyValue)
  log:trace("OPC.Automatic_Updates('%s')", propertyValue)
  if gInitialized then
    updateSettings:share("Automatic Updates", propertyValue)
  end
end

--- An update setting changed on another item.
function EC.SET_UPDATE_SETTING(params)
  log:trace("EC.SET_UPDATE_SETTING(%s)", params)
  updateSettings:take(params)
end

--- Not logged: the value is the code.
function OPC.Support_Code(propertyValue)
  supportCode:enter(propertyValue)
end
--#endif

function OPC.Log_Mode(propertyValue)
  log:trace("OPC.Log_Mode('%s')", propertyValue)
  log:setLogMode(propertyValue)
  CancelTimer("LogMode")
  if not log:isEnabled() then
    UpdateProperty("Log Level", "3 - Info", true)
    return
  end
  log:warn("Log mode '%s' will expire in 3 hours", propertyValue)
  SetTimer("LogMode", 3 * ONE_HOUR, function()
    log:warn("Setting log mode to 'Off' (timer expired)")
    UpdateProperty("Log Mode", "Off", true)
  end)
  OnPropertyChanged("Log Level")
end

function OPC.Log_Level(propertyValue)
  log:trace("OPC.Log_Level('%s')", propertyValue)
  log:setLogLevel(propertyValue)
end
