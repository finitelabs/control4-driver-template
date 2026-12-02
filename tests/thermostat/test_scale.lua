-- lib.thermostat.scale: conversions, rounding, the resolutions the proxy is told, the device's step, ranges
-- and the heat/cool deadband.

local T = require("testlib")

local Scale = require("lib.thermostat.scale")

T.section("Celsius and Fahrenheit convert exactly, both ways")
do
  T.eq("0 C", Scale.c2f(0), 32)
  T.eq("100 C", Scale.c2f(100), 212)
  T.eq("-40 is the same in both", Scale.c2f(-40), -40)
  T.eq("68 F", Scale.f2c(68), 20)
  T.check("a round trip keeps a value", math.abs(Scale.f2c(Scale.c2f(21.37)) - 21.37) < 1e-9)
  T.eq("a Celsius difference as Fahrenheit has no offset", Scale.deltaF(2), 3.6)
end

T.section("rounding is half away from zero, and a value on a step stays on it")
do
  T.eq("20.25 to 0.5", Scale.roundTo(20.25, 0.5), 20.5)
  T.eq("20.24 to 0.5", Scale.roundTo(20.24, 0.5), 20)
  T.eq("-0.25 to 0.5", Scale.roundTo(-0.25, 0.5), -0.5)
  T.eq("70.3 to 0.2", Scale.format(Scale.roundTo(70.3, 0.2)), "70.4")
  T.eq("0.1 steps keep their value", Scale.format(Scale.roundTo(0.1 * 3, 0.1)), "0.3")
  T.eq("ceil to 0.5", Scale.ceilTo(20.1, 0.5), 20.5)
  T.eq("ceil of a value on a step", Scale.ceilTo(20.5, 0.5), 20.5)
  T.eq("floor to 0.5", Scale.floorTo(20.9, 0.5), 20.5)
  T.eq("floor of a binary near-step", Scale.format(Scale.floorTo(0.1 * 3, 0.1)), "0.3")
end

T.section("a number is told with no trailing zeros and never as -0")
do
  T.eq("whole", Scale.format(21), "21")
  T.eq("half", Scale.format(21.5), "21.5")
  T.eq("two places", Scale.format(70.25), "70.25")
  T.eq("rounded to two places", Scale.format(70.199999999), "70.2")
  T.eq("negative zero", Scale.format(-0.0001), "0")
  T.eq("negative", Scale.format(-3.5), "-3.5")
end

T.section("the resolutions told for a step: the nearest the proxy takes, held to what it shows correctly")
do
  local function res(step)
    local r = Scale.resolution(step)
    return { r.c, r.f }
  end
  T.eq("0.1 C", res(0.1), { 0.1, 0.2 })
  T.eq("0.5 C", res(0.5), { 0.5, 1 })
  T.eq("0.25 C", res(0.25), { 0.1, 0.5 })
  T.eq("1 C is held to 0.5 C, 1.8 F to 1 F", res(1), { 0.5, 1 })
  T.eq("2 C is held to 0.5 C and 1 F", res(2), { 0.5, 1 })
  T.eq("5 C", res(5), { 0.5, 1 })
  local caps = { 0.1, 0.25, 0.5, 1, 2, 5, 10, 0.01 }
  for _, step in ipairs(caps) do
    local r = Scale.resolution(step)
    T.check("step " .. step .. " tells under 1 C and 2 F", r.c < 1 and r.f < 2, r)
  end
end

T.section("a value is shown in a scale rounded to that scale's resolution")
do
  local res = { c = 0.5, f = 1 }
  T.eq("C", Scale.shown(21.3, "C", res), 21.5)
  T.eq("F", Scale.shown(21.3, "F", res), 70)
  T.check("the same shown in F", Scale.sameShown(21.1, 21.3, "F", res))
  T.check("not the same shown in C", not Scale.sameShown(21.1, 21.3, "C", res))
end

T.section("scale names: every form the proxy uses, and nothing else")
do
  for _, s in ipairs({ "C", "c", "CELSIUS", "Celsius" }) do
    T.eq(s, Scale.letter(s), "C")
  end
  for _, s in ipairs({ "F", "f", "FAHRENHEIT" }) do
    T.eq(s, Scale.letter(s), "F")
  end
  for _, s in ipairs({ "K", "", "KELVIN" }) do
    T.eq(s, Scale.letter(s), nil)
  end
  T.eq("not a string", Scale.letter(1), nil)
end

T.section("the device's step: nearest, or onward in a direction")
do
  T.eq("nearest", Scale.onStep(20.3, 0.5), 20.5)
  T.eq("up", Scale.onStep(20.1, 0.5, 1), 20.5)
  T.eq("down", Scale.onStep(20.4, 0.5, -1), 20)
  T.eq("a value on the step stays up", Scale.onStep(20.5, 0.5, 1), 20.5)
end

T.section("a range on the device's step moves its ends inward; a value is held inside it")
do
  local lo, hi = Scale.stepRange({ min = 4.4, max = 35.2 }, 0.5)
  T.eq("ends", { lo, hi }, { 4.5, 35 })
  T.eq("below", Scale.clamp(3, { min = 4.4, max = 35.2 }, 0.5), 4.5)
  T.eq("above", Scale.clamp(40, { min = 4.4, max = 35.2 }, 0.5), 35)
  T.eq("inside", Scale.clamp(20, { min = 4.4, max = 35.2 }, 0.5), 20)
  local a, b = Scale.stepRange({ min = 20.1, max = 20.2 }, 0.5)
  T.eq("a range with no step keeps its ends", { a, b }, { 20.1, 20.2 })
end

T.section("the deadband moves the other setpoint, and the one being set gives way at the other's range")
do
  local ranges = { heat = { min = 5, max = 30 }, cool = { min = 15, max = 35 } }
  T.eq("apart already", { Scale.deadband(20, 25, 2, "heat", ranges, 0.5) }, { 20, 25 })
  T.eq("heat pushes cool", { Scale.deadband(24, 25, 2, "heat", ranges, 0.5) }, { 24, 26 })
  T.eq("cool pushes heat", { Scale.deadband(20, 21, 2, "cool", ranges, 0.5) }, { 19, 21 })
  T.eq("cool stopped at its max, heat gives way", { Scale.deadband(34.5, 35, 2, "heat", ranges, 0.5) }, { 30, 35 })
  T.eq("heat stopped at its min, cool gives way", { Scale.deadband(5, 6, 2, "cool", ranges, 0.5) }, { 5, 15 })
  T.eq(
    "a deadband off the step takes the next step",
    { Scale.deadband(20, 20.5, 1.2, "heat", ranges, 0.5) },
    { 20, 21.5 }
  )
end

T.finish()
