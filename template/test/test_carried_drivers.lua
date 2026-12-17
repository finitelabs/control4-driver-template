-- A host in the embedded_drivers answer installs the drivers it carries only through lib.companions' begin: it loads
-- lib.companions, whose restore makes it call begin, and no driver code of the repo calls InstallDrivers itself. The
-- template owns this file.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_carried_drivers.lua

local T = require("testlib")
local F = require("c4_fixtures")

local root = F.repoRoot()

--- @param path string
--- @return string|nil
local function read(path)
  local file = io.open(root .. "/" .. path)
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

--- @param command string
--- @return string[]
local function lines(command)
  local pipe = assert(io.popen(string.format("cd '%s' && %s 2>/dev/null", root:gsub("'", "'\\''"), command)))
  local found = {}
  for line in pipe:lines() do
    found[#found + 1] = line
  end
  pipe:close()
  return found
end

T.section("No driver code installs drivers itself")
local own = lines("find drivers src -name '*.lua' -not -path 'src/lib/*' | sort")
local installing = {}
for _, path in ipairs(own) do
  local text = read(path) or ""
  for line in text:gmatch("[^\n]+") do
    if line:match("InstallDrivers%s*%(") and not line:match("^%s*%-%-") then
      installing[#installing + 1] = path
      break
    end
  end
end
T.eq("only the template's libraries call InstallDrivers", installing, {})

T.section("Each host loads lib.companions, so it calls begin")
local answer = (read(".copier-answers.yml") or ""):match("\nembedded_drivers:%s*['\"]?([^'\"\n]*)") or ""
local hosts = 0
for pair in answer:gmatch("%S+") do
  local host = pair:match("^([^:]+):")
  hosts = hosts + 1
  local text = read("drivers/" .. host .. "/driver.lua") or ""
  T.truthy(host .. " loads lib.companions", text:find('require%("lib%.companions"%)') ~= nil)
end
if hosts == 0 then
  T.truthy("no driver carries another, so there is nothing to check", true)
end

T.finish()
