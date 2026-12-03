-- lib.thermostat.caps: the profile's and the device's checks and defaults, held to what
-- lib.thermostat.types states, the static block the build writes, and the dynamic set the proxy is told.

local T = require("testlib")

local Caps = require("lib.thermostat.caps")

local function hasError(errors, fragment)
  for _, e in ipairs(errors) do
    if e:find(fragment, 1, true) then
      return true
    end
  end
  return false
end

local BASE = { api = 1, setpoints = { "heat" }, hvacModes = { "Off", "Heat" }, hvacStates = { "Off", "Heat" } }

local function profileOf(fields)
  local p = {}
  for k, v in pairs(BASE) do
    p[k] = v
  end
  for k, v in pairs(fields or {}) do
    p[k] = v
  end
  local checked, errors = Caps.profile(p)
  assert(checked, table.concat(errors, "; "))
  return checked
end

local function deviceOf(profile, fields)
  local d = { setpoints = profile.setpoints[1], hvacModes = profile.hvacModes }
  for k, v in pairs(fields or {}) do
    d[k] = v
  end
  return Caps.device(d, profile)
end

local function rows(profile)
  local out = {}
  for _, row in ipairs(Caps.static(profile)) do
    out[row.key] = row.value
  end
  return out
end

T.section("the profile's defaults are the contract's")
do
  local p, errors = Caps.profile(BASE)
  T.eq("no errors", errors, {})
  T.eq("defaults", p, {
    api = 1,
    proxy = 5001,
    setpoints = { "heat" },
    hvacModes = { "Off", "Heat" },
    hvacStates = { "Off", "Heat" },
    holdModes = { "Off" },
    holds = "device",
    humidity = false,
    outdoor = false,
    presets = false,
    extras = false,
    customFanModes = false,
  })
end

T.section("the profile's checks")
do
  for _, case in ipairs({
    { "not a table", nil, "required" },
    { "no setpoints", { setpoints = {} }, "profile.setpoints is required" },
    { "an unknown model", { setpoints = { "both" } }, "not a setpoint model" },
    { "no hvac modes", { hvacModes = {} }, "profile.hvacModes is required" },
    { "a mode with a comma", { hvacModes = { "Off,Heat" } }, "without a comma" },
    { "a boolean that is not one", { presets = 1 }, "profile.presets must be true or false" },
    { "an unknown field", { vacation = true }, "profile.vacation is not a field" },
    { "a preset schedule without presets", { schedule = "presets" }, "needs presets" },
    { "library holds without a preset schedule", { holds = "library" }, 'needs schedule "presets"' },
    { "entries without a default", { schedule = "entries" }, "scheduleDefault is required" },
    { "a bad binding", { remoteSensor = 0 }, "profile.remoteSensor must be a binding id" },
    { "a bad output", { outputs = { temperature = "5010" } }, "profile.outputs.temperature" },
  }) do
    local p = nil
    if case[2] then
      p = {}
      for k, v in pairs(BASE) do
        p[k] = v
      end
      for k, v in pairs(case[2]) do
        p[k] = v
      end
    end
    local checked, errors = Caps.profile(p)
    T.check(case[1], checked == nil and hasError(errors, case[3]), errors)
  end
end

T.section("hold modes: Off always first; aliases named as the library names them; library holds are its own")
do
  local p = profileOf({ holdModes = { "Permanent", "Next Event", "Off" } })
  T.eq("device holds", p.holdModes, { "Off", "Permanent", "Until Next" })
  local same = profileOf({ holdModes = { "Off", "Next Event", "Permanent" } })
  local d, errors = deviceOf(same, { holdModes = { "off", "Next Event", "permanent", "Until Next" } })
  T.eq("a device's holds are named the same way", d.holdModes, { "Off", "Until Next", "Permanent" })
  T.eq("and none is dropped", errors, {})
  local lib = profileOf({ presets = true, schedule = "presets", holds = "library" })
  T.eq("library holds", lib.holdModes, { "Off", "Until Next", "Permanent" })
  local _, errors = Caps.profile({
    api = 1,
    setpoints = { "dual" },
    hvacModes = { "Off" },
    hvacStates = { "Off" },
    presets = true,
    schedule = "presets",
    holds = "library",
    holdModes = { "Off" },
  })
  T.check("library holds take no hold modes", hasError(errors, "library's own"), errors)
end

T.section("a weekly schedule's default fills its names and times")
do
  local p = profileOf({ schedule = "entries", scheduleDefault = { entries = 4, heat = 21, cool = 35 } })
  T.eq("names", p.scheduleDefault.names, { "Entry 1", "Entry 2", "Entry 3", "Entry 4" })
  T.eq("times spread over the day", p.scheduleDefault.minutes, { 0, 360, 720, 1080 })
end

T.section("a device's defaults")
do
  local p = profileOf()
  local d, errors = deviceOf(p)
  T.eq("no errors", errors, {})
  T.eq("defaults", d, {
    setpoints = "heat",
    step = 0.5,
    temperatureStep = 0.5,
    ranges = { heat = { min = 5, max = 35 } },
    hvacModes = { "Off", "Heat" },
    fanModes = {},
    humidityModes = {},
    holdModes = { "Off" },
    humidityRanges = {},
    outdoor = false,
    presets = false,
    schedule = false,
    feedback = { waitMs = 5000 },
  })
end

T.section("a device never exceeds the profile")
do
  local p = profileOf({ setpoints = { "single", "dual" }, hvacModes = { "Off", "Heat", "Cool", "Auto" } })
  local d, errors = deviceOf(p, {
    setpoints = "cool",
    hvacModes = { "Off", "Dry" },
    outdoor = true,
    humidity = { current = true },
    remote = {},
    extras = {},
    presets = true,
  })
  T.eq("an unknown model takes the profile's first", d.setpoints, "single")
  T.eq("a mode beyond the profile is dropped", d.hvacModes, { "Off" })
  T.eq("outdoor dropped", d.outdoor, false)
  T.eq("humidity dropped", d.humidity, nil)
  T.eq("remote dropped", d.remote, nil)
  T.eq("extras dropped", d.extras, nil)
  T.eq("presets dropped", d.presets, false)
  for _, fragment in ipairs({
    "not one of the profile's",
    '"Dry", beyond the profile',
    "outdoor is beyond",
    "humidity is beyond",
    "remote is beyond",
    "extras is beyond",
    "presets is beyond",
  }) do
    T.check("logged: " .. fragment, hasError(errors, fragment), errors)
  end
end

T.section("customFanModes: a device's own fan modes are kept, the profile's or not")
do
  local fixed = profileOf({ fanModes = { "Auto", "On" } })
  local d, errors = deviceOf(fixed, { fanModes = { "Auto", "Turbo" } })
  T.eq("without it, a fan mode beyond the profile is dropped", d.fanModes, { "Auto" })
  T.check("logged", hasError(errors, '"Turbo", beyond the profile'), errors)
  local open = profileOf({ fanModes = { "Auto", "On" }, customFanModes = true })
  d, errors = deviceOf(open, { fanModes = { "Auto", "Turbo", "Night" } })
  T.eq("with it, each is kept in order", d.fanModes, { "Auto", "Turbo", "Night" })
  T.eq("nothing logged", errors, {})
  T.eq("driver.xml lists the profile's", rows(open).fan_modes, "Auto,On")
  local _, perrors = Caps.profile({
    api = 1,
    setpoints = { "heat" },
    hvacModes = { "Off" },
    hvacStates = { "Off" },
    customFanModes = "yes",
  })
  T.check("a profile's customFanModes is true or false", hasError(perrors, "profile.customFanModes must be"), perrors)
end

T.section("ranges by the model's kinds; a bad range takes the default")
do
  local p = profileOf({ setpoints = { "dual" }, hvacModes = { "Off", "Heat", "Cool", "Auto" } })
  local d, errors = deviceOf(p, { ranges = { heat = { min = 7, max = 30 }, cool = { min = 30, max = 10 } } })
  T.eq("heat kept", d.ranges.heat, { min = 7, max = 30 })
  T.eq("cool defaulted", d.ranges.cool, { min = 5, max = 35 })
  T.check("logged", hasError(errors, "ranges.cool"), errors)
  T.eq("no single range on a dual device", d.ranges.single, nil)
end

T.section("deadband is for dual devices only")
do
  local p = profileOf({ setpoints = { "heat", "dual" }, hvacModes = { "Off", "Heat", "Cool" } })
  local d, errors = deviceOf(p, { deadband = 2 })
  T.eq("dropped on heat", d.deadband, nil)
  T.check("logged", hasError(errors, "deadband is for"), errors)
  local d2 = deviceOf(p, { setpoints = "dual", deadband = 1.5 })
  T.eq("kept on dual", d2.deadband, 1.5)
end

T.section("extras: objects checked, ids unique, a section with none left is dropped")
do
  local p = profileOf({ extras = true })
  local d, errors = deviceOf(p, {
    extras = {
      {
        label = "Mode",
        objects = {
          { type = "list", id = "mode", label = "Mode", items = { "Eco", "Boost" } },
          { type = "list", id = "mode", label = "Again", items = { "A" } },
          { type = "number", id = "n", label = "N" },
          { type = "button", id = "go", label = "Go", buttontext = "Go" },
        },
      },
      { label = "Empty", objects = { { type = "nope", id = "x", label = "X" } } },
    },
  })
  T.eq("one section", #d.extras, 1)
  T.eq("its objects", { d.extras[1].objects[1].id, d.extras[1].objects[2].id }, { "mode", "go" })
  T.check("a repeated id", hasError(errors, "no other object has"), errors)
  T.check("a number without bounds", hasError(errors, "needs min, max and res"), errors)
  T.check("an unknown type", hasError(errors, "no known type"), errors)
end

T.section("the profile's own Extras sections: checked like a device's, and a device's ids may not repeat theirs")
do
  local own = {
    {
      label = "Account",
      objects = {
        { type = "text", id = "status", label = "Status" },
        { type = "button", id = "link", label = "Link", buttontext = "Get Link" },
      },
    },
  }
  local p = profileOf({ extras = own })
  T.eq("kept", p.extras, {
    {
      label = "Account",
      objects = {
        { type = "text", id = "status", label = "Status", hidden = false },
        { type = "button", id = "link", label = "Link", buttontext = "Get Link", hidden = false },
      },
    },
  })
  T.eq("driver.xml has extras", rows(p).has_extras, "True")
  T.eq("no extras by default", rows(profileOf()).has_extras, "False")
  local d, errors = deviceOf(p, {
    extras = {
      {
        label = "Device",
        objects = {
          { type = "text", id = "status", label = "Again" },
          { type = "switch", id = "eco", label = "Eco" },
        },
      },
    },
  })
  T.eq("a device may add its own", #d.extras[1].objects, 1)
  T.eq("but not under an id of the profile's", d.extras[1].objects[1].id, "eco")
  T.check("logged", hasError(errors, "no other object has"), errors)
  T.eq("the dynamic set has extras without a device's", Caps.dynamic(deviceOf(p), p).HAS_EXTRAS, true)
  for _, case in ipairs({
    { "a section without objects", { { label = "X" } }, "profile.extras section 1" },
    { "an object without a type", { { label = "X", objects = { { id = "x", label = "X" } } } }, "no known type" },
    { "not a list", "yes", "profile.extras must be" },
  }) do
    local q = {}
    for k, v in pairs(BASE) do
      q[k] = v
    end
    q.extras = case[2]
    local checked, perrors = Caps.profile(q)
    T.check(case[1] .. " stops the profile", checked == nil and hasError(perrors, case[3]), perrors)
  end
end

T.section("the profile's ranges: driver.xml's before a device declares, and a device's default")
do
  local p = profileOf({
    setpoints = { "heat", "single" },
    ranges = { heat = { min = 4, max = 30 }, single = { min = 30, max = 70 } },
  })
  local r = rows(p)
  T.eq("heat", { r.setpoint_heat_min_c, r.setpoint_heat_max_c }, { "4", "30" })
  T.eq("heat in F", { r.setpoint_heat_min_f, r.setpoint_heat_max_f }, { "40", "86" })
  T.eq("single", { r.setpoint_single_min_c, r.setpoint_single_max_c }, { "30", "70" })
  T.eq("a kind it gives no range keeps 5 to 35", { r.setpoint_cool_min_c, r.setpoint_cool_max_c }, { "5", "35" })
  local d, errors = deviceOf(p)
  T.eq("a device that gives none takes the profile's", d.ranges, { heat = { min = 4, max = 30 } })
  T.eq("no errors", errors, {})
  T.eq("one it gives is its own", deviceOf(p, { ranges = { heat = { min = 7, max = 28 } } }).ranges.heat, {
    min = 7,
    max = 28,
  })
  local base = rows(profileOf())
  T.eq("without, 5 to 35", { base.setpoint_heat_min_c, base.setpoint_heat_max_c }, { "5", "35" })
  for _, case in ipairs({
    { "a reversed range", { heat = { min = 30, max = 4 } }, "profile.ranges.heat must be" },
    { "not a kind", { dual = { min = 4, max = 30 } }, "profile.ranges.dual is not a setpoint kind" },
    { "not a table", 5, "profile.ranges must be" },
  }) do
    local q = {}
    for k, v in pairs(BASE) do
      q[k] = v
    end
    q.ranges = case[2]
    local checked, perrors = Caps.profile(q)
    T.check(case[1] .. " stops the profile", checked == nil and hasError(perrors, case[3]), perrors)
  end
end

T.section("a device's lists and its one model default to the profile's")
do
  local p = profileOf({
    hvacModes = { "Off", "Heat" },
    fanModes = { "Auto", "On" },
    holdModes = { "Permanent" },
    humidityModes = { "Off", "Humidify" },
  })
  local d, errors = Caps.device({}, p)
  T.eq("no errors", errors, {})
  T.eq("the model", d.setpoints, "heat")
  T.eq("the lists", { d.hvacModes, d.fanModes, d.holdModes, d.humidityModes }, {
    { "Off", "Heat" },
    { "Auto", "On" },
    { "Off", "Permanent" },
    { "Off", "Humidify" },
  })
  local none = Caps.device({ fanModes = {}, humidityModes = {}, holdModes = {}, hvacModes = { "Heat" } }, p)
  T.eq("a list it gives is its own", { none.hvacModes, none.fanModes, none.humidityModes, none.holdModes }, {
    { "Heat" },
    {},
    {},
    { "Off" },
  })
  local two = profileOf({ setpoints = { "heat", "single" } })
  local d2, errors2 = Caps.device({}, two)
  T.eq("with two models, the first", d2.setpoints, "heat")
  T.check("and it is logged", hasError(errors2, "not one of the profile's"), errors2)
end

T.section("a device's extras that are not a list are ignored and logged")
do
  local p = profileOf({ extras = true })
  local ok, d, errors = pcall(Caps.device, { setpoints = "heat", extras = true }, p)
  T.check("it does not raise", ok, d)
  T.check("it is logged", ok and hasError(errors, "extras must be a list of sections; ignored"), errors)
end

T.section("a preset schedule needs presets on the device too")
do
  local p = profileOf({ presets = true, schedule = "presets" })
  local d = deviceOf(p)
  T.eq("presets and schedule by default", { d.presets, d.schedule }, { true, true })
  local d2, errors = deviceOf(p, { presets = false })
  T.eq("no presets, no schedule", { d2.presets, d2.schedule }, { false, false })
  T.check("logged", hasError(errors, "needs presets"), errors)
end

T.section("told bounds lie inside the device's range in both scales")
do
  local b = Caps.bounds({ min = 4.4, max = 35.2 }, { c = 0.5, f = 1 })
  T.eq("C", { b.minC, b.maxC }, { 4.5, 35 })
  T.eq("F", { b.minF, b.maxF }, { 40, 95 })
  local n = Caps.bounds({ min = 20.1, max = 20.2 }, { c = 0.5, f = 1 })
  T.eq("a range narrower than a resolution keeps its ends rounded", { n.minC, n.maxC }, { 20, 20 })
end

T.section("the dynamic set: models, ranges, resolutions and the deadband")
do
  local p = profileOf({
    setpoints = { "single", "dual", "heat" },
    hvacModes = { "Off", "Heat", "Cool", "Auto" },
    humidity = true,
  })
  local single = Caps.dynamic(deviceOf(p, { setpoints = "single", ranges = { single = { min = 10, max = 30 } } }), p)
  T.eq(
    "single",
    { single.CAN_HEAT, single.CAN_COOL, single.CAN_AUTO, single.HAS_SINGLE_SETPOINT },
    { false, false, false, true }
  )
  T.eq("single bounds", { single.SINGLE_SETPOINT_MIN_C, single.SINGLE_SETPOINT_MAX_F }, { 10, 86 })
  T.eq("no heat bounds on a single device", single.HEAT_SETPOINT_MIN_C, nil)
  local heat = Caps.dynamic(deviceOf(p, { setpoints = "heat" }), p)
  T.eq("heat", { heat.CAN_HEAT, heat.CAN_COOL, heat.HAS_SINGLE_SETPOINT }, { true, false, false })
  local dual = Caps.dynamic(deviceOf(p, { setpoints = "dual", step = 1, deadband = 1 }), p)
  T.eq("dual with Auto", { dual.CAN_HEAT, dual.CAN_COOL, dual.CAN_AUTO }, { true, true, true })
  T.eq(
    "a 1 C step is told 0.5 C and 1 F",
    { dual.HEAT_SETPOINT_RESOLUTION_C, dual.COOL_SETPOINT_RESOLUTION_F },
    { 0.5, 1 }
  )
  T.eq(
    "the deadband in both scales",
    { dual.HEATCOOL_SETPOINTS_DEADBAND_C, dual.HEATCOOL_SETPOINTS_DEADBAND_F },
    { 1, 2 }
  )
  local noAuto = Caps.dynamic(deviceOf(p, { setpoints = "dual", hvacModes = { "Off", "Heat", "Cool" } }), p)
  T.eq("dual without Auto", noAuto.CAN_AUTO, false)
  local h = Caps.dynamic(
    deviceOf(
      p,
      { humidity = { current = true, setpoints = "both" }, humidityRanges = { humidify = { min = 20, max = 60 } } }
    ),
    p
  )
  T.eq("humidity", { h.HAS_HUMIDITY, h.CAN_HUMIDIFY, h.CAN_DEHUMIDIFY }, { true, true, true })
  T.eq("humidify bounds", { h.HUMIDIFY_SETPOINT_MIN, h.HUMIDIFY_SETPOINT_MAX }, { 20, 60 })
  T.eq("the humidity deadband", h.HUMIDITY_SETPOINTS_DEADBAND, 10)
end

T.section("the static block: explicit values, the state lists, and fallbacks the dynamic set corrects")
do
  local r = rows(profileOf({
    setpoints = { "dual" },
    hvacModes = { "Off", "Heat", "Cool", "Auto" },
    hvacStates = { "Off", "Heating", "Cooling" },
    fanModes = { "Auto", "On" },
    fanStates = { "Off", "On" },
    remoteSensor = 7100,
    presets = true,
    schedule = "presets",
    holds = "library",
  }))
  T.eq("connection status", r.has_connection_status, "True")
  T.eq("the library steps setpoints", r.can_inc_dec_setpoints, "True")
  T.eq("auto", r.can_do_auto, "True")
  T.eq("hvac states", r.hvac_states, "Off,Heating,Cooling")
  T.eq("fan states", r.fan_states, "Off,On")
  T.eq("hold modes", r.hold_modes, "Off,Until Next,Permanent")
  T.eq("remote sensor", r.has_remote_sensor, "True")
  T.eq("presets", { r.can_preset, r.can_preset_schedule, r.scheduling }, { "True", "True", "False" })
  T.eq("humidify off unless a device has it", { r.can_humidify, r.can_dehumidify }, { "False", "False" })
  T.eq("resolutions", { r.setpoint_heat_resolution_c, r.setpoint_heat_resolution_f }, { "0.5", "1" })
  T.eq("an empty list", rows(profileOf()).fan_modes, "")
  for key, value in pairs(r) do
    T.check(key .. " has a value", type(value) == "string" and not value:find("nil") and not value:find("nan"), value)
  end
end

T.section("the hold modes told: a device's own, or the library's by its events")
do
  local p = profileOf({ holdModes = { "Until Next", "Permanent" } })
  T.eq("device", Caps.holdModes(deviceOf(p, { holdModes = { "Permanent" } }), p, false), { "Off", "Permanent" })
  local lib = profileOf({ setpoints = { "dual" }, presets = true, schedule = "presets", holds = "library" })
  local d = deviceOf(lib, { setpoints = "dual" })
  T.eq("library, events", Caps.holdModes(d, lib, true), { "Off", "Until Next", "Permanent" })
  T.eq("library, none", Caps.holdModes(d, lib, false), { "Off" })
end

T.section("schedule_default: one day's block, in tenths of a degree Celsius, entries spread over the day")
do
  local p = profileOf({ schedule = "entries", scheduleDefault = { entries = 2, heat = 20.5, cool = 24 } })
  local block = Caps.scheduleDefault(p, "    ")
  T.check("one block", select(2, block:gsub("<schedule_day_info ", "")) == 1, block)
  T.check("tenths", block:find('DefaultHeat="205" DefaultCool="240"', 1, true) ~= nil, block)
  T.eq("two entries", select(2, block:gsub("<schedule_entry ", "")), 2)
  T.check("the first named and timed", block:find('Name="Entry 1" Time="0"', 1, true) ~= nil, block)
  T.check("the second at noon", block:find('Name="Entry 2" Time="720"', 1, true) ~= nil, block)
  T.eq("none without entries", Caps.scheduleDefault(profileOf(), "  "), nil)
end

T.section("the build's writer fills the capabilities and the schedule, and stops without the line above them")
do
  local caps = assert(package.searchpath("lib.thermostat.caps", package.path))
  local write = dofile((caps:gsub("src/lib/thermostat/caps%.lua$", "tools/thermostat-caps.lua")))
  local LINE =
    "<!-- The thermostat's capabilities are the build's, written from the profile the driver gives Thermostat.new. -->"
  local path = os.tmpname()
  --- @param body string What driver.xml holds inside its devicedata element.
  --- @param profile ThermostatProfile
  --- @return boolean ok, string|nil err, string xml
  local function build(body, profile)
    local f = assert(io.open(path, "wb"))
    f:write("<devicedata>\n" .. body .. "</devicedata>\n")
    f:close()
    local ok, err = pcall(write, { profile = profile }, path)
    f = assert(io.open(path, "rb"))
    local xml = f:read("*a")
    f:close()
    return ok, err, xml
  end
  local entries = profileOf({ schedule = "entries", scheduleDefault = { entries = 1, heat = 21, cool = 35 } })
  local ok, _, xml = build("  " .. LINE .. "\n  <capabilities/>\n", entries)
  T.check("the capabilities are written", ok and xml:find("<scheduling>True</scheduling>", 1, true) ~= nil, xml)
  T.check(
    "and the schedule, inside them",
    xml:find("<schedule_default .-</schedule_default>%s*</capabilities>") ~= nil,
    xml
  )
  T.check("and the line stays", xml:find(LINE, 1, true) ~= nil, xml)
  local again
  ok, _, again = build(xml:match("<devicedata>\n(.*)</devicedata>"), entries)
  T.eq("a second build changes nothing", again, xml)
  local kept
  ok, _, kept = build(
    "  "
      .. LINE
      .. "\n  <capabilities>\n    <navigator_display_option>x</navigator_display_option>\n  </capabilities>\n",
    profileOf()
  )
  T.check(
    "a capability the driver keeps stays",
    kept:find("<navigator_display_option>x</navigator_display_option>", 1, true) ~= nil,
    kept
  )
  local without, err = build("  <capabilities/>\n", profileOf())
  T.check("without the line, the build stops and names it", not without and tostring(err):find(LINE, 1, true), err)
  T.check(
    "with an element between them, it stops",
    not build("  " .. LINE .. "\n  <name>x</name>\n  <capabilities/>\n", profileOf())
  )
  local ranged
  ok, _, ranged =
    build("  " .. LINE .. "\n  <capabilities/>\n", profileOf({ ranges = { heat = { min = 4, max = 30 } } }))
  T.check(
    "the profile's ranges are written",
    ok
      and ranged:find("<setpoint_heat_min_c>4</setpoint_heat_min_c>", 1, true) ~= nil
      and ranged:find("<setpoint_heat_max_c>30</setpoint_heat_max_c>", 1, true) ~= nil,
    ranged
  )
  os.remove(path)
end

T.finish()
