-- lib.thermostat schedule "entries": a weekly schedule the device keeps. What the editor is told, how its edits
-- are read, the drift guard, and an edit shown until the device agrees.

local T = require("testlib")

require("c4_shim")

local F = require("c4_fixtures")
local persist = require("lib.persist")

local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
local Types = require("lib.thermostat.types")
local Handlers = require("lib.thermostat.handlers")

local PROXY = 5001

local clock = F.virtualClock()

local sent = {}
C4.SendToProxy = function(_, id, cmd, params)
  sent[#sent + 1] = { id = id, cmd = cmd, params = params }
end
C4.GetDeviceVariable = function()
  return nil
end
C4.GetBoundConsumerDevices = function()
  return {}
end

local function told(name)
  local out = {}
  for _, s in ipairs(sent) do
    if s.id == PROXY and s.cmd == name then
      out[#out + 1] = s.params
    end
  end
  return out
end

local PROFILE = {
  api = Types.API,
  proxy = PROXY,
  setpoints = { "heat" },
  hvacModes = { "Off", "Heat" },
  hvacStates = { "Off", "Heat" },
  holdModes = { "Off", "Until Next", "Permanent" },
  schedule = "entries",
  scheduleDefault = { entries = 2, heat = 21, cool = 35 },
}

local DEVICE = {
  setpoints = "heat",
  ranges = { heat = { min = 5, max = 40 } },
  hvacModes = { "Off", "Heat" },
  holdModes = { "Off", "Until Next", "Permanent" },
}

--- Tenths of a kelvin.
local function dk(c)
  return tostring(math.floor((c + 273.15) * 10 + 0.5))
end

local function fresh(scale)
  persist:set("thermostat_scale", { letter = scale or "F", chosen = true })
  sent = {}
  local adapter = { sent = {} }
  function adapter:send(cmd)
    self.sent[#self.sent + 1] = cmd
  end
  function adapter:refresh() end
  local t = Fixture.new(adapter, PROFILE)
  t:start()
  t:declare(DEVICE)
  t:report({ kind = "push", temperature = 21, heat = 21, hvacMode = "Heat" })
  t:entries({
    { day = 1, index = 0, minutes = 360, enabled = true, heat = 21 },
    { day = 1, index = 1, minutes = 1320, enabled = true, heat = 18.5 },
  })
  return t, adapter
end

T.section("each entry is told in whole numbers of the display scale, with a cool placeholder for a heat-only device")
do
  fresh("F")
  local all = told("SCHEDULE_ENTRY_CHANGED")
  T.eq("two entries", #all, 2)
  T.eq("the first", all[1], {
    DayIndex = "1",
    EntryIndex = "0",
    TimeMinutes = "360",
    EnabledFlag = "true",
    HeatSetpoint = "70",
    CoolSetpoint = "95",
    Units = "F",
  })
  T.eq("18.5 C is 65 F", all[2].HeatSetpoint, "65")
  T.eq("HAS_SCHEDULE", told("DYNAMIC_CAPABILITIES_CHANGED")[1].HAS_SCHEDULE, "true")
end

T.section("the same schedule tells nothing; a scale change tells every entry again in it")
do
  local t = fresh("F")
  sent = {}
  t:entries({ { day = 1, index = 0, minutes = 360, enabled = true, heat = 21 } })
  T.eq("nothing", #told("SCHEDULE_ENTRY_CHANGED"), 0)
  ReceivedFromProxy(PROXY, "SET_SCALE", { SCALE = "C" })
  local all = told("SCHEDULE_ENTRY_CHANGED")
  T.eq("both again", #all, 2)
  T.eq("in C", { all[1].HeatSetpoint, all[1].CoolSetpoint, all[1].Units }, { "21", "35", "C" })
  T.eq("18.5 C rounds to 19", all[2].HeatSetpoint, "19")
end

T.section("an edit is read in tenths of a kelvin, sent as the entries that changed, and shown at once")
do
  local _, adapter = fresh("F")
  sent = {}
  ReceivedFromProxy(PROXY, "UPDATE_SCHEDULE_ENTRIES", {
    ENTRIES = '<ScheduleEntryUpdate DayOfWeek="1" EntryIndex="1" EntryTime="1380" IsEnabled="true" HeatSetpoint="'
      .. dk(17.78)
      .. '"/>',
  })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("an entries command", cmd.kind, "entries")
  T.eq("one entry", #cmd.entries, 1)
  T.eq("its time", cmd.entries[1].minutes, 1380)
  T.check("64 F in Celsius", math.abs(cmd.entries[1].heat - 17.78) <= 0.05, cmd.entries[1].heat)
  T.eq("shown", told("SCHEDULE_ENTRY_CHANGED")[1].HeatSetpoint, "64")
end

T.section("a setpoint the editor shows unchanged keeps its stored value")
do
  local _, adapter = fresh("C")
  ReceivedFromProxy(PROXY, "UPDATE_SCHEDULE_ENTRIES", {
    ENTRIES = '<ScheduleEntryUpdate DayOfWeek="1" EntryIndex="1" EntryTime="1400" IsEnabled="true" HeatSetpoint="'
      .. dk(19)
      .. '"/>',
  })
  T.eq("18.5 kept, though 19 was sent", adapter.sent[#adapter.sent].entries[1].heat, 18.5)
end

T.section("an edit stays shown against a stale schedule until its time, and the device's comes back after")
do
  local t, adapter = fresh("F")
  ReceivedFromProxy(PROXY, "UPDATE_SCHEDULE_ENTRIES", {
    ENTRIES = '<ScheduleEntryUpdate DayOfWeek="1" EntryIndex="0" EntryTime="420" IsEnabled="true" HeatSetpoint="'
      .. dk(21)
      .. '"/>',
  })
  T.eq("sent", adapter.sent[#adapter.sent].entries[1].minutes, 420)
  sent = {}
  t:entries({ { day = 1, index = 0, minutes = 360, enabled = true, heat = 21 } })
  T.eq("the stale entry is not told", #told("SCHEDULE_ENTRY_CHANGED"), 0)
  clock.run(5000)
  T.eq("the device's again", told("SCHEDULE_ENTRY_CHANGED")[1].TimeMinutes, "360")
end

T.section("the editor's forms: several elements, a lone one, flat params; a malformed edit is skipped")
do
  local two = Handlers.entries({
    ENTRIES = '<ScheduleEntryUpdate DayOfWeek="0" EntryIndex="0" EntryTime="60" IsEnabled="false" HeatSetpoint="2950"/>'
      .. '<ScheduleEntryUpdate DayOfWeek="6" EntryIndex="1" EntryTime="90" IsEnabled="true" HeatSetpoint="2960"/>',
  })
  T.eq("two", #two, 2)
  T.eq("disabled", two[1].enabled, false)
  T.check("2950 dK is 21.85 C", math.abs(two[1].heat - 21.85) < 1e-9, two[1].heat)
  local flat = Handlers.entries({ DAY_INDEX = "3", ENTRY_INDEX = "2", ENTRY_TIME = "600", ENABLED = "true" })
  T.eq("flat", { flat[1].day, flat[1].index, flat[1].minutes, flat[1].enabled }, { 3, 2, 600, true })
  T.eq("no setpoint", flat[1].heat, nil)
  T.eq("a day past Saturday", #Handlers.entries({ DAY_INDEX = "7", ENTRY_INDEX = "0" }), 0)
end

T.section("a bad entry from the device is dropped alone")
do
  local t = fresh("F")
  sent = {}
  t:entries({
    { day = 2, index = 0, minutes = 2000, enabled = true, heat = 20 },
    { day = 2, index = 1, minutes = 480, enabled = true, heat = 20 },
  })
  local all = told("SCHEDULE_ENTRY_CHANGED")
  T.eq("only the good one", #all, 1)
  T.eq("it", all[1].EntryIndex, "1")
end

T.section("the cool placeholder the editor sends back is no setpoint; an untouched entry is no change")
do
  local t, adapter = fresh("F")
  local n = #adapter.sent
  ReceivedFromProxy(PROXY, "UPDATE_SCHEDULE_ENTRIES", {
    ENTRIES = '<ScheduleEntryUpdate DayOfWeek="1" EntryIndex="0" EntryTime="360" IsEnabled="true" HeatSetpoint="'
      .. dk(21)
      .. '" CoolSetpoint="'
      .. dk(35)
      .. '"/>',
  })
  T.eq("an untouched entry sends nothing", #adapter.sent, n)
  ReceivedFromProxy(PROXY, "UPDATE_SCHEDULE_ENTRIES", {
    ENTRIES = '<ScheduleEntryUpdate DayOfWeek="1" EntryIndex="1" EntryTime="1380" IsEnabled="true" HeatSetpoint="'
      .. dk(18.5)
      .. '" CoolSetpoint="'
      .. dk(35)
      .. '"/>',
  })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("the edit carries no cool", cmd.entries[1].cool, nil)
  t:entries({ { day = 1, index = 1, minutes = 1380, enabled = true, heat = 18.5 } })
  T.eq("the device's report confirms it", t.schedule.pending[1001], nil)
end

T.section("on a dual device, the placeholder echoed for an entry with no cool is unset")
do
  persist:set("thermostat_scale", { letter = "F", chosen = true })
  local adapter = { sent = {} }
  function adapter:send(cmd)
    self.sent[#self.sent + 1] = cmd
  end
  function adapter:refresh() end
  local t = Fixture.new(adapter, {
    api = Types.API,
    proxy = PROXY,
    setpoints = { "dual" },
    hvacModes = { "Off", "Heat", "Cool", "Auto" },
    hvacStates = { "Off", "Heat", "Cool" },
    schedule = "entries",
    scheduleDefault = { entries = 1, heat = 21, cool = 24 },
  })
  t:start()
  t:declare({
    setpoints = "dual",
    ranges = { heat = { min = 5, max = 30 }, cool = { min = 16, max = 35 } },
    hvacModes = { "Off", "Heat", "Cool", "Auto" },
  })
  t:report({ kind = "push", temperature = 21, heat = 21, cool = 24, hvacMode = "Heat" })
  t:entries({ { day = 1, index = 0, minutes = 360, enabled = true, heat = 21 } })
  local n = #adapter.sent
  ReceivedFromProxy(PROXY, "UPDATE_SCHEDULE_ENTRIES", {
    ENTRIES = '<ScheduleEntryUpdate DayOfWeek="1" EntryIndex="0" EntryTime="360" IsEnabled="true" HeatSetpoint="'
      .. dk(21)
      .. '" CoolSetpoint="'
      .. dk(35)
      .. '"/>',
  })
  T.eq("the untouched echo sends nothing", #adapter.sent, n)
  ReceivedFromProxy(PROXY, "UPDATE_SCHEDULE_ENTRIES", {
    ENTRIES = '<ScheduleEntryUpdate DayOfWeek="1" EntryIndex="0" EntryTime="420" IsEnabled="true" HeatSetpoint="'
      .. dk(21)
      .. '" CoolSetpoint="'
      .. dk(35)
      .. '"/>',
  })
  T.eq("a time edit carries no cool", adapter.sent[#adapter.sent].entries[1].cool, nil)
end

T.section("on a cool-only device, the editor's HeatSetpoint is the cool setpoint")
do
  persist:set("thermostat_scale", { letter = "C", chosen = true })
  local adapter = { sent = {} }
  function adapter:send(cmd)
    self.sent[#self.sent + 1] = cmd
  end
  function adapter:refresh() end
  local t = Fixture.new(adapter, {
    api = Types.API,
    proxy = PROXY,
    setpoints = { "cool" },
    hvacModes = { "Off", "Cool" },
    hvacStates = { "Off", "Cool" },
    schedule = "entries",
    scheduleDefault = { entries = 1, heat = 21, cool = 24 },
  })
  t:start()
  t:declare({ setpoints = "cool", ranges = { cool = { min = 16, max = 32 } }, hvacModes = { "Off", "Cool" } })
  t:report({ kind = "push", temperature = 25, cool = 24, hvacMode = "Cool" })
  t:entries({ { day = 2, index = 0, minutes = 600, enabled = true, cool = 24 } })
  ReceivedFromProxy(PROXY, "UPDATE_SCHEDULE_ENTRIES", {
    ENTRIES = '<ScheduleEntryUpdate DayOfWeek="2" EntryIndex="0" EntryTime="600" IsEnabled="true" HeatSetpoint="'
      .. dk(26)
      .. '" CoolSetpoint="'
      .. dk(24)
      .. '"/>',
  })
  local e = adapter.sent[#adapter.sent].entries[1]
  T.eq("the cool setpoint moves, and no heat is sent", { e.heat, math.floor(e.cool + 0.5) }, { nil, 26 })
end

T.section("an entry from the device with no setpoint is dropped with an error")
do
  local t = fresh("F")
  sent = {}
  t:entries({ { day = 3, index = 0, minutes = 480, enabled = true } })
  T.eq("not told", #told("SCHEDULE_ENTRY_CHANGED"), 0)
end

T.section("an edit while not connected is refused")
do
  local t, adapter = fresh("F")
  t:lost()
  local n = #adapter.sent
  ReceivedFromProxy(
    PROXY,
    "UPDATE_SCHEDULE_ENTRY_ENABLED_FLAG",
    { DAY_INDEX = "1", ENTRY_INDEX = "0", ENABLED = "false" }
  )
  T.eq("nothing sent", #adapter.sent, n)
end

clock.restore()
T.finish()
