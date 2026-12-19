-- lib.update-settings: which items a change is sent to, what an item does with a setting it is sent, and a change
-- made just before a driver update, which Director's update undoes.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_update_settings.lua

local F = require("c4_fixtures")
local T = require("testlib")

require("c4_shim")
package.loaded["lib.driver-filenames"] = { "a.c4z", "b.c4z", "c.c4z" } -- what the build writes in
local updateSettings = require("lib.update-settings")

-- Director's project: two items of one driver, one of another, and the repo's third driver not installed.
local ITEMS = { ["a.c4z"] = { 601, 602 }, ["b.c4z"] = { 611 } }
local me = 601
function C4:GetDeviceID()
  return me
end
function C4:GetDevicesByC4iName(filename)
  local found
  for _, id in ipairs(ITEMS[filename] or {}) do
    found = found or {}
    found[id] = "Item " .. id
  end
  return found
end

local sent, written = {}, {}
function C4:SendToDevice(id, cmd, params)
  sent[#sent + 1] = string.format("%d %s %s %s", id, cmd, params.Name, params.Value)
end
-- Director keeps Properties current with what a driver writes.
function C4:UpdateProperty(name, value)
  Properties[name] = value
  written[#written + 1] = name .. " " .. value
end
function C4:GetDriverConfigInfo(section)
  if section == "config" then
    return table.concat({
      "<properties>",
      "<property><name>Automatic Updates</name><type>LIST</type><items><item>Off</item><item>On</item></items></property>",
      "<property><name>Update Channel</name><type>LIST</type>",
      "<items><item>Production</item><item>Prerelease</item></items></property>",
      "<property><name>Log Level</name><type>STRING</type></property>",
      "</properties>",
    })
  end
end
Properties["Automatic Updates"], Properties["Log Level"] = "On", "3 - Info"

local function commands()
  table.sort(sent)
  return sent
end

T.section("A change goes to every other item of the repo's drivers, once")
updateSettings:share("Automatic Updates", "Off")
T.eq(
  "each other item is sent it, and this one is not",
  commands(),
  { "602 SET_UPDATE_SETTING Automatic Updates Off", "611 SET_UPDATE_SETTING Automatic Updates Off" }
)
sent = {}
updateSettings:share("Automatic Updates", "Off", { "a.c4z" })
T.eq(
  "or of the drivers given, for a driver that stands alone",
  sent,
  { "602 SET_UPDATE_SETTING Automatic Updates Off" }
)

T.section("An item just added is given this one's settings")
sent = {}
updateSettings:give(620)
T.eq("those this item has", sent, { "620 SET_UPDATE_SETTING Automatic Updates On" })

T.section("A setting another item sends is set, and goes no further")
sent, written = {}, {}
local ran = 0
OPC.Automatic_Updates = function()
  ran = ran + 1
end
updateSettings:take({ Name = "Automatic Updates", Value = "Off" })
T.eq("it reads Off", Properties["Automatic Updates"], "Off")
T.eq("written as the driver writes a property", written, { "Automatic Updates Off" })
T.eq("which runs no OnPropertyChanged", ran, 0)
T.eq("so nothing is sent", sent, {})

T.section("Only an update setting the item has, and only a value it offers, is taken")
written = {}
T.capture(function()
  updateSettings:take({ Name = "Automatic Updates", Value = "Maybe" })
end)
T.eq("a value the setting does not offer is not set", Properties["Automatic Updates"], "Off")
updateSettings:take({ Name = "Log Level", Value = "6 - Trace" })
T.eq("nor is a setting other than an update setting", Properties["Log Level"], "3 - Info")
local _, _, output = T.capture(function()
  updateSettings:take({ Name = "Update Channel", Value = "Prerelease" })
end)
T.eq("an update setting the item does not have is passed over", Properties["Update Channel"], nil)
T.eq("without a word", output, "")
T.eq("and none of them is written", written, {})

-- Director's side of a driver update: a property changed since its last save goes back to what was saved, then the
-- new version loads.
local now = 1700000000
os.time = function()
  return now
end
local saved

--- Loads the driver's `build` as Director starts it.
--- @param build? string "oss" unless given.
--- @return UpdateSettings
local function start(build)
  ShimUpdateDriver()
  package.loaded["lib.persist"] = nil
  sent, written = {}, {}
  return F.dofileBuild(assert(package.searchpath("lib.update-settings", package.path)), build or "oss")
end

--- A driver update `seconds` after the last thing that happened.
--- @param seconds number
--- @param build? string
--- @return UpdateSettings
local function update(seconds, build)
  now = now + seconds
  Properties["Automatic Updates"], Properties["Update Channel"] = saved["Automatic Updates"], saved["Update Channel"]
  return start(build)
end

--- Someone changes a setting on this item.
--- @param settings UpdateSettings
--- @param name string
--- @param value string
local function change(settings, name, value)
  Properties[name] = value
  settings:share(name, value)
end

--- An item with nothing kept, both settings saved as their defaults.
--- @param build? string
--- @return UpdateSettings
local function fresh(build)
  require("lib.persist"):delete("UpdateSettings")
  saved = { ["Automatic Updates"] = "On", ["Update Channel"] = "Production" }
  now = now + 24 * 60 * 60
  return update(0, build)
end

T.section("A change made just before an update is there after it")
local settings = fresh()
change(settings, "Update Channel", "Prerelease")
change(settings, "Automatic Updates", "Off")
ran = 0
settings = update(5)
T.eq("Update Channel", Properties["Update Channel"], "Prerelease")
T.eq("and Automatic Updates", Properties["Automatic Updates"], "Off")
T.eq("with no OnPropertyChanged", ran, 0)
T.eq("and nothing sent to the other items", sent, {})
update(45)
T.eq("and a second update soon after the first keeps it", Properties["Update Channel"], "Prerelease")
for _ = 1, 5 do
  update(60)
end
T.eq("as does each update that comes before Director saves it", Properties["Update Channel"], "Prerelease")

T.section("So is a change another item sent")
settings = fresh()
settings:take({ Name = "Update Channel", Value = "Prerelease" })
update(5)
T.eq("it is put back", Properties["Update Channel"], "Prerelease")
T.eq("and nothing is sent", sent, {})

T.section("A later change wins over the one put back")
settings = fresh()
change(settings, "Update Channel", "Prerelease")
settings = update(5)
change(settings, "Update Channel", "Production")
saved["Update Channel"] = "Prerelease"
settings = update(5)
T.eq("made here", Properties["Update Channel"], "Production")
settings:take({ Name = "Update Channel", Value = "Prerelease" })
saved["Update Channel"] = "Production"
update(5)
T.eq("or sent by another item", Properties["Update Channel"], "Prerelease")

T.section("A change Director has saved is never put back")
settings = fresh()
change(settings, "Update Channel", "Prerelease")
update(90)
T.eq("Director may take 90 seconds to save it", Properties["Update Channel"], "Prerelease")
settings = fresh()
change(settings, "Update Channel", "Prerelease")
update(2 * 60)
T.eq("two minutes on, the property is the newer choice", Properties["Update Channel"], "Production")
T.eq("and is not written", written, {})
settings = fresh()
change(settings, "Update Channel", "Prerelease")
saved["Update Channel"] = "Prerelease"
update(60)
saved["Update Channel"] = "Production"
update(60)
T.eq("and an update that undid nothing doesn't keep it longer", Properties["Update Channel"], "Production")
settings = fresh()
change(settings, "Update Channel", "Prerelease")
update(-60)
T.eq("nor is one from after now, on a clock set back", Properties["Update Channel"], "Production")

T.section("A change of a setting the new version dropped is passed over")
settings = fresh()
change(settings, "Update Channel", "Prerelease")
saved["Update Channel"] = nil
_, _, output = T.capture(function()
  update(5)
end)
T.eq("it is not put back", Properties["Update Channel"], nil)
T.eq("without a word", output, "")

T.section("A DriverCentral build leaves Automatic Updates to its client")
settings = fresh("drivercentral")
change(settings, "Automatic Updates", "Off")
settings:take({ Name = "Automatic Updates", Value = "Off" })
update(5, "drivercentral")
T.eq("it puts nothing back", Properties["Automatic Updates"], "On")
update(5, "oss")
T.eq("and keeps nothing", Properties["Automatic Updates"], "On")
settings = fresh()
change(settings, "Automatic Updates", "Off")
update(5, "drivercentral")
T.eq("nor does it put back what an OSS build kept", Properties["Automatic Updates"], "On")

T.finish()
