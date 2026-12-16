-- The light library's behavior over MemoryLight behind the fake proxy: color, the color held while
-- off, the on modes, Dim-To-Warm and the picks. The template's own test: no driver repo gets it.

local HERE = debug.getinfo(1, "S").source:match("@(.*[/\\])") or "./"
package.path = HERE .. "?.lua;" .. package.path

local T = require("testlib")

require("c4_shim")

local Color = require("lib.light.color")
local K = require("behavior_kit")
local M = require("memory_light")

local function case(fn)
  K.case(T, fn)
end

local near = K.near
local RED, GREEN = K.RED, K.GREEN

--- The commands sent since the mark that set a color.
--- @param w MemoryWorld
--- @return LightCommand[]
local function colored(w)
  local out = {}
  for _, c in ipairs(w.m.sent) do
    if c.setsColor then
      out[#out + 1] = c
    end
  end
  return out
end

--------------------------------------------------------------------------------
-- Color commands
--------------------------------------------------------------------------------

T.section("a color over a rate: CHANGING to it, CHANGED at its end, and the device ends there")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.color(w, RED.x, RED.y, 2000)
  local changing = w.proxy:last("LIGHT_COLOR_CHANGING") or {}
  T.check("CHANGING to it", near(changing.LIGHT_COLOR_TARGET_X, RED.x), changing)
  T.eq("one command over the rate", { #w.m.sent, (w.m.sent[1] or {}).transitionMs }, { 1, 2000 })
  w.run(1000)
  T.eq("no CHANGED part way", w.proxy:count("LIGHT_COLOR_CHANGED"), 0)
  w.run(4000)
  T.check("CHANGED at its end", near((w.proxy.color or {}).x, RED.x), w.proxy.color)
  T.check("the device there", near(K.device(w).color.x, RED.x, 0.01), K.device(w).color)
  w.restore()
end)

T.section("a color for an off light that takes it goes with on = false, and lights nothing")
case(function()
  local w = K.world(K.ES, {}, 0)
  K.color(w, RED.x, RED.y)
  local c = w.m.sent[1] or {}
  T.eq("sent with on = false", { #w.m.sent, c.on, c.setsColor }, { 1, false, true })
  w.run(3000)
  T.eq("the light stays off", K.device(w).on, false)
  T.check("and the proxy shows it off", (w.proxy.level or 0) == 0, w.proxy.level)
  T.check("the device holds the color", near(K.device(w).color.x, RED.x, 0.01), K.device(w).color)
  w.restore()
end)

T.section("hold: a color for an off light is told, not sent, and the next On carries it")
for _, base in ipairs({ K.HOLD, K.WALK }) do
  case(function()
    local w = K.world(base, {}, 0)
    K.color(w, RED.x, RED.y)
    T.eq("nothing sent", #w.m.sent, 0)
    T.check("the proxy shows it", near((w.proxy.color or {}).x, RED.x), w.proxy.color)
    w.proxy:send("ON")
    local on = colored(w)[1] or {}
    T.eq("the On carries it", { on.fromOff, on.setsColor }, { true, true })
    T.check("in that color", near((on.color or {}).x, RED.x), on.color)
    w.run(5000)
    T.check("the device lit in it", near(K.device(w).color.x, RED.x, 0.01), K.device(w).color)
    T.eq("and dropped no color", w.device.droppedColors, 0)
    w.restore()
  end)
end

T.section("on a hold device, a report that says off carries no color news")
case(function()
  local w = K.world(K.HOLD, {}, 0)
  K.color(w, RED.x, RED.y)
  w.proxy:mark()
  w.light:report({ kind = "push", on = false, color = { x = 0.3127, y = 0.329, mode = "xy" } })
  w.light:report({ kind = "push", color = { x = 0.3127, y = 0.329, mode = "xy" } })
  w.run(1000)
  T.eq("no color told", w.proxy:count("LIGHT_COLOR_CHANGED") + w.proxy:count("LIGHT_COLOR_CHANGING"), 0)
  T.check("the held color stands", near((w.proxy.color or {}).x, RED.x), w.proxy.color)
  w.restore()
end)

T.section("a restart keeps the held color: the proxy's stands at the first report, and the next On carries it")
case(function()
  local w = K.world(K.HOLD, {}, 0)
  K.color(w, RED.x, RED.y)
  w.run(1000)
  w.restart()
  w.run(5000)
  T.eq("no color told at the restart", w.proxy:count("LIGHT_COLOR_CHANGED") + w.proxy:count("LIGHT_COLOR_CHANGING"), 0)
  w.proxy:send("ON")
  local on = colored(w)[1] or {}
  T.check("the On carries the held color", near((on.color or {}).x, RED.x), on.color)
  w.restore()
end)

T.section("a hold device lit by another hand while a color is held is told the color it kept, with no report of it")
case(function()
  -- Its pushes carry only what changed, so its on says nothing of the color it lit in, and it can't be read.
  local o = K.copy(K.HOLD)
  o.feedback = { shows = "position", waitMs = 300, refresh = false }
  local w = K.world(o, { split = true }, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.color(w, RED.x, RED.y)
  w.run(1000)
  T.check("the pick is told", near((w.proxy.color or {}).x, RED.x), w.proxy.color)
  w.m:other({ on = true, level = 0.5 })
  w.run(5000)
  T.check("the device lit in the color it kept", near(K.device(w).color.x, GREEN.x, 0.005), K.device(w).color)
  T.check("and the proxy shows it", near((w.proxy.color or {}).x, GREEN.x, 0.005), w.proxy.color)
  w.restore()
end)

T.section("a white on a light with color and CCT goes as a color temperature, clamped to the device's range")
case(function()
  local w = K.world(K.ES, {}, 100)
  local x, y = C4:ColorCCTtoXY(2700)
  K.color(w, x, y, 0, K.CCT)
  local c = (w.m.sent[1] or {}).color or {}
  T.eq("a cct color", c.mode, "cct")
  T.check("at its Kelvin", c.kelvin and math.abs(c.kelvin - 2700) <= 30, c.kelvin)
  w.run(2000)
  w.m.sent = {}
  x, y = C4:ColorCCTtoXY(1500)
  K.color(w, x, y, 0, K.CCT)
  c = (w.m.sent[1] or {}).color or {}
  T.eq("one below the range at its floor", c.kelvin, 2000)
  w.restore()
end)

T.section("a color preset is told with its id and its origin")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.color(w, RED.x, RED.y, 0, K.FULL, { id = 3, origin = 2 })
  w.run(3000)
  local told = w.proxy:last("LIGHT_COLOR_CHANGED") or w.proxy:last("LIGHT_COLOR_CHANGING") or {}
  local id, origin
  for k, v in pairs(told) do
    if k:match("PRESET_ID$") then
      id = v
    elseif k:match("PRESET_ORIGIN$") then
      origin = v
    end
  end
  T.eq("the preset's id and origin", { id, origin }, { 3, 2 })
  w.restore()
end)

T.section("another hand's color is told with no preset id")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.color(w, RED.x, RED.y, 0, K.FULL, { id = 3, origin = 2 })
  w.run(5000)
  w.proxy:mark()
  w.m:other({ color = { x = GREEN.x, y = GREEN.y, mode = "xy" } })
  w.run(2000)
  local told = w.proxy:last("LIGHT_COLOR_CHANGED") or {}
  T.check("told", near(told.LIGHT_COLOR_CURRENT_X, GREEN.x, 0.01), told)
  T.eq("with no preset", told.LIGHT_COLOR_CURRENT_PRESET_ID, nil)
  w.restore()
end)

--------------------------------------------------------------------------------
-- The on modes
--------------------------------------------------------------------------------

T.section("the proxy's setup at start: its Dim-To-Warm and its default rate act before any push")
case(function()
  local Fake = require("light_proxy_fake")
  local w = K.world(K.ES, { setup = Fake.setupFile("setup-607.xml") }, 100)
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  local c = (colored(w)[1] or {}).color or {}
  T.check("a level carries the Dim-To-Warm mix", c.mode == "cct" and c.kelvin ~= nil, c)
  w.run(5000)
  T.eq("and lands", w.proxy.level, 50)
  w.proxy:send("SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 70 })
  T.eq("a target with no rate takes the setup's default", (w.m.sent[#w.m.sent] or {}).transitionMs, 750)
  w.run(5000)
  w.restore()
end)

T.section("an On goes to the brightness on mode's level, else the preset level, and follows the preset's edits")
case(function()
  local w = K.world(K.ES, {}, 0)
  w.proxy:send("SET_PRESET_LEVEL", { LEVEL = 70 })
  w.proxy:send("ON")
  w.run(10000)
  T.eq("an On goes to the preset level", w.proxy.level, 70)
  w.proxy:send("UPDATE_BRIGHTNESS_PRESET", { COMMAND = "ADDED", ID = 4, NAME = "Reading", LEVEL = 35 })
  w.proxy:send("SET_BRIGHTNESS_ON_MODE", { PRESET_ID = 4 })
  w.proxy:send("OFF")
  w.run(10000)
  w.proxy:send("ON")
  w.run(10000)
  T.eq("with an on mode, to its preset's level", w.proxy.level, 35)
  w.proxy:send("UPDATE_BRIGHTNESS_PRESET", { COMMAND = "MODIFIED", ID = 4, NAME = "Reading", LEVEL = 45 })
  w.proxy:send("OFF")
  w.run(10000)
  w.proxy:send("ON")
  w.run(10000)
  T.eq("which follows an edit of the preset", w.proxy.level, 45)
  w.restore()
end)

T.section("removing the on mode's preset sends an On to the preset level, though the removal carries its LEVEL")
case(function()
  local w = K.world(K.ES, {}, 0)
  w.proxy:send("SET_PRESET_LEVEL", { LEVEL = 70 })
  w.proxy:send("UPDATE_BRIGHTNESS_PRESET", { COMMAND = "ADDED", ID = 4, NAME = "Reading", LEVEL = 35 })
  w.proxy:send("SET_BRIGHTNESS_ON_MODE", { PRESET_ID = 4 })
  w.proxy:send("UPDATE_BRIGHTNESS_PRESET", { COMMAND = "REMOVED", ID = 4, NAME = "Reading", LEVEL = 35 })
  w.proxy:send("ON")
  w.run(10000)
  T.eq("an On goes to the preset level", w.proxy.level, 70)
  w.proxy:send("UPDATE_BRIGHTNESS_PRESET", { COMMAND = "ADDED", ID = 4, NAME = "Hall", LEVEL = 20 })
  w.proxy:send("OFF")
  w.run(10000)
  w.proxy:send("ON")
  w.run(10000)
  T.eq("and a new preset under its id does not take it over", w.proxy.level, 70)
  w.restore()
end)

T.section("a Color Agent preset named without coordinates is not the device's preset with the same id")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.color(w, RED.x, RED.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(10000)
  w.proxy:send("ON")
  w.run(10000)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  local sent = #w.m.sent
  w.proxy:send("SET_COLOR_TARGET", { LIGHT_COLOR_TARGET_PRESET_ID = 10, LIGHT_COLOR_TARGET_PRESET_ORIGIN = 2 })
  w.run(3000)
  T.eq("nothing is sent", #w.m.sent, sent)
  T.check("the light keeps its color", near(K.device(w).color.x, GREEN.x, 0.01), K.device(w).color)
  w.restore()
end)

T.section("without Default On, an On with no on mode resumes at the level the device kept")
case(function()
  local o = K.copy(K.HOLD)
  local profile = require("memory_light").profile(o)
  profile.defaultOn = false
  o.profile = profile
  local w = K.world(o, {}, 40)
  w.proxy:send("SET_PRESET_LEVEL", { LEVEL = 90 })
  w.proxy:send("OFF")
  w.run(5000)
  w.proxy:send("ON")
  w.run(5000)
  T.eq("back at 40, not the preset", w.proxy.level, 40)
  w.restore()
end)

T.section("Color On Mode preset: Navigator's On from off lights in it, with no follow-up")
case(function()
  local w = K.world(K.ES, {}, 0)
  K.onMode(w, K.ON_PRESET)
  w.proxy:appOn(100)
  w.run(10)
  local first = colored(w)
  T.eq("the pre-on and the change both carry a color", #first, 2)
  T.check(
    "the preset's, from the first light",
    near(((first[1] or {}).color or {}).x, K.ON_PRESET.x) and near(((first[2] or {}).color or {}).x, K.ON_PRESET.x),
    first
  )
  w.run(5000)
  T.eq("and no color after it", #colored(w), 2)
  T.check("told in it", near((w.proxy.color or {}).x, K.ON_PRESET.x), w.proxy.color)
  w.restore()
end)

T.section("Dim-To-Warm: Navigator's On comes on in the mix for its level, though its follow-up names the On color")
case(function()
  local w = K.world(K.ES, {}, 0)
  K.onMode(w, K.WARM, K.DIM)
  w.proxy:mark()
  w.proxy:appOn(60)
  w.run(5000)
  local x, y =
    C4:ColorCCTtoXY(C4:ColorXYtoCCT(K.DIM.x + (K.WARM.x - K.DIM.x) * 0.6, K.DIM.y + (K.WARM.y - K.DIM.y) * 0.6))
  local told = w.proxy:last("LIGHT_COLOR_CHANGED") or {}
  T.check(
    "told the mix at 60",
    near(tonumber(told.LIGHT_COLOR_CURRENT_X), x, 0.003) and near(tonumber(told.LIGHT_COLOR_CURRENT_Y), y, 0.003),
    told
  )
  T.eq("as a color temperature", tonumber(told.LIGHT_COLOR_CURRENT_COLOR_MODE), 1)
  T.check("and the device is in it", near(K.device(w).color.x, x, 0.01), K.device(w).color)
  T.eq("at 60", w.proxy.level, 60)
  w.restore()
end)

T.section("Previous: an On from off comes on in the color it was last on in")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.onMode(w, { id = 10, origin = 1, x = 0, y = 0 })
  w.m.sent = {}
  w.proxy:send("ON")
  w.run(10)
  local first = w.m.sent[#w.m.sent] or {}
  T.check("the On names the previous color", near((first.color or {}).x, GREEN.x, 0.01), first.color)
  w.run(3000)
  T.check("and the device comes on in it", near(K.device(w).color.x, GREEN.x, 0.01), K.device(w).color)
  w.restore()
end)

local TOP, PRESS, RELEASE_HOLD = 0, 1, 0

--- A hold on the Top button from off, let go part way up its ramp.
--- @param w MemoryWorld
local function holdUpFromOff(w)
  w.proxy:send("SET_HOLD_RATE_UP", { RATE = 5000 })
  K.button(w, TOP, PRESS)
  w.run(1500)
  K.button(w, TOP, RELEASE_HOLD)
  w.run(3000)
end

--- Dim-To-Warm's mix at a C4 level, as a color temperature.
--- @param level number
--- @return number x
--- @return number y
local function mix(level)
  local b = level / 100
  return C4:ColorCCTtoXY(C4:ColorXYtoCCT(K.DIM.x + (K.WARM.x - K.DIM.x) * b, K.DIM.y + (K.WARM.y - K.DIM.y) * b))
end

T.section("Color On Mode preset: a hold from off let go part way is in the preset's color, not one on the way to it")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.onMode(w, K.ON_PRESET)
  holdUpFromOff(w)
  local level = w.proxy.level
  T.check("it stops part way up", level > 0 and level < 100, level)
  local c = w.proxy.color or {}
  T.check("told in the preset's color", near(c.x, K.ON_PRESET.x, 0.003) and near(c.y, K.ON_PRESET.y, 0.003), c)
  T.check("and the device is in it", near(K.device(w).color.x, K.ON_PRESET.x, 0.01), K.device(w).color)
  w.restore()
end)

T.section("a walked light: a hold from off lights in the preset's color with its first step")
case(function()
  local w = K.world(K.WALK, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.onMode(w, K.ON_PRESET)
  w.m.sent = {}
  holdUpFromOff(w)
  local first = w.m.sent[1] or {}
  T.check(
    "the first step carries the preset's color",
    first.on and first.setsColor and near((first.color or {}).x, K.ON_PRESET.x, 0.01),
    first
  )
  local c = w.proxy.color or {}
  T.check("told in it at the stop", near(c.x, K.ON_PRESET.x, 0.003) and near(c.y, K.ON_PRESET.y, 0.003), c)
  T.check("and the device is in it", near(K.device(w).color.x, K.ON_PRESET.x, 0.01), K.device(w).color)
  w.restore()
end)

T.section("a light that fades itself with no pre-on: a hold from off let go part way is in the preset's color")
case(function()
  local o = K.copy(K.ES)
  o.fade = { kind = "device", curve = "linear", preOn = false }
  local w = K.world(o, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.onMode(w, K.ON_PRESET)
  w.m.sent = {}
  holdUpFromOff(w)
  T.eq("no pre-on", #w.m:sentOf("preOn"), 0)
  local stop = w.m:sentOf("stop")[1] or {}
  T.check("the stop sends the preset's color", stop.setsColor and near((stop.color or {}).x, K.ON_PRESET.x, 0.01), stop)
  local level = w.proxy.level
  T.check("it stops part way up", level > 0 and level < 100, level)
  local c = w.proxy.color or {}
  T.check("told in the preset's color", near(c.x, K.ON_PRESET.x, 0.003) and near(c.y, K.ON_PRESET.y, 0.003), c)
  T.check("and the device is in it", near(K.device(w).color.x, K.ON_PRESET.x, 0.01), K.device(w).color)
  w.restore()
end)

T.section("a light that runs its own fades: an On from off under a preset fades from the color kept, told once")
case(function()
  local w = K.world(K.OWN, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.onMode(w, K.ON_PRESET)
  w.proxy:mark()
  w.proxy:send("ON")
  w.run(5000)
  local changing = w.proxy:last("LIGHT_COLOR_CHANGING") or {}
  T.check(
    "CHANGING from the color kept, where the device starts",
    near(tonumber(changing.LIGHT_COLOR_CURRENT_X), GREEN.x, 0.01),
    changing
  )
  T.eq("one CHANGED", w.proxy:count("LIGHT_COLOR_CHANGED"), 1)
  T.check("in the preset's color", near((w.proxy.color or {}).x, K.ON_PRESET.x, 0.003), w.proxy.color)
  w.restore()
end)

local BLUE = { x = 0.15, y = 0.06 }

--- A light left green and turned off, 1 s into a scene step that lights it to 60 in blue over 3 s.
--- @param o table
--- @return MemoryWorld
local function sceneFromOff(o)
  local w = K.world(o, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.scene(w, 9, { { level = 60, color = BLUE, rate = 3000 } })
  w.proxy:mark()
  w.m.sent = {}
  w.proxy:send("ACTIVATE_SCENE", { SCENE_ID = 9 })
  w.run(1000)
  return w
end

T.section("a scene step in a color lights a light from off in that color, not one on the way from the color kept")
for _, base in ipairs({ { "a walked light", K.WALK }, { "a light with a pre-on", K.ES } }) do
  case(function()
    local w = sceneFromOff(base[2])
    local first = w.m.sent[1] or {}
    T.check(
      base[1] .. ": its first command carries the step's color",
      first.on and first.setsColor and near((first.color or {}).x, BLUE.x, 0.01),
      first
    )
    T.check(base[1] .. ": the device is in it part way up", near(K.device(w).color.x, BLUE.x, 0.01), K.device(w).color)
    T.eq(base[1] .. ": no color CHANGING", w.proxy:count("LIGHT_COLOR_CHANGING"), 0)
    w.run(10000)
    T.check(base[1] .. ": told in it", near((w.proxy.color or {}).x, BLUE.x, 0.003), w.proxy.color)
    w.restore()
  end)
end

local NO_PRE_ON = K.copy(K.ES)
NO_PRE_ON.fade = { kind = "device", curve = "linear", preOn = false }

T.section("a light that fades itself from dark: a scene step from off fades from the color kept, as the device does")
for _, base in ipairs({ { "with no pre-on", NO_PRE_ON }, { "running its own fades", K.OWN } }) do
  case(function()
    local w = sceneFromOff(base[2])
    local changing = w.proxy:last("LIGHT_COLOR_CHANGING") or {}
    T.check(
      base[1] .. ": CHANGING from the color kept",
      near(tonumber(changing.LIGHT_COLOR_CURRENT_X), GREEN.x, 0.01),
      changing
    )
    w.run(10000)
    T.check(base[1] .. ": told in the step's color", near((w.proxy.color or {}).x, BLUE.x, 0.003), w.proxy.color)
    T.check(base[1] .. ": and the device is in it", near(K.device(w).color.x, BLUE.x, 0.01), K.device(w).color)
    w.restore()
  end)
end

--- A rated level from off under `preset`, and 20 ms on the proxy's copy of its color at the same rate, as
--- programming's level sends under a Color On Mode.
--- @param w MemoryWorld
--- @param preset KitPreset
--- @return integer before Commands sent before the copy.
--- @return integer after Commands sent once the copy is handled.
local function onThenCopy(w, preset)
  K.onMode(w, preset)
  w.m.sent = {}
  K.target(w, 100, 4000)
  w.run(20)
  local before = #w.m.sent
  K.color(w, preset.x, preset.y, 4000, preset.mode, preset)
  return before, #w.m.sent
end

local NO_PRE_ON = K.copy(K.ES)
NO_PRE_ON.fade = { kind = "device", curve = "linear", preOn = false }

T.section("the proxy's copy of a rated On's color, with the light lit in it, puts nothing more out")
local OTHER, SAME = { "off in another color", GREEN }, { "off in the preset's color", RED }
-- A light that runs its own fades and was off in another color still takes the copy: its own change gets the color
-- there sooner than the On's.
for _, light in ipairs({
  { "a light with a pre-on", K.ES, { OTHER, SAME } },
  { "a light that fades itself with no pre-on", NO_PRE_ON, { OTHER, SAME } },
  { "a walked light", K.WALK, { OTHER, SAME } },
  { "a light that runs its own fades", K.OWN, { SAME } },
}) do
  for _, kept in ipairs(light[3]) do
    local name = light[1] .. ", " .. kept[1]
    case(function()
      local w = K.world(light[2], {}, 100)
      K.color(w, kept[2].x, kept[2].y)
      w.run(3000)
      w.proxy:send("OFF")
      w.run(3000)
      local before, after = onThenCopy(w, K.ON_PRESET)
      T.eq(name .. ": nothing goes out for the copy", after, before)
      w.run(5000)
      T.check(name .. ": told in the preset", near((w.proxy.color or {}).x, K.ON_PRESET.x, 0.003), w.proxy.color)
      T.check(name .. ": and the device is in it", near(K.device(w).color.x, K.ON_PRESET.x, 0.01), K.device(w).color)
      w.restore()
    end)
  end
end

T.section("the proxy's copy of a rated On's white off the curve puts nothing more out")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  local before, after = onThenCopy(w, K.WARM)
  T.eq("nothing goes out for the copy", after, before)
  w.restore()
end)

T.section("a light that fades itself with no pre-on: after the copy, a stop part way still sends the preset's color")
case(function()
  local w = K.world(NO_PRE_ON, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  onThenCopy(w, K.ON_PRESET)
  w.run(1500)
  w.proxy:send("SET_BRIGHTNESS_STOP")
  w.run(3000)
  local stop = w.m:sentOf("stop")[1] or {}
  T.check("the stop sends the preset's color", stop.setsColor and near((stop.color or {}).x, K.ON_PRESET.x, 0.01), stop)
  local level = w.proxy.level
  T.check("it stops part way up", level > 0 and level < 100, level)
  T.check("and the device is in the preset", near(K.device(w).color.x, K.ON_PRESET.x, 0.01), K.device(w).color)
  w.restore()
end)

T.section("Dim-To-Warm: a hold from off starts at the Dim color, whatever color the light kept, and stops in the mix")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.onMode(w, K.WARM, K.DIM)
  -- A color picked in an on cycle holds through its off, so the light keeps it rather than the Dim color.
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  w.m.sent = {}
  holdUpFromOff(w)
  local pre = w.m:sentOf("preOn")[1] or {}
  T.check("the pre-on lights it in the Dim color", pre.setsColor and near((pre.color or {}).x, K.DIM.x, 0.01), pre)
  local level = w.proxy.level
  T.check("it stops part way up", level > 0 and level < 100, level)
  local x, y = mix(level)
  local c = w.proxy.color or {}
  T.check("told in the mix for that level", near(c.x, x, 0.005) and near(c.y, y, 0.005), c)
  T.check("and the device is in it", near(K.device(w).color.x, x, 0.01), K.device(w).color)
  w.restore()
end)

-- A bulb that fades itself with no pre-on and drops a color sent with an off or while off.
local HOLD_NO_PRE_ON = K.copy(K.ES)
HOLD_NO_PRE_ON.fade = { kind = "device", curve = "linear", preOn = false }
HOLD_NO_PRE_ON.colorWhileOff = "hold"

T.section("a hold device under Dim-To-Warm: an off sends no color and tells the Dim color once")
case(function()
  local w = K.world(HOLD_NO_PRE_ON)
  K.onMode(w, K.WARM, K.DIM)
  K.target(w, 25)
  w.run(5000)
  local kept = K.device(w).color
  w.proxy:mark()
  w.m.sent = {}
  w.proxy:send("OFF")
  w.run(5000)
  local off = w.m.sent[1] or {}
  T.check("the off sends no color", off.on == false and not off.setsColor, off)
  T.eq("the device drops none", w.device.droppedColors, 0)
  T.check("and keeps the mix", near(K.device(w).color.x, kept.x, 0.005), K.device(w).color)
  w.light:report({ kind = "push", on = false, color = { x = kept.x, y = kept.y, mode = "xy" } })
  w.run(3000)
  T.eq("the proxy is told one color, its report while off none", w.proxy:count("LIGHT_COLOR_CHANGED"), 1)
  T.check("the Dim color", near((w.proxy.color or {}).x, K.DIM.x, 0.005), w.proxy.color)
  w.m.sent = {}
  holdUpFromOff(w)
  local on = colored(w)[1] or {}
  T.check("the On carries a color", on.on and on.setsColor, on)
  local level = w.proxy.level
  T.check("it stops part way up", level > 0 and level < 100, level)
  local x, y = mix(level)
  local c = w.proxy.color or {}
  T.check("told in the mix for that level", near(c.x, x, 0.005) and near(c.y, y, 0.005), c)
  T.check("and the device is in it", near(K.device(w).color.x, x, 0.01), K.device(w).color)
  w.restore()
end)

T.section("a hold device off under Dim-To-Warm part way through a scene's color fade: its positions tell nothing")
case(function()
  -- It reports where it is and is read at a deadline, and its color fade runs on after the off. The scene's color
  -- is the On color, so the off goes to the Dim color.
  local o = K.copy(K.ES)
  o.colorWhileOff = "hold"
  o.cct = nil
  o.feedback = { shows = "position", waitMs = 300, refresh = true }
  local w = K.world(o, { answers = true, latency = 20, pushEveryMs = 250 }, 0)
  local dim = { id = 2, origin = 1, x = 0.15, y = 0.06 }
  local on = { id = 1, origin = 1, x = 0.61, y = 0.31 }
  K.onMode(w, on, dim)
  w.proxy:send("SET_LEVEL", { LEVEL = 60 })
  w.run(5000)
  K.scene(w, 1, { { level = 100, color = { x = on.x, y = on.y }, rate = 2000 } })
  w.proxy:send("ACTIVATE_SCENE", { SCENE_ID = 1 })
  w.run(1100)
  w.proxy:mark()
  w.proxy:send("SET_LEVEL", { LEVEL = 0 })
  w.run(5000)
  T.eq("the proxy is told one color", w.proxy:count("LIGHT_COLOR_CHANGED"), 1)
  T.check("the Dim color", near((w.proxy.color or {}).x, dim.x, 0.005), w.proxy.color)
  w.restore()
end)

T.section("a hold device fading itself to off: a lit report of the color it kept on its way down is no news")
case(function()
  local o = K.copy(K.OWN)
  o.colorWhileOff = "hold"
  o.feedback = { shows = "position", waitMs = 5000, refresh = true }
  local w = K.world(o)
  K.onMode(w, K.WARM, K.DIM)
  K.target(w, 25)
  w.run(5000)
  local kept = K.device(w).color
  w.proxy:mark()
  w.proxy:send("OFF")
  w.run(80)
  w.light:report({ kind = "push", on = true, level = 0.25, color = { x = kept.x, y = kept.y, mode = "xy" } })
  w.run(5000)
  T.eq("the proxy is told one color", w.proxy:count("LIGHT_COLOR_CHANGED"), 1)
  T.check("the Dim color", near((w.proxy.color or {}).x, K.DIM.x, 0.005), w.proxy.color)
  w.proxy:mark()
  w.light:report({ kind = "push", on = true, level = 0.5, color = { x = GREEN.x, y = GREEN.y, mode = "xy" } })
  w.run(3000)
  T.check(
    "once off, another hand's on in its own color is news",
    near((w.proxy.color or {}).x, GREEN.x, 0.005),
    w.proxy.color
  )
  w.restore()
end)

T.section("a hold device lit again before its off answers: the color it kept, in that late answer, is history")
for _, shows in ipairs({ "target", "position" }) do
  case(function()
    local o = K.copy(K.OWN)
    o.colorWhileOff = "hold"
    o.feedback = { shows = shows, waitMs = 300, refresh = true }
    local w = K.world(o)
    K.onMode(w, K.WARM, K.DIM)
    K.target(w, 100)
    w.run(5000)
    local kept = K.device(w).color
    w.proxy:send("OFF")
    w.run(5000)
    w.proxy:send("OFF")
    w.run(18)
    w.proxy:mark()
    w.m.sent = {}
    w.proxy:send("SET_LEVEL", { LEVEL = 41 })
    local on = (colored(w)[1] or {}).color or {}
    w.run(62)
    w.light:report({ kind = "push", on = false, color = { x = kept.x, y = kept.y, mode = "xy" } })
    w.run(5000)
    T.eq(shows .. ": the proxy is told one color", w.proxy:count("LIGHT_COLOR_CHANGED"), 1)
    T.eq(shows .. ": and one level", w.proxy:count("LIGHT_BRIGHTNESS_CHANGED"), 1)
    T.check(shows .. ": the On's", near((w.proxy.color or {}).x, on.x or 0, 0.005), w.proxy.color)
    w.restore()
  end)
end

T.section("a hold device fading itself on to a held color: its positions from the color it kept are no news")
for _, by in ipairs({ "ours", "another hand's" }) do
  case(function()
    -- It kept the color it was last lit in, or one another hand gave it while off, which a light that can't be
    -- read reports in a frame of its own. Then the color held is the one it was lit in.
    local other = by ~= "ours"
    local held = other and GREEN or RED
    local o = K.copy(K.OWN)
    o.dims = false
    o.colorWhileOff = "hold"
    o.fade = { kind = "own", own = { onMs = 1000, offMs = 0, changeMs = 0 } }
    o.feedback = { shows = "position", waitMs = other and 300 or 400, refresh = not other }
    local w = K.world(o, { latency = other and 20 or 150, pushEveryMs = 250, split = other }, 100)
    K.color(w, GREEN.x, GREEN.y)
    w.run(3000)
    w.proxy:send("OFF")
    w.run(3000)
    K.color(w, held.x, held.y)
    w.run(1000)
    if other then
      w.m:other({ color = { x = 0.15, y = 0.06, mode = "xy" } })
      w.run(1000)
    end
    w.proxy:mark()
    w.proxy:send("ON")
    w.run(5000)
    T.eq(by .. ": the color is told once", w.proxy:count("LIGHT_COLOR_CHANGED"), 1)
    T.check(by .. ": the one held", near((w.proxy.color or {}).x, held.x, 0.005), w.proxy.color)
    T.check(by .. ": and the device is in it", near(K.device(w).color.x, held.x, 0.005), K.device(w).color)
    w.restore()
  end)
end

T.section("a hold device with no pre-on: a color picked while off, held, is where a hold from off stops")
case(function()
  local w = K.world(HOLD_NO_PRE_ON, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.color(w, RED.x, RED.y)
  w.run(1000)
  w.m.sent = {}
  holdUpFromOff(w)
  local stop = w.m:sentOf("stop")[1] or {}
  T.check("the stop sends the color", stop.setsColor and near((stop.color or {}).x, RED.x, 0.01), stop)
  local level = w.proxy.level
  T.check("it stops part way up", level > 0 and level < 100, level)
  T.check("told in it", near((w.proxy.color or {}).x, RED.x, 0.003), w.proxy.color)
  T.check("and the device is in it", near(K.device(w).color.x, RED.x, 0.01), K.device(w).color)
  w.restore()
end)

T.section("Dim-To-Warm: each level carries the mix between the Dim and On colors, as a color temperature")
case(function()
  local w = K.world(K.ES)
  K.dimToWarm(w, 100)
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  local c = (colored(w)[1] or {}).color or {}
  local x, y =
    C4:ColorCCTtoXY(C4:ColorXYtoCCT(K.DIM.x + (K.WARM.x - K.DIM.x) * 0.5, K.DIM.y + (K.WARM.y - K.DIM.y) * 0.5))
  T.check("half way, on the line of whites", c.mode == "cct" and near(c.x, x, 0.003) and near(c.y, y, 0.003), c)
  w.run(5000)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.m.sent = {}
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  -- A color set in an on cycle is a pick until the next off, so the mix waits for it.
  T.eq("a color set is a pick: the next level brings no mix", #colored(w), 0)
  w.run(5000)
  w.proxy:send("OFF")
  w.run(5000)
  w.proxy:send("ON")
  w.run(5000)
  w.m.sent = {}
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  T.eq("after the off, a level brings the mix again", #colored(w), 1)
  w.run(5000)
  w.restore()
end)

T.section("Dim-To-Warm with the On and Dim colors the same: a level fade tells no color event")
for _, base in ipairs({ K.ES, K.ZB, K.WALK }) do
  for _, pair in ipairs({
    { name = "a white", on = K.WARM, dim = { id = 2, origin = 1, x = K.WARM.x, y = K.WARM.y, mode = K.CCT } },
    { name = "a full color", on = K.ON_PRESET, dim = { id = 2, origin = 1, x = K.ON_PRESET.x, y = K.ON_PRESET.y } },
  }) do
    case(function()
      local w = K.world(base)
      K.dimToWarm(w, 100, pair.on, pair.dim)
      K.target(w, 30, 3000)
      w.run(1500)
      K.target(w, 80, 3000)
      w.run(20000)
      T.eq(pair.name .. ": no color CHANGING", w.proxy:count("LIGHT_COLOR_CHANGING"), 0)
      T.eq(pair.name .. ": no color CHANGED", w.proxy:count("LIGHT_COLOR_CHANGED"), 0)
      T.check(pair.name .. ": while the level moved", w.proxy:count("LIGHT_BRIGHTNESS_CHANGING") > 0)
      w.restore()
    end)
  end
end
case(function()
  local w = K.world(K.ES)
  K.dimToWarm(w, 100)
  K.target(w, 30, 3000)
  w.run(20000)
  T.check("the control: On and Dim apart, the fade tells its color", w.proxy:count("LIGHT_COLOR_CHANGING") > 0)
  w.restore()
end)

T.section("the walk under Dim-To-Warm: the color fades straight to the mix at the target, and lands there")
case(function()
  local w = K.world(K.WALK)
  K.dimToWarm(w, 100)
  K.target(w, 20, 1000)
  w.run(3000)
  local steps = colored(w)
  local last = steps[#steps]
  local want = w.light.motion.color
  T.check(
    "the last step lands the color the walk was heading for, exactly",
    last ~= nil and want ~= nil and math.abs(last.color.x - want.x) <= 1e-9 and math.abs(last.color.y - want.y) <= 1e-9,
    { last = last and last.color, want = want }
  )
  w.restore()
end)

T.section("colorUnchosen: Previous On's color, and a level change's Dim-To-Warm color, but not an on's")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.color(w, GREEN.x, GREEN.y)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.onMode(w, { id = 10, origin = 1, x = 0, y = 0 })
  w.m.sent = {}
  K.target(w, 80, 4000)
  local on = w.m.sent[#w.m.sent] or {}
  T.eq("Previous On's color is unchosen", on.colorUnchosen, true)
  w.run(1000)
  w.m.sent = {}
  w.proxy:send("SET_BRIGHTNESS_STOP")
  T.eq("and so is its stop", (w.m:sentOf("stop")[1] or {}).colorUnchosen, true)
  w.restore()
end)
case(function()
  local w = K.world(K.ES, {}, 0)
  K.onMode(w, K.WARM, K.DIM)
  K.target(w, 80, 4000)
  local chosen = 0
  for _, c in ipairs(w.m.sent) do
    if c.colorUnchosen then
      chosen = chosen + 1
    end
  end
  T.eq("an on's Dim-To-Warm color is no unchosen color", chosen, 0)
  w.run(6000)
  w.m.sent = {}
  K.target(w, 20, 4000)
  w.run(1000)
  w.m.sent = {}
  w.proxy:send("SET_BRIGHTNESS_STOP")
  T.eq("a level change's mix is: its stop says so", (w.m:sentOf("stop")[1] or {}).colorUnchosen, true)
  w.restore()
end)

--------------------------------------------------------------------------------
-- The picks
--------------------------------------------------------------------------------

T.section("DRV-163: a color picked while off is the next On's, over Dim-To-Warm, until the light is off again")
case(function()
  local w = K.world(K.ES, {}, 0)
  K.onMode(w, K.WARM, K.DIM)
  K.color(w, GREEN.x, GREEN.y)
  w.run(1000)
  w.m.sent = {}
  w.proxy:send("ON")
  local on = colored(w)
  T.check("the On comes on in the pick", #on == 0 or near(((on[#on] or {}).color or {}).x, GREEN.x, 0.01), on)
  w.run(5000)
  w.m.sent = {}
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  T.eq("a level in that on cycle brings no mix", #colored(w), 0)
  w.run(5000)
  w.proxy:send("OFF")
  w.run(5000)
  w.m.sent = {}
  w.proxy:send("ON")
  T.eq("the next on cycle takes Dim-To-Warm again", #colored(w), 1)
  w.run(5000)
  w.restore()
end)

T.section("a color set while off stays a pick when another client turns the light on")
case(function()
  local w = K.world(K.ES, {}, 0)
  K.onMode(w, K.WARM, K.DIM)
  K.color(w, GREEN.x, GREEN.y)
  w.run(2000)
  w.m:other({ on = true, level = 1 })
  w.run(2000)
  w.m.sent = {}
  w.proxy:mark()
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  w.run(5000)
  T.eq("the level sends no color", #colored(w), 0)
  T.eq("and tells none", w.proxy:count("LIGHT_COLOR_CHANGED") + w.proxy:count("LIGHT_COLOR_CHANGING"), 0)
  w.restore()
end)

T.section("a color set during a fade to off is a pick until that off")
case(function()
  local w = K.world(K.ES, {}, 100)
  K.onMode(w, K.WARM, K.DIM)
  w.proxy:send("SET_LEVEL", { LEVEL = 100 })
  w.run(5000)
  K.target(w, 0, 4000)
  w.run(1000)
  K.color(w, GREEN.x, GREEN.y)
  w.run(500)
  w.m.sent = {}
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  local mixed = 0
  for _, c in ipairs(colored(w)) do
    if not near(c.color and c.color.x, GREEN.x, 0.01) then
      mixed = mixed + 1
    end
  end
  T.eq("the level before the off sends no Dim-To-Warm color", mixed, 0)
  w.run(5000)
  w.restore()
end)

T.section("Dim-To-Warm: a color picked while on stays through every level command until the light goes off")
for _, base in ipairs({ K.ZB, K.ES }) do
  case(function()
    local w = K.world(base, {}, 0)
    K.onMode(w, K.WARM, K.DIM)
    w.proxy:send("ON")
    w.run(15000)
    K.color(w, GREEN.x, GREEN.y)
    w.run(15000)
    local steps = {
      {
        "Set Level",
        function()
          w.proxy:send("SET_LEVEL", { LEVEL = 50 })
        end,
      },
      {
        "a rated dim",
        function()
          K.target(w, 10, 4000)
        end,
      },
      {
        "Ramp To Level",
        function()
          w.proxy:send("RAMP_TO_LEVEL", { LEVEL = 30, TIME = 2000 })
        end,
      },
      {
        "a held Toggle",
        function()
          K.button(w, 2, 1)
          w.run(1000)
          K.button(w, 2, 0)
        end,
      },
      {
        "a scene step that sets a level alone",
        function()
          K.scene(w, 7, { { level = 40, rate = 1000 } })
          w.proxy:send("ACTIVATE_SCENE", { SCENE_ID = 7 })
        end,
      },
      {
        "On",
        function()
          w.proxy:send("ON")
        end,
      },
    }
    for _, s in ipairs(steps) do
      w.m.sent = {}
      w.proxy:mark()
      s[2]()
      w.run(15000)
      T.eq(s[1] .. ": no color sent", #colored(w), 0)
      T.eq(s[1] .. ": none told", w.proxy:count("LIGHT_COLOR_CHANGED") + w.proxy:count("LIGHT_COLOR_CHANGING"), 0)
    end
    w.restore()
  end)
end

T.section("Dim-To-Warm: with nothing picked, a scene step that sets a level alone takes the mix")
case(function()
  local w = K.world(K.ES, {}, 0)
  K.onMode(w, K.WARM, K.DIM)
  w.proxy:send("ON")
  w.run(15000)
  w.m.sent = {}
  K.scene(w, 7, { { level = 40, rate = 1000 } })
  w.proxy:send("ACTIVATE_SCENE", { SCENE_ID = 7 })
  w.run(15000)
  T.eq("the step sends the mix", #colored(w), 1)
  w.restore()
end)

--------------------------------------------------------------------------------
-- Dim-To-Warm and a light showing another color
--------------------------------------------------------------------------------

-- Composer's default: 3200 K at both ends.
local ON_3200, DIM_3200 = { id = 1, origin = 1, mode = K.CCT }, { id = 2, origin = 1, mode = K.CCT }
ON_3200.x, ON_3200.y = Color.kelvinToXY(3200)
DIM_3200.x, DIM_3200.y = ON_3200.x, ON_3200.y

local DIM_TO_WARMS = {
  { name = "3200 K at both ends", on = ON_3200, dim = DIM_3200 },
  { name = "On and Dim apart", on = K.WARM, dim = K.DIM },
}
local LIGHTS = {
  { name = "a light that fades itself", o = K.ES },
  { name = "a light read back as it fades", o = K.ZB },
  { name = "a walked light", o = K.WALK },
  { name = "a light with its own fades that holds a color while off", o = K.HOLD },
}

--- The proxy shows Dim-To-Warm's color for the level it shows, and the device is in it.
--- @param name string
--- @param w MemoryWorld
--- @param on KitPreset
--- @param dim KitPreset
local function inMix(name, w, on, dim)
  local b = w.proxy.level / 100
  local mix = { x = dim.x + (on.x - dim.x) * b, y = dim.y + (on.y - dim.y) * b, mode = "cct" }
  local want = Color.forDevice(mix, w.m:declaration()) or {}
  local told, shown = w.proxy.color or {}, K.device(w).color
  T.check(name .. ": the proxy shows the mix", near(told.x, want.x, 0.006) and near(told.y, want.y, 0.006), told)
  T.check(name .. ": and the device is in it", near(shown.x, want.x, 0.006) and near(shown.y, want.y, 0.006), shown)
end

--- Colors Dim-To-Warm doesn't give, as a light with these facts shows them.
--- @param o MemoryOptions
--- @return {name: string, color: LightColor}[]
local function others(o)
  local x, y = Color.kelvinToXY(5000)
  local white = { x = x, y = y, mode = "cct", kelvin = 5000 }
  return {
    { name = "green", color = { x = GREEN.x, y = GREEN.y, mode = "xy" } },
    { name = "5000 K", color = o.cct and white or { x = x, y = y, mode = "xy" } },
  }
end

--- Levels while on, then an off: none changes the color, at the device or as told.
--- @param name string
--- @param w MemoryWorld
--- @param color LightColor
local function keepsColor(name, w, color)
  for _, s in ipairs({
    {
      "Set Level",
      function()
        w.proxy:send("SET_LEVEL", { LEVEL = 30 })
      end,
    },
    {
      "a rated level up",
      function()
        K.target(w, 80, 2000)
      end,
    },
    {
      "On",
      function()
        w.proxy:send("ON")
      end,
    },
    {
      "a hold down",
      function()
        K.button(w, 1, 1)
        w.run(1500)
        K.button(w, 1, 0)
      end,
    },
    {
      "an off",
      function()
        w.proxy:send("OFF")
      end,
    },
  }) do
    w.m.sent = {}
    w.proxy:mark()
    s[2]()
    w.run(15000)
    T.check(name .. ": " .. s[1] .. " is sent", #w.m.sent > 0)
    T.eq(name .. ": " .. s[1] .. " sends no color", #colored(w), 0)
    local told = w.proxy:count("LIGHT_COLOR_CHANGED") + w.proxy:count("LIGHT_COLOR_CHANGING")
    T.eq(name .. ": " .. s[1] .. " tells none", told, 0)
    T.check(name .. ": " .. s[1] .. " leaves the device in it", near(K.device(w).color.x, color.x, 0.006))
  end
end

--- A color set from Control4.
--- @param w MemoryWorld
--- @param color LightColor
local function pick(w, color)
  K.color(w, color.x, color.y, 0, color.mode == "cct" and K.CCT or K.FULL)
  w.run(5000)
end

--- How a light comes to show a color with no pick of it held.
--- @type {name: string, show: fun(w: MemoryWorld, color: LightColor)}[]
local ways = {
  {
    name = "set by another hand",
    show = function(w, color)
      w.m:other({ color = color })
      w.run(5000)
    end,
  },
  {
    name = "picked, then the driver reloads",
    show = function(w, color)
      pick(w, color)
      w.restart()
      w.run(5000)
    end,
  },
  {
    name = "picked, then the light drops off and comes back",
    show = function(w, color)
      pick(w, color)
      w.m:drop()
      w.run(60000)
      w.m:back()
      w.run(5000)
    end,
  },
  {
    name = "picked, then Reset Driver",
    show = function(w, color)
      pick(w, color)
      w.light:reset()
      w.run(1000)
      w.m:connect()
      w.run(5000)
    end,
  },
  {
    name = "set by another hand while the light is away",
    show = function(w, color)
      w.m:drop()
      w.run(1000)
      w.device:set({ color = color })
      w.m:back()
      w.run(5000)
    end,
  },
  {
    name = "set with the level by a scene",
    show = function(w, color)
      local mode = color.mode == "cct" and K.CCT or K.FULL
      K.scene(w, 7, { { level = 60, color = { x = color.x, y = color.y, mode = mode } } })
      w.proxy:send("ACTIVATE_SCENE", { SCENE_ID = 7 })
      w.run(5000)
    end,
  },
}

for _, way in ipairs(ways) do
  T.section("Dim-To-Warm: a color " .. way.name .. " stays until the light is off, and the next On is the mix again")
  for _, light in ipairs(LIGHTS) do
    for _, mode in ipairs(DIM_TO_WARMS) do
      for _, other in ipairs(others(light.o)) do
        case(function()
          local name = light.name .. ", " .. mode.name .. ", " .. other.name
          local w = K.world(light.o)
          K.dimToWarm(w, 70, mode.on, mode.dim)
          way.show(w, other.color)
          T.check(name .. ": the proxy shows it", near((w.proxy.color or {}).x, other.color.x, 0.006), w.proxy.color)
          keepsColor(name, w, other.color)
          w.proxy:send("SET_LEVEL", { LEVEL = 100 })
          w.run(15000)
          w.proxy:send("SET_LEVEL", { LEVEL = 20 })
          w.run(15000)
          inMix(name .. ", on again", w, mode.on, mode.dim)
          w.restore()
        end)
      end
    end
  end
end

T.section("Dim-To-Warm goes on after a reload, an outage, another hand's level or on, and a stop part way")
do
  --- @type {name: string, run: fun(w: MemoryWorld)}[]
  local events = {
    {
      name = "a reload",
      run = function(w)
        w.restart()
      end,
    },
    {
      name = "an outage",
      run = function(w)
        w.m:drop()
        w.run(60000)
        w.m:back()
      end,
    },
    {
      name = "an outage in which another hand dims it",
      run = function(w)
        w.m:drop()
        w.device:set({ level = 0.15 })
        w.m:back()
      end,
    },
    {
      name = "another hand's level",
      run = function(w)
        w.m:other({ level = 0.2 })
      end,
    },
    {
      name = "another hand's off and on",
      run = function(w)
        w.m:other({ on = false })
        w.run(5000)
        w.m:other({ on = true, level = 0.5 })
      end,
    },
    {
      name = "Control4's off, then another hand's on",
      run = function(w)
        w.proxy:send("OFF")
        w.run(9000)
        w.m:other({ on = true, level = 0.6 })
      end,
    },
    {
      name = "Control4's off, a reload, then another hand's on",
      run = function(w)
        w.proxy:send("OFF")
        w.run(9000)
        w.restart()
        w.run(5000)
        w.m:other({ on = true, level = 0.6 })
      end,
    },
    {
      name = "Control4's slow off, then another hand's on",
      run = function(w)
        K.target(w, 0, 3000)
        w.run(12000)
        w.m:other({ on = true, level = 0.6 })
      end,
    },
    {
      name = "an outage part way through a slow level",
      run = function(w)
        K.target(w, 10, 12000)
        w.run(3000)
        w.m:drop()
        w.run(2000)
        w.m:back()
        w.run(15000)
      end,
    },
    {
      name = "a reload part way through a level",
      run = function(w)
        K.target(w, 10, 4000)
        w.run(2000)
        w.restart()
      end,
    },
    {
      name = "a level stopped part way",
      run = function(w)
        K.target(w, 10, 4000)
        w.run(2000)
        w.proxy:send("SET_BRIGHTNESS_STOP")
      end,
    },
    {
      name = "a hold from off let go part way",
      run = function(w)
        w.proxy:send("OFF")
        w.run(5000)
        holdUpFromOff(w)
      end,
    },
  }
  -- Ends far apart, so a color part way through a fade is well off the line of whites.
  local cool, warm = { id = 1, origin = 1, mode = K.CCT }, { id = 2, origin = 1, mode = K.CCT }
  cool.x, cool.y = Color.kelvinToXY(6500)
  warm.x, warm.y = Color.kelvinToXY(2000)
  local rgb = K.copy(K.ES)
  rgb.cct = nil
  for _, light in ipairs({
    LIGHTS[1],
    LIGHTS[2],
    LIGHTS[3],
    LIGHTS[4],
    { name = "a light with color and no color temperature", o = rgb },
  }) do
    for _, event in ipairs(events) do
      case(function()
        local name = light.name .. ", " .. event.name
        local w = K.world(light.o)
        K.dimToWarm(w, 90, cool, warm)
        event.run(w)
        w.run(10000)
        -- The second level overtakes the first part way.
        for _, level in ipairs({ 60, 25 }) do
          w.m.sent = {}
          K.target(w, level, 3000)
          w.run(1500)
          T.check(name .. ": a level of " .. level .. " carries the mix", #colored(w) > 0)
        end
        w.run(15000)
        inMix(name, w, cool, warm)
        w.restore()
      end)
    end
  end
end

T.section("Dim-To-Warm between colors a light can't all show follows the level from the nearest it shows")
do
  -- Blue and green past its corners. A walk stops at the first color it didn't send, so no walked light is among these.
  local gamut = { { x = 0.675, y = 0.322 }, { x = 0.409, y = 0.518 }, { x = 0.167, y = 0.04 } }
  local blue, green = { id = 1, origin = 1, x = 0.15, y = 0.06 }, { id = 1, origin = 1, x = 0.3, y = 0.6 }
  local warm = { id = 2, origin = 1, mode = K.CCT }
  warm.x, warm.y = Color.kelvinToXY(3200)
  local ways = {
    { name = "levels at once", levels = { 97, 94, 60, 30, 5, 80, 100 }, rate = 0, run = 15000 },
    { name = "levels over a second", levels = { 97, 94, 60, 30, 5, 80, 100 }, rate = 1000, run = 15000 },
    { name = "each before the last has landed", levels = { 90, 75, 60, 45, 30 }, rate = 2000, run = 700 },
    {
      name = "a stop part way",
      levels = { 60, 30 },
      rate = 2000,
      run = 15000,
      before = function(w)
        K.target(w, 90, 2000)
        w.run(900)
        w.proxy:send("SET_BRIGHTNESS_STOP")
        w.run(5000)
      end,
    },
    {
      name = "an outage",
      levels = { 60, 30 },
      rate = 0,
      run = 15000,
      before = function(w)
        w.m:drop()
        w.run(60000)
        w.m:back()
        w.run(5000)
      end,
    },
    {
      name = "a reload",
      levels = { 60, 30 },
      rate = 0,
      run = 15000,
      before = function(w)
        w.restart()
        w.run(5000)
      end,
    },
    {
      name = "another hand's level",
      levels = { 60, 30 },
      rate = 0,
      run = 15000,
      before = function(w)
        w.m:other({ level = 0.5 })
        w.run(5000)
      end,
    },
  }
  for _, light in ipairs({ LIGHTS[1], LIGHTS[2], LIGHTS[4], { name = "a light with its own fades", o = K.OWN } }) do
    for _, ends in ipairs({
      { "3200 K to blue", blue, warm },
      { "3200 K to green", green, warm },
      { "blue to green", green, blue },
    }) do
      for _, way in ipairs(ways) do
        case(function()
          local name = light.name .. ", " .. ends[1] .. ", " .. way.name
          local w = K.world(light.o, { gamut = gamut })
          local on, dim = ends[2], K.copy(ends[3])
          dim.id = 2
          K.dimToWarm(w, 100, on, dim)
          if way.before then
            way.before(w)
          end
          local kept = {}
          for _, level in ipairs(way.levels) do
            w.m.sent = {}
            K.target(w, level, way.rate)
            w.run(way.run)
            if #colored(w) == 0 then
              kept[#kept + 1] = level
            end
          end
          T.eq(name .. ": the levels that carry no mix", kept, {})
          w.run(15000)
          local b = way.levels[#way.levels] / 100
          local mix = { x = dim.x + (on.x - dim.x) * b, y = dim.y + (on.y - dim.y) * b, mode = "xy" }
          local want, shown = M.nearest(gamut, mix), K.device(w).color
          T.check(
            name .. ": it ends in its nearest to the mix",
            near(shown.x, want.x, 0.01) and near(shown.y, want.y, 0.01),
            shown
          )
          w.m:other({ color = { x = 0.45, y = 0.2, mode = "xy" } })
          w.run(5000)
          w.m.sent = {}
          w.proxy:send("SET_LEVEL", { LEVEL = 50 })
          w.run(5000)
          T.eq(name .. ": a color another hand then sets stays", #colored(w), 0)
          w.restore()
        end)
      end
    end
  end
end

T.section("Dim-To-Warm: a white between the Dim and On colors is kept at the next level like any other color")
do
  local x, y = Color.kelvinToXY(2650)
  local between = { x = x, y = y, mode = "cct", kelvin = 2650 }
  for _, light in ipairs(LIGHTS) do
    --- @param name string
    --- @param show fun(w: MemoryWorld)
    local function shown(name, show)
      case(function()
        local w = K.world(light.o)
        K.dimToWarm(w, 100)
        show(w)
        w.m.sent = {}
        w.proxy:send("SET_LEVEL", { LEVEL = 60 })
        w.run(5000)
        T.eq(light.name .. ": " .. name, #colored(w), 0)
        w.restore()
      end)
    end
    shown("picked", function(w)
      pick(w, between)
    end)
    shown("another hand's after a pick", function(w)
      pick(w, { x = GREEN.x, y = GREEN.y, mode = "xy" })
      w.m:other({ color = between })
      w.run(5000)
    end)
    for _, way in ipairs(ways) do
      shown(way.name, function(w)
        way.show(w, between)
      end)
    end
  end
end

T.section("Dim-To-Warm: a color picked is kept through a reload, though it is the mix for the light's level")
for _, light in ipairs(LIGHTS) do
  case(function()
    local w = K.world(light.o)
    K.dimToWarm(w, 100)
    local mix = Color.dimToWarm(K.DIM, K.WARM, 60)
    pick(w, GREEN)
    w.proxy:send("SET_LEVEL", { LEVEL = 60 })
    w.run(5000)
    pick(w, { x = mix.x, y = mix.y, mode = "cct" })
    w.restart()
    w.run(5000)
    w.m.sent = {}
    w.proxy:send("SET_LEVEL", { LEVEL = 20 })
    w.run(5000)
    T.eq(light.name .. ": a level sends no color", #colored(w), 0)
    w.restore()
  end)
end

T.section("Dim-To-Warm: a color another hand sets while a level fades stays at the next level")
for _, light in ipairs({ LIGHTS[1], LIGHTS[2], LIGHTS[4], { name = "a light with its own fades", o = K.OWN } }) do
  for _, mode in ipairs({
    DIM_TO_WARMS[1],
    { name = "3200 K to blue", on = { id = 1, origin = 1, x = 0.15, y = 0.06 } },
  }) do
    case(function()
      local name = light.name .. ", " .. mode.name
      local w = K.world(light.o)
      K.dimToWarm(w, 100, mode.on, DIM_3200)
      K.target(w, 40, 3000)
      w.run(1500)
      w.m:other({ color = { x = GREEN.x, y = GREEN.y, mode = "xy" } })
      w.run(15000)
      w.m.sent = {}
      w.proxy:send("SET_LEVEL", { LEVEL = 70 })
      w.run(5000)
      if light == LIGHTS[2] and mode ~= DIM_TO_WARMS[1] then
        -- Read only once the fade has landed, it may be this light's nearest to a full color it can't show.
        T.eq(name .. ": taken for the light's answer, so the mix", #colored(w), 1)
      else
        T.eq(name .. ": no color sent", #colored(w), 0)
        T.check(name .. ": the device keeps it", near(K.device(w).color.x, GREEN.x, 0.006), K.device(w).color)
      end
      w.restore()
    end)
  end
end

T.section(
  "Dim-To-Warm: new On and Dim colors, set while the light is on in the old ones' mix, show from the next level"
)
for _, light in ipairs(LIGHTS) do
  case(function()
    local w = K.world(light.o)
    K.dimToWarm(w, 80, ON_3200, DIM_3200)
    local cool, warm = { id = 1, origin = 1, mode = K.CCT }, { id = 2, origin = 1, mode = K.CCT }
    cool.x, cool.y = Color.kelvinToXY(5000)
    warm.x, warm.y = Color.kelvinToXY(4000)
    K.onMode(w, cool, warm)
    w.proxy:send("SET_LEVEL", { LEVEL = 30 })
    w.run(15000)
    inMix(light.name, w, cool, warm)
    w.restore()
  end)
end

T.section(
  "Dim-To-Warm, a color set outside Control4 while a hold device is off: a level after another hand's on keeps it"
)
case(function()
  -- It drops the Dim color, reports one attribute at a time, and is lit again in the color it was given meanwhile.
  local o = K.copy(K.ZB)
  o.colorWhileOff = "hold"
  o.fade.preOn = false
  local w = K.world(o)
  K.dimToWarm(w, 70)
  w.proxy:send("OFF")
  w.run(5000)
  w.m:other({ color = { x = GREEN.x, y = GREEN.y, mode = "xy" } })
  w.run(5000)
  w.m:other({ on = true, level = 0.6 })
  w.run(5000)
  T.check("the light is on in green", near(K.device(w).color.x, GREEN.x, 0.006), K.device(w))
  w.m.sent = {}
  w.proxy:send("SET_LEVEL", { LEVEL = 30 })
  w.run(5000)
  T.eq("no color sent", #colored(w), 0)
  w.restore()
end)

T.section(
  "Dim-To-Warm, a color set outside Control4 again after an on whose answer a lost connection swallowed: it stays"
)
for _, light in ipairs(LIGHTS) do
  case(function()
    local w = K.world(light.o)
    K.dimToWarm(w, 70)
    local green = { color = { x = GREEN.x, y = GREEN.y, mode = "xy" } }
    w.m:other(green)
    w.run(5000)
    w.proxy:send("OFF")
    w.run(9000)
    w.proxy:send("ON")
    w.run(45)
    w.m:drop()
    w.run(9000)
    w.m:back()
    w.run(9000)
    w.m:other(green)
    w.run(5000)
    w.m.sent = {}
    w.proxy:send("SET_LEVEL", { LEVEL = 30 })
    w.run(5000)
    T.eq(light.name .. ": no color sent", #colored(w), 0)
    w.restore()
  end)
end

T.section("Dim-To-Warm, a color set outside Control4 again while an on it never answered is lost: it stays")
for _, light in ipairs(LIGHTS) do
  case(function()
    local w = K.world(light.o)
    K.dimToWarm(w, 70)
    local green = { x = GREEN.x, y = GREEN.y, mode = "xy" }
    w.m:other({ color = green })
    w.run(5000)
    w.proxy:send("OFF")
    w.run(9000)
    w.proxy:send("ON")
    w.run(45)
    w.m:drop()
    w.run(3000)
    w.device:set({ color = green })
    w.run(3000)
    w.m:back()
    w.run(9000)
    w.m.sent = {}
    w.proxy:send("SET_LEVEL", { LEVEL = 30 })
    w.run(5000)
    T.eq(light.name .. ": no color sent", #colored(w), 0)
    w.restore()
  end)
end

T.section(
  "Dim-To-Warm, a white set outside Control4: it stays though another hand dims it to the level whose mix it is"
)
do
  local retimes = K.copy(K.ES)
  retimes.fade = { kind = "device", curve = "smootherstep", preOn = true, retimes = true }
  for _, o in ipairs({ K.ES, retimes }) do
    case(function()
      local w = K.world(o)
      K.dimToWarm(w, 100)
      local mix = Color.dimToWarm(K.DIM, K.WARM, 40)
      mix = Color.forDevice({ x = mix.x, y = mix.y, mode = "cct" }, w.m:declaration())
      w.m:other({ color = mix })
      w.run(5000)
      w.m:other({ level = 0.4 })
      w.run(5000)
      w.m.sent = {}
      w.proxy:send("SET_LEVEL", { LEVEL = 80 })
      w.run(5000)
      T.eq("no color sent, fades " .. (o.fade.retimes and "re-timed" or "kept"), #colored(w), 0)
      w.restore()
    end)
  end
end

T.section("Dim-To-Warm, the light turned on by another hand in a color of its own: a level keeps that color")
for _, light in ipairs(LIGHTS) do
  case(function()
    local w = K.world(light.o)
    K.dimToWarm(w, 70)
    w.proxy:send("OFF")
    w.run(5000)
    w.m:other({ on = true, level = 0.6, color = { x = GREEN.x, y = GREEN.y, mode = "xy" } })
    w.run(5000)
    w.m.sent = {}
    w.proxy:send("SET_LEVEL", { LEVEL = 30 })
    w.run(5000)
    T.eq(light.name .. ": no color sent", #colored(w), 0)
    T.check(light.name .. ": the device keeps it", near(K.device(w).color.x, GREEN.x, 0.006), K.device(w).color)
    w.restore()
  end)
end

--- The color modes told by CHANGED since the mark.
--- @param w MemoryWorld
--- @return integer[]
local function toldModes(w)
  local out = {}
  for _, q in ipairs(w.proxy:told("LIGHT_COLOR_CHANGED")) do
    out[#out + 1] = q.LIGHT_COLOR_CURRENT_COLOR_MODE
  end
  return out
end

--- A light with color and CCT at 50 % under Dim-To-Warm, set by another hand to a full color at the mix's xy.
--- @return MemoryWorld
local function inColorAtMix()
  local w = K.world(K.ES)
  K.dimToWarm(w, 50)
  local mix = w.proxy.color
  w.m:other({ color = { x = mix.x, y = mix.y, mode = "xy" } })
  w.run(3000)
  w.proxy:mark()
  w.m.sent = {}
  return w
end

T.section("Dim-To-Warm: a full color at the mix's xy, heard while the mix is out, is the light's own")
case(function()
  -- The device pushes nothing of its own: the full color is the one report while the level's mix is out.
  local w = K.world(K.ES)
  K.dimToWarm(w, 100)
  w.m.o.silent = true
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  local mix = (colored(w)[1] or {}).color or {}
  w.run(20)
  w.m:deliver({ kind = "push", on = true, level = 0.5, color = { x = mix.x, y = mix.y, mode = "xy" } })
  w.run(5000)
  w.proxy:mark()
  w.m.sent = {}
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  T.eq("the level again sends the mix", #colored(w), 1)
  T.eq("and the proxy is told it once, as a white", toldModes(w), { K.CCT })
  w.restore()
end)

T.section("Dim-To-Warm: a report from before a level, of another hand's full color at the mix, landing after it")
case(function()
  local w = inColorAtMix()
  local before = w.device:values(w.clock.now(), true)
  before.kind = "push"
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  w.m:inject(w.clock.now() + 20, before)
  w.run(5000)
  T.eq("the level again sends the mix", #colored(w), 1)
  T.eq("the proxy is told it once, as a white: the report is from before", toldModes(w), { K.CCT })
  T.eq("and the light is in it", (K.device(w).color or {}).mode, "cct")
  w.restore()
end)
T.section("a full color's echo, landing after a white sent at the same xy, is that older command's, not the white's")
case(function()
  -- The device pushes nothing of its own: each report lands as the case delivers it.
  local w = K.world(K.ES, {}, 100)
  w.m.o.silent = true
  K.color(w, K.RED.x, K.RED.y)
  w.run(20)
  w.m:deliver({ kind = "push", on = true, level = 1, color = { x = K.RED.x, y = K.RED.y, mode = "xy" } })
  w.run(5000)
  K.color(w, K.WARM.x, K.WARM.y)
  w.run(10)
  w.proxy:mark()
  K.color(w, K.WARM.x, K.WARM.y, 0, K.CCT)
  local white = K.copy(w.m.sent[#w.m.sent].color)
  w.run(10)
  w.m:deliver({ kind = "push", on = true, level = 1, color = { x = K.WARM.x, y = K.WARM.y, mode = "xy" } })
  w.run(10)
  w.m:deliver({ kind = "push", on = true, level = 1, color = white })
  w.run(5000)
  T.eq("the proxy is told the white once, and not the full color the late echo repeats", toldModes(w), { K.CCT })
  w.restore()
end)
--- Replay commands at their ms offsets from the first, then run `tail` ms.
--- @param w MemoryWorld
--- @param steps {at: integer, cmd: string, params: table|nil}[]
--- @param tail integer
local function replay(w, steps, tail)
  local at = steps[1].at
  for _, step in ipairs(steps) do
    w.run(step.at - at)
    at = step.at
    w.proxy:send(step.cmd, step.params)
  end
  w.run(tail)
end

--- A SET_BRIGHTNESS_TARGET's params.
local function target(level, rate)
  return { LIGHT_BRIGHTNESS_TARGET = level, RATE = rate }
end

T.section("a light that shows a full color at a white as the Kelvin: an On preset at that white is told as the white")
case(function()
  -- An RGB and white bulb: it reports a white it was sent as a full color as the Kelvin, and re-times its fades.
  local o = K.copy(K.ES)
  o.fade.retimes = true
  local w = K.world(o, { kelvinWhites = true }, 50)
  local x, y = Color.kelvinToXY(3200)
  K.color(w, x, y, 0, K.CCT)
  w.run(3000)
  w.proxy:send("OFF")
  w.run(3000)
  K.onMode(w, { id = 5, origin = 1, x = x, y = y })
  w.proxy:mark()
  w.m.sent = {}
  -- The bulb's live pass: fades, then an ON, an OFF 1.5 s on, a SET_LEVEL 100 and an OFF a second on.
  replay(w, {
    { at = 3007, cmd = "SET_BRIGHTNESS_TARGET", params = target(100, 300) },
    { at = 4508, cmd = "SET_BRIGHTNESS_TARGET", params = target(0, 300) },
    { at = 8007, cmd = "SET_BRIGHTNESS_TARGET", params = target(60, 300) },
    { at = 10007, cmd = "SET_BRIGHTNESS_TARGET", params = target(20, 300) },
    { at = 12007, cmd = "SET_BRIGHTNESS_TARGET", params = target(60, 300) },
    { at = 14007, cmd = "SET_BRIGHTNESS_TARGET", params = target(0, 300) },
    { at = 17007, cmd = "SET_BRIGHTNESS_TARGET", params = target(100, 300) },
    { at = 18207, cmd = "SET_BRIGHTNESS_TARGET", params = target(0, 300) },
    { at = 21007, cmd = "ON" },
    { at = 22511, cmd = "OFF" },
    { at = 25007, cmd = "SET_LEVEL", params = { LEVEL = 100 } },
    { at = 26007, cmd = "OFF" },
  }, 3000)
  T.eq("each of its five ons tells the white once, as a white", toldModes(w), { K.CCT, K.CCT, K.CCT, K.CCT, K.CCT })
  local full = 0
  for _, c in ipairs(colored(w)) do
    full = full + (c.color.mode == "xy" and 1 or 0)
  end
  T.eq("and never sent as one", full, 0)
  T.eq("the light ends in the white", (K.device(w).color or {}).mode, "cct")
  w.restore()
end)

T.section("a light without color temperature that reports a white as a Kelvin is told the white as a full color")
case(function()
  -- A strip with RGB and white LEDs, no color temperature: it shows a white on its white LEDs and reports it as
  -- the Kelvin.
  local o = K.copy(K.ES)
  o.cct = nil
  o.fade = { kind = "device", curve = "linear", preOn = true, retimes = true }
  o.feedback = { shows = "target", waitMs = 1000, refresh = true }
  local w = K.world(o, { kelvinWhites = true }, 100)
  local x, y = Color.kelvinToXY(4000)
  local px, py = Color.kelvinToXY(3200)
  K.onMode(w, { id = 1, origin = 1, x = px, y = py })
  w.run(100)
  w.proxy:mark()
  -- The strip's live pass: a Kelvin and an off at once, then four fades on to the On preset's white and off.
  local steps = {
    {
      at = 2,
      cmd = "SET_COLOR_TARGET",
      params = {
        LIGHT_COLOR_TARGET_X = x,
        LIGHT_COLOR_TARGET_Y = y,
        LIGHT_COLOR_TARGET_MODE = K.CCT,
        LIGHT_COLOR_TARGET_COLOR_RATE = 0,
      },
    },
    { at = 13, cmd = "SET_BRIGHTNESS_TARGET", params = target(0, 0) },
  }
  for i, on in ipairs({ 3033, 7017, 11017, 15017 }) do
    steps[#steps + 1] = { at = on, cmd = "SET_BRIGHTNESS_TARGET", params = target(100, 300) }
    steps[#steps + 1] = { at = on + (i == 1 and 1484 or 1200), cmd = "SET_BRIGHTNESS_TARGET", params = target(0, 300) }
  end
  replay(w, steps, 3000)
  T.eq(
    "the Kelvin and each of the four ons tell the white once, as a full color",
    toldModes(w),
    { K.FULL, K.FULL, K.FULL, K.FULL, K.FULL }
  )
  w.restore()
end)

T.section("a light without color temperature that reports a color near the whites as a Kelvin keeps the color")
case(function()
  -- The strip reports a color in the white band as its Kelvin, whose white is a little off the color sent.
  local px, py = Color.kelvinToXY(3000)
  local near_white = { x = px, y = py - 0.01 }
  local feedbacks = {
    { shows = "position", waitMs = 5000, refresh = false },
    { shows = "target", waitMs = 300, refresh = true },
  }
  for _, feedback in ipairs(feedbacks) do
    local o = K.copy(K.ES)
    o.cct = nil
    o.feedback = feedback
    local w = K.world(o, { kelvinWhites = true, answers = true, readbackMs = 1500 }, 50)
    K.color(w, near_white.x, near_white.y, 0)
    w.run(15000)
    local label = feedback.shows .. ": "
    T.eq(label .. "told once", w.proxy:count("LIGHT_COLOR_CHANGED"), 1)
    local c = w.proxy.color or {}
    T.check(label .. "the color sent", near(c.x, near_white.x, 0.001) and near(c.y, near_white.y, 0.001), c)
    w.restore()
  end
end)

T.section("a light with color temperature shown a color near the whites tells another hand's white at its Kelvin")
case(function()
  local px, py = Color.kelvinToXY(3000)
  local near_white = { x = px, y = py - 0.01 }
  local k = Color.kelvin(near_white.x, near_white.y)
  local wx, wy = Color.kelvinToXY(k)
  local w = K.world(K.ES, {}, 50)
  K.color(w, near_white.x, near_white.y, 0)
  w.run(5000)
  w.proxy:mark()
  w.m:other({ color = { x = wx, y = wy, mode = "cct", kelvin = k } })
  w.run(2000)
  T.eq("told once", w.proxy:count("LIGHT_COLOR_CHANGED"), 1)
  local c = w.proxy.color or {}
  T.check("in the white's own form", tonumber(c.mode) == K.CCT and near(c.x, wx, 0.003) and near(c.y, wy, 0.003), c)
  w.restore()
end)

T.section("a Kelvin command, and a level on a lit white, are told once in the white's own form")
case(function()
  for _, o in ipairs({ K.ES, K.ZB, K.WALK }) do
    local w = K.world(o, { kelvinWhites = true }, 50)
    local x, y = Color.kelvinToXY(3200)
    K.color(w, x, y, 0, K.CCT)
    w.run(3000)
    T.eq("a Kelvin is told once, as a white", toldModes(w), { K.CCT })
    w.proxy:mark()
    for _, level in ipairs({ 30, 80 }) do
      w.proxy:send("SET_LEVEL", { LEVEL = level })
      w.run(3000)
    end
    T.eq("a level on it tells no color", toldModes(w), {})
    w.restore()
  end
end)

T.section("a light fading itself, reporting a white as a full color on its way: the mix is told once at most")
for _, hold in ipairs({ false, true }) do
  case(function()
    local name = hold and "an On from off on a hold device" or "a level on a lit light"
    local o = K.copy(K.OWN)
    o.cct = { minK = 2000, maxK = 6500 }
    o.fade = { kind = "own", own = { onMs = 300, offMs = 300, changeMs = 300 } }
    o.feedback = { shows = "position", waitMs = 5000, refresh = true }
    o.colorWhileOff = hold and "hold" or nil
    local w = K.world(o, { pushEveryMs = 250 })
    K.onMode(w, K.WARM, K.DIM)
    K.target(w, 97)
    w.run(5000)
    if hold then
      w.proxy:send("OFF")
      w.run(5000)
    end
    w.proxy:mark()
    w.proxy:send("SET_LEVEL", { LEVEL = 100 })
    w.run(5000)
    T.eq(name .. ": the mix is told once at most, as a white", toldModes(w), { K.CCT })
    w.restore()
  end)
end
--- The color temperature of the color the proxy was last told, as the controller reads it.
--- @param w MemoryWorld
--- @return number|nil
local function toldKelvin(w)
  local c = w.proxy.color or {}
  return c.x and Color.kelvin(c.x, c.y) or nil
end

-- A bulb behind a device driver that takes its whites in whole mireds.
local MIREDS = K.copy(K.ZB)
MIREDS.mireds = true

T.section("a white another hand moves a few Kelvin is told")
case(function()
  for _, o in ipairs({ K.ES, K.ZB, K.WALK, MIREDS }) do
    for _, pair in ipairs({ { 2970, 3000 }, { 4000, 4030 } }) do
      local w = K.world(o, {}, 50)
      local fx, fy = Color.kelvinToXY(pair[1])
      K.color(w, fx, fy, 0, K.CCT)
      w.run(3000)
      w.proxy:mark()
      local x, y = Color.kelvinToXY(pair[2])
      w.m:other({ color = { x = x, y = y, mode = "cct", kelvin = pair[2] } })
      w.run(3000)
      T.eq(pair[1] .. " K to " .. pair[2] .. " K: told once, as a white", toldModes(w), { K.CCT })
      T.eq("at the device's Kelvin", toldKelvin(w), pair[2])
      w.restore()
    end
  end
end)

T.section("a Kelvin command a few Kelvin from the white the proxy shows is told")
case(function()
  for _, o in ipairs({ K.ES, K.ZB, K.WALK, MIREDS }) do
    for _, pair in ipairs({ { 2970, 3000 }, { 4000, 4030 } }) do
      for _, rate in ipairs({ 0, 1000 }) do
        local w = K.world(o, {}, 50)
        local fx, fy = Color.kelvinToXY(pair[1])
        K.color(w, fx, fy, 0, K.CCT)
        w.run(3000)
        w.proxy:mark()
        w.m.sent = {}
        local x, y = Color.kelvinToXY(pair[2])
        K.color(w, x, y, rate, K.CCT)
        w.run(5000)
        local name = pair[1] .. " K to " .. pair[2] .. " K over " .. rate .. " ms"
        local sent = colored(w)
        T.eq(name .. ": sent at the Kelvin asked", ((sent[#sent] or {}).color or {}).kelvin, pair[2])
        T.eq("told once, as a white", toldModes(w), { K.CCT })
        T.eq("at the Kelvin asked", toldKelvin(w), pair[2])
        w.restore()
      end
    end
  end
end)
T.section("a light that takes whole mireds keeps the Kelvin asked: its own rounding is no news")
case(function()
  for _, kelvin in ipairs({ 2010, 2820, 4500, 6500 }) do
    for _, rate in ipairs({ 0, 1000 }) do
      local w = K.world(MIREDS, {}, 50)
      w.proxy:mark()
      local x, y = Color.kelvinToXY(kelvin)
      K.color(w, x, y, rate, K.CCT)
      w.run(5000)
      local name = kelvin .. " K over " .. rate .. " ms"
      T.check(name .. ": the bulb rounds it", K.device(w).color.kelvin ~= kelvin, K.device(w).color)
      T.eq("told once, as a white", toldModes(w), { K.CCT })
      T.eq("at the Kelvin asked", toldKelvin(w), kelvin)
      w.restore()
    end
  end
end)
T.finish()
