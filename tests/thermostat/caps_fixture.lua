-- A thermostat from a whole proxy surface: the profile fields go to Thermostat.new, and the rest is answered as
-- driver.xml's capabilities, as the driver.xml that surface needs would declare them.

require("c4_shim")

local Caps = require("lib.thermostat.caps")
local Thermostat = require("lib.thermostat")
local Types = require("lib.thermostat.types")

local Fixture = {}

--- What a driver gives Thermostat.new.
local GIVEN = {
  proxy = true,
  outputs = true,
  remoteSensor = true,
  holds = true,
  customFanModes = true,
  customHumidityModes = true,
  misreportHumidityAsTemperature = true,
}

--- @param c number
--- @return string
local function tenths(c)
  return tostring(math.floor(c * 10 + 0.5))
end

--- schedule_default's inner XML for a checked surface's scheduleDefault.
--- @param d ThermostatScheduleDefault
--- @return string
local function scheduleDefault(d)
  local attrs =
    string.format('Entries="%d" DefaultHeat="%s" DefaultCool="%s"', d.entries, tenths(d.heat), tenths(d.cool))
  local lines = { "<schedule_day_info " .. attrs .. ">" }
  for i = 1, d.entries do
    lines[#lines + 1] = string.format(
      '<schedule_entry Name="%s" Time="%d" Enabled="True" Heat="%s" Cool="%s" />',
      d.names[i]:gsub("&", "&amp;"):gsub('"', "&quot;"):gsub("<", "&lt;"),
      d.minutes[i],
      tenths(d.heat),
      tenths(d.cool)
    )
  end
  lines[#lines + 1] = "</schedule_day_info>"
  return table.concat(lines)
end

--- The capabilities driver.xml declares for a whole surface, by name.
--- @param whole table A whole surface, as Caps.profile takes it.
--- @return table<string, string>
function Fixture.capabilities(whole)
  local checked, errors = Caps.profile(whole)
  assert(checked, table.concat(errors, "; "))
  local caps = {}
  for _, row in ipairs(Caps.expected(checked)) do
    caps[row.key] = row.value
  end
  if checked.schedule == "entries" then
    caps.schedule_default = scheduleDefault(checked.scheduleDefault)
  end
  return caps
end

--- What a driver gives Thermostat.new for a whole surface.
--- @param whole table
--- @return ThermostatProfile
function Fixture.given(whole)
  local given = { api = Types.API }
  for k, v in pairs(whole) do
    if GIVEN[k] then
      given[k] = v
    end
  end
  if type(whole.extras) == "table" then
    given.extras = whole.extras
  end
  if whole.setpoints and #whole.setpoints > 1 then
    given.setpoints = {}
    for i = 2, #whole.setpoints do
      given.setpoints[#given.setpoints + 1] = whole.setpoints[i]
    end
  end
  return given
end

--- Answer driver.xml's capabilities for a whole surface, and make a thermostat on it, loaded.
--- @param adapter ThermostatAdapter
--- @param whole table
--- @return Thermostat
function Fixture.new(adapter, whole)
  ShimSetCapabilities(Fixture.capabilities(whole))
  local t = Thermostat.new(adapter, Fixture.given(whole))
  t:_load()
  return t
end

return Fixture
