-- A preset schedule over a simulated week: the proxy's part played here, every timer late by a little, the
-- user changing the setpoint between events, and a driver restart each day. SET_EVENT comes from the proxy
-- only where an event changes the preset, so a repeated one is the library's to notice.

local T = require("testlib")

require("c4_shim")

local F = require("c4_fixtures")
local persist = require("lib.persist")

local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
local Types = require("lib.thermostat.types")

local PROXY = 5001
local MINUTE, HOUR = 60, 3600

local clock = F.virtualClock({ start = 1000000 })
local onTime = C4.SetTimer
function C4:SetTimer(ms, ...)
  return onTime(self, math.floor(ms * 1.004) + 35, ...)
end

-- The wall clock follows the virtual one, from a Sunday's midnight.
local realDate = os.date
local START = os.time({ year = 2026, month = 12, day = 6, hour = 0, min = 0, sec = 0 })
local function wall()
  return START + math.floor((clock.now() - 1000000) / 1000)
end
os.time = (function(realTime)
  return function(t)
    return t and realTime(t) or wall()
  end
end)(os.time)
os.date = function(fmt, t)
  return realDate(fmt, t or wall())
end

local shown = {}
C4.SendToProxy = function(_, id, cmd, params)
  if id == PROXY then
    shown[cmd] = params
  end
end
C4.GetDeviceVariable = function()
  return nil
end
C4.GetBoundConsumerDevices = function()
  return {}
end

local PRESETS = { Home = 20, Away = 16, Night = 17 }
local WEEKDAY = { { "Home", 6, 30 }, { "Away", 8, 0 }, { "Home", 17, 5 }, { "Night", 22, 15 } }
-- Home again at noon and in the evening, which the proxy says nothing of.
local WEEKEND = { { "Home", 8, 0 }, { "Home", 12, 0 }, { "Home", 18, 47 }, { "Night", 23, 59 } }

local function presetsXml()
  local parts = {}
  for name, heat in pairs(PRESETS) do
    local fields = '<fields><field id="hvac_mode" value="Heat"/><field id="heat_setpoint_c" value="'
      .. heat
      .. '"/></fields>'
    fields = fields:gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;")
    parts[#parts + 1] = string.format('<preset name="%s" preset_fields="%s"/>', name, fields)
  end
  return "<presets>" .. table.concat(parts) .. "</presets>"
end

local events, eventParts = {}, {}
for day = 0, 6 do
  for _, e in ipairs((day == 0 or day == 6) and WEEKEND or WEEKDAY) do
    events[#events + 1] = { preset = e[1], at = day * 24 * HOUR + e[2] * HOUR + e[3] * MINUTE }
    eventParts[#eventParts + 1] =
      string.format('<event preset="%s" weekday="%d" hour="%d" minute="%d"/>', e[1], day, e[2], e[3])
  end
end
table.sort(events, function(a, b)
  return a.at < b.at
end)

local PROFILE = {
  api = Types.API,
  proxy = PROXY,
  setpoints = { "heat" },
  hvacModes = { "Off", "Heat" },
  hvacStates = { "Off", "Heat" },
  presets = true,
  schedule = "presets",
  holds = "library",
}
local DEVICE = { setpoints = "heat", ranges = { heat = { min = 5, max = 30 } }, hvacModes = { "Off", "Heat" } }

local state = { heat = 20, hvacMode = "Heat" }
local thermostat

--- A driver load: what is persisted stays, and the device tells its state again.
local function load()
  CancelTimer("Thermostat.boundary")
  local adapter = {}
  function adapter:refresh() end
  function adapter:send(cmd)
    state.heat, state.hvacMode = cmd.heat or state.heat, cmd.hvacMode or state.hvacMode
    clock.at(400, function()
      thermostat:report({ kind = "push", temperature = 19, heat = state.heat, hvacMode = state.hvacMode })
    end)
  end
  thermostat = Fixture.new(adapter, PROFILE)
  thermostat:start()
  thermostat:declare(DEVICE)
  thermostat:report({ kind = "push", temperature = 19, heat = state.heat, hvacMode = state.hvacMode })
end

local function runTo(second)
  local ms = second * 1000 - (clock.now() - 1000000)
  if ms > 0 then
    clock.run(ms)
  end
end

for _, key in ipairs({ "Presets", "Schedule", "ScheduledPreset", "Hold" }) do
  persist:delete(key)
end
persist:set("thermostat_scale", { letter = "C", chosen = true })
load()
ReceivedFromProxy(PROXY, "SET_PRESETS", { XML = presetsXml() })
ReceivedFromProxy(PROXY, "SET_EVENTS", { XML = "<events>" .. table.concat(eventParts) .. "</events>" })
ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Night" })

T.section("every event of the week, repeated or not, is in force within seconds")
local inForce, missed, undone, held, repeats = "Night", {}, {}, {}, 0
for i, e in ipairs(events) do
  local name = string.format("%s %s", realDate("%a %H:%M", START + e.at), e.preset)
  -- The user changes it some time before, which holds until the event.
  runTo(e.at - 40 * MINUTE)
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "23" })
  runTo(e.at - 30 * MINUTE)
  if state.heat ~= 23 or shown.HOLD_MODE_CHANGED.MODE ~= "Until Next" then
    held[#held + 1] = name
  end
  if i % 4 == 0 then
    load()
  end
  runTo(e.at)
  if e.preset ~= inForce then
    ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = e.preset })
    inForce = e.preset
  else
    repeats = repeats + 1
  end
  runTo(e.at + 5)
  if state.heat ~= PRESETS[e.preset] or shown.HOLD_MODE_CHANGED.MODE ~= "Off" then
    missed[#missed + 1] = name
  end
  -- And again just after, which nothing undoes.
  runTo(e.at + 10)
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "24" })
  runTo(e.at + 3 * MINUTE)
  if state.heat ~= 24 then
    undone[#undone + 1] = name
  end
end
T.eq("events that repeated the preset in force", repeats, 4)
T.eq("missed or late", missed, {})
T.eq("a change made just after, undone", undone, {})
T.eq("a change made before, not held until the event", held, {})
T.eq("no timer failed", clock.errors, {})

T.finish()
