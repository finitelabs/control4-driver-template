-- lib.light.oncolor, pure: the level an on goes to, the color it comes on in, the Dim-To-Warm color a level
-- carries, and the proxy's follow-up of an on.

local T = require("testlib")
local Color = require("lib.light.color")
local OnColor = require("lib.light.oncolor")

local COLOR_CCT = { dims = true, color = true, cct = { minK = 2000, maxK = 6500 } }
local CCT_ONLY = { dims = true, color = false, cct = { minK = 2700, maxK = 6500 } }
local DIMMER = { dims = true, color = false }

local RED = { x = 0.6, y = 0.32, mode = "xy" }
local BLUE = { x = 0.15, y = 0.06, mode = "xy" }
--- A white on the locus at a Kelvin.
local function white(kelvin)
  local x, y = Color.kelvinToXY(kelvin)
  return { x = x, y = y, mode = "cct", kelvin = kelvin }
end
local WARM = white(2700)
local COOL = white(5000)

--- Settings with every default, and the overrides given.
local function settings(over)
  local s = { defaultOn = true, onLo = 1, onHi = 100, presetLevel = 100, colorOnMode = "none" }
  for k, v in pairs(over or {}) do
    s[k] = v
  end
  return s
end

local function inputs(o)
  return {
    now = o.now or { on = false, level = 0.5, levelRamping = false, colorRamping = false },
    device = o.device or COLOR_CCT,
    settings = settings(o.settings),
    picks = o.picks or {},
  }
end

local OFF = { on = false, level = 0.5, levelRamping = false, colorRamping = false }
local ON = { on = true, level = 0.5, color = RED, levelRamping = false, colorRamping = false }
local DIM_TO_WARM = { colorOnMode = "fade", onColor = COOL, dimColor = WARM }
--- The light on in a color.
local function lit(color)
  return { on = true, level = 0.5, color = color, levelRamping = false, colorRamping = false }
end
-- On in the color DIM_TO_WARM gives half way.
local MIXED = lit(Color.forDevice(Color.dimToWarm(WARM, COOL, 50), COLOR_CCT))

local function intent(kind, fields)
  local i = { kind = kind, source = "proxy" }
  for k, v in pairs(fields or {}) do
    i[k] = v
  end
  return i
end

local function near(a, b)
  return a ~= nil and b ~= nil and Color.alike(a, b)
end

T.section("which intents light the light, and which turn it off")
for _, c in ipairs({
  { "an on from off", intent("on"), OFF, true, false },
  { "a toggle from off", intent("toggle"), OFF, true, false },
  { "a level from off", intent("level", { level = 30 }), OFF, true, false },
  { "a level of 0 from off", intent("level", { level = 0 }), OFF, false, true },
  { "an on while on", intent("on"), ON, false, false },
  { "a toggle while on", intent("toggle"), ON, false, true },
  { "an off", intent("off"), ON, false, true },
  { "a color", intent("color", { color = RED }), OFF, false, false },
  { "a stop", intent("stopLevel"), ON, false, false },
}) do
  T.eq(c[1] .. ": lights, darkens", { OnColor.lights(c[2], c[3]), OnColor.darkens(c[2], c[3]) }, { c[4], c[5] })
end

T.section("the level an On goes to")
for _, c in ipairs({
  { "the on mode's level", { onModeLevel = 60, presetLevel = 80 }, OFF, 60 },
  { "with no on mode, the Default On level", { presetLevel = 80 }, OFF, 80 },
  { "without Default On, the level the device kept", { defaultOn = false, presetLevel = 80 }, OFF, 50 },
  {
    "without Default On and no level kept, the Default On level",
    { defaultOn = false, presetLevel = 80 },
    { on = false, level = 0 },
    80,
  },
  { "the on mode over a kept level", { defaultOn = false, onModeLevel = 25 }, OFF, 25 },
}) do
  local choice = OnColor.choose(intent("on"), inputs({ settings = c[2], now = c[3] }))
  T.eq(c[1], choice and choice.level, c[4])
end
T.eq("a toggle from off goes to the On level too", OnColor.choose(intent("toggle"), inputs({})).level, 100)
T.eq("a level from off goes to its own level", OnColor.choose(intent("level", { level = 30 }), inputs({})).level, 30)
T.eq(
  "an On while on goes to the On level, so a volume plays on rather than restarts",
  OnColor.choose(intent("on"), inputs({ now = ON, settings = { presetLevel = 70 } })).level,
  70
)

T.section("the color an on from off comes on in, by the color on mode")
do
  local dimToWarm = { colorOnMode = "fade", onColor = COOL, dimColor = WARM, onPresetId = 1, onPresetOrigin = 1 }
  local fadeAt30 = Color.forDevice(Color.dimToWarm(WARM, COOL, 30), COLOR_CCT)
  local cases = {
    {
      "a preset: the On preset's color, the mode's own choice, as its preset",
      { colorOnMode = "preset", onColor = RED, onPresetId = 4, onPresetOrigin = 2 },
      { RED, false, 4, 2 },
    },
    {
      "Previous: the color it went off in, no one's choice now",
      { colorOnMode = "previous", previousColor = BLUE, onPresetId = 10, onPresetOrigin = 1 },
      { BLUE, true, 10, 1 },
    },
    { "Dim-To-Warm: the mix at the level it comes on at, as no preset", dimToWarm, { fadeAt30, false } },
    { "no on mode: none", {}, { nil, false } },
  }
  for _, c in ipairs(cases) do
    local choice = OnColor.choose(intent("level", { level = 30 }), inputs({ settings = c[2] }))
    T.check(c[1] .. ": color", c[3][1] == nil and choice.color == nil or near(choice.color, c[3][1]), choice.color)
    T.eq(
      c[1] .. ": unchosen, preset",
      { choice.unchosen, choice.presetId, choice.presetOrigin },
      { c[3][2], c[3][3], c[3][4] }
    )
  end
end

T.section("where an on from off has its color start: its own color, or under Dim-To-Warm the Dim color")
do
  local dimToWarm = { colorOnMode = "fade", onColor = COOL, dimColor = WARM }
  local dim = Color.forDevice(Color.dimToWarm(WARM, COOL, 0), COLOR_CCT)
  local function from(settingsOver, now, picks)
    return OnColor.choose(
      intent("level", { level = 30 }),
      inputs({ settings = settingsOver, now = now, picks = picks })
    ).from
  end
  T.check("a preset: the preset's color", near(from({ colorOnMode = "preset", onColor = RED }), RED))
  T.check("Previous: the color it went off in", near(from({ colorOnMode = "previous", previousColor = BLUE }), BLUE))
  T.check("Dim-To-Warm: the Dim color, the mix at level 0", near(from(dimToWarm), dim))
  T.check(
    "a pick: the pick",
    near(from({ colorOnMode = "preset", onColor = RED }, nil, { picked = { color = BLUE } }), BLUE)
  )
  T.eq("no on mode: none", from({}), nil)
  T.eq("a level while on: none, the color goes from where the light has it", from(dimToWarm, MIXED), nil)
end

T.section("the color is in the form the device takes it")
do
  local preset = { colorOnMode = "preset", onColor = RED }
  T.eq(
    "a light with no color and no CCT comes on in none",
    OnColor.choose(intent("on"), inputs({ device = DIMMER, settings = preset })).color,
    nil
  )
  local white = OnColor.choose(intent("on"), inputs({ device = CCT_ONLY, settings = preset })).color
  T.check(
    "a CCT light takes a full color as its nearest white",
    white ~= nil and white.mode == "cct" and white.kelvin ~= nil,
    white
  )
  local white = OnColor.choose(
    intent("on"),
    inputs({ device = CCT_ONLY, settings = { colorOnMode = "preset", onColor = { x = 0.5, y = 0.41, mode = "cct" } } })
  )
  T.check(
    "a white is clamped to the CCT range, with its Kelvin",
    white.color and white.color.mode == "cct" and white.color.kelvin >= 2700 and white.color.kelvin <= 6500,
    white.color
  )
end

T.section("an on mode's full color at the white the light shows as a Kelvin comes on in that white")
do
  local asFull = { x = WARM.x, y = WARM.y, mode = "xy" }
  local offInWarm = { on = false, level = 0.5, color = WARM, levelRamping = false, colorRamping = false }
  local cases = {
    { "a preset", { colorOnMode = "preset", onColor = asFull, onPresetId = 4, onPresetOrigin = 2 }, WARM },
    { "Previous", { colorOnMode = "previous", previousColor = asFull }, WARM },
    { "a preset at another color", { colorOnMode = "preset", onColor = RED }, RED },
  }
  for _, c in ipairs(cases) do
    local choice = OnColor.choose(intent("on"), inputs({ now = offInWarm, settings = c[2] }))
    T.check(c[1] .. ": comes on in " .. c[3].mode, near(choice.color, c[3]), choice.color)
  end
  local picked = OnColor.choose(
    intent("on"),
    inputs({
      now = offInWarm,
      settings = { colorOnMode = "preset", onColor = RED },
      picks = { picked = { color = asFull } },
    })
  )
  T.check("a pick at that white comes on as picked", near(picked.color, asFull), picked.color)
end

T.section("a pick comes ahead of every on mode")
do
  local pick = { color = BLUE, presetId = 7, presetOrigin = 2 }
  local choice = OnColor.choose(
    intent("on"),
    inputs({
      settings = { colorOnMode = "preset", onColor = RED, onPresetId = 4, onPresetOrigin = 1 },
      picks = {
        picked = pick,
      },
    })
  )
  T.check("an on comes on in the pick", near(choice.color, BLUE), choice.color)
  T.eq("chosen, as the preset that set it", { choice.unchosen, choice.presetId, choice.presetOrigin }, { false, 7, 2 })
end

T.section("a level while on carries Dim-To-Warm's color, unless a color was picked")
do
  local choice = OnColor.choose(intent("level", { level = 80 }), inputs({ now = MIXED, settings = DIM_TO_WARM }))
  T.check(
    "the mix at the new level",
    choice and near(choice.color, Color.forDevice(Color.dimToWarm(WARM, COOL, 80), COLOR_CCT)),
    choice
  )
  T.eq("which no one chose now", choice and choice.unchosen, true)
  T.eq(
    "with a pick it carries none, so there is nothing to choose, even a pick of a color Dim-To-Warm gives",
    OnColor.choose(
      intent("level", { level = 80 }),
      inputs({ now = MIXED, settings = DIM_TO_WARM, picks = { picked = { color = MIXED.color } } })
    ),
    nil
  )
  T.eq(
    "without Dim-To-Warm a level while on needs no choice",
    OnColor.choose(
      intent("level", { level = 80 }),
      inputs({ now = ON, settings = { colorOnMode = "preset", onColor = RED } })
    ),
    nil
  )
  local on = OnColor.choose(intent("on"), inputs({ now = MIXED, settings = DIM_TO_WARM }))
  T.check(
    "an On while on carries the mix at the On level",
    on and near(on.color, Color.forDevice(Color.dimToWarm(WARM, COOL, 100), COLOR_CCT)),
    on
  )
end

--- The Dim-To-Warm color a level of 80 carries for a lit light, or nil.
--- @param shown LightColor|nil
--- @param device LightDevice
--- @param mode table
--- @param picks table|nil
--- @return LightColor|nil
local function carried(shown, device, mode, picks)
  local choice = OnColor.choose(
    intent("level", { level = 80 }),
    inputs({ now = lit(shown), device = device, settings = mode, picks = picks })
  )
  return choice and choice.color
end

T.section("a light showing any other color keeps it: no level, On or off while it is on carries Dim-To-Warm's")
do
  for _, c in ipairs({
    { "blue", BLUE },
    { "a white cooler than the On color", white(5300) },
    { "a white warmer than the Dim color", white(2600) },
  }) do
    local now = lit(c[2])
    T.eq(c[1] .. ": a level", carried(c[2], COLOR_CCT, DIM_TO_WARM), nil)
    local on = OnColor.choose(intent("on"), inputs({ now = now, settings = DIM_TO_WARM }))
    T.eq(c[1] .. ": an On goes to its level", on and { on.level, on.color, on.unchosen }, { 100, nil, false })
    for _, off in ipairs({ intent("off"), intent("toggle"), intent("level", { level = 0 }) }) do
      local choice = OnColor.choose(off, inputs({ now = now, settings = DIM_TO_WARM }))
      T.eq(c[1] .. ": a " .. off.kind .. " to off", choice, nil)
    end
  end
  local same = { colorOnMode = "fade", onColor = white(3200), dimColor = white(3200) }
  for _, kelvin in ipairs({ 2700, 3100, 3300, 5000 }) do
    T.eq("On and Dim both 3200 K, the light at " .. kelvin .. " K", carried(white(kelvin), COLOR_CCT, same), nil)
  end
  local redToBlue = { colorOnMode = "fade", onColor = BLUE, dimColor = RED }
  for _, c in ipairs({ { "green", { x = 0.3, y = 0.6, mode = "xy" } }, { "3000 K", white(3000) } }) do
    T.eq("red to blue, the light in " .. c[1], carried(c[2], COLOR_CCT, redToBlue), nil)
  end
  T.check("no color known yet: the level carries Dim-To-Warm's", carried(nil, COLOR_CCT, DIM_TO_WARM) ~= nil)
end

T.section("a light sent a Dim-To-Warm color follows its level, whatever it made of that color; in another it doesn't")
do
  --- DIM_TO_WARM with what was last sent.
  local function after(sent)
    return { colorOnMode = "fade", onColor = COOL, dimColor = WARM, dimToWarm = sent }
  end
  T.check("a level", carried(BLUE, COLOR_CCT, after(WARM)) ~= nil)
  for _, i in ipairs({ intent("on"), intent("off") }) do
    local choice = OnColor.choose(i, inputs({ now = lit(BLUE), settings = after(WARM) }))
    T.check("an " .. i.kind, choice ~= nil and choice.color ~= nil, choice)
  end
  T.eq("a pick still holds", carried(BLUE, COLOR_CCT, after(WARM), { picked = { color = BLUE } }), nil)
  T.eq("and no on mode gives no color", carried(BLUE, COLOR_CCT, { dimToWarm = WARM }), nil)
  T.eq("another color since: none, even at the mix for its level", carried(MIXED.color, COLOR_CCT, after(false)), nil)
  T.eq("nor with the color not known", carried(nil, COLOR_CCT, after(false)), nil)
end

T.section("the Dim-To-Warm color an intent sends, false for another and nil for none")
do
  --- @param i LightIntent
  --- @param o table
  local function sends(i, o)
    local all = inputs(o)
    local sent = OnColor.sendsDimToWarm(i, OnColor.choose(i, all), all)
    return sent and sent.kelvin or sent
  end
  local level = intent("level", { level = 60 })
  local mixAt60 = OnColor.dimToWarm(60, COLOR_CCT, DIM_TO_WARM)
  for _, c in ipairs({
    { "an on from off in it", intent("on"), { settings = DIM_TO_WARM }, 5000 },
    { "a level that carries its mix", level, { now = MIXED, settings = DIM_TO_WARM }, mixAt60.kelvin },
    { "an off in the Dim color", intent("off"), { now = MIXED, settings = DIM_TO_WARM }, 2700 },
    { "a level on another color sends none", level, { now = ON, settings = DIM_TO_WARM }, nil },
    { "nor does a stop", intent("stopLevel"), { now = MIXED, settings = DIM_TO_WARM }, nil },
    { "a color", intent("color", { color = WARM }), { now = MIXED, settings = DIM_TO_WARM }, false },
    {
      "a scene's level and color",
      intent("level", { level = 60, color = WARM }),
      { now = MIXED, settings = DIM_TO_WARM },
      false,
    },
    {
      "a group's level and color, in the light's own mix for that level",
      intent("level", { level = 60, color = mixAt60 }),
      { now = ON, settings = DIM_TO_WARM },
      mixAt60.kelvin,
    },
    {
      "an on in a color picked",
      intent("on"),
      { settings = DIM_TO_WARM, picks = { picked = { color = BLUE } } },
      false,
    },
    { "an on in a preset's", intent("on"), { settings = { colorOnMode = "preset", onColor = RED } }, false },
    {
      "the proxy's copy of an on's color sends none",
      intent("color", { color = COOL, presetId = 1, presetOrigin = 1 }),
      { now = MIXED, settings = DIM_TO_WARM, picks = { followUp = true } },
      nil,
    },
  }) do
    T.eq(c[1], sends(c[2], c[3]), c[4])
  end
end

T.section("an intent that lights nothing and follows nothing has no choice")
for _, c in ipairs({
  { "a stop", intent("stopLevel"), ON },
  { "a color stop", intent("stopColor"), ON },
  { "a color with no window open", intent("color", { color = RED }), ON },
}) do
  T.eq(
    c[1],
    OnColor.choose(c[2], inputs({ now = c[3], settings = { colorOnMode = "fade", onColor = COOL, dimColor = WARM } })),
    nil
  )
end

T.section("the proxy's follow-up of an on: only a preset color in the window a Navigator On opens")
do
  local open = { followUp = true }
  local cases = {
    {
      "a color naming a preset, in the window",
      intent("color", { color = BLUE, presetId = 1, presetOrigin = 1 }),
      open,
      true,
    },
    { "the color the light heads for, bare, in the window: a pick", intent("color", { color = RED }), open, false },
    { "another color, bare, in the window", intent("color", { color = BLUE }), open, false },
    { "a preset id without its origin names no preset", intent("color", { color = BLUE, presetId = 1 }), open, false },
    {
      "a color naming a preset with no window",
      intent("color", { color = BLUE, presetId = 1, presetOrigin = 1 }),
      {},
      false,
    },
  }
  for _, c in ipairs(cases) do
    T.eq(c[1], OnColor.followUp(c[2], c[3]), c[4])
  end
  -- On a profile with on modes the follow-up is the Color On Mode's own preset.
  local onModes = settings({ onModes = true, onPresetId = 7, onPresetOrigin = 1 })
  local withModes = {
    { "with on modes: the Color On Mode's own preset", { presetId = 7, presetOrigin = 1 }, true },
    { "with on modes: another preset is a pick", { presetId = 1, presetOrigin = 1 }, false },
    { "with on modes: the same id from another origin is a pick", { presetId = 7, presetOrigin = 2 }, false },
  }
  for _, c in ipairs(withModes) do
    local named = intent("color", { color = RED, presetId = c[2].presetId, presetOrigin = c[2].presetOrigin })
    T.eq(c[1], OnColor.followUp(named, open, onModes), c[3])
  end
  T.eq(
    "without on modes: any named preset",
    OnColor.followUp(intent("color", { color = BLUE, presetId = 1, presetOrigin = 1 }), open, settings()),
    true
  )
  -- Bare colors the proxy holds for its on modes are picks too.
  local fade = settings({ colorOnMode = "fade", onColor = COOL, dimColor = WARM })
  for _, c in ipairs({
    { "the On color, bare", COOL, settings({ colorOnMode = "preset", onColor = COOL }) },
    { "Previous On's color, bare", BLUE, settings({ colorOnMode = "previous", previousColor = BLUE }) },
    { "Dim-To-Warm's mix, bare", Color.dimToWarm(WARM, COOL, 50), fade },
  }) do
    T.eq(c[1] .. ", in the window: a pick", OnColor.followUp(intent("color", { color = c[2] }), open, c[3]), false)
  end
  local followUp = intent("color", { color = BLUE, presetId = 1, presetOrigin = 1 })
  local choice = OnColor.choose(followUp, inputs({ now = ON, picks = open }))
  T.eq("choose says follow-up, with the light's own color and level", {
    choice.followUp,
    near(choice.color, RED),
    choice.level,
  }, { true, true, 50 })
  T.eq(
    "and a bare color in the window is no choice of the on's",
    OnColor.choose(intent("color", { color = RED }), inputs({ now = ON, picks = open })),
    nil
  )
end

T.section("an off under Dim-To-Warm fades to the Dim color: the formula's color at level 0")
do
  local fade = { colorOnMode = "fade", onColor = COOL, dimColor = WARM }
  for _, c in ipairs({
    { "an off", intent("off") },
    { "a level of 0", intent("level", { level = 0 }) },
    { "a toggle of a lit light", intent("toggle") },
  }) do
    local choice = OnColor.choose(c[2], inputs({ now = MIXED, settings = fade }))
    T.check(
      c[1] .. ": the Dim color, unchosen",
      choice ~= nil and choice.level == 0 and near(choice.color, WARM) and choice.unchosen == true,
      choice
    )
  end
  T.eq(
    "an off to a light already off: nothing",
    OnColor.choose(intent("off"), inputs({ now = OFF, settings = fade })),
    nil
  )
  T.eq(
    "a pick holds Dim-To-Warm off until the off: no Dim color",
    OnColor.choose(intent("off"), inputs({ now = MIXED, settings = fade, picks = { picked = { color = BLUE } } })),
    nil
  )
  T.eq("without Dim-To-Warm an off chooses nothing", OnColor.choose(intent("off"), inputs({ now = ON })), nil)
  T.eq(
    "on a light with no color, nothing",
    OnColor.choose(intent("off"), inputs({ now = MIXED, settings = fade, device = DIMMER })),
    nil
  )
end

T.finish()
