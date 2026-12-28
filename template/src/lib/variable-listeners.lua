--- Keeps listening to other devices' variables when their drivers update.
---
--- An update can take a device's variables away and add them back: some drivers delete their own as they unload, and
--- Director rebuilds a thermostat's proxy. Director says nothing more to a listener of the old variable, and refuses
--- one for a variable that isn't there yet. This listens again once the variable is added.

require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

local log = require("lib.logging")

local VariableListeners = {}

--- How long a returning variable may hold a placeholder before it is taken as its value.
VariableListeners.HOLD_MS = 60 * 1000

--- The callback each listener that is waiting for a value stands in for.
--- @type table<function, function>
local standsFor = setmetatable({}, { __mode = "k" })

--- Whether a value may only be a placeholder: a variable is empty as it is added, and a thermostat's proxy reads 0
--- until its driver reports.
--- @param value string|nil
--- @return boolean
local function isPlaceholder(value)
  return IsEmpty(value) or tonumber(value) == 0
end

--- Listen again to a variable that was added back. Its callback hears the first real value, or whatever the variable
--- holds after `HOLD_MS`.
--- @param deviceId integer
--- @param variableId integer
local function renew(deviceId, variableId)
  local current = Select(OWVC, deviceId, variableId)
  if type(current) ~= "function" then
    return
  end
  local callback = standsFor[current] or current
  local timerName = string.format("VariableListener::%d:%d", deviceId, variableId)

  local waiting, held
  --- @param value string|nil
  local function deliver(value)
    CancelTimer(timerName)
    OWVC[deviceId][variableId] = callback
    callback(deviceId, variableId, value)
  end
  waiting = function(_, _, value)
    held = value
    if not isPlaceholder(value) then
      deliver(value)
    end
  end
  standsFor[waiting] = callback

  log:debug("Variable %d of device %d was added; listening to it again", variableId, deviceId)
  -- Set first: Director calls back with the current value before the registration returns.
  SetTimer(timerName, VariableListeners.HOLD_MS, function()
    if held ~= nil and Select(OWVC, deviceId, variableId) == waiting then
      deliver(held)
    end
  end)
  RegisterVariableListener(deviceId, variableId, waiting)
end

local started = false

--- RegisterVariableListener, for a variable whose driver may update while this one runs. Stop it with
--- UnregisterVariableListener.
--- @param deviceId integer
--- @param variableId integer
--- @param callback fun(deviceId: integer, variableId: integer, value: string)
function VariableListeners.register(deviceId, variableId, callback)
  if not started then
    started = true
    -- One arrives for every variable in the project as a controller starts.
    OSE.suppressDebug.OnVariableAdded = true
    OSE.OnVariableAdded = function(event)
      local device = tointeger(string.match(event, '<param name="iddevice" type="ulong">(%d+)</param>'))
      local variable = tointeger(string.match(event, '<param name="idvariable" type="ulong">(%d+)</param>'))
      if device and variable then
        renew(device, variable)
      end
    end
    C4:RegisterSystemEvent(C4SystemEvents.OnVariableAdded, 0)
  end
  RegisterVariableListener(deviceId, variableId, callback)
end

return VariableListeners
