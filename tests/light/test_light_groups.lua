-- The light library in Control4 load groups, over MemoryLight behind the fake proxy: what a stock load group
-- sends a member (measured on a controller), and a group in sync taking the light's own commands. The template's
-- own test: no driver repo gets it.

local HERE = debug.getinfo(1, "S").source:match("@(.*[/\\])") or "./"
package.path = HERE .. "?.lua;" .. package.path

local T = require("testlib")

require("c4_shim")

local K = require("behavior_kit")
local M = require("memory_light")

local GROUP = 1205

local function case(fn)
  K.case(T, fn)
end

local near = K.near

--- A world over a light that offers load groups, lit to `level` when given.
--- @param level integer|nil
--- @return MemoryWorld
local function world(level)
  local o = M.copy(K.ES)
  local profile = M.profile(o)
  profile.loadGroups = true
  o.profile = profile
  return K.world(o, {}, level)
end

--- The commands sent since the mark that change the level.
--- @param w MemoryWorld
--- @return LightCommand[]
local function changes(w)
  local out = {}
  for _, c in ipairs(w.m.sent) do
    if c.kind == "change" and c.setsLevel then
      out[#out + 1] = c
    end
  end
  return out
end

--- Record what the light hands to other devices until `restore` is called.
--- @return {[1]: integer, [2]: string, [3]: table}[] handed
--- @return fun() restore
local function recordHanded()
  local handed = {}
  local sendToDevice = C4.SendToDevice
  C4.SendToDevice = function(c4, id, cmd, params, ...)
    handed[#handed + 1] = { id, cmd, params }
    return sendToDevice(c4, id, cmd, params, ...)
  end
  return handed, function()
    C4.SendToDevice = sendToDevice
  end
end

T.section("a group's On, Off and Set Level arrive as GROUP_SET_LEVEL and act as Set Level")
case(function()
  local w = world(30)
  w.proxy:send("GROUP_SET_LEVEL", { GROUP_ID = GROUP, LEVEL = 100 })
  w.run(5000)
  T.eq("full", w.proxy.level, 100)
  w.proxy:send("GROUP_SET_LEVEL", { GROUP_ID = GROUP, LEVEL = 0 })
  w.run(5000)
  T.eq("off", { w.proxy.level, K.device(w).on }, { 0, false })
  w.restore()
end)

T.section("a group's ramp goes over its time")
case(function()
  local w = world(20)
  w.proxy:send("GROUP_RAMP_TO_LEVEL", { GROUP_ID = GROUP, LEVEL = 80, TIME = 2000 })
  local moved = changes(w)
  T.eq(
    "one change to 80 over 2000 ms",
    { #moved, near((moved[1] or {}).level, 0.8, 0.01), (moved[1] or {}).transitionMs },
    {
      1,
      true,
      2000,
    }
  )
  w.run(5000)
  T.eq("lands", w.proxy.level, 80)
  w.restore()
end)

T.section("a group's hold goes over its rate scaled by the distance left, and its stop holds the light there")
case(function()
  local w = world(30)
  w.proxy:send("GROUP_START_RAMP", { GROUP_ID = GROUP, RAMP_UP = 1, RATE = 5000 })
  local moved = changes(w)
  T.eq("to full over 70 % of 5000 ms", { near((moved[1] or {}).level, 1, 0.01), (moved[1] or {}).transitionMs }, {
    true,
    3500,
  })
  w.run(1000)
  w.proxy:send("GROUP_STOP_RAMP", { GROUP_ID = GROUP })
  T.eq("the stop is sent", #w.m:sentOf("stop"), 1)
  w.run(5000)
  local held = w.proxy.level
  T.check("part way", held > 30 and held < 100, held)
  w.restore()
end)

T.section("a group's click: a hold start and, 3 ms later, a ramp to the end at the click rate, with no stop")
case(function()
  local w = world(60)
  w.proxy:send("GROUP_START_RAMP", { GROUP_ID = GROUP, RAMP_UP = 0, RATE = 5000 })
  w.run(3)
  w.proxy:send("GROUP_RAMP_TO_LEVEL", { GROUP_ID = GROUP, LEVEL = 0, TIME = 750 })
  w.run(5000)
  T.eq("the ramp replaces the hold and ends off", { w.proxy.level, K.device(w).on }, { 0, false })
  T.eq("nothing was stopped", #w.m:sentOf("stop"), 0)
  w.restore()
end)

T.section("two groups that both answer one held press ramp the light once, and their stops hold it on the way")
for _, c in ipairs({ { name = "down from 80", from = 80, up = 0 }, { name = "up from off", from = 0, up = 1 } }) do
  case(function()
    local w = world(80)
    if c.from == 0 then
      w.proxy:send("OFF")
      w.run(10000)
      w.proxy:mark()
    end
    for _, group in ipairs({ GROUP, GROUP + 1 }) do
      w.proxy:send("GROUP_START_RAMP", { GROUP_ID = group, RAMP_UP = c.up, RATE = 5000 })
    end
    w.run(1500)
    T.eq(c.name .. ": no end is told while it ramps", w.proxy:changed(), {})
    for _, group in ipairs({ GROUP, GROUP + 1 }) do
      w.proxy:send("GROUP_STOP_RAMP", { GROUP_ID = group })
    end
    T.eq(c.name .. ": one stop is sent", #w.m:sentOf("stop"), 1)
    w.run(8000)
    local held = w.proxy.level
    T.check(c.name .. ": part way", held > 0 and held < 80, held)
    T.eq(c.name .. ": and the light is there", K.devicePercent(w), held)
    w.restore()
  end)
end

T.section("a group in sync takes the light's On, Off, levels and buttons; the group's own commands still act")
case(function()
  local w = world(30)
  local handed, restore = recordHanded()
  w.proxy:send("JOIN_GROUP", { GROUP_ID = GROUP, KEEP_SYNC = 0 })
  w.proxy:send("SET_LEVEL", { LEVEL = 50 })
  w.run(5000)
  T.eq("out of sync, the light acts and hands nothing on", { w.proxy.level, #handed }, { 50, 0 })

  w.proxy:send("SET_GROUP_SYNC", { GROUP_ID = GROUP, KEEP_SYNC = 1 })
  w.m.sent = {}
  w.proxy:send("OFF")
  w.proxy:send("SET_LEVEL", { LEVEL = 10 })
  w.proxy:send("SET_BRIGHTNESS_TARGET", { LIGHT_BRIGHTNESS_TARGET = 20 })
  K.button(w, 0, 1)
  w.run(5000)
  T.eq("each goes to the group", handed, {
    { GROUP, "OFF", {} },
    { GROUP, "SET_LEVEL", { LEVEL = 10 } },
    { GROUP, "RAMP_TO_LEVEL", { LEVEL = 20, TIME = tostring(w.m.light.settings:forMotion().rate) } },
    { GROUP, "BUTTON_ACTION", { BUTTON_ID = 0, ACTION = 1 } },
  })
  T.eq("and the light does nothing itself", { #w.m.sent, w.proxy.level }, { 0, 50 })

  w.proxy:send("GROUP_SET_LEVEL", { GROUP_ID = GROUP, LEVEL = 0 })
  w.run(5000)
  T.eq("the group's own level acts, and is not handed back", { w.proxy.level, #handed }, { 0, 4 })

  w.proxy:send("LEAVE_GROUP", { GROUP_ID = GROUP })
  w.proxy:send("ON")
  w.run(5000)
  T.eq("out of the group, the light acts", { K.device(w).on, #handed }, { true, 4 })
  restore()
  w.restore()
end)

T.section("a press a group in sync takes is echoed after what the group has the light do, and a link's is not")
case(function()
  local w = world()
  w.proxy:send("JOIN_GROUP", { GROUP_ID = GROUP, KEEP_SYNC = 1 })
  local handed = {}
  local sendToDevice = C4.SendToDevice
  -- Answer inside the command, so the light tells its CHANGING before the handoff returns.
  C4.SendToDevice = function(_, _, cmd, params)
    handed[#handed + 1] = { cmd, tonumber(params.BUTTON_ID), tonumber(params.ACTION) }
    if tonumber(params.ACTION) == 1 then
      w.proxy:send("GROUP_START_RAMP", { GROUP_ID = GROUP, RAMP_UP = 1, RATE = 5000 })
    else
      w.proxy:send("GROUP_RAMP_TO_LEVEL", { GROUP_ID = GROUP, LEVEL = 100, TIME = 250 })
    end
  end
  local function said()
    local out = {}
    for _, cmd in ipairs(w.proxy:said()) do
      if cmd == "LIGHT_BRIGHTNESS_CHANGING" or cmd == "BUTTON_ACTION" then
        out[#out + 1] = cmd
      end
    end
    return out
  end
  w.proxy:mark()
  K.button(w, 2, 1)
  T.eq("the press, after its ramp", said(), { "LIGHT_BRIGHTNESS_CHANGING", "BUTTON_ACTION" })
  T.eq("as it came", w.proxy:last("BUTTON_ACTION"), { BUTTON_ID = 2, ACTION = 1 })
  w.run(100)
  w.proxy:mark()
  K.button(w, 2, 2)
  T.eq("the click, after its ramp", said(), { "LIGHT_BRIGHTNESS_CHANGING", "BUTTON_ACTION" })
  T.eq("as it came", w.proxy:last("BUTTON_ACTION"), { BUTTON_ID = 2, ACTION = 2 })
  w.run(5000)
  T.eq("the group had one press and one click", handed, { { "BUTTON_ACTION", 2, 1 }, { "BUTTON_ACTION", 2, 2 } })
  T.eq("and the light is full", w.proxy.level, 100)
  w.proxy:mark()
  w.proxy:link(301, "DO_PUSH")
  w.proxy:link(301, "DO_CLICK")
  T.eq("a link's press goes to the group", #handed, 4)
  T.eq("and is not echoed", w.proxy:last("BUTTON_ACTION"), nil)
  C4.SendToDevice = sendToDevice
  w.restore()
end)

T.section("a hold during a fade, on a light whose groups in sync take it, dims on, is echoed, and stops at the release")
for _, c in ipairs({
  { name = "Bottom, fading to off", button = 1, from = 80, to = 0 },
  { name = "Bottom, fading to off, two groups", button = 1, from = 80, to = 0, second = true },
  { name = "Top, fading up", button = 0, from = 20, to = 100 },
  { name = "Top, fading up, two groups", button = 0, from = 20, to = 100, second = true },
}) do
  case(function()
    local w = world(c.from)
    local groups = { GROUP, c.second and GROUP + 1 or nil }
    for _, group in ipairs(groups) do
      w.proxy:send("JOIN_GROUP", { GROUP_ID = group, KEEP_SYNC = 1 })
    end
    local handed = {}
    local sendToDevice = C4.SendToDevice
    C4.SendToDevice = function(_, id, _, params)
      handed[#handed + 1] = { id, tonumber(params.BUTTON_ID), tonumber(params.ACTION) }
      if tonumber(params.ACTION) == 1 then
        w.proxy:send("GROUP_START_RAMP", { GROUP_ID = id, RAMP_UP = c.to > 0 and 1 or 0, RATE = 5000 })
      else
        w.proxy:send("GROUP_STOP_RAMP", { GROUP_ID = id })
      end
    end
    for _, group in ipairs(groups) do
      w.proxy:send("GROUP_RAMP_TO_LEVEL", { GROUP_ID = group, LEVEL = c.to, TIME = 4000 })
    end
    w.run(1000)
    w.proxy:mark()
    K.button(w, c.button, 1)
    T.eq(c.name .. ": the press, after its ramp", w.proxy:said(), { "LIGHT_BRIGHTNESS_CHANGING", "BUTTON_ACTION" })
    w.run(1000)
    T.eq(c.name .. ": no end is told while it ramps", w.proxy:changed(), {})
    K.button(w, c.button, 0)
    local echoed = {}
    for _, params in ipairs(w.proxy:told("BUTTON_ACTION")) do
      echoed[#echoed + 1] = { params.BUTTON_ID, params.ACTION }
    end
    T.eq(c.name .. ": the press and the release are echoed", echoed, { { c.button, 1 }, { c.button, 0 } })
    w.run(8000)
    local each = {}
    for _, action in ipairs({ 1, 0 }) do
      for _, group in ipairs(groups) do
        each[#each + 1] = { group, c.button, action }
      end
    end
    T.eq(c.name .. ": each group has one press and one release", handed, each)
    T.eq(c.name .. ": one stop is sent", #w.m:sentOf("stop"), 1)
    local held = w.proxy.level
    T.check(c.name .. ": held on the way", held > math.min(c.from, c.to) and held < math.max(c.from, c.to), held)
    T.eq(c.name .. ": and the light is there", K.devicePercent(w), held)
    C4.SendToDevice = sendToDevice
    w.restore()
  end)
end

T.section("an offline light in a group in sync still echoes, so the group has each press once")
case(function()
  local w = world(30)
  w.proxy:send("JOIN_GROUP", { GROUP_ID = GROUP, KEEP_SYNC = 1 })
  local handed, restore = recordHanded()
  w.m.light:lost()
  K.button(w, 2, 1)
  K.button(w, 2, 2)
  T.eq("one press and one click", handed, {
    { GROUP, "BUTTON_ACTION", { BUTTON_ID = 2, ACTION = 1 } },
    { GROUP, "BUTTON_ACTION", { BUTTON_ID = 2, ACTION = 2 } },
  })
  restore()
  w.restore()
end)

T.section("membership survives a driver restart")
case(function()
  local w = world(30)
  local handed, restore = recordHanded()
  w.proxy:send("JOIN_GROUP", { GROUP_ID = GROUP, KEEP_SYNC = 1 })
  w.restart()
  w.proxy:send("TOGGLE")
  T.eq("the group in sync still takes the light's Toggle", handed, { { GROUP, "TOGGLE", {} } })
  w.proxy:send("LEAVE_GROUP", { GROUP_ID = GROUP })
  restore()
  w.restore()
end)

T.finish()
