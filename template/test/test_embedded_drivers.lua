-- A host installs the drivers it embeds only through lib.companions' begin, which test_driver_restores holds each host
-- in the embedded_drivers answer to: no driver code of the repo calls InstallDrivers itself. The template owns this
-- file.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_embedded_drivers.lua

local T = require("testlib")
local F = require("c4_fixtures")

local root = F.repoRoot()

--- @param text string
--- @return boolean
local function installs(text)
  for line in text:gmatch("[^\n]+") do
    if line:match("InstallDrivers%s*%(") and not line:match("^%s*%-%-") then
      return true
    end
  end
  return false
end

T.section("A call is found, and a comment isn't")
T.eq("a call", installs('local x = 1\nInstallDrivers({ { name = "a.c4z" } })\n'), true)
T.eq("a call in an expression", installs("  return InstallDrivers (packages):next(done)\n"), true)
T.eq("a commented-out call", installs('  -- InstallDrivers({ { name = "a.c4z" } })\n'), false)
T.eq("no call", installs("local companions = require('lib.companions')\n"), false)

T.section("The hosts are read from an answer the answers file folded")
T.eq(
  "each host, once, also one only on the folded line",
  F.embeddedHosts("_commit: v1\nembedded_drivers: hub:hub_light hub:hub_lock\n    other_hub:other_light\nfixed: true\n"),
  { "hub", "other_hub" }
)
T.eq("a quoted answer", F.embeddedHosts("embedded_drivers: 'hub:hub_light'\n"), { "hub" })
T.eq("no answer", F.embeddedHosts("_commit: v1\nembedded_drivers: ''\n"), {})

T.section("No driver code installs drivers itself")
local pipe =
  assert(io.popen(string.format("cd '%s' && find drivers src -name '*.lua' -not -path 'src/lib/*' 2>/dev/null", root)))
local installing = {}
for path in pipe:lines() do
  local file = io.open(root .. "/" .. path)
  if file and installs(file:read("*a")) then
    installing[#installing + 1] = path
  end
  if file then
    file:close()
  end
end
pipe:close()
table.sort(installing)
T.eq("only the template's libraries call InstallDrivers", installing, {})

T.finish()
