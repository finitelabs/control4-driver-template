-- lib.thermostat.holds: hold mode names and the modes a library-run schedule offers.

local T = require("testlib")

local Holds = require("lib.thermostat.holds")

T.section("the proxy's forms of a hold mode map to the library's names")
do
  T.eq("Off", Holds.name("Off"), "Off")
  T.eq("off", Holds.name("off"), "Off")
  T.eq("Until Next", Holds.name("Until Next"), "Until Next")
  T.eq("Next Event is Until Next", Holds.name("Next Event"), "Until Next")
  T.eq("PERMANENT", Holds.name("PERMANENT"), "Permanent")
  T.eq("a device's own mode keeps its name", Holds.name("Vacation"), "Vacation")
  T.eq("empty", Holds.name(""), nil)
  T.eq("not a string", Holds.name(nil), nil)
end

T.section("a library-run schedule offers holds only while it has events")
do
  T.eq("with events", Holds.libraryModes(true), { "Off", "Until Next", "Permanent" })
  T.eq("without", Holds.libraryModes(false), { "Off" })
end

T.finish()
