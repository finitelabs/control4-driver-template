--- The lock's battery: the band the proxy shows, and a low-battery alert at most once a controller-local day.

local persist = require("lib.persist")

local Battery = {}
Battery.__index = Battery

--- The day the alert last went, saved so a restart does not repeat it.
local DAY_KEY = "Lock.LowBatteryDay"

--- The proxy's band for a percentage: normal above 50, warning from 26 to 50, critical at 25 or below.
--- @param percent number|nil
--- @return "normal"|"warning"|"critical"|nil
function Battery.bandOf(percent)
  if type(percent) ~= "number" or percent ~= percent or percent < 0 or percent > 100 then
    return nil
  end
  return percent > 50 and "normal" or percent > 25 and "warning" or "critical"
end

--- @class LockBattery
--- @field percent number|nil
--- @field band "normal"|"warning"|"critical"|nil
--- @field low boolean|nil
--- @field fire fun() Fires the Low battery event.
--- @field push fun(percent: number|nil)|nil The driver's push hook.

--- @param fire fun()
--- @param push fun(percent: number|nil)|nil
--- @return LockBattery
function Battery.new(fire, push)
  return setmetatable({ fire = fire, push = push }, Battery)
end

--- The controller-local day now.
--- @return string
local function today()
  return os.date("%Y-%m-%d", math.floor(C4:GetTime() / 1000)) --[[@as string]]
end

--- Take a report's battery. True when the band changed, so the proxy is told.
--- @param percent number|nil
--- @param low boolean|nil The device's own flag; default the band is critical.
--- @return boolean bandChanged
function Battery:heard(percent, low)
  -- Only what the report carries changes: a missing or unusable percent keeps the last one, and a missing flag
  -- keeps the last flag unless a new percent says it.
  local band = Battery.bandOf(percent)
  if band == nil and low == nil then
    return false
  end
  local changed = false
  if band ~= nil then
    changed = band ~= self.band
    self.percent, self.band = percent, band
    if low == nil then
      low = band == "critical"
    end
  end
  self.low = low
  if low then
    self:_alert()
  end
  return changed
end

--- Forget the last lock's battery, its alert today included: another lock is bound.
function Battery:forget()
  self.percent, self.band, self.low = nil, nil, nil
  persist:set(DAY_KEY, nil)
end

--- The alert, unless it went today.
--- @private
function Battery:_alert()
  local day = today()
  if persist:get(DAY_KEY) == day then
    return
  end
  persist:set(DAY_KEY, day)
  self.fire()
  if self.push then
    local ok, err = pcall(self.push, self.percent)
    if not ok then
      require("lib.logging"):error("Lock: the low-battery push hook raised: %s", tostring(err))
    end
  end
end

return Battery
