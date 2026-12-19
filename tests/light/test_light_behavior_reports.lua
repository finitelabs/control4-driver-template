-- The light library's behavior over MemoryLight behind the fake proxy: how reports are weighed against
-- the commands sent, what a LightRest tells, and when the device is asked. The
-- template's own test: no driver repo gets it.

local HERE = debug.getinfo(1, "S").source:match("@(.*[/\\])") or "./"
package.path = HERE .. "?.lua;" .. package.path

local T = require("testlib")

require("c4_shim")

local K = require("behavior_kit")

local function case(fn)
  K.case(T, fn)
end

local near = K.near

--- A world whose device pushes nothing of its own: reports come only as a section injects them, or as
--- answers to reads.
--- @param base MemoryOptions
--- @param level integer|nil
--- @return MemoryWorld
local function quiet(base, level)
  local w = K.world(base, {}, level)
  w.m.o.silent = true
  w.m.o.readbackMs = nil
  return w
end

--- A push now.
--- @param w MemoryWorld
--- @param values LightValues
--- @param kind LightReportKind|nil
local function report(w, values, kind)
  local r = K.copy(values)
  r.kind = kind or "push"
  w.m:deliver(r)
end

--------------------------------------------------------------------------------
-- Echoes and positions
--------------------------------------------------------------------------------

T.section("target feedback: an echo during a ramp ends nothing; the ramp is told CHANGED at its own end")
case(function()
  local w = K.world(K.ES, {}, 20)
  K.target(w, 80, 3000)
  w.run(1500)
  T.eq("the device's echo of the target tells nothing part way", w.proxy:changed(), {})
  w.run(3000)
  T.eq("CHANGED once, at the ramp's end", w.proxy:changed(), { 80 })
  w.restore()
end)

T.section("position feedback: a device that lands before the ramp's time ends the ramp, told at its report")
case(function()
  local w = K.world(K.ZB, { slow = 0.5 }, 20)
  K.target(w, 80, 4000)
  w.run(2600)
  T.eq("told at the landing push", w.proxy:changed(), { 80 })
  w.run(5000)
  T.eq("and nothing more at the ramp's own time", w.proxy:changed(), { 80 })
  w.restore()
end)

T.section("position feedback: a push on the way tells nothing while the ramp runs")
case(function()
  local w = K.world(K.ZB, {}, 20)
  K.target(w, 80, 4000)
  w.run(3000)
  T.check("the device pushed its way", #w.m.reports > 1, #w.m.reports)
  T.eq("nothing told part way", w.proxy:changed(), {})
  w.run(5000)
  T.eq("CHANGED at the end", w.proxy:changed(), { 80 })
  w.restore()
end)

--------------------------------------------------------------------------------
-- Read answers
--------------------------------------------------------------------------------

T.section("a final answer ends a running ramp at its value, whatever it shows")
case(function()
  local w = quiet(K.ZB, 20)
  K.target(w, 80, 4000)
  w.run(1000)
  report(w, { on = true, level = 0.5 }, "final")
  T.eq("told at once", w.proxy:changed(), { 50 })
  w.run(10000)
  T.eq("the ramp told nothing more", w.proxy:changed(), { 50 })
  w.restore()
end)

T.section("a moving answer is held, and the deadline reads the device before adopting it")
case(function()
  local w = quiet(K.ZB, 20)
  K.target(w, 80, 2000)
  w.run(500)
  report(w, { on = true, level = 0.4 }, "moving")
  T.eq("held: nothing told", w.proxy:changed(), {})
  w.run(1600)
  T.eq("the ramp's end is told", w.proxy:changed(), { 80 })
  -- A held position may lag the light: the deadline reads it once, and the device's answer, its ramp's end,
  -- settles, so the stale 40 is never told.
  w.run(5600)
  T.eq("the read's answer stands: nothing more told", w.proxy:changed(), { 80 })
  w.restore()
end)

--------------------------------------------------------------------------------
-- Another hand, and history
--------------------------------------------------------------------------------

T.section("another hand's change with no window open is adopted and told at once")
for _, base in ipairs({ K.ES, K.ZB, K.HOLD, K.WALK }) do
  case(function()
    local w = K.world(base, {}, 50)
    w.run(10000)
    w.proxy:mark()
    w.m:other({ on = true, level = 0.3 })
    w.run(500)
    T.eq("told", w.proxy:changed(), { 30 })
    w.restore()
  end)
end

T.section("another hand's color ends a level fade the library walks, though its report names only the color")
case(function()
  local w = K.world(K.WALK, { split = true }, 50)
  K.color(w, K.RED.x, K.RED.y)
  w.run(10000)
  K.target(w, 100, 4000)
  w.run(1000)
  w.m:other({ color = { x = K.GREEN.x, y = K.GREEN.y, mode = "xy" } })
  w.run(50)
  w.m.sent = {}
  w.run(5000)
  T.eq("no step goes out once the color is heard", #w.m.sent, 0)
  T.check("the level stops short of the walk's target", K.devicePercent(w) < 100, K.devicePercent(w))
  T.check("the color stays the other hand's", K.near(K.device(w).color.x, K.GREEN.x), K.device(w).color)
  local told = w.proxy:changed()
  T.eq("the proxy shows the level where the light is", told[#told], K.devicePercent(w))
  w.restore()
end)

T.section("a light first heard off, lit by another hand one aspect at a time, is told only the level it came on at")
case(function()
  local w = K.world(K.ES, { split = true })
  w.run(10000)
  w.proxy:mark()
  w.m:other({ on = true, level = 0.5 })
  w.run(5000)
  T.eq("told once, with its level", w.proxy:changed(), { 50 })
  w.restore()
end)

T.section("a light that doesn't dim, turned off while another hand's on is still read, sends no color while off")
case(function()
  local base = K.copy(K.WALK)
  base.dims = false
  local w = K.world(base, { latency = 150 })
  w.run(10000)
  w.m:other({ on = true })
  w.run(160)
  K.color(w, K.GREEN.x, K.GREEN.y, 2000)
  w.proxy:send("OFF", {})
  local sent = #w.m.sent
  w.run(3000)
  T.eq("nothing after the off: the color waits for the next on", #w.m.sent - sent, 0)
  T.eq("and the light is off", K.device(w).on, false)
  w.restore()
end)

T.section("a report made between any command and an off, landing after the off, is from before the off")
for _, c in ipairs({
  { name = "a level", level = 60 },
  { name = "a level fade", level = 60, rate = 2000 },
  { name = "a color", color = K.GREEN },
  { name = "a color fade", color = K.GREEN, rate = 2000 },
  { name = "a white sent as a white", color = K.WARM, mode = K.CCT },
  { name = "a white sent as a color", color = K.WARM },
}) do
  case(function()
    local base = K.copy(K.ES)
    base.cct = nil
    local w = K.world(base, { kelvinWhites = true }, 15)
    K.color(w, K.RED.x, K.RED.y)
    w.run(3000)
    w.proxy:mark()
    if c.level then
      K.target(w, c.level, c.rate)
    else
      K.color(w, c.color.x, c.color.y, c.rate, c.mode)
    end
    w.run(15)
    K.target(w, 0, 0)
    w.run(3000)
    local told, off = w.proxy:changed(), nil
    for i, level in ipairs(told) do
      off = off or (level == 0 and i or nil)
    end
    T.check(c.name .. ": the proxy is told off once, and nothing after", off ~= nil and off == #told, told)
    T.eq(c.name .. ": and the light is off", K.device(w).on, false)
    w.restore()
  end)
end

T.section("a white sent in xy that the light reports as a Kelvin is told as a Kelvin, as the light's own")
case(function()
  local w = K.world(K.ES, { kelvinWhites = true }, 50)
  K.color(w, K.RED.x, K.RED.y)
  w.run(3000)
  w.proxy:mark()
  K.color(w, K.WARM.x, K.WARM.y)
  w.run(3000)
  local c = w.proxy.color or {}
  T.check("the proxy shows the white as a Kelvin", c.mode == K.CCT and math.abs(c.x - K.WARM.x) < 0.003, c)
  T.eq("and no level is told", w.proxy:changed(), {})
  w.restore()
end)

T.section("a white sent in xy over a rate, that the light echoes as a Kelvin while it fades, ends told as a Kelvin")
case(function()
  local w = K.world(K.ES, { kelvinWhites = true }, 50)
  K.color(w, K.RED.x, K.RED.y)
  w.run(3000)
  K.color(w, K.WARM.x, K.WARM.y, 2000)
  w.run(5000)
  local c = w.proxy.color or {}
  T.check("the proxy shows the white as a Kelvin", c.mode == K.CCT and math.abs(c.x - K.WARM.x) < 0.003, c)
  w.proxy:mark()
  w.m:push("push", w.device:values(w.clock.now(), true))
  w.run(1000)
  T.eq("and the light's next report tells nothing", w.proxy:count("LIGHT_COLOR_CHANGED"), 0)
  w.restore()
end)

T.section("another hand's off is adopted, and the LEDs follow")
case(function()
  local w = K.world(K.ES, {}, 50)
  w.run(10000)
  w.proxy:mark()
  w.m:other({ on = false })
  w.run(500)
  T.eq("off told", w.proxy:changed(), { 0 })
  T.eq("every link dark with it", w.proxy.leds[require("memory_light").LINKS.bottom], false)
  w.restore()
end)

T.section("another hand's off during our on from off: the level it keeps, reported beside the off, is no news")
case(function()
  -- A hold device that reports where it is, its color fade still running and reported under the off.
  local base = K.copy(K.ES)
  base.levelSteps = 100
  base.fade = { kind = "device", curve = "linear", retimes = true }
  base.feedback = { shows = "position", waitMs = 2500, refresh = true }
  base.colorWhileOff = "hold"
  local w = K.world(base, { latency = 20, pushEveryMs = 250 }, 50)
  K.color(w, 0.33, 0.6, 5000)
  w.run(700)
  w.proxy:send("OFF")
  w.run(2500)
  w.proxy:mark()
  K.target(w, 8, 750)
  w.run(300)
  w.m:other({ on = false, level = 0.16 })
  w.run(10000)
  local changed = w.proxy:changed()
  T.eq("it ends off", changed[#changed], 0)
  T.check("and is never told the level kept", not table.concat(changed, ","):find("16", 1, true), changed)
  w.restore()
end)

T.section("target feedback: a push matching nothing in a window is another hand's: adopted, the ramp ends")
case(function()
  local w = quiet(K.ES, 20)
  K.target(w, 80, 3000)
  w.run(500)
  report(w, { on = true, level = 0.3 })
  T.eq("told at once", w.proxy:changed(), { 30 })
  w.run(5000)
  T.eq("the ramp ended there", w.proxy:changed(), { 30 })
  w.restore()
end)

T.section("a push of an older command is history: held, and the newest's echo clears it")
case(function()
  local w = quiet(K.ES, 20)
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  w.proxy:send("SET_LEVEL", { LEVEL = 70 })
  report(w, { on = true, level = 0.5 })
  T.eq("the older level tells nothing", w.proxy:changed(), { 50, 70 })
  report(w, { on = true, level = 0.7 })
  w.run(5000)
  T.eq("the newest's echo stands", w.proxy.level, 70)
  T.eq("nothing more told", #w.proxy:changed(), 2)
  w.restore()
end)

T.section("two ramps up alike send one pre-on, so no report of a second ends the ramp early")
for _, split in ipairs({ false, true }) do
  for _, gap in ipairs({ 0, 20, 60, 300 }) do
    case(function()
      local w = K.world(K.ES, { split = split })
      K.target(w, 100, 5000)
      w.run(gap)
      K.target(w, 100, 5000)
      w.run(2500)
      local name = string.format("%s reports, %d ms apart", split and "split" or "whole", gap)
      T.eq(name .. ": one pre-on", #w.m:sentOf("preOn"), 1)
      T.eq(name .. ": no end is told while it ramps", w.proxy:changed(), {})
      w.proxy:send("SET_BRIGHTNESS_STOP")
      w.run(8000)
      T.check(name .. ": the stop holds it on the way", w.proxy.level > 10 and w.proxy.level < 90, w.proxy.level)
      T.eq(name .. ": and the light is there", K.devicePercent(w), w.proxy.level)
      w.restore()
    end)
  end
end

T.section("a second ramp up taken while the first reads as off goes on from where the first has the light")
case(function()
  local w = K.world(K.ZB, {})
  w.proxy:send("SET_MIN_ON_LEVEL", { LEVEL = 40 })
  K.target(w, 100, 5000)
  w.run(900)
  local before = K.device(w).level
  K.target(w, 100, 5000)
  T.check("the light goes on from there", near(w.m.sent[#w.m.sent].from.level, before, 0.01), w.m.sent[#w.m.sent].from)
  w.run(2000)
  before = K.device(w).level
  w.proxy:send("SET_BRIGHTNESS_STOP")
  w.run(100)
  T.check("a stop holds it where it is", near(K.device(w).level, before, 0.01), { before, K.device(w).level })
  w.run(8000)
  w.restore()
end)

T.section("a second ramp up from off in another color still sends the pre-on that places its color")
case(function()
  local w = K.world(K.ES, {})
  for i, color in ipairs({ K.RED, K.GREEN }) do
    K.scene(w, i, { { level = 100, color = color, rate = 5000 } })
    w.proxy:send("ACTIVATE_SCENE", { SCENE_ID = i })
    w.run(20)
  end
  local preOns = w.m:sentOf("preOn")
  T.eq("two pre-ons", #preOns, 2)
  T.check(
    "the second sets the second color",
    (preOns[2] or {}).setsColor and near(preOns[2].color.x, K.GREEN.x),
    preOns[2]
  )
  w.run(10000)
  T.check("the light ends in it", near(K.device(w).color.x, K.GREEN.x), K.device(w).color)
  w.restore()
end)

T.section("history held to the deadline, with no echo of the newest, is adopted then")
case(function()
  local w = quiet(K.ES, 20)
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  w.proxy:send("SET_LEVEL", { LEVEL = 70 })
  report(w, { on = true, level = 0.5 })
  w.run(5000)
  T.eq("the device's word stands at the deadline", w.proxy.level, 50)
  w.restore()
end)

--------------------------------------------------------------------------------
-- Silence and asks
--------------------------------------------------------------------------------

T.section("a command nothing contradicts is never reverted")
for _, base in ipairs({ K.ES, K.HOLD }) do
  case(function()
    local w = quiet(base, 20)
    w.m.dropReads = true
    w.m.dropNext = true
    w.proxy:send("SET_LEVEL", { LEVEL = 60 })
    w.run(20000)
    T.eq("the command stands", w.proxy.level, 60)
    w.restore()
  end)
end

T.section("silence on a refresh device asks one read at the deadline and waits once more")
case(function()
  local w = quiet(K.OWN, 20)
  w.m.dropReads = true
  local reads = w.m.reads
  w.proxy:send("SET_LEVEL", { LEVEL = 60 })
  w.run(500)
  T.eq("no read before the deadline", w.m.reads, reads)
  w.run(1000)
  T.eq("one read at it", w.m.reads, reads + 1)
  w.run(10000)
  T.eq("and no more", w.m.reads, reads + 1)
  T.eq("then the command stands", w.proxy.level, 60)
  w.restore()
end)

T.section("silence on a device whose refresh is costly asks nothing")
case(function()
  local w = quiet(K.ES, 20)
  local reads = w.m.reads
  w.proxy:send("SET_LEVEL", { LEVEL = 60 })
  w.run(10000)
  T.eq("no read", w.m.reads, reads)
  T.eq("the command stands", w.proxy.level, 60)
  w.restore()
end)

T.section("a write the device dropped is put right by the answer to the deadline's read")
case(function()
  local w = quiet(K.OWN, 20)
  w.m.dropNext = true
  w.proxy:send("SET_LEVEL", { LEVEL = 60 })
  w.run(10000)
  T.eq("the device's word at the read", w.proxy.level, 20)
  w.restore()
end)

T.section("another hand's turn-on with no level asks one read, and the on is told with the level it brings")
case(function()
  local w = quiet(K.ZB, 0)
  local reads = w.m.reads
  w.device:set({ on = true, level = 0.7 })
  report(w, { on = true })
  T.eq("one read asked", w.m.reads, reads + 1)
  w.run(5000)
  T.eq("the on told with the read's level", w.proxy:changed(), { 70 })
  w.restore()
end)

T.section("on a refresh device, an off held against a command that lights the light asks one read")
case(function()
  local w = quiet(K.ZB, 0)
  local reads = w.m.reads
  w.proxy:send("ON")
  report(w, { on = false })
  report(w, { on = false })
  T.eq("one read for both", w.m.reads, reads + 1)
  w.run(10000)
  w.restore()
end)

--------------------------------------------------------------------------------
-- Seeds, matching and partial reports
--------------------------------------------------------------------------------

T.section("a seed after the aspect's first report is dropped")
case(function()
  local w = quiet(K.ZB, 50)
  w.run(10000)
  w.proxy:mark()
  report(w, { on = true, level = 0.9 }, "seed")
  w.run(5000)
  T.eq("nothing told", w.proxy:changed(), {})
  w.restore()
end)

T.section("a seed as the first report fills the aspects not yet heard")
case(function()
  local w = K.world(K.ZB, { offline = true })
  w.m.online = true
  w.light:declare(w.m:declaration())
  report(w, { on = true, level = 0.4 }, "seed")
  w.run(1000)
  T.eq("told", w.proxy.level, 40)
  w.restore()
end)

T.section("matching is in device units: a level within the device's step tells nothing")
case(function()
  local w = quiet(K.ZB, 50)
  w.run(10000)
  w.proxy:mark()
  report(w, { on = true, level = 0.5 + 0.4 / 254 })
  w.run(1000)
  T.eq("nothing told", w.proxy:changed(), {})
  report(w, { on = true, level = 0.5 + 3 / 254 })
  w.run(1000)
  T.eq("three steps away is another hand's", #w.proxy:changed(), 1)
  w.restore()
end)

T.section("a report says only what it carries: a level alone says nothing of color or on")
case(function()
  local w = quiet(K.ES, 50)
  K.color(w, K.RED.x, K.RED.y)
  w.run(10000)
  w.proxy:mark()
  report(w, { level = 0.5 })
  w.run(1000)
  T.eq("no color told", w.proxy:count("LIGHT_COLOR_CHANGED"), 0)
  T.eq("no level told", w.proxy:changed(), {})
  w.restore()
end)

--------------------------------------------------------------------------------
-- One aspect per report: On/Off, level and color each come alone
--------------------------------------------------------------------------------

T.section("one aspect per report: a level alone during a fade to off is that fade on its way")
case(function()
  local w = K.world(K.ZB, {}, 80)
  K.target(w, 0, 2000)
  w.run(1800)
  T.eq("nothing is told before the fade ends", w.proxy:changed(), {})
  T.eq("the device is still fading", K.device(w).on, true)
  w.run(10000)
  T.eq("the off is told once, at its end", w.proxy:changed(), { 0 })
  w.restore()
end)

T.section("one aspect per report: after Reset Driver, an On alone tells no level the light never had")
case(function()
  local w = K.world(K.ZB, {}, 80)
  w.m:other({ on = true, level = 0.4 }, true)
  w.light:reset()
  w.run(10000)
  T.eq("only the device's own level is told", w.proxy:changed(), { 40 })
  w.restore()
end)

T.section("a color held for the next on, after a first report that carries none, is told at once")
case(function()
  local w = K.world(K.HOLD, {}, 0)
  w.m.dropReads = true
  w.light:reset()
  report(w, { on = false })
  w.run(100)
  w.proxy:mark()
  w.m.sent = {}
  K.color(w, K.GREEN.x, K.GREEN.y)
  w.run(100)
  T.eq("the proxy is told it at once", #K.toldColors(w), 1)
  T.eq("and the light is sent nothing", #w.m.sent, 0)
  w.run(6000)
  T.eq("nor told again when the wait ends", #K.toldColors(w), 1)
  w.restore()
end)

T.section("one aspect per report: a level that never follows the first On is told as held once the wait ends")
case(function()
  local w = K.world(K.ZB, {}, 80)
  w.m.dropReads = true
  w.light:reset()
  report(w, { on = true })
  w.run(2000)
  T.eq("nothing is told while the level is awaited", w.proxy:changed(), {})
  w.run(1000)
  T.eq("then the level held, once", w.proxy:changed(), { 80 })
  T.eq("and the color held, once", w.proxy:count("LIGHT_COLOR_CHANGED"), 1)
  w.restore()
end)

--------------------------------------------------------------------------------
-- LightRest
--------------------------------------------------------------------------------

T.section("LightRest: a favorite's own level is told once, as the command goes out, and its echo tells nothing (F2)")
case(function()
  local o = K.copy(K.HOLD)
  o.color = false
  o.rest = function(cmd)
    if cmd.fromOff then
      return { level = 0.4 }
    end
  end
  local w = K.world(o, {}, 0)
  w.proxy:send("SET_LEVEL", { LEVEL = 80 })
  T.eq("one CHANGED, at the rest", w.proxy:changed(), { 40 })
  w.run(10000)
  T.eq("the device's echo tells nothing more", w.proxy:changed(), { 40 })
  T.eq("the device rests there", K.devicePercent(w), 40)
  w.restore()
end)

T.section("LightRest: a stop held where the adapter's own fade had got to is told there")
case(function()
  local o = K.copy(K.ES)
  o.rest = function(cmd)
    if cmd.kind == "stop" then
      return { level = 0.3 }
    end
  end
  local w = K.world(o, {}, 20)
  K.target(w, 80, 4000)
  w.run(2000)
  w.proxy:send("SET_BRIGHTNESS_STOP")
  T.eq("told at the rest, once", w.proxy:changed(), { 30 })
  w.run(5000)
  T.eq("and nothing after", w.proxy:changed(), { 30 })
  w.restore()
end)

T.section("an off 5 ms into a ramp from off: the turn-on's late echo tells nothing")
for _, base in ipairs({ K.ES, K.ZB, K.WALK, K.OWN }) do
  K.case(T, function()
    local w = K.world(base, {}, 0)
    w.proxy:mark()
    K.target(w, 60, 2000)
    w.run(5)
    w.proxy:send("OFF")
    w.run(15000)
    local told = w.proxy:changed()
    T.eq("it ends at 0", told[#told], 0)
    T.check("and tells no lit level after the off", #told <= 2, K.story(w))
    T.eq("the device is off", K.device(w).on, false)
    w.restore()
  end)
end

T.section("a re-timing target device's push from before an off is history: the light is never told lit after it")
case(function()
  -- It reports its targets, may report up to 2.5 s late, and re-times every channel.
  local base = K.copy(K.ES)
  base.fade = { kind = "device", curve = "linear", preOn = true, retimes = true, maxMs = 999999 }
  base.feedback = { shows = "target", waitMs = 2500, refresh = true }
  local w = quiet(base, 35)
  local warm = { x = 0.3805, y = 0.3768, mode = "cct" }
  K.color(w, warm.x, warm.y, 0, K.CCT)
  K.target(w, 0, 0)
  w.run(56)
  -- The device's answer to the color, from before the off, at a level a few steps from the one the library keeps.
  report(w, { on = true, level = 92 / 255, color = warm })
  T.eq("the stale push tells nothing", w.proxy:changed(), { 0 })
  w.run(1000)
  report(w, { on = false, level = 92 / 255, color = warm })
  w.run(5000)
  T.eq("the off is told once, and nothing after", w.proxy:changed(), { 0 })
  T.eq("the device is off", K.device(w).on, false)
  w.restore()
end)

T.section("a re-timing device reporting one attribute at a time: the level it keeps, alone beside our off, is no news")
case(function()
  local base = K.copy(K.ES)
  base.fade = { kind = "device", curve = "linear", preOn = true, retimes = true }
  base.feedback = { shows = "target", waitMs = 2500, refresh = false }
  local w = quiet(base, 87)
  K.color(w, K.GREEN.x, K.GREEN.y, 3000)
  w.run(10)
  K.target(w, 100, 2000)
  report(w, { level = 1 })
  w.run(245)
  w.proxy:mark()
  K.target(w, 0, 890)
  report(w, { on = false })
  w.run(10)
  -- Its fade to 100 had only begun, so it keeps the level it had before.
  report(w, { level = 0.87 })
  w.run(5000)
  T.eq("the off is told, and no level after it", w.proxy:changed(), { 0 })
  local c = w.proxy.color or {}
  T.check(
    "the color fade the off carried on ends where the light heads",
    near(c.x, K.GREEN.x) and near(c.y, K.GREEN.y),
    c
  )
  w.restore()
end)

T.section("a re-timing device: another client's level ends a color fade part way, and the light's echo of it tells it")
case(function()
  local base = K.copy(K.ES)
  base.fade.retimes = true
  base.retimes = true
  local w = quiet(base, 50)
  K.color(w, K.RED.x, K.RED.y)
  w.run(3000)
  K.color(w, K.GREEN.x, K.GREEN.y, 750)
  w.run(10)
  report(w, { on = true, level = 0.3 })
  w.run(10)
  report(w, { color = { x = K.GREEN.x, y = K.GREEN.y, mode = "xy" } })
  w.run(5000)
  local c = w.proxy.color or {}
  T.check("the proxy ends in the color the light heads to", near(c.x, K.GREEN.x) and near(c.y, K.GREEN.y), c)
  w.restore()
end)
T.finish()
