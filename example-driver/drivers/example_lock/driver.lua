require("lib.utils")
require("drivers-common-public.global.handlers")
require("drivers-common-public.global.lib")
require("drivers-common-public.global.timer")

JSON = require("JSON")

local log = require("lib.logging")
local values = require("lib.values")
local Lock = require("lib.lock")
--#ifdef DRIVERCENTRAL
local drivercentral = require("lib.drivercentral")
local supportCode = require("lib.support-code")
local updateSettings = require("lib.update-settings")
--#endif

-- The lock this driver drives, in memory so the example needs no device: a deadbolt that takes each command at
-- once, turns for a moment and pushes its state. The adapter holds it, as an adapter holds its transport.

-- How long the bolt turns, and how long after it a report comes, as one over a network does.
local TURN_MS = 400
local REPORT_MS = 40

--- The deadbolt's state.
--- @class ExampleDeadbolt
--- @field status LockStatus
--- @field moving LockMoving|nil
--- @field battery number

--- example_lock's adapter, whose transport is the deadbolt.
--- @class ExampleLockAdapter : LockAdapter
--- @field bolt ExampleDeadbolt
local Adapter = {}
Adapter.__index = Adapter

--- @type Lock
local lock

--- Hand the lock the deadbolt's state.
function Adapter:report()
  local bolt = self.bolt
  lock:report({ status = bolt.status, moving = bolt.moving, battery = bolt.battery })
end

--- Turn the bolt: it moves, reports, then settles and reports again.
--- @param cmd LockCommand
function Adapter:send(cmd)
  local bolt = self.bolt
  local to = cmd.op == "lock" and "locked" or "unlocked"
  lock:answered(cmd.id, "accepted")
  if bolt.status == to and not bolt.moving then
    return
  end
  bolt.moving = cmd.op == "lock" and "locking" or "unlocking"
  SetTimer("ExampleLock.Moving", REPORT_MS, function()
    self:report()
  end)
  SetTimer("ExampleLock.Turned", TURN_MS, function()
    bolt.status, bolt.moving = to, nil
    self:report()
  end)
end

--- Ask the deadbolt for its whole state.
function Adapter:refresh()
  SetTimer("ExampleLock.Answer", REPORT_MS, function()
    self:report()
  end)
end

-- The deadbolt is the only device this driver drives. Its Lock Code goes with each command, and a relay follows it.
lock = Lock.new(setmetatable({ bolt = { status = "locked", battery = 90 } }, Adapter), {
  api = 1,
  backend = "Example deadbolt",
  relay = 10,
  commandCode = true,
})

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
  lock:start()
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
