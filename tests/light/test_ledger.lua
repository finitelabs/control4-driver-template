-- The Ledger's rules, case by case: what each report and deadline
-- tells Light to adopt, which aspects another hand moved, and when it asks the device.
--
-- Run against a render with the light token:
--   "$RENDER/test/run_test.sh" "$PWD/tests/light/test_ledger.lua"

local T = require("testlib")

require("c4_shim")

local F = require("c4_fixtures")
local Ledger = require("lib.light.ledger")

local clock = F.virtualClock()

local RED = { x = 0.64, y = 0.33, mode = "xy" }
local BLUE = { x = 0.15, y = 0.06, mode = "xy" }
local GREEN = { x = 0.3, y = 0.6, mode = "xy" }
local WHITE = { mode = "cct", kelvin = 3200 }
WHITE.x, WHITE.y = C4:ColorCCTtoXY(WHITE.kelvin)
local NEAR_RED = { x = 0.644, y = 0.326, mode = "xy" }
local PAST_RED = { x = 0.646, y = 0.33, mode = "xy" }

--- @class LedgerCaseDevice
--- @field shows LightMidChange|nil
--- @field waitMs integer|nil
--- @field refresh boolean|nil
--- @field colorWhileOff LightColorWhileOff|nil
--- @field levelSteps integer|nil
--- @field dims boolean|nil Default true.
--- @field walk boolean|nil A walk fade, in 0 ms steps every 100 ms.
--- @field retimes boolean|nil A device fade whose commands restart every channel.
--- @field members LightGamut[]|nil

--- A checked device: every default but the case's own.
--- @param o LedgerCaseDevice|nil
--- @return LightDevice
local function device(o)
  o = o or {}
  return {
    dims = o.dims ~= false,
    color = true,
    members = o.members,
    colorWhileOff = o.colorWhileOff or "send",
    levelSteps = o.levelSteps or 255,
    fade = o.walk and { kind = "walk", maxMs = 60000, stepMs = 100 }
      or { kind = "device", curve = "linear", preOn = false, retimes = o.retimes == true, maxMs = 65535 },
    feedback = { shows = o.shows or "target", waitMs = o.waitMs or 1000, refresh = o.refresh == true },
  }
end

--- @class LedgerCaseCommand
--- @field on boolean|nil Default true.
--- @field fromOff boolean|nil
--- @field level number|nil
--- @field color LightColor|nil
--- @field fromLevel number|nil Default 0.5.
--- @field fromColor LightColor|nil
--- @field setsLevel boolean|nil Default: a level, an off or an on from off. false: the on is only carried.

--- A command: a level when it names one, a color when it names one.
--- @param o LedgerCaseCommand
--- @return LightCommand
local function command(o)
  return {
    kind = "change",
    on = o.on ~= false,
    fromOff = o.fromOff == true,
    level = o.level or 0.5,
    color = o.color,
    -- Every off and every on from off changes the output (types.lua, setsLevel).
    setsLevel = o.setsLevel ~= false and (o.level ~= nil or o.on == false or o.fromOff == true),
    setsColor = o.color ~= nil,
    transitionMs = 0,
    from = { level = o.fromLevel or 0.5, color = o.fromColor },
    colorUnchosen = false,
  }
end

--- @class LedgerOut
--- @field due LightAspect|nil The deadline's aspect; nil for a report.
--- @field heard LightHeard

--- @param o table|nil { settle, foreign, ask, first, others, kept }
--- @param due LightAspect|nil
--- @return LedgerOut
local function H(o, due)
  o = o or {}
  return {
    due = due,
    heard = {
      settle = o.settle or {},
      foreign = o.foreign or {},
      ask = o.ask == true,
      first = o.first or {},
      others = o.others,
      kept = o.kept,
    },
  }
end

--- @class LedgerStep
--- @field now LightNow|nil Changes to Motion's values before the step.
--- @field send LedgerCaseCommand|nil
--- @field land integer|nil The command's landing, ms from now.
--- @field hear LightReport|nil
--- @field run integer|nil

--- @class LedgerCase
--- @field name string
--- @field dev LedgerCaseDevice|nil
--- @field now LightNow|nil Motion's values at the start; by default on at 0.5 in red.
--- @field unknown LightAspect[]|nil Aspects Motion does not know at the start.
--- @field fresh boolean|nil Start before the first report, so the first-report rule applies.
--- @field inDimToWarm boolean|nil The light was in Dim-To-Warm before the commands.
--- @field steps LedgerStep[]
--- @field want LedgerOut[]

--- Run one case and return what each report and deadline said.
--- @param case LedgerCase
--- @return LedgerOut[]
local function run(case)
  local outs = {}
  local now = { on = true, level = 0.5, color = RED, levelRamping = false, colorRamping = false }
  for k, v in pairs(case.now or {}) do
    now[k] = v
  end
  for _, aspect in ipairs(case.unknown or {}) do
    now[aspect] = nil
  end
  local ledger
  local light = {}
  function light._due(_, aspect)
    outs[#outs + 1] = { due = aspect, heard = ledger:due(aspect, now) }
  end
  ledger = Ledger.new(light)
  ledger:declare(device(case.dev))
  ledger.inDimToWarm = case.inDimToWarm
  if not case.fresh then
    ledger:heard({ kind = "push", on = now.on, level = now.level, color = now.color }, now)
  end
  for _, step in ipairs(case.steps) do
    for k, v in pairs(step.now or {}) do
      now[k] = v
    end
    if step.send then
      local cmd = command(step.send)
      local landing = clock.now() + (step.land or 0)
      ledger:sent(cmd, { on = landing, level = landing, color = landing })
      now.on = cmd.on
      if cmd.setsLevel then
        now.level = cmd.level
      end
      if cmd.setsColor then
        now.color = cmd.color
      end
    elseif step.hear then
      outs[#outs + 1] = { heard = ledger:heard(step.hear, now) }
    elseif step.run then
      clock.run(step.run)
    end
  end
  ledger:closeAll()
  return outs
end

--- @type table<string, LedgerCase[]>
local CASES = {}

CASES["a held color"] = {
  {
    name = "while a color is held, an off report carries no color news, its first included, only the color kept",
    dev = { colorWhileOff = "hold" },
    now = { on = false, colorHeld = true },
    fresh = true,
    steps = {
      { hear = { kind = "push", on = false, level = 0.5, color = BLUE } },
      { hear = { kind = "push", on = true, color = RED } },
    },
    -- The color's first report is the lit one, and it matches the color the proxy shows.
    want = {
      H({ first = { "on", "level" }, kept = BLUE }),
      H({ settle = { on = true }, foreign = { "on" }, first = { "color" } }),
    },
  },
  {
    name = "a report with no on, while a color is held, carries no color news, only the color kept",
    dev = { colorWhileOff = "hold" },
    now = { on = false, colorHeld = true },
    steps = { { hear = { kind = "push", color = BLUE } } },
    want = { H({ kept = BLUE }) },
  },
  {
    name = "a hold device off with no color held takes the color an off report brings (a vendor app's pick)",
    dev = { colorWhileOff = "hold" },
    now = { on = false },
    steps = { { hear = { kind = "push", on = false, color = BLUE } } },
    want = { H({ settle = { color = BLUE }, foreign = { "color" }, others = true }) },
  },
  {
    name = "a report that says on carries its color even while one is held",
    dev = { colorWhileOff = "hold" },
    now = { on = false, colorHeld = true },
    steps = { { hear = { kind = "push", on = true, color = BLUE } } },
    -- The held color kept the start's report from being the color's first: this one is, so the first-report rule adopts it.
    want = { H({ settle = { on = true, color = BLUE }, foreign = { "on" }, first = { "color" }, others = true }) },
  },
  {
    name = "a send device takes the color an off report carries",
    now = { on = false },
    fresh = true,
    steps = { { hear = { kind = "push", on = false, color = BLUE } } },
    want = { H({ settle = { color = BLUE }, first = { "on", "color" }, others = true }) },
  },
}

CASES["the first report"] = {
  {
    name = "a match with what the library holds tells nothing",
    fresh = true,
    steps = { { hear = { kind = "push", on = true, level = 0.5, color = RED } } },
    want = { H({ first = { "on", "level", "color" } }) },
  },
  {
    name = "a difference is adopted, and is no other hand's",
    fresh = true,
    steps = { { hear = { kind = "final", on = false, level = 0.3 } } },
    want = { H({ settle = { on = false, level = 0.3 }, first = { "on", "level" } }) },
  },
  {
    name = "a seed counts as the first",
    fresh = true,
    steps = { { hear = { kind = "seed", level = 0.3 } } },
    want = { H({ settle = { level = 0.3 }, first = { "level" } }) },
  },
  {
    name = "each aspect has a first of its own",
    fresh = true,
    steps = {
      { hear = { kind = "push", level = 0.5 } },
      { hear = { kind = "push", level = 0.3, color = BLUE } },
    },
    want = {
      H({ first = { "level" } }),
      H({ settle = { level = 0.3, color = BLUE }, foreign = { "level" }, first = { "color" }, others = true }),
    },
  },
  {
    name = "within the device's step is a match",
    dev = { levelSteps = 100 },
    fresh = true,
    steps = { { hear = { kind = "push", level = 0.504 } } },
    want = { H({ first = { "level" } }) },
  },
  {
    name = "a value the library does not know is a difference",
    unknown = { "level" },
    fresh = true,
    steps = { { hear = { kind = "push", level = 0.4 } } },
    want = { H({ settle = { level = 0.4 }, first = { "level" } }) },
  },
  {
    name = "a full color at the xy the library holds as a white is news: colors compare with their mode",
    fresh = true,
    now = { color = { x = 0.64, y = 0.33, mode = "cct" } },
    steps = { { hear = { kind = "push", on = true, level = 0.5, color = RED } } },
    want = { H({ settle = { color = RED }, first = { "on", "level", "color" } }) },
  },
}

CASES["seeds"] = {
  {
    name = "a seed after the first fills nothing",
    steps = { { hear = { kind = "seed", level = 0.3, color = BLUE } } },
    want = { H() },
  },
  {
    name = "nor inside a window",
    steps = { { send = { level = 0.8 } }, { hear = { kind = "seed", level = 0.3 } } },
    want = { H() },
  },
}

CASES["no command out"] = {
  {
    name = "a report of what the library holds is nothing",
    steps = { { hear = { kind = "push", level = 0.5 } } },
    want = { H() },
  },
  {
    name = "another hand's value is adopted and named",
    steps = { { hear = { kind = "push", level = 0.2 } } },
    want = { H({ settle = { level = 0.2 }, foreign = { "level" } }) },
  },
  {
    name = "a final or a moving answer outside a window is weighed the same",
    steps = { { hear = { kind = "final", level = 0.2 } }, { hear = { kind = "moving", level = 0.3 } } },
    want = {
      H({ settle = { level = 0.2 }, foreign = { "level" } }),
      H({ settle = { level = 0.3 }, foreign = { "level" } }),
    },
  },
  {
    name = "on a refresh device, an on with no level asks, and is told with the level",
    dev = { refresh = true },
    now = { on = false },
    steps = { { hear = { kind = "push", on = true } }, { hear = { kind = "push", level = 0.7 } } },
    want = { H({ foreign = { "on" }, ask = true }), H({ settle = { level = 0.7, on = true } }) },
  },
  {
    name = "with no level by the deadline, the on is told at the level last known",
    dev = { refresh = true },
    now = { on = false },
    steps = { { hear = { kind = "push", on = true } }, { run = 1000 } },
    want = { H({ foreign = { "on" }, ask = true }), H({ settle = { on = true } }, "on"), H(nil, "level") },
  },
  {
    name = "a device that cannot refresh has its on adopted at once",
    now = { on = false },
    steps = { { hear = { kind = "push", on = true } } },
    want = { H({ settle = { on = true }, foreign = { "on" } }) },
  },
  {
    name = "a color sent while the on waits for its level opens no on window, and the level asks again",
    dev = { refresh = true },
    now = { on = false },
    steps = {
      { hear = { kind = "push", on = true } },
      { send = { on = false, setsLevel = false, color = BLUE } },
      { run = 1000 },
      { hear = { kind = "final", level = 0.7 } },
    },
    want = {
      H({ foreign = { "on" }, ask = true }),
      H({ settle = { on = true } }, "on"),
      H({ ask = true }, "level"),
      H({ ask = true }, "color"),
      H({ settle = { level = 0.7 } }),
    },
  },
  {
    name = "a level sent while the on waits for its level is a command's, and the on stands as lit for it",
    dev = { refresh = true },
    now = { on = false },
    steps = {
      { hear = { kind = "push", on = true } },
      { send = { fromOff = true, level = 0.8 } },
      { hear = { kind = "push", level = 0.8 } },
      { run = 1000 },
    },
    -- The command lit the light, so at the deadline the held on is one the library already holds: no news.
    want = { H({ foreign = { "on" }, ask = true }), H(), H(nil, "on") },
  },
  {
    name = "an on answered alone waits for its level: the on is told with the level, never at the level kept",
    dev = { refresh = true, shows = "position" },
    now = { on = false },
    steps = {
      { hear = { kind = "push", on = true } },
      { hear = { kind = "seed", on = true, level = 1 } },
      { hear = { kind = "final", on = true } },
      { hear = { kind = "final", level = 0.2 } },
    },
    want = { H({ foreign = { "on" }, ask = true }), H(), H(), H({ settle = { level = 0.2, on = true } }) },
  },
}

CASES["answers to a read"] = {
  {
    name = "a final settles whatever it shows, and the window closes",
    steps = { { send = { level = 0.8 }, land = 500 }, { hear = { kind = "final", level = 0.6 } }, { run = 3000 } },
    want = { H({ settle = { level = 0.6 } }) },
  },
  {
    name = "a final during a ramp ends it there",
    steps = {
      { send = { level = 0.8 }, land = 3000, now = { levelRamping = true } },
      { hear = { kind = "final", level = 0.6 } },
    },
    want = { H({ settle = { level = 0.6 } }) },
  },
  {
    name = "a moving answer is held, and adopted at the deadline",
    dev = { shows = "position", refresh = true },
    steps = {
      { send = { level = 0.8 }, land = 500 },
      { hear = { kind = "moving", level = 0.6 } },
      { run = 1500 },
      { run = 1000 },
    },
    -- On a position device that reads back, a held position is read once at the deadline before it's adopted.
    want = { H(), H({ ask = true }, "level"), H({ settle = { level = 0.6 } }, "level") },
  },
  {
    name = "an off pushed during a lit ramp, then read back moving, is another hand's off at once",
    dev = { shows = "position", refresh = true },
    now = { level = 0.2 },
    steps = {
      { send = { level = 1, fromLevel = 0.2 }, land = 30000, now = { levelRamping = true } },
      { run = 3000 },
      { hear = { kind = "push", on = false } },
      { hear = { kind = "moving", on = false } },
    },
    -- A light on its way to lit is never off.
    want = { H({ ask = true }), H({ settle = { on = false }, foreign = { "on" } }) },
  },
  {
    name = "a stale off read back moving on ends there, so a real off after it is read and told at once",
    dev = { shows = "position", refresh = true },
    now = { level = 0.2 },
    steps = {
      { send = { level = 1, fromLevel = 0.2 }, land = 20000, now = { levelRamping = true } },
      { run = 3000 },
      { hear = { kind = "push", on = false } },
      { hear = { kind = "moving", on = true } },
      { run = 3000 },
      { hear = { kind = "push", on = false } },
      { hear = { kind = "moving", on = false } },
    },
    want = { H({ ask = true }), H(), H({ ask = true }), H({ settle = { on = false }, foreign = { "on" } }) },
  },
  {
    name = "a moving on during a fade to off is the light on its way, held",
    dev = { shows = "position", refresh = true },
    steps = {
      { send = { on = false }, land = 3000, now = { levelRamping = true } },
      { hear = { kind = "moving", on = true } },
    },
    want = { H() },
  },
  {
    name = "a final that matches the newest sent in device steps settles on the sent value, not its rounding",
    dev = { shows = "position" },
    steps = { { send = { level = 0.5 } }, { hear = { kind = "final", level = 0.5013 } } },
    want = { H({ settle = { level = 0.5 } }) },
  },
}

CASES["the newest command's echo"] = {
  {
    name = "under target with no ramp running, it closes the window",
    steps = { { send = { level = 0.8 } }, { hear = { kind = "push", level = 0.8 } }, { run = 2000 } },
    want = { H() },
  },
  {
    name = "under target during a ramp, it keeps the window open and drops what was held",
    steps = {
      { send = { level = 0.8 }, land = 3000, now = { levelRamping = true } },
      { hear = { kind = "push", level = 0.5 } },
      { hear = { kind = "push", level = 0.8 } },
      { run = 5000 },
    },
    want = { H(), H(), H(nil, "level") },
  },
  {
    name = "under position, the light is at the end, so a running ramp ends there",
    dev = { shows = "position" },
    steps = {
      { send = { level = 0.8 }, land = 3000, now = { levelRamping = true } },
      { hear = { kind = "push", level = 0.8 } },
      { run = 5000 },
    },
    want = { H({ settle = { level = 0.8 } }) },
  },
  {
    name = "under position, a color's target read while its ramp runs is read at once by the device: the ramp runs on",
    dev = { shows = "position", refresh = true },
    steps = {
      { send = { color = BLUE }, land = 2000, now = { colorRamping = true } },
      { hear = { kind = "push", color = BLUE } },
      { now = { colorRamping = false }, run = 3000 },
    },
    -- The ramp's end tells the color; its deadline, the echo heard, closes quietly.
    want = { H(), H(nil, "color") },
  },
  {
    name = "a color within the tolerance is the echo",
    steps = { { send = { color = RED } }, { hear = { kind = "push", color = NEAR_RED } }, { run = 2000 } },
    want = { H() },
  },
  {
    name = "an off's echo closes its window, after a stale on from before it was held",
    steps = {
      { send = { on = false } },
      { hear = { kind = "push", on = true } },
      { hear = { kind = "push", on = false } },
      { run = 2000 },
    },
    want = { H(), H() },
  },
}

CASES["history"] = {
  {
    name = "an older command's value is held, and the newest's echo clears it",
    steps = {
      { send = { level = 0.8 } },
      { send = { level = 0.3 } },
      { hear = { kind = "push", level = 0.8 } },
      { hear = { kind = "push", level = 0.3 } },
      { run = 2000 },
    },
    want = { H(), H() },
  },
  {
    name = "the value from before the window, with no echo after, is adopted at the deadline",
    steps = { { send = { level = 0.8 } }, { hear = { kind = "push", level = 0.5 } }, { run = 1000 } },
    want = { H(), H({ settle = { level = 0.5 } }, "level") },
  },
  {
    name = "on a refresh device, an off held against an on asks once",
    dev = { refresh = true },
    now = { on = false },
    steps = {
      { send = { on = true, fromOff = true } },
      { hear = { kind = "push", on = false } },
      { hear = { kind = "push", on = false } },
    },
    want = { H({ ask = true }), H() },
  },
  {
    name = "a device that cannot refresh holds it without asking",
    now = { on = false },
    steps = { { send = { on = true, fromOff = true } }, { hear = { kind = "push", on = false } }, { run = 1000 } },
    -- The on from off set the level too: its window closes on the command at the deadline.
    want = { H(), H({ settle = { on = false } }, "on"), H(nil, "level") },
  },
  {
    name = "once the newest command's echo is heard, the value from before is another hand's",
    steps = {
      { send = { level = 0.3, fromLevel = 1.0 }, land = 5000, now = { levelRamping = true } },
      { hear = { kind = "push", level = 0.3 } },
      { hear = { kind = "push", level = 1.0 } },
    },
    want = { H(), H({ settle = { level = 1.0 }, foreign = { "level" } }) },
  },
  {
    name = "under target, history during the aspect's ramp is dropped, so the deadline keeps the ramp",
    steps = {
      { send = { color = BLUE, fromColor = RED, setsLevel = false }, land = 5000, now = { colorRamping = true } },
      { hear = { kind = "push", color = RED } },
      { run = 6000 },
    },
    want = { H(), H(nil, "color") },
  },
  {
    name = "under position the same report may be the light on its way: held, and adopted at the deadline",
    dev = { shows = "position" },
    steps = {
      { send = { color = BLUE, fromColor = RED, setsLevel = false }, land = 5000, now = { colorRamping = true } },
      { hear = { kind = "push", color = RED } },
      { run = 6000 },
    },
    want = { H(), H({ settle = { color = RED } }, "color") },
  },
  {
    name = "a report another hand made is its state whole: an on held as history comes with its foreign level",
    now = { on = false },
    steps = {
      { send = { on = true, fromOff = true, level = 0.6 } },
      { send = { on = false } },
      { hear = { kind = "push", on = true, level = 0.8 } },
    },
    want = { H({ settle = { level = 0.8, on = true }, foreign = { "level", "on" } }) },
  },
  {
    name = "an off held as history carries that stale state's kept level, never a lit one",
    now = { on = false },
    steps = {
      { send = { on = true, fromOff = true, level = 0.6 } },
      { hear = { kind = "push", on = false, level = 0.87 } },
    },
    want = { H() },
  },
  {
    name = "an on sent back before the off ahead of it is heard: the light's on from before both is history",
    steps = {
      { send = { on = false } },
      { send = { on = true, fromOff = true } },
      { hear = { kind = "push", on = true } },
      { hear = { kind = "push", on = false } },
      { hear = { kind = "push", on = true } },
      { run = 2000 },
    },
    -- The off's late echo is history too, and the on's echo after it closes the window: nothing is news.
    want = { H(), H(), H(), H(nil, "level") },
  },
  {
    name = "an on sent back before the off ahead of it is heard, with no report after its own: adopted at the deadline",
    steps = {
      { send = { on = false } },
      { send = { on = true, fromOff = true } },
      { hear = { kind = "push", on = true } },
      { run = 2000 },
    },
    -- The on adopted is the one the proxy shows: no news.
    want = { H(), H(nil, "on"), H(nil, "level") },
  },
}

CASES["a value no command sent"] = {
  {
    name = "under target, it is another hand's and closes the window",
    steps = { { send = { level = 0.8 } }, { hear = { kind = "push", level = 0.2 } }, { run = 2000 } },
    want = { H({ settle = { level = 0.2 }, foreign = { "level" } }) },
  },
  {
    name = "under position, it may be the light on its way, and is held",
    dev = { shows = "position" },
    steps = { { send = { level = 0.8 }, land = 1000 }, { hear = { kind = "push", level = 0.6 } }, { run = 3000 } },
    want = { H(), H({ settle = { level = 0.6 } }, "level") },
  },
  {
    name = "a color past the tolerance is another hand's",
    steps = { { send = { color = RED } }, { hear = { kind = "push", color = PAST_RED } } },
    want = { H({ settle = { color = PAST_RED }, foreign = { "color" } }) },
  },
  {
    name = "a command that keeps the light on opens no on window, so an off is another hand's",
    steps = { { send = { level = 0.8 } }, { hear = { kind = "push", on = false } } },
    want = { H({ settle = { on = false }, foreign = { "on" } }) },
  },
}

CASES["after the deadline's ask"] = {
  {
    name = "the first push settles, even one that reads as history",
    dev = { refresh = true },
    steps = {
      { send = { level = 0.8 } },
      { run = 1000 },
      { hear = { kind = "push", level = 0.5 } },
      { run = 3000 },
    },
    want = { H({ ask = true }, "level"), H({ settle = { level = 0.5 } }) },
  },
  {
    name = "a moving answer after it is still held",
    dev = { refresh = true, shows = "position" },
    steps = {
      { send = { level = 0.8 } },
      { run = 1000 },
      { hear = { kind = "moving", level = 0.6 } },
      { run = 1000 },
    },
    want = { H({ ask = true }, "level"), H(), H({ settle = { level = 0.6 } }, "level") },
  },
}

CASES["the deadline"] = {
  {
    name = "a position no command sent, reported once the change landed, is adopted at the deadline with no read",
    dev = { shows = "position", refresh = true },
    steps = {
      { send = { level = 0.01 } },
      { run = 60 },
      { hear = { kind = "push", level = 0.05 } },
      { run = 1000 },
    },
    -- A light that clamps a level to its minimum landed there; one still on its way is read first.
    want = { H(), H({ settle = { level = 0.05 } }, "level") },
  },
  {
    name = "heard with nothing held keeps the command",
    steps = {
      { send = { level = 0.8 }, land = 2000, now = { levelRamping = true } },
      { hear = { kind = "push", level = 0.8 } },
      { run = 3000 },
    },
    want = { H(), H(nil, "level") },
  },
  {
    name = "silence on a refresh device asks once and extends once, then keeps the command",
    dev = { refresh = true },
    steps = { { send = { level = 0.8 } }, { run = 1000 }, { run = 1000 }, { run = 5000 } },
    want = { H({ ask = true }, "level"), H(nil, "level") },
  },
  {
    name = "silence on a device that cannot refresh keeps the command",
    steps = { { send = { level = 0.8 } }, { run = 1000 } },
    want = { H(nil, "level") },
  },
  {
    name = "it falls at the landing plus the wait",
    dev = { waitMs = 500 },
    steps = { { send = { level = 0.8 }, land = 2000 }, { run = 2499 }, { hear = { kind = "moving" } }, { run = 1 } },
    -- The empty report marks the time: nothing came due before it.
    want = { H(), H(nil, "level") },
  },
  {
    name = "a second command extends the window and moves its deadline",
    steps = {
      { send = { level = 0.8 } },
      { run = 600 },
      { send = { level = 0.3 } },
      { run = 900 },
      { hear = { kind = "moving" } },
      { run = 100 },
    },
    want = { H(), H(nil, "level") },
  },
  {
    name = "on a refresh device a report from before the command, held at the deadline, is read once first",
    dev = { refresh = true },
    steps = {
      { send = { color = BLUE, fromColor = RED } },
      { hear = { kind = "push", color = RED } },
      { run = 1000 },
      { hear = { kind = "push", color = BLUE } },
    },
    -- The command may have landed unheard: the read, not the stale report, says where the light is.
    want = { H(), H({ ask = true }, "color"), H({ settle = { color = BLUE } }) },
  },
  {
    name = "an off just after a turn-on: the turn-on's late echo is history, and nothing is told",
    now = { on = false, level = 0.6 },
    steps = {
      { send = { level = 0.6 } },
      -- 5 ms in, the light has barely left its bottom step: that is the level the off keeps.
      { send = { on = false, level = 0.02 } },
      { hear = { kind = "push", on = true, level = 0.6 } },
      { hear = { kind = "push", on = false, level = 0.02 } },
    },
    want = { H(), H() },
  },
  {
    name = "an off keeps the window of the level before it, whose deadline adopts and asks nothing",
    dev = { refresh = true },
    steps = { { send = { level = 0.7 } }, { send = { on = false, level = 0.7 } }, { run = 2000 } },
    want = { H(nil, "level"), H({ ask = true }, "on"), H(nil, "on") },
  },
  {
    name = "an off after the level's read was asked: its window waits out the off's fade and tells nothing",
    dev = { shows = "position", refresh = true },
    steps = {
      { send = { level = 0.6 } },
      { run = 1000 },
      { send = { on = false, level = 0.6, fromLevel = 0.6 }, land = 3000, now = { levelRamping = true } },
      { hear = { kind = "push", on = true, level = 0.3 } },
      { run = 3500 },
      { now = { levelRamping = false } },
      { run = 1000 },
    },
    -- The position on its way to off is the fade's own, and the read's late answer is moot once the light is off.
    want = { H({ ask = true }, "level"), H(), H({ ask = true }, "on"), H(nil, "level") },
  },
}

CASES["One attribute at a time, and walks"] = {
  {
    name = "a pre-on's On/Off echo on a position device settles nothing: the level's ramp runs on",
    dev = { shows = "position", refresh = true, waitMs = 1500 },
    now = { on = false },
    steps = {
      { send = { fromOff = true, level = 0.0039 } },
      { send = { level = 1 }, land = 3000 },
      { now = { levelRamping = true } },
      { hear = { kind = "push", on = true } },
    },
    want = { H() },
  },
  {
    name = "a read's On/Off answer alone waits for its Level answer, and both are told together",
    dev = { shows = "position", refresh = true },
    now = { on = true, level = 0.2 },
    steps = {
      { send = { on = false, level = 0.2 } },
      { now = { levelRamping = true } },
      { hear = { kind = "final", on = true } },
      { hear = { kind = "final", level = 0.0118 } },
    },
    want = { H(), H({ settle = { level = 0.0118, on = true } }) },
  },
  {
    name = "an Off report while a lit light's level runs is held, and the device is read once",
    dev = { shows = "position", refresh = true },
    steps = {
      { send = { level = 0.8 }, land = 2000 },
      { now = { levelRamping = true } },
      { hear = { kind = "push", on = false } },
      { hear = { kind = "final", on = true } },
    },
    -- The read's answer says lit: the off was from before the command.
    want = { H({ ask = true }), H() },
  },
  {
    name = "an Off report held while a lit light's level runs is adopted at the deadline when nothing else comes",
    dev = { shows = "position", refresh = true },
    steps = {
      { send = { level = 0.8 }, land = 2000 },
      { now = { levelRamping = true } },
      { hear = { kind = "push", on = false } },
      { now = { levelRamping = false } },
      { run = 3000 },
    },
    -- The level command was never answered, so its deadline asks; the on's adopts the held off.
    want = { H({ ask = true }), H({ ask = true }, "level"), H({ settle = { on = false } }, "on") },
  },
  {
    name = "a position device's held color is read once before the deadline adopts it",
    dev = { shows = "position", refresh = true },
    steps = {
      { send = { color = BLUE }, land = 500 },
      { hear = { kind = "push", color = NEAR_RED } },
      { run = 1500 },
      { hear = { kind = "push", color = PAST_RED } },
      { hear = { kind = "final", color = BLUE } },
    },
    -- A push after the ask is still the light on its way; the read's answer settles.
    want = { H(), H({ ask = true }, "color"), H(), H({ settle = { color = BLUE } }) },
  },
  {
    name = "a command while another hand's on waits for its level asks again once it is out, not at the deadline",
    dev = { shows = "position", refresh = true, waitMs = 11500 },
    now = { on = false },
    steps = {
      { hear = { kind = "push", on = true } },
      { run = 100 },
      { send = { color = BLUE } },
      -- Motion holds the light off: only the Ledger holds another hand's on.
      { now = { on = false }, run = 1 },
      { hear = { kind = "final", on = true } },
      { hear = { kind = "final", level = 0.5 } },
    },
    -- The read under way answers from before the color, and the device may drop that answer.
    want = {
      H({ foreign = { "on" }, ask = true }),
      H({ ask = true }, "on"),
      H(),
      H({ settle = { on = true, level = 0.5 } }),
    },
  },
  {
    name = "a light that doesn't dim: another hand's on is read once, and the read's on is told alone",
    dev = { refresh = true, dims = false },
    now = { on = false, level = 1 },
    steps = { { hear = { kind = "push", on = true } }, { hear = { kind = "final", on = true } } },
    want = { H({ foreign = { "on" }, ask = true }), H({ settle = { on = true } }) },
  },
  {
    name = "a light that doesn't dim: a stale on the read answers off is put right, never told",
    dev = { refresh = true, dims = false },
    now = { on = false, level = 1 },
    steps = { { hear = { kind = "push", on = true } }, { hear = { kind = "final", on = false } } },
    want = { H({ foreign = { "on" }, ask = true }), H() },
  },
  {
    name = "a walk to off: a poll that shows the light still lit at a step it passed is the walk's own",
    dev = { walk = true, refresh = true, waitMs = 2000, levelSteps = 100 },
    steps = {
      { now = { levelRamping = true } },
      { send = { level = 0.3 } },
      { send = { level = 0.22 } },
      { now = { on = false, level = 0.5 } },
      { hear = { kind = "push", on = true, level = 0.22 } },
      { send = { level = 0.2 } },
      { now = { on = false, level = 0.5 } },
      { hear = { kind = "push", on = true, level = 0.22 } },
    },
    want = { H(), H() },
  },
  {
    name = "a walk's first poll that reads the level it started from is where the walk is: it may predate the step",
    dev = { walk = true, refresh = true, waitMs = 2000, levelSteps = 100 },
    now = { level = 0.5 },
    steps = {
      { send = { level = 0.51, fromLevel = 0.5 }, now = { levelRamping = true } },
      { hear = { kind = "push", on = true, level = 0.5 } },
    },
    want = { H() },
  },
  {
    name = "once a walk is heard, a poll that reads the level it started from is another hand's: the walk never sent it",
    dev = { walk = true, refresh = true, waitMs = 2000, levelSteps = 100 },
    now = { level = 0.05 },
    steps = {
      { send = { level = 0.06, fromLevel = 0.05 }, now = { levelRamping = true } },
      { hear = { kind = "push", on = true, level = 0.06 } },
      { send = { level = 0.07, fromLevel = 0.06 } },
      { hear = { kind = "push", on = true, level = 0.05 } },
    },
    want = { H(), H({ settle = { level = 0.05 }, foreign = { "level" } }) },
  },
  {
    name = "a walk's first poll tells a color no command sent as the light's state; a later poll's is another hand's",
    dev = { walk = true, refresh = true, waitMs = 2000, levelSteps = 100 },
    steps = {
      { send = { level = 0.6, fromLevel = 0.5 }, now = { levelRamping = true } },
      { hear = { kind = "push", on = true, level = 0.6, color = BLUE } },
      { hear = { kind = "push", on = true, level = 0.6, color = { x = 0.3, y = 0.3, mode = "xy" } } },
    },
    -- The first poll may read a change made before the walk was asked for.
    want = {
      H({ settle = { color = BLUE }, others = true }),
      H({ settle = { color = { x = 0.3, y = 0.3, mode = "xy" } }, foreign = { "color" }, others = true }),
    },
  },
  {
    name = "a walk from off: a read that shows the light still off before the first step is the walk's own",
    dev = { walk = true, refresh = true, waitMs = 2000, levelSteps = 100 },
    now = { on = false, level = 0.6 },
    steps = {
      { now = { on = true, level = 0.6, levelRamping = true } },
      { hear = { kind = "final", on = false, level = 0.6 } },
    },
    want = { H() },
  },
  {
    name = "a walk from off that has not lit the light: an off report's level is only the level kept",
    dev = { walk = true, refresh = true, waitMs = 2000, levelSteps = 100 },
    now = { on = false, level = 0.3 },
    steps = {
      { now = { levelRamping = true } },
      { hear = { kind = "push", on = false, level = 0.9 } },
    },
    want = { H() },
  },
  {
    name = "a walk from off: a poll that still shows off after the first step is never adopted, and read when the walk ends",
    dev = { walk = true, refresh = true, waitMs = 2000, levelSteps = 100 },
    now = { on = false, level = 0.6 },
    steps = {
      { now = { on = true, level = 0.6, levelRamping = true } },
      { send = { fromOff = true, level = 0.1 } },
      { hear = { kind = "push", on = false, level = 0.6 } },
      { run = 2500 },
      { now = { levelRamping = false } },
      { run = 2000 },
    },
    -- The level's deadline waits while the walk runs.
    want = { H(), H(nil, "on"), H(nil, "level"), H({ ask = true }, "level") },
  },
  {
    name = "a deadline before a walk's first step waits for it: what the window held is not told",
    dev = { walk = true, shows = "position", waitMs = 1000, levelSteps = 100 },
    steps = {
      { send = { level = 0.8 } },
      { hear = { kind = "push", level = 0.6 } },
      { now = { levelRamping = true } },
      { run = 1000 },
      { send = { level = 0.7, fromLevel = 0.8 } },
      { now = { levelRamping = false } },
      { run = 1000 },
    },
    want = { H(), H(nil, "level"), H(nil, "level") },
  },
  {
    name = "after a walk to off is lit, another hand's off is still news",
    dev = { walk = true, refresh = true, waitMs = 2000, levelSteps = 100 },
    now = { on = false, level = 0.6 },
    steps = {
      { now = { on = true, level = 0.6, levelRamping = true } },
      { send = { fromOff = true, level = 0.1 } },
      { hear = { kind = "push", on = true, level = 0.1 } },
      { run = 2500 },
      { now = { levelRamping = false } },
      { hear = { kind = "push", on = false } },
    },
    -- The on window stays open while the walk runs, and its deadline closes it quietly.
    want = { H(), H(nil, "on"), H(nil, "level"), H({ settle = { on = false }, foreign = { "on" } }) },
  },
}

CASES["Another hand, and fades on their way"] = {
  {
    name = "a target device's push from before our off: its on held as history carries that state's level, never told lit",
    dev = { waitMs = 2500, refresh = true, retimes = true },
    now = { level = 92 / 255, color = RED },
    steps = {
      { send = { color = { x = 0.3805, y = 0.3768, mode = "cct" } } },
      { run = 20 },
      -- The level the library keeps, a few steps from the light's own after a hold's estimate.
      { send = { on = false, level = 92 / 255, fromLevel = 92 / 255 } },
      { run = 36 },
      { hear = { kind = "push", on = true, level = 89 / 255, color = { x = 0.3805, y = 0.3768, mode = "cct" } } },
    },
    -- The device's answer to the color's frame, from before the off; its level is not the one the library keeps.
    want = { H() },
  },
  {
    name = "beside the echo of an off of ours, the level is the one the light keeps for its next on, not news",
    dev = { shows = "target" },
    now = { on = true, level = 0.91 },
    steps = {
      { send = { on = false, level = 0.91, fromLevel = 0.91 }, land = 4000, now = { levelRamping = true } },
      { hear = { kind = "push", on = false, level = 1 } },
    },
    want = { H() },
  },
  {
    name = "a level alone below where a fade to off started is the fade on its way: neither settled nor another hand's",
    dev = { shows = "position", refresh = true },
    now = { on = true, level = 0.8 },
    steps = {
      { send = { on = false, level = 0.8, fromLevel = 0.8 }, land = 2000, now = { levelRamping = true } },
      { run = 1100 },
      { hear = { kind = "push", level = 0.4 } },
      { now = { levelRamping = false }, run = 1900 },
      { hear = { kind = "final", on = false } },
    },
    -- The fade's end tells the off; its deadline reads the light once, and the read's off is no news.
    want = { H(), H({ ask = true }, "on"), H() },
  },
  {
    name = "a lit report below where a fade to off started is the fade on its way: held, and the off settles",
    dev = { shows = "position", refresh = true },
    now = { on = true, level = 1 },
    steps = {
      { send = { on = false, level = 1, fromLevel = 1 }, land = 300 },
      { now = { levelRamping = true } },
      { hear = { kind = "push", on = true, level = 0.165 } },
      { hear = { kind = "push", on = false } },
    },
    want = { H(), H() },
  },
  {
    name = "on a device that re-times, another hand's report gives where every channel heads, an echo included",
    dev = { retimes = true },
    steps = {
      { send = { level = 0.3 }, land = 4000 },
      { now = { levelRamping = true } },
      { hear = { kind = "push", on = true, level = 0.3, color = BLUE } },
    },
    want = { H({ settle = { color = BLUE, on = true, level = 0.3 }, foreign = { "color" }, others = true }) },
  },
  {
    name = "a connection's first report in another color mode than the turn-on gave is adopted, never another hand's",
    fresh = true,
    now = { on = false },
    steps = {
      { send = { fromOff = true, level = 1 }, land = 3000 },
      { now = { levelRamping = true } },
      { hear = { kind = "push", on = true, color = { x = 0.64, y = 0.33, mode = "cct" } } },
    },
    want = { H({ settle = { color = { x = 0.64, y = 0.33, mode = "cct" } }, first = { "on", "color" } }) },
  },
}

CASES["The start tell: each aspect's first report"] = {
  {
    name = "a first report that matches is still a first, so the proxy is told it once",
    fresh = true,
    steps = { { hear = { kind = "push", on = true, level = 0.5 } } },
    want = { H({ first = { "on", "level" } }) },
  },
  {
    name = "a first report that differs is a first and is adopted",
    fresh = true,
    steps = { { hear = { kind = "push", level = 0.2 } } },
    want = { H({ settle = { level = 0.2 }, first = { "level" } }) },
  },
  {
    name = "a second report is no first",
    fresh = true,
    steps = { { hear = { kind = "push", level = 0.5 } }, { hear = { kind = "push", level = 0.5 } } },
    want = { H({ first = { "level" } }), H() },
  },
  {
    name = "a deadline names no first",
    steps = { { send = { level = 0.8 } }, { run = 1000 } },
    want = { H(nil, "level") },
  },
}

-- What a light with fewer colors shows for GREEN.
local GREENEST = { x = 0.41, y = 0.52, mode = "xy" }
local YELLOW = { x = 0.5, y = 0.45, mode = "xy" }
local ORANGE = { x = 0.53, y = 0.37, mode = "xy" }
local FULL_WHITE = { x = WHITE.x, y = WHITE.y, mode = "xy" }
local COLD = { mode = "cct", kelvin = 9000 }
COLD.x, COLD.y = C4:ColorCCTtoXY(COLD.kelvin)
local NEUTRAL = { mode = "cct", kelvin = 4000 }
NEUTRAL.x, NEUTRAL.y = C4:ColorCCTtoXY(NEUTRAL.kelvin)

CASES["a color no command explains"] = {
  {
    name = "a color heard before the echo of a full color sent may be the light's nearest to that",
    steps = { { send = { color = GREEN, fromColor = RED } }, { hear = { kind = "push", color = GREENEST } } },
    want = { H({ settle = { color = GREENEST }, foreign = { "color" } }) },
  },
  {
    name = "and so is the next until the deadline, the first having answered a step before",
    steps = {
      { send = { color = GREEN, fromColor = RED } },
      { hear = { kind = "push", color = { x = 0.6, y = 0.36, mode = "xy" } } },
      { run = 500 },
      { hear = { kind = "push", color = GREENEST } },
      { run = 600 },
      { hear = { kind = "push", color = YELLOW } },
    },
    want = {
      H({ settle = { color = { x = 0.6, y = 0.36, mode = "xy" } }, foreign = { "color" } }),
      H({ settle = { color = GREENEST }, foreign = { "color" } }),
      H({ settle = { color = YELLOW }, foreign = { "color" }, others = true }),
    },
  },
  {
    name = "under position, where it landed settles at the deadline as its nearest",
    dev = { shows = "position" },
    steps = {
      { send = { color = GREEN, fromColor = RED } },
      { hear = { kind = "push", color = GREENEST } },
      { run = 1000 },
    },
    want = { H(), H({ settle = { color = GREENEST } }, "color") },
  },
  {
    name = "its nearest to the color before the newest explains it too, while the newest is on its way",
    steps = {
      { send = { color = GREEN, fromColor = RED } },
      { send = { color = BLUE, fromColor = GREEN } },
      { hear = { kind = "push", color = GREENEST } },
    },
    want = { H({ settle = { color = GREENEST }, foreign = { "color" } }) },
  },
  {
    name = "after the echo another color is another hand's",
    steps = {
      { send = { color = GREEN, fromColor = RED } },
      { hear = { kind = "push", color = GREEN } },
      { hear = { kind = "push", color = YELLOW } },
    },
    want = { H(), H({ settle = { color = YELLOW }, foreign = { "color" }, others = true }) },
  },
  {
    name = "and after a read that shows it",
    steps = {
      { send = { color = GREEN, fromColor = RED } },
      { hear = { kind = "final", color = GREEN } },
      { hear = { kind = "push", color = YELLOW } },
    },
    want = {
      H({ settle = { color = GREEN } }),
      H({ settle = { color = YELLOW }, foreign = { "color" }, others = true }),
    },
  },
  {
    name = "no color but its own explains a white sent: a light shows the whites it says it can",
    steps = { { send = { color = WHITE, fromColor = RED } }, { hear = { kind = "push", color = ORANGE } } },
    want = { H({ settle = { color = ORANGE }, foreign = { "color" }, others = true }) },
  },
  {
    name = "nor a white colder than most lights go",
    steps = { { send = { color = COLD, fromColor = RED } }, { hear = { kind = "push", color = ORANGE } } },
    want = { H({ settle = { color = ORANGE }, foreign = { "color" }, others = true }) },
  },
  {
    name = "nor one sent as a full color",
    steps = { { send = { color = FULL_WHITE, fromColor = RED } }, { hear = { kind = "push", color = ORANGE } } },
    want = { H({ settle = { color = ORANGE }, foreign = { "color" }, others = true }) },
  },
  {
    name = "but on a group it does as one of its lights shows it, and stays so when another light stands for the group",
    dev = { members = { { color = true }, { color = false, cct = { minK = 4000, maxK = 6500 } } } },
    steps = {
      { send = { color = WHITE, fromColor = RED } },
      { hear = { kind = "push", color = WHITE } },
      { run = 60000 },
      { hear = { kind = "push", color = NEUTRAL } },
      { hear = { kind = "push", color = COLD } },
    },
    want = {
      H(),
      H({ settle = { color = NEUTRAL }, foreign = { "color" } }),
      H({ settle = { color = COLD }, foreign = { "color" }, others = true }),
    },
  },
  {
    name = "the Dim-To-Warm color from before, with no echo of the new one, is a light that never took it",
    inDimToWarm = true,
    steps = {
      { send = { color = WHITE, fromColor = RED } },
      { run = 1500 },
      { hear = { kind = "push", color = RED } },
    },
    want = { H(nil, "color"), H({ settle = { color = RED }, foreign = { "color" } }) },
  },
  {
    name = "any other color from before is another hand's",
    steps = {
      { send = { color = WHITE, fromColor = RED } },
      { run = 1500 },
      { hear = { kind = "push", color = RED } },
    },
    want = { H(nil, "color"), H({ settle = { color = RED }, foreign = { "color" }, others = true }) },
  },
  {
    name = "the color the library holds, in another form, is no news",
    now = { color = WHITE },
    fresh = true,
    steps = { { hear = { kind = "push", on = true, level = 0.5, color = FULL_WHITE } } },
    want = { H({ settle = { color = FULL_WHITE }, first = { "on", "level", "color" } }) },
  },
}

local ORDER = {
  "a held color",
  "the first report",
  "seeds",
  "no command out",
  "answers to a read",
  "the newest command's echo",
  "history",
  "a value no command sent",
  "a color no command explains",
  "after the deadline's ask",
  "the deadline",
  "One attribute at a time, and walks",
  "Another hand, and fades on their way",
  "The start tell: each aspect's first report",
}

for _, title in ipairs(ORDER) do
  T.section(title)
  for _, case in ipairs(CASES[title]) do
    T.eq(case.name, run(case), case.want)
  end
end

T.section("a reset keeps the newest color sent, so the light that comes back in it is in a command's color")
do
  local now = { on = true, level = 0.5, color = RED, levelRamping = false, colorRamping = false }
  local ledger = Ledger.new({ _due = function() end })
  ledger:declare(device())
  ledger:heard({ kind = "push", on = true, level = 0.5, color = RED }, now)
  ledger:sent(command({ color = WHITE, fromColor = RED }), { color = clock.now() })
  ledger:reset()
  clock.run(60000)
  local heard = ledger:heard({ kind = "push", on = true, level = 0.5, color = WHITE }, now)
  T.eq("the white sent", { heard.settle.color, heard.others }, { WHITE })
  ledger:reset()
  heard = ledger:heard({ kind = "push", on = true, level = 0.5, color = BLUE }, now)
  T.eq("any other is another hand's", { heard.settle.color, heard.others }, { BLUE, true })
  ledger:closeAll()
end

T.section("after a reload, the Dim-To-Warm color last sent explains the light's first report")
do
  --- @param o { held: LightColor|nil, sent: LightColor|false|nil, shown: LightColor, dev: LedgerCaseDevice|nil }
  --- @return boolean|nil others
  local function first(o)
    local ledger = Ledger.new({ _due = function() end })
    ledger:declare(device(o.dev))
    local now = { on = true, level = 0.5, color = o.held, levelRamping = false, colorRamping = false }
    local heard = ledger:heard({ kind = "push", on = true, level = 0.5, color = o.shown }, now, o.sent)
    ledger:closeAll()
    return heard.others
  end
  T.eq("in it, where the proxy held another", first({ held = RED, sent = WHITE, shown = WHITE }), nil)
  T.eq("part way through a fade, which left the proxy no color", first({ sent = WHITE, shown = ORANGE }), nil)
  local group = { members = { { color = false, cct = { minK = 4000, maxK = 6500 } } } }
  T.eq("as one of a group's lights shows it", first({ held = RED, sent = WHITE, shown = NEUTRAL, dev = group }), nil)
  T.eq("in any other color it is another hand's", first({ held = WHITE, sent = WHITE, shown = BLUE }), true)
  T.eq("as it is with none sent", first({ held = RED, shown = WHITE }), true)
  T.eq("and with no color held", first({ sent = false, shown = WHITE }), true)
end

T.section("a command that re-times another aspect's running ramp moves that aspect's deadline")
do
  local dues = {}
  local now = { on = true, level = 0.5, color = RED, levelRamping = false, colorRamping = false }
  local ledger
  local light = {}
  function light._due(_, aspect)
    dues[#dues + 1] = { aspect = aspect, at = clock.now() }
    ledger:due(aspect, now)
  end
  ledger = Ledger.new(light)
  ledger:declare(device({ retimes = true }))
  ledger:heard({ kind = "push", on = true, level = 0.5, color = RED }, now)
  local start = clock.now()
  ledger:sent(command({ color = BLUE }), { on = start, level = start, color = start + 250 })
  now.colorRamping = true
  -- A level alone, over 2550 ms, that re-times the color ramp to land with it.
  ledger:sent(command({ level = 0.2 }), { on = start, level = start + 2550, color = start + 2550 })
  clock.run(2000)
  T.eq("no color deadline at the color's first landing plus the wait", #dues, 0)
  clock.run(2000)
  local colorAt
  for _, d in ipairs(dues) do
    if d.aspect == "color" then
      colorAt = d.at - start
    end
  end
  T.eq("the color's deadline is its new landing plus the wait", colorAt, 2550 + 1000)
  ledger:closeAll()
end

T.section("a stop ends a change early, so a lone off after it is adopted at the stop's landing plus the wait")
do
  local dues = {}
  local now = { on = false, level = 0.4, color = RED, levelRamping = false, colorRamping = false }
  local ledger
  local light = {}
  function light._due(_, aspect)
    dues[#dues + 1] = { aspect = aspect, at = clock.now(), heard = ledger:due(aspect, now) }
  end
  ledger = Ledger.new(light)
  ledger:declare(device())
  ledger:heard({ kind = "push", on = false, level = 0.4, color = RED }, now)
  local start = clock.now()
  -- A rated on from off, landing in 6 s.
  ledger:sent(command({ fromOff = true, level = 0.6, fromLevel = 0.4 }), { on = start + 6000, level = start + 6000 })
  now.on, now.levelRamping = true, true
  clock.run(50)
  -- A stop at 50 ms holds the light lit where it got to.
  local stop = command({ level = 0.01, fromLevel = 0.01 })
  stop.kind = "stop"
  ledger:sent(stop, { on = clock.now(), level = clock.now() })
  now.level, now.levelRamping = 0.01, false
  clock.run(40)
  T.eq(
    "a lone off nothing sent explains is held, not told at once",
    ledger:heard({ kind = "push", on = false }, now).settle.on,
    nil
  )
  clock.run(1500)
  local onDue
  for _, d in ipairs(dues) do
    if d.aspect == "on" then
      onDue = d
    end
  end
  T.eq("the on's deadline comes at the stop's landing plus the wait", onDue and onDue.at - start, 50 + 1000)
  T.eq("and adopts the off", onDue and onDue.heard.settle.on, false)
  ledger:closeAll()
end

T.section("Windows and the run")
do
  local outs = {}
  local now = { on = true, level = 0.5, color = RED, levelRamping = false, colorRamping = false }
  local ledger
  local light = {}
  function light._due(_, aspect)
    outs[#outs + 1] = ledger:due(aspect, now)
  end
  ledger = Ledger.new(light)
  ledger:declare(device({ refresh = true }))
  ledger:heard({ kind = "push", on = true, level = 0.5, color = RED }, now)

  local at = clock.now()
  ledger:sent(command({ level = 0.8, color = BLUE }), { on = at, level = at, color = at })
  T.check("a command opens a window per aspect it changes", ledger.windows.level ~= nil and ledger.windows.color ~= nil)
  T.eq("and none for an on it keeps", ledger.windows.on, nil)
  ledger:closeAll()
  clock.run(5000)
  T.eq("closeAll stops every deadline", #outs, 0)

  ledger:sent(command({ level = 0.8 }), { on = at, level = clock.now(), color = at })
  ledger:reset()
  clock.run(5000)
  T.eq("reset stops them too", #outs, 0)
  T.eq(
    "after a loss the next report is a first again: a difference is adopted, not another hand's",
    ledger:heard({ kind = "push", level = 0.2 }, now),
    { settle = { level = 0.2 }, foreign = {}, ask = false, first = { "level" } }
  )
  ledger:reset()
  T.eq(
    "and after a loss a first that matches is still a first, so it is told once",
    ledger:heard({ kind = "push", on = true, level = 0.5 }, now),
    { settle = {}, foreign = {}, ask = false, first = { "on", "level" } }
  )
  T.eq(
    "the deadline timers are named for their aspect",
    (function()
      ledger:sent(command({ level = 0.8 }), { on = at, level = clock.now(), color = at })
      local named = Timer["Light.Wait.level"] ~= nil
      ledger:closeAll()
      return named and Timer["Light.Wait.level"] == nil
    end)(),
    true
  )
end

T.section("a connection's first report: what it leaves out is awaited until a report, a command or the wait's end")
do
  local now = { on = true, level = 0.5, color = RED, levelRamping = false, colorRamping = false }
  local awaited = {}
  local ledger
  local light = {}
  function light._due() end
  function light._awaited()
    awaited[#awaited + 1] = ledger:awaited()
  end
  ledger = Ledger.new(light)
  ledger:declare(device({ waitMs = 1000 }))
  ledger:heard({ kind = "push", on = true }, now)
  T.eq("an on alone awaits the level and the color", ledger.awaiting, { level = true, color = true })
  ledger:heard({ kind = "push", level = 0.4 }, now)
  T.eq("the level's own report ends its wait", ledger.awaiting, { color = true })
  clock.run(1000)
  T.eq(
    "the wait's end gives the color as a first, told as held",
    awaited[1],
    { settle = {}, foreign = {}, ask = false, first = { "color" } }
  )
  T.eq("and nothing is awaited after", ledger.awaiting, {})

  ledger:reset()
  ledger:heard({ kind = "push", on = true }, now)
  local at = clock.now()
  ledger:sent(command({ level = 0.8, color = BLUE }), { on = at, level = at, color = at })
  T.eq("a command that sets them ends the wait", ledger.awaiting, {})
  clock.run(2000)
  T.eq("and its timer with it", #awaited, 1)

  ledger:reset()
  ledger:heard({ kind = "push", on = false }, now)
  T.eq("an off alone awaits only the color: an off's level is 0", ledger.awaiting, { color = true })
  ledger:taken({ kind = "color", color = BLUE, source = "proxy" })
  T.eq("a color the library takes, held or sent, ends its wait", ledger.awaiting, {})
  ledger:reset()
  ledger:heard({ kind = "push", on = true }, now)
  ledger:taken({ kind = "level", level = 60, source = "proxy" })
  T.eq("and so does a level", ledger.awaiting, { color = true })
  ledger:reset()
  ledger:heard({ kind = "push", on = false }, now)
  ledger:reset()
  T.eq("a reset ends the wait", ledger.awaiting, {})
  clock.run(2000)
  T.eq("and its timer", #awaited, 1)
  ledger:heard({ kind = "push", on = true, level = 0.5, color = RED }, now)
  T.eq("a whole first report awaits nothing", ledger.awaiting, {})
  ledger:reset()
  ledger:declare(device({ waitMs = 0 }))
  ledger:heard({ kind = "push", on = true }, now)
  clock.run(1)
  T.eq(
    "a wait of 0 ends a millisecond on",
    awaited[2],
    { settle = {}, foreign = {}, ask = false, first = { "level", "color" } }
  )
  ledger:closeAll()
end

clock.restore()
T.finish()
