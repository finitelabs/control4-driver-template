-- lib.thermostat.caps: the profile's and the device's checks and defaults, held to what
-- lib.thermostat.types states, the surface drawn from driver.xml and held to it, and the dynamic set the proxy
-- is told.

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
  for _, row in ipairs(Caps.expected(profile)) do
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
    humidityOnly = false,
    misreportHumidityAsTemperature = false,
    outdoor = false,
    presets = false,
    extras = false,
    customFanModes = false,
    customHumidityModes = false,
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

T.section("reportScale: C or F is kept; anything else is dropped and logged")
do
  local p = profileOf()
  for _, scale in ipairs({ "C", "F" }) do
    local d, errors = deviceOf(p, { reportScale = scale })
    T.eq(scale .. " kept", d.reportScale, scale)
    T.eq(scale .. ": a field this version knows", errors, {})
  end
  for _, bad in ipairs({ "K", "f", "FAHRENHEIT", 1, true }) do
    local d, errors = deviceOf(p, { reportScale = bad })
    T.eq(tostring(bad) .. " dropped", d.reportScale, nil)
    T.eq(tostring(bad) .. " logged", errors, { 'reportScale must be "C" or "F"; ignored' })
  end
  T.eq("absent: none", deviceOf(p).reportScale, nil)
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
    deviceOf(p, {
      humidity = { current = true, setpoints = "both" },
      humidityRanges = { humidify = { min = 20, max = 60 } },
    }),
    p
  )
  T.eq("humidity", { h.HAS_HUMIDITY, h.CAN_HUMIDIFY, h.CAN_DEHUMIDIFY }, { true, true, true })
  T.eq("humidify bounds", { h.HUMIDIFY_SETPOINT_MIN, h.HUMIDIFY_SETPOINT_MAX }, { 20, 60 })
  T.eq("the humidity deadband", h.HUMIDITY_SETPOINTS_DEADBAND, 10)
end

T.section("driver.xml's capabilities: explicit values, the state lists, and fallbacks the dynamic set corrects")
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

--- A capability reader over a table, "" for one it lacks.
--- @param caps table<string, string>
--- @return fun(key: string): string
local function reader(caps)
  return function(key)
    return caps[key] or ""
  end
end

T.section("the profile takes only what driver.xml can't hold")
do
  local given, errors = Caps.given({ api = 2, outputs = { temperature = 5010 }, holds = "device" })
  T.eq("no errors", errors, {})
  T.eq("the proxy binding's default", given.proxy, 5001)
  _, errors = Caps.given({ api = 2, hvacModes = { "Off" }, presets = true, extras = true })
  T.check(
    "a list driver.xml holds names its capability",
    hasError(errors, "profile.hvacModes is driver.xml's: declare hvac_modes there"),
    errors
  )
  T.check("a flag driver.xml holds names its capability", hasError(errors, "declare can_preset there"), errors)
  T.check("extras true is driver.xml's has_extras", hasError(errors, "declare has_extras in driver.xml"), errors)
  _, errors = Caps.given({ api = 2, color = true })
  T.check("an unknown field is named", hasError(errors, "profile.color is not a field this version knows"), errors)
end

T.section("the surface drawn from driver.xml is the surface it was declared for")
do
  local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
  local wholes = {
    { api = 2, setpoints = { "heat" }, hvacModes = { "Off", "Heat" }, hvacStates = { "Off", "Heat" } },
    {
      api = 2,
      setpoints = { "dual", "single" },
      ranges = { heat = { min = 7, max = 30 }, cool = { min = 16, max = 32 } },
      hvacModes = { "Off", "Heat", "Cool", "Auto" },
      hvacStates = { "Off", "Heat", "Cool" },
      fanModes = { "Auto", "On" },
      fanStates = { "Off", "On" },
      humidity = true,
      humidityModes = { "Off", "Humidify" },
      outdoor = true,
      presets = true,
      schedule = "presets",
      holds = "library",
      extras = { { id = "s", label = "S", objects = { { id = "a", label = "A", type = "button" } } } },
      remoteSensor = 7100,
    },
    {
      api = 2,
      setpoints = { "cool" },
      hvacModes = { "Off", "Cool" },
      hvacStates = { "Off", "Cool" },
      holdModes = { "Off", "Permanent" },
      schedule = "entries",
      scheduleDefault = { entries = 2, heat = 20.5, cool = 24, names = { "Wake & go", "Sleep" } },
      extras = true,
    },
  }
  for i, whole in ipairs(wholes) do
    local want = profileOf(whole)
    -- driver.xml declares every kind's range: the default for one the surface leaves out.
    local ranges = {}
    for _, kind in ipairs({ "heat", "cool", "single" }) do
      ranges[kind] = Caps.range(want, kind)
    end
    want.ranges = ranges
    local got, errors = Caps.load(Fixture.given(whole), reader(Fixture.capabilities(whole)))
    T.eq(i .. ": no errors", errors, {})
    T.eq(i .. ": the same surface", got, want)
  end
end

T.section("driver.xml held to the surface it declares: each error names the capability")
do
  local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
  local whole =
    { api = 2, setpoints = { "dual" }, hvacModes = { "Off", "Heat", "Cool", "Auto" }, hvacStates = { "Off" } }
  local given = Fixture.given(whole)
  --- @param edit table<string, string|false>
  --- @return ThermostatCaps|nil, string[]
  local function load(edit)
    local caps = Fixture.capabilities(whole)
    for k, v in pairs(edit) do
      caps[k] = v or nil
    end
    return Caps.load(given, reader(caps))
  end
  local p, errors = load({ can_do_auto = "False" })
  T.check(
    "a capability the surface needs otherwise",
    p and hasError(errors, "driver.xml's can_do_auto is False: it must be True"),
    errors
  )
  _, errors = load({ has_extras = false })
  T.check("a flag it lacks", hasError(errors, "driver.xml has no has_extras: it must be True or False"), errors)
  _, errors = load({ can_heat = "Maybe" })
  T.check(
    "a flag that is not one",
    hasError(errors, "driver.xml's can_heat is Maybe: it must be True or False"),
    errors
  )
  _, errors = load({ hvac_modes = "Off, Heat ,Cool,Auto", can_heat = "true" })
  T.eq("spaces in a list and a flag's case are the same", errors, {})
  p, errors = load({ can_heat = "False", can_cool = "False" })
  T.eq("no setpoint leaves no thermostat", p, nil)
  T.check("and says so", hasError(errors, "it names no setpoint"), errors)
  _, errors = load({ hvac_modes = false })
  T.check(
    "a check the surface fails names driver.xml's capability",
    hasError(errors, "driver.xml's hvac_modes"),
    errors
  )
  _, errors = Caps.load(
    Fixture.given({
      api = 2,
      extras = { { id = "s", label = "S", objects = { { id = "a", label = "A", type = "button" } } } },
    }),
    reader(Fixture.capabilities(whole))
  )
  T.check("the driver's own sections need has_extras", hasError(errors, "driver.xml's has_extras must be True"), errors)
end

T.section("schedule_default: one schedule_day_info, in tenths of a degree Celsius")
do
  local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
  local whole = {
    api = 2,
    setpoints = { "heat" },
    hvacModes = { "Off", "Heat" },
    hvacStates = { "Off", "Heat" },
    schedule = "entries",
    scheduleDefault = { entries = 2, heat = 20.5, cool = 24 },
  }
  local caps = Fixture.capabilities(whole)
  local p = Caps.load(Fixture.given(whole), reader(caps))
  T.eq(
    "read back",
    p and p.scheduleDefault,
    { entries = 2, heat = 20.5, cool = 24, names = { "Entry 1", "Entry 2" }, minutes = { 0, 720 } }
  )
  caps.schedule_default = caps.schedule_default .. caps.schedule_default
  local _, errors = Caps.load(Fixture.given(whole), reader(caps))
  T.check("two blocks are an error", hasError(errors, "schedule_default needs one schedule_day_info, not 2"), errors)
end

--- A humidity-only surface, whole, as Caps.profile takes it.
local HUMIDIFIER = {
  api = 2,
  setpoints = { "none" },
  humidity = true,
  humidityOnly = true,
  humidityModes = { "Off", "Auto" },
  humidityStates = { "Off", "Humidifying" },
}

T.section("a humidity-only proxy: has_temperature False with has_humidity True, model none, no HVAC lists")
do
  local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
  local caps = Fixture.capabilities(HUMIDIFIER)
  T.eq(
    "driver.xml declares no temperature, scale or temperature setpoint",
    { caps.has_temperature, caps.can_change_scale, caps.can_heat, caps.can_cool, caps.has_single_setpoint },
    { "False", "False", "False", "False", "False" }
  )
  T.eq("and no HVAC modes", caps.hvac_modes, "")
  local p, errors = Caps.load(Fixture.given(HUMIDIFIER), reader(caps))
  T.eq("it loads with no errors", errors, {})
  T.eq("humidity-only, from has_temperature", p and p.humidityOnly, true)
  T.eq("its model is none", p and p.setpoints, { "none" })
  T.eq("it needs no HVAC modes or states", p and { p.hvacModes, p.hvacStates }, {})
  local whole = {
    api = 2,
    setpoints = { "heat" },
    hvacModes = { "Off", "Heat" },
    hvacStates = { "Off", "Heat" },
    humidity = true,
  }
  p, errors = Caps.load(Fixture.given(whole), reader(Fixture.capabilities(whole)))
  T.eq("has_temperature True with has_humidity: no errors", errors, {})
  T.eq("is a thermostat with humidity, not humidity-only", p and p.humidityOnly, false)
  caps = Fixture.capabilities(whole)
  caps.has_humidity = "False"
  caps.has_temperature = "False"
  p, errors = Caps.load(Fixture.given(whole), reader(caps))
  T.eq("has_temperature False without has_humidity is not humidity-only", p and p.humidityOnly, false)
  T.check(
    "and is held to has_temperature True",
    hasError(errors, "driver.xml's has_temperature is False: it must be True"),
    errors
  )
  _, errors = Caps.given({ api = 2, humidityOnly = true })
  T.check(
    "the profile cannot say humidity-only: driver.xml's has_temperature does",
    hasError(errors, "profile.humidityOnly is driver.xml's: declare has_temperature there"),
    errors
  )
end

T.section("a humidity-only proxy declares no temperature control or binding")
do
  local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
  for _, case in ipairs({
    { "a heat setpoint", { can_heat = "True" }, {} },
    { "a single setpoint", { has_single_setpoint = "True" }, {} },
    { "an outdoor temperature", { has_outdoor_temperature = "True" }, {} },
    { "a further setpoint model", {}, { setpoints = { "single" } } },
    { "a remote sensor", { has_remote_sensor = "True" }, { remoteSensor = 7100 } },
    { "a temperature output", {}, { outputs = { temperature = 5010 } } },
  }) do
    local caps = Fixture.capabilities(HUMIDIFIER)
    for k, v in pairs(case[2]) do
      caps[k] = v
    end
    local given = Fixture.given(HUMIDIFIER)
    for k, v in pairs(case[3]) do
      given[k] = v
    end
    local p, errors = Caps.load(given, reader(caps))
    T.check(
      case[1] .. " is refused",
      p == nil and hasError(errors, "a humidity-only proxy cannot declare a temperature control or binding"),
      errors
    )
  end
  local given = Fixture.given(HUMIDIFIER)
  given.outputs = { humidity = 5011 }
  local p, errors = Caps.load(given, reader(Fixture.capabilities(HUMIDIFIER)))
  T.check("a humidity output is not", p ~= nil and #errors == 0, errors)
end

--- HUMIDIFIER with misreportHumidityAsTemperature.
local DIAL = {}
for k, v in pairs(HUMIDIFIER) do
  DIAL[k] = v
end
DIAL.misreportHumidityAsTemperature = true

T.section("a humidity-only device without misreportHumidityAsTemperature: no temperature at all")
do
  local p = Caps.profile(HUMIDIFIER)
  T.eq("off by default", p.misreportHumidityAsTemperature, false)
  local d = Caps.device({ humidity = { current = true, setpoints = "humidify" } }, p)
  local c = Caps.dynamic(d, p)
  T.eq("no temperature, though it has a current humidity", { c.HAS_TEMPERATURE, c.HAS_HUMIDITY }, { false, true })
  T.eq("no scale control", c.CAN_CHANGE_SCALE, false)
end

T.section("a humidity-only device: no temperature setpoint or scale, humidity on the temperature dial")
do
  local p = Caps.profile(DIAL)
  local d, errors = Caps.device({
    humidity = { current = true, setpoints = "humidify" },
    humidityRanges = { humidify = { min = 20, max = 80 } },
  }, p)
  T.eq("no errors, though it has no HVAC modes", errors, {})
  T.eq("model none, no ranges, no HVAC modes", { d.setpoints, d.ranges, d.hvacModes }, { "none", {}, {} })
  local c = Caps.dynamic(d, p)
  T.eq(
    "no temperature setpoint",
    { c.CAN_HEAT, c.CAN_COOL, c.CAN_AUTO, c.HAS_SINGLE_SETPOINT },
    { false, false, false, false }
  )
  T.eq("no scale control", c.CAN_CHANGE_SCALE, false)
  T.eq("its humidity shown on the temperature dial", { c.HAS_TEMPERATURE, c.HAS_HUMIDITY }, { true, true })
  T.eq("humidify", { c.CAN_HUMIDIFY, c.CAN_DEHUMIDIFY }, { true, false })
  T.eq("no temperature setpoint bounds", { c.HEAT_SETPOINT_MIN_C, c.SINGLE_SETPOINT_MIN_C }, {})
  d = Caps.device({ humidity = { setpoints = "dehumidify" } }, p)
  c = Caps.dynamic(d, p)
  T.eq("without a current humidity, no temperature dial", { c.HAS_TEMPERATURE, c.HAS_HUMIDITY }, { false, false })
  T.eq("its hold modes are only Off", Caps.holdModes(d, p, false), { "Off" })
end

T.section("a thermostat with temperature keeps its scale and temperature, with humidity or without")
do
  local p = profileOf({ humidity = true })
  local c = Caps.dynamic(deviceOf(p), p)
  T.eq("scale and temperature", { c.CAN_CHANGE_SCALE, c.HAS_TEMPERATURE, c.HAS_HUMIDITY }, { true, true, false })
  c = Caps.dynamic(deviceOf(p, { humidity = { current = true } }), p)
  T.eq("with humidity", { c.CAN_CHANGE_SCALE, c.HAS_TEMPERATURE, c.HAS_HUMIDITY }, { true, true, true })
  local r = rows(p)
  T.eq("driver.xml", { r.has_temperature, r.can_change_scale }, { "True", "True" })
  local _, errors = deviceOf(p, { hvacModes = {} })
  T.check("its hvacModes may not be empty", hasError(errors, "hvacModes is empty"), errors)
end

T.section("humidity.step: the humidity setpoints' resolution, 1 by default")
do
  local p = profileOf({ humidity = true })
  local function resolution(step)
    local d, errors = deviceOf(p, {
      humidity = { setpoints = "both", step = step },
      humidityRanges = { humidify = { min = 10, max = 50 }, dehumidify = { min = 40, max = 90 } },
    })
    local c = Caps.dynamic(d, p)
    return { d.humidity.step, c.HUMIDIFY_SETPOINT_RESOLUTION, c.DEHUMIDIFY_SETPOINT_RESOLUTION }, errors
  end
  local got, errors = resolution(5)
  T.eq("a step of 5", got, { 5, 5, 5 })
  T.eq("is a field the device may give", errors, {})
  T.eq("the default", (resolution(nil)), { 1, 1, 1 })
  for _, bad in ipairs({ 0, 0.5, 2.5, -5, "5" }) do
    got, errors = resolution(bad)
    T.eq(tostring(bad) .. " is not a whole percent of 1 or more: the default", got, { 1, 1, 1 })
    T.check("and is logged", hasError(errors, "humidity.step must be a whole percent of 1 or more; ignored"), errors)
  end
end

T.section("customHumidityModes: a device's own humidity modes replace driver.xml's")
do
  local fixed = profileOf({ humidity = true, humidityModes = { "Off", "Humidify" } })
  local d, errors = deviceOf(fixed, { humidityModes = { "Off", "Auto" } })
  T.eq("without it, a mode beyond driver.xml's is dropped", d.humidityModes, { "Off" })
  T.check("logged", hasError(errors, '"Auto", beyond the profile'), errors)
  local p = profileOf({ humidity = true, humidityModes = { "Off", "Humidify" }, customHumidityModes = true })
  d, errors = deviceOf(p, { humidityModes = { "Off", "Auto", "Sleep" } })
  T.eq("with it, each is kept, in order", d.humidityModes, { "Off", "Auto", "Sleep" })
  T.eq("nothing logged", errors, {})
  T.eq("without its own, the device takes driver.xml's", deviceOf(p).humidityModes, { "Off", "Humidify" })
  T.eq("driver.xml lists the profile's", rows(p).humidity_modes, "Off,Humidify")
  _, errors = deviceOf(p, { humidityModes = "Auto" })
  T.check("a list that is not one is still refused", hasError(errors, "humidityModes"), errors)
  local dry = profileOf({ humidityModes = { "Off" }, customHumidityModes = true })
  d, errors = deviceOf(dry, { humidityModes = { "Off", "Auto" } })
  T.eq("without has_humidity, a mode beyond driver.xml's is still dropped", d.humidityModes, { "Off" })
  T.check("and logged", hasError(errors, '"Auto", beyond the profile'), errors)
  _, errors = Caps.given({ api = 2, customHumidityModes = "yes" })
  T.check("given, it is true or false", hasError(errors, "profile.customHumidityModes must be true or false"), errors)
end

T.section("misreportHumidityAsTemperature is for a humidity-only proxy: elsewhere it is logged and ignored")
do
  local Fixture = dofile(debug.getinfo(1, "S").source:match("^@(.*/)") .. "caps_fixture.lua")
  local p, errors = Caps.load(Fixture.given(DIAL), reader(Fixture.capabilities(HUMIDIFIER)))
  T.eq("on a humidity-only proxy: no errors", errors, {})
  T.eq("and on", p and p.misreportHumidityAsTemperature, true)
  local whole = {
    api = 2,
    setpoints = { "heat" },
    hvacModes = { "Off", "Heat" },
    hvacStates = { "Off", "Heat" },
    humidity = true,
    misreportHumidityAsTemperature = true,
  }
  p, errors = Caps.load(Fixture.given(whole), reader(Fixture.capabilities(whole)))
  T.check("a thermostat with temperature still loads", p ~= nil, errors)
  T.check(
    "logged",
    hasError(
      errors,
      "profile.misreportHumidityAsTemperature is for a humidity-only proxy, so driver.xml's has_temperature must be"
    ),
    errors
  )
  T.eq("and off", p and p.misreportHumidityAsTemperature, false)
  local c = Caps.dynamic(deviceOf(p, { humidity = { current = true } }), p)
  T.eq("its temperature as before", c.HAS_TEMPERATURE, true)
  T.eq(
    "a profile that is not humidity-only holds it off",
    profileOf({ misreportHumidityAsTemperature = true }).misreportHumidityAsTemperature,
    false
  )
  _, errors = Caps.given({ api = 2, misreportHumidityAsTemperature = 1 })
  T.check(
    "given, it is true or false",
    hasError(errors, "profile.misreportHumidityAsTemperature must be true or false"),
    errors
  )
end

T.finish()
