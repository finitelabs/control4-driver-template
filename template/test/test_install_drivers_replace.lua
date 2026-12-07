-- Tests that InstallDrivers never leaves a damaged .c4z in the driver store. The
-- vendored FileWrite deletes a file before it writes, so a write that raises or
-- comes up short would leave a truncated archive unless the old one is kept on
-- disk until something reads back.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_install_drivers_replace.lua

local T = require("testlib")
local F = require("c4_fixtures")

require("drivers-common-public.global.lib")
require("lib.utils")

local NAME = "example_companion.c4z"
local BACKUP = NAME .. ".bak"
local INSTALLED = "installed payload"
local RELEASE = "release payload"

C4.GetDevicesByC4iName = function()
  return { 1 }
end

local root = ShimFiles("C4Z_ROOT")
local realFileOpen = C4.FileOpen
local realFileWrite = C4.FileWrite
local openNames = {}
C4.FileOpen = function(self, name)
  local fh = realFileOpen(self, name)
  openNames[fh] = name
  return fh
end

--- Makes C4:FileWrite fail for the files `failures` names: "raise" raises before writing, "partial" writes 3 bytes and
--- then raises, "short" writes 3 bytes and returns.
local function failWrites(failures)
  C4.FileWrite = function(self, fh, count, data)
    local failure = failures[openNames[fh]]
    if type(failure) == "table" then
      failure = failure[data]
    end
    if failure == "raise" then
      error("write failed")
    elseif failure == "partial" then
      realFileWrite(self, fh, 3, data)
      error("write failed")
    elseif failure == "short" then
      return realFileWrite(self, fh, 3, data)
    end
    return realFileWrite(self, fh, count, data)
  end
end

--- Runs InstallDrivers with the store holding `installed` and reports what it did.
local function install(installed)
  root[NAME] = installed
  local tcp = F.captureTcpClient()
  local result = {}
  InstallDrivers({ { name = NAME, body = RELEASE } }):next(function(written)
    result.written = written
  end, function(err)
    result.err = err
  end)
  tcp.restore()
  result.sent = #tcp.writes
  return result
end

T.section("a write that reads back leaves no copy behind")
failWrites({})
local result = install(INSTALLED)
T.eq("the release is installed", result.written, { NAME })
T.eq("the release is on disk", root[NAME], RELEASE)
T.eq("no copy is left", root[BACKUP], nil)

for _, failure in ipairs({ "raise", "partial", "short" }) do
  T.section("a replacement that fails with '" .. failure .. "' is put back")
  failWrites({ [NAME] = { [RELEASE] = failure } })
  result = install(INSTALLED)
  T.truthy("InstallDrivers rejects", result.err)
  T.contains("the error says the old file was put back", tostring(result.err), "the old file was put back")
  T.eq("nothing is sent to Director", result.sent, 0)
  T.eq("the installed file is put back", root[NAME], INSTALLED)
  T.eq("no copy is left", root[BACKUP], nil)
end

T.section("a failed restoration keeps the copy and names it")
failWrites({ [NAME] = "short" })
result = install(INSTALLED)
T.truthy("InstallDrivers rejects", result.err)
T.contains("the error names the copy", tostring(result.err), BACKUP)
T.eq("nothing is sent to Director", result.sent, 0)
T.eq("the copy holds the installed file", root[BACKUP], INSTALLED)

T.section("a later install over the damaged file starts from the copy")
failWrites({ [NAME] = { [RELEASE] = "short" } })
result = install(root[NAME])
T.truthy("InstallDrivers rejects", result.err)
T.eq("the file from the copy is put back", root[NAME], INSTALLED)
T.eq("the copy is removed once it reads back", root[BACKUP], nil)

T.section("a later install that reads back removes the copy")
failWrites({ [NAME] = "short" })
install(INSTALLED)
failWrites({})
result = install(root[NAME])
T.eq("the release is installed", result.written, { NAME })
T.eq("the release is on disk", root[NAME], RELEASE)
T.eq("the copy is removed", root[BACKUP], nil)

T.section("a copy that doesn't read back stops the install before the file is touched")
failWrites({ [BACKUP] = "short" })
result = install(INSTALLED)
T.truthy("InstallDrivers rejects", result.err)
T.eq("nothing is sent to Director", result.sent, 0)
T.eq("the installed file is untouched", root[NAME], INSTALLED)
T.eq("no copy is left", root[BACKUP], nil)

T.section("a new file that fails is removed")
failWrites({ [NAME] = "partial" })
result = install(nil)
T.truthy("InstallDrivers rejects", result.err)
T.eq("no partial file is left", root[NAME], nil)

C4.FileWrite = realFileWrite
C4.FileOpen = realFileOpen
T.finish()
