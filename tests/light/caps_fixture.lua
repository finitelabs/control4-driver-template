-- A light from a whole proxy surface: the profile fields go to Light.new, and the rest is answered as driver.xml's
-- capabilities, as the driver.xml that surface needs would declare them.

require("c4_shim")

local Caps = require("lib.light.caps")
local Light = require("lib.light")
local Types = require("lib.light.types")

local Fixture = {}

--- The capabilities driver.xml declares for a whole surface, by name.
--- @param whole table A whole surface, as Caps.profile takes it.
--- @return table<string, string>
function Fixture.capabilities(whole)
  local checked, errors = Caps.profile(whole)
  assert(checked, table.concat(errors, "; "))
  local caps = {}
  for _, row in ipairs(Caps.expected(checked)) do
    caps[row.key] = row.value
  end
  return caps
end

--- What a driver gives Light.new for a whole surface.
--- @param whole table
--- @return LightProfile
function Fixture.given(whole)
  local given = { api = Types.API, proxy = whole.proxy, links = whole.links, known = whole.known }
  if not whole.known then
    given.color, given.cct = whole.color, whole.cct
  end
  return given
end

--- Answer driver.xml's capabilities for a whole surface, and make a light on it, loaded.
--- @param adapter LightAdapter
--- @param whole table
--- @return Light
function Fixture.new(adapter, whole)
  ShimSetCapabilities(Fixture.capabilities(whole))
  local light = Light.new(adapter, Fixture.given(whole))
  light:_load()
  return light
end

return Fixture
