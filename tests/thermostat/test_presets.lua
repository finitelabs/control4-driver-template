-- lib.thermostat presets, the proxy's schedule and library holds: SET_PRESETS, SET_PRESET, SET_EVENTS,
-- SET_EVENT, SET_MODE_HOLD, the boundary poll, renames and edits, and what each persists.

local T = require("testlib")

require("c4_shim")

local F = require("c4_fixtures")
local persist = require("lib.persist")

local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
local Types = require("lib.thermostat.types")

local PROXY = 5001

local clock = F.virtualClock()

-- os.date and os.time read a clock of the test's, so a boundary falls when the test says.
local realDate = os.date
local now = os.time({ year = 2026, month = 12, day = 2, hour = 7, min = 0, sec = 30 }) -- a Wednesday
os.date = function(fmt, t)
  return realDate(fmt, t or now)
end
local realTime = os.time
os.time = function(t)
  return t and realTime(t) or now
end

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

local function last(name)
  local all = told(name)
  return all[#all]
end

local PROFILE = {
  api = Types.API,
  proxy = PROXY,
  setpoints = { "dual" },
  hvacModes = { "Off", "Heat", "Cool", "Auto" },
  hvacStates = { "Off", "Heat", "Cool" },
  fanModes = { "Auto", "On" },
  presets = true,
  schedule = "presets",
  holds = "library",
}

local DEVICE = {
  setpoints = "dual",
  ranges = { heat = { min = 5, max = 30 }, cool = { min = 10, max = 35 } },
  hvacModes = { "Off", "Heat", "Cool", "Auto" },
  fanModes = { "Auto", "On" },
  presetFields = { { id = "swing", label = "Swing", items = { "Off", "Both" } } },
}

--- A preset's XML entry.
local function preset(name, fields, previous)
  local parts = {}
  for id, v in pairs(fields) do
    parts[#parts + 1] = string.format('<field id="%s" value="%s"/>', id, v)
  end
  local inner = "<fields>" .. table.concat(parts) .. "</fields>"
  inner = inner:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;")
  return string.format(
    '<preset name="%s"%s preset_fields="%s"/>',
    name,
    previous and (' previous_name="' .. previous .. '"') or "",
    inner
  )
end

local HOME = { hvac_mode = "Heat", heat_setpoint_c = "20", cool_setpoint_c = "25" }
local AWAY = { hvac_mode = "Heat", heat_setpoint_f = "62", cool_setpoint_c = "28", swing = "Both" }
local ECO = { hvac_mode = "Cool", cool_setpoint_c = "27" }

local function presets(list)
  return { XML = "<presets>" .. table.concat(list) .. "</presets>" }
end

local function events(list)
  local parts = {}
  for _, e in ipairs(list) do
    parts[#parts + 1] = string.format('<event preset="%s" weekday="%d" hour="%d" minute="%d"/>', e[1], e[2], e[3], e[4])
  end
  return { XML = "<events>" .. table.concat(parts) .. "</events>" }
end

--- A thermostat online at Home's state, Heat 20/25, with Home, Away and Eco stored.
local function fresh(opts)
  opts = opts or {}
  for _, key in ipairs({ "thermostat_scale", "Presets", "Schedule", "ScheduledPreset", "Hold" }) do
    persist:delete(key)
  end
  for key, v in pairs(opts.persisted or {}) do
    persist:set(key, v)
  end
  persist:set("thermostat_scale", { letter = "C", chosen = true })
  sent = {}
  local adapter = { sent = {} }
  function adapter:send(cmd)
    self.sent[#self.sent + 1] = cmd
  end
  function adapter:refresh() end
  local t = Fixture.new(adapter, PROFILE)
  t:start()
  t:declare(DEVICE)
  if not opts.offline then
    t:report({ kind = "push", temperature = 21, heat = 20, cool = 25, hvacMode = "Heat", fanMode = "Auto" })
  end
  if not opts.noPresets then
    ReceivedFromProxy(PROXY, "SET_PRESETS", presets({ preset("Home", HOME), preset("Away", AWAY), preset("Eco", ECO) }))
  end
  return t, adapter
end

--- Settle the newest command as the device's answer.
local function settle(t, adapter)
  local cmd = adapter.sent[#adapter.sent]
  t:report({
    kind = "final",
    heat = cmd.heat,
    cool = cmd.cool,
    hvacMode = cmd.hvacMode,
    fanMode = cmd.fanMode,
    fields = cmd.fields,
  })
end

T.section("the preset fields: each setpoint in both scales on its bounds and resolution, the lists, the device's own")
do
  fresh({ noPresets = true })
  local xml = last("PRESET_FIELDS_CHANGED").XML
  for _, want in ipairs({
    '<field id="heat_setpoint_f" type="number" label="Heat Setpoint" min="41" max="86" res="1"/>',
    '<field id="heat_setpoint_c" type="number" label="Heat Setpoint" min="5" max="30" res="0.5"/>',
    '<field id="cool_setpoint_c" type="number" label="Cool Setpoint" min="10" max="35" res="0.5"/>',
    '<field id="hvac_mode" type="list" label="HVAC Mode"><list><item text="Off" value="Off"/>',
    '<field id="swing" type="list" label="Swing"><list><item text="Off" value="Off"/><item text="Both" value="Both"/>',
  }) do
    T.check(want, xml:find(want, 1, true) ~= nil, xml)
  end
  T.eq("no single setpoint on a dual device", xml:find("single_setpoint", 1, true), nil)
  T.eq("CAN_PRESET", last("DYNAMIC_CAPABILITIES_CHANGED").CAN_PRESET, "true")
  T.eq("no schedule yet: only Off", last("ALLOWED_HOLD_MODES_CHANGED"), { MODES = "Off" })
end

T.section("SET_PRESETS stores the list as sent, and the preset the state matches is told")
do
  fresh()
  T.eq("stored verbatim", persist:get("Presets").Home, HOME)
  T.eq("matched", last("PRESET_CHANGED"), { NAME = "Home" })
end

T.section("loaded with presets stored, the preset is told blank and then by name, once a load")
do
  fresh()
  local kept = persist:get("Presets")
  local t = fresh({ persisted = { Presets = kept }, noPresets = true })
  local names = {}
  for _, p in ipairs(told("PRESET_CHANGED")) do
    names[#names + 1] = p.NAME
  end
  T.eq("so a driver update's blank variable is filled", names, { "Home", "", "Home" })
  t:report({ kind = "push", temperature = 22 })
  T.eq("not again at the next report", #told("PRESET_CHANGED"), 3)
end

T.section("SET_PRESET applies one command, Fahrenheit-only fields read and the device's own field carried")
do
  local t, adapter = fresh()
  ReceivedFromProxy(PROXY, "SET_PRESET", { NAME = "Away" })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("one state command", { cmd.kind, cmd.preset }, { "state", "Away" })
  T.eq("62 F on the device's step", cmd.heat, 16.5)
  T.eq("cool", cmd.cool, 28)
  T.eq("the driver's field", cmd.fields, { swing = "Both" })
  T.eq("not matched until the device shows swing", last("PRESET_CHANGED"), { NAME = "None" })
  settle(t, adapter)
  T.eq("matched", last("PRESET_CHANGED"), { NAME = "Away" })
  T.eq("no schedule: no hold", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
end

T.section("SET_EVENTS offers holds; SET_EVENT applies the scheduled preset and persists it")
do
  local t, adapter = fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Eco", 3, 7, 0 }, { "Home", 3, 18, 0 } }))
  T.eq("holds offered", last("ALLOWED_HOLD_MODES_CHANGED"), { MODES = "Off,Until Next,Permanent" })
  T.eq("persisted", #persist:get("Schedule"), 2)
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Eco" })
  local cmd = adapter.sent[#adapter.sent]
  T.eq("Eco applied", { cmd.preset, cmd.hvacMode, cmd.cool }, { "Eco", "Cool", 27 })
  T.eq("persisted", persist:get("ScheduledPreset"), { preset = "Eco" })
  T.eq("no hold", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
  settle(t, adapter)
  T.eq("matched", last("PRESET_CHANGED"), { NAME = "Eco" })
  local n = #adapter.sent
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Eco" })
  T.eq("a repeat is ignored", #adapter.sent, n)
end

T.section("leaving the scheduled preset raises Until Next; returning releases it")
do
  local t, adapter = fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "22" })
  T.eq("raised", last("HOLD_MODE_CHANGED"), { MODE = "Until Next" })
  T.eq("not a user hold", persist:get("Hold").user, false)
  settle(t, adapter)
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "20" })
  T.eq("released", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
end

T.section("a preset chosen by hand holds until the next event, and is persisted as the user's")
do
  fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  ReceivedFromProxy(PROXY, "SET_PRESET", { NAME = "Eco" })
  T.eq("Until Next", last("HOLD_MODE_CHANGED"), { MODE = "Until Next" })
  T.eq("persisted", persist:get("Hold"), { mode = "Until Next", user = true, preset = "Eco" })
  T.eq("Eco shown", last("PRESET_CHANGED"), { NAME = "Eco" })
end

T.section("a Permanent hold defers the schedule; releasing it applies the scheduled preset")
do
  local _, adapter = fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 }, { "Eco", 3, 9, 0 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Permanent" })
  T.eq("Permanent", last("HOLD_MODE_CHANGED"), { MODE = "Permanent" })
  local n = #adapter.sent
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Eco" })
  T.eq("deferred", #adapter.sent, n)
  T.eq("remembered", persist:get("ScheduledPreset"), { preset = "Eco" })
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Off" })
  T.eq("Eco applied", adapter.sent[#adapter.sent].preset, "Eco")
  T.eq("Off", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
end

T.section("Until Next chosen over a deferred event holds; the event due is not applied")
do
  local t, adapter = fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 }, { "Eco", 3, 9, 0 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Permanent" })
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Eco" })
  local n = #adapter.sent
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Until Next" })
  T.eq("Until Next", last("HOLD_MODE_CHANGED"), { MODE = "Until Next" })
  T.eq("persisted", persist:get("Hold").mode, "Until Next")
  T.eq("Eco not applied", #adapter.sent, n)
  T.eq("Eco still scheduled", persist:get("ScheduledPreset"), { preset = "Eco" })
  t:lost()
  t:report({ kind = "push", temperature = 21, heat = 20, cool = 25, hvacMode = "Heat", fanMode = "Auto" })
  T.eq("a reconnect does not release it", last("HOLD_MODE_CHANGED"), { MODE = "Until Next" })
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  T.eq("the next event releases it", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
end

T.section("a hold with no schedule but Permanent is refused, and Off told back")
do
  local _, adapter = fresh()
  local n = #adapter.sent
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Until Next" })
  T.eq("nothing sent", #adapter.sent, n)
  T.eq("told back", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Next Event" })
  T.eq("by any name", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
end

T.section("the poll applies a boundary that selects the preset already in force")
do
  local t, adapter = fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 }, { "Home", 3, 7, 2 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "22" })
  settle(t, adapter)
  T.eq("diverged", last("HOLD_MODE_CHANGED"), { MODE = "Until Next" })
  local n = #adapter.sent
  now = now + 60
  clock.run(60000)
  T.eq("no boundary at 7:01", #adapter.sent, n)
  now = now + 60
  clock.run(30000) -- to the look itself, before the device has answered
  T.eq("7:02 applies Home", adapter.sent[#adapter.sent].preset, "Home")
  T.eq("released", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
  settle(t, adapter)
  now = now + 30
  clock.run(60000)
  T.eq("once per minute", #adapter.sent, n + 1)
end

T.section("a look that comes late still applies the minutes it missed, but not those a clock change skipped")
do
  --- Diverged from Home at 7:00:30, with Home again at the time given; the next look comes after `seconds`.
  local function applied(hour, minute, seconds)
    now = os.time({ year = 2026, month = 12, day = 2, hour = 7, min = 0, sec = 30 })
    local t, adapter = fresh()
    ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 }, { "Home", 3, hour, minute } }))
    ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
    ReceivedFromProxy(PROXY, "SET_SETPOINT_HEAT", { CELSIUS = "22" })
    settle(t, adapter)
    local n = #adapter.sent
    now = now + seconds
    clock.run(30000)
    return #adapter.sent > n
  end
  T.eq("7:02, looked for at 7:03", applied(7, 2, 150), true)
  T.eq("7:02, with the clock set on to 8:00", applied(7, 2, 3570), false)
  T.eq("8:00, with the clock set on to it", applied(8, 0, 3570), true)
  T.eq("6:30, with the clock set back to it", applied(6, 30, -1830), true)
  T.eq("6:10, with the clock set back to 6:30", applied(6, 10, -1830), false)
end

T.section("a device that doesn't run the schedule applies no scheduled preset and holds nothing over it")
do
  local t, adapter = fresh()
  local device = {}
  for k, v in pairs(DEVICE) do
    device[k] = v
  end
  device.schedule = false
  t:declare(device)
  local n = #adapter.sent
  local at = os.date("*t", now + 60)
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Eco", at.wday - 1, at.hour, at.min } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Eco" })
  T.eq("a schedule event applies nothing", #adapter.sent, n)
  T.eq("only Off is offered", last("ALLOWED_HOLD_MODES_CHANGED"), { MODES = "Off" })
  T.eq("and no hold is raised", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
  now = now + 60
  clock.run(60000)
  T.eq("nor does a boundary", #adapter.sent, n)
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Off" })
  T.eq("nor does releasing the hold", #adapter.sent, n)
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Until Next" })
  T.eq("Until Next is refused", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
  ReceivedFromProxy(PROXY, "SET_PRESET", { NAME = "Away" })
  T.eq("a preset chosen by hand applies", adapter.sent[#adapter.sent].preset, "Away")
  T.eq("and holds nothing", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
  ReceivedFromProxy(PROXY, "SET_PRESET", { NAME = "" })
  T.eq("returning to the schedule applies nothing", #adapter.sent, n + 1)
  ReceivedFromProxy(PROXY, "SET_PRESETS", presets({ preset("Home", HOME), preset("Away", AWAY), preset("Eco", HOME) }))
  T.eq("nor does an edit to the scheduled preset", #adapter.sent, n + 1)
end

T.section("a hold set while the device ran the schedule is released when it stops running it")
do
  local t, adapter = fresh()
  t:declare(DEVICE)
  local at = os.date("*t", now + 60)
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Eco", at.wday - 1, at.hour, at.min } }))
  ReceivedFromProxy(PROXY, "SET_PRESET", { NAME = "Away" })
  T.eq("a preset chosen by hand holds Until Next", last("HOLD_MODE_CHANGED"), { MODE = "Until Next" })
  local device = {}
  for k, v in pairs(DEVICE) do
    device[k] = v
  end
  device.schedule = false
  local n = #adapter.sent
  t:declare(device)
  T.eq("turning the schedule off releases it", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
  T.eq("to the one mode offered", last("ALLOWED_HOLD_MODES_CHANGED"), { MODES = "Off" })
  T.eq("and applies nothing", #adapter.sent, n)
  ReceivedFromProxy(PROXY, "SET_PRESETS", presets({ preset("Home", HOME), preset("Away", HOME), preset("Eco", HOME) }))
  T.eq("the preset chosen by hand stays in force: an edit to it re-applies it", #adapter.sent, n + 1)
  T.eq("as Away", adapter.sent[#adapter.sent].preset, "Away")
end

T.section(
  "a rename keeps the scheduled preset, the hold and the schedule; an edit to the preset in force re-applies it"
)
do
  local _, adapter = fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  ReceivedFromProxy(
    PROXY,
    "SET_PRESETS",
    presets({ preset("House", HOME, "Home"), preset("Away", AWAY), preset("Eco", ECO) })
  )
  T.eq("scheduled", persist:get("ScheduledPreset"), { preset = "House" })
  T.eq("schedule", persist:get("Schedule")[1].preset, "House")
  local n = #adapter.sent
  local edited = { hvac_mode = "Heat", heat_setpoint_c = "19", cool_setpoint_c = "25" }
  ReceivedFromProxy(
    PROXY,
    "SET_PRESETS",
    presets({ preset("House", edited), preset("Away", AWAY), preset("Eco", ECO) })
  )
  T.eq("re-applied", { #adapter.sent, adapter.sent[#adapter.sent].heat }, { n + 1, 19 })
  ReceivedFromProxy(
    PROXY,
    "SET_PRESETS",
    presets({ preset("House", edited), preset("Away", AWAY), preset("Eco", ECO) })
  )
  T.eq("a resend applies nothing", #adapter.sent, n + 1)
end

T.section("a deleted preset is no longer held or scheduled")
do
  fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  ReceivedFromProxy(PROXY, "SET_PRESET", { NAME = "Eco" })
  ReceivedFromProxy(PROXY, "SET_PRESETS", presets({ preset("Home", HOME), preset("Away", AWAY) }))
  T.eq("the hold released", persist:get("Hold").preset, nil)
end

T.section("an empty SET_EVENTS clears only a schedule that had events, and keeps a Permanent hold")
do
  fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", { XML = "<events/>" })
  T.eq("nothing scheduled to clear", persist:get("ScheduledPreset"), nil)
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  ReceivedFromProxy(PROXY, "SET_MODE_HOLD", { MODE = "Permanent" })
  ReceivedFromProxy(PROXY, "SET_EVENTS", { XML = "<events/>" })
  T.eq("scheduled cleared", persist:get("ScheduledPreset"), {})
  T.eq("Permanent kept", last("HOLD_MODE_CHANGED"), { MODE = "Permanent" })
  T.eq("only Off is offered", last("ALLOWED_HOLD_MODES_CHANGED"), { MODES = "Off" })
end

T.section("SET_EVENT while not connected is applied at the first report")
do
  local t, adapter = fresh({ offline = true })
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Eco", 3, 7, 0 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Eco" })
  T.eq("nothing sent offline", #adapter.sent, 0)
  t:report({ kind = "push", temperature = 21, heat = 20, cool = 25, hvacMode = "Heat", fanMode = "Auto" })
  T.eq("applied", adapter.sent[#adapter.sent].preset, "Eco")
end

T.section("a user's hold comes back from persist")
do
  fresh({
    persisted = {
      Schedule = { { preset = "Home", weekday = 3, hour = 7, minute = 0 } },
      ScheduledPreset = { preset = "Home" },
      Hold = { mode = "Permanent", user = true, preset = "Away" },
    },
  })
  T.eq("Permanent", last("HOLD_MODE_CHANGED"), { MODE = "Permanent" })
  T.eq("offered", last("ALLOWED_HOLD_MODES_CHANGED"), { MODES = "Off,Until Next,Permanent" })
end

T.section("SET_PRESET with no name returns to the schedule")
do
  local _, adapter = fresh()
  ReceivedFromProxy(PROXY, "SET_EVENTS", events({ { "Home", 3, 7, 0 } }))
  ReceivedFromProxy(PROXY, "SET_EVENT", { PRESET = "Home" })
  ReceivedFromProxy(PROXY, "SET_PRESET", { NAME = "Eco" })
  ReceivedFromProxy(PROXY, "SET_PRESET", { NAME = "" })
  T.eq("Home applied", adapter.sent[#adapter.sent].preset, "Home")
  T.eq("Off", last("HOLD_MODE_CHANGED"), { MODE = "Off" })
end

T.section("a humidity setpoint's preset field is on the device's humidity step")
do
  local Caps = require("lib.thermostat.caps")
  local Presets = require("lib.thermostat.presets")
  local whole = {}
  for k, v in pairs(PROFILE) do
    whole[k] = v
  end
  whole.humidity = true
  local p = assert(Caps.profile(whole))
  local function field(step)
    local d = Caps.device({
      setpoints = "dual",
      hvacModes = DEVICE.hvacModes,
      humidity = { setpoints = "humidify", step = step },
      humidityRanges = { humidify = { min = 20, max = 80 } },
    }, p)
    return Presets.fieldsXml(d):match('<field id="humidify_setpoint"[^>]*/>')
  end
  T.eq(
    "a step of 5",
    field(5),
    '<field id="humidify_setpoint" type="number" label="Humidify Setpoint" min="20" max="80" res="5"/>'
  )
  T.eq(
    "the default, 1",
    field(nil),
    '<field id="humidify_setpoint" type="number" label="Humidify Setpoint" min="20" max="80" res="1"/>'
  )
end

os.date = realDate
clock.restore()
T.finish()
