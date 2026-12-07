-- Tests that updateAll writes nothing until every .c4z has downloaded, and reads
-- back each one it writes. The vendored FileWrite returns nothing, so a write that
-- failed was still sent to Director to install. It also deletes the file before it
-- writes, so the old .c4z is kept on disk until something reads back, and a write
-- that raises or comes up short never leaves a damaged file. Also that each
-- download takes the http library's streaming path, since the controller's plain
-- transfer fails on a body past 4 MiB.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_github_updater_write.lua

local T = require("testlib")
local F = require("c4_fixtures")

local updater = require("lib.github-updater")
require("drivers-common-public.global.lib")
JSON = require("JSON")
local deferred = require("deferred")
local semver = require("version")
local http = require("lib.http")

local RUNNING = C4:GetDriverFileName()
local INSTALLED = "installed payload"
local RELEASE = "release payload"

C4.GetDevicesByC4iName = function()
  return { 1 }
end
GetDriverVersion = function()
  return "1.0.0"
end
updater.getLatestRelease = function()
  return deferred.new():resolve({
    version = semver("2.0.0"),
    assets = { { name = RUNNING, browser_download_url = "https://example.invalid/self" } },
  })
end
local downloadOptions
http.get = function(_, _, _, options)
  downloadOptions = options
  return deferred.new():resolve({ body = RELEASE })
end

local root = ShimFiles("C4Z_ROOT")
local BACKUP = RUNNING .. ".bak"
local realFileOpen = C4.FileOpen
local realFileWrite = C4.FileWrite
local openNames = {}
C4.FileOpen = function(self, name)
  local fh = realFileOpen(self, name)
  openNames[fh] = name
  return fh
end

--- Makes C4:FileWrite fail for the files `failures` names, or for some of their contents: "raise" raises before
--- writing, "partial" writes 3 bytes and then raises, "short" writes 3 bytes and returns.
--- @param failures table<string, string|table<string, string>>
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

--- Run updateAll over the installed drivers and report what it did.
--- @param filenames string[]
--- @param stored? string What the store holds for the running driver first; INSTALLED when nil.
local function update(filenames, stored)
  root[RUNNING] = stored or INSTALLED
  local tcp = F.captureTcpClient()
  local result = {}
  updater:updateAll("example-org/example", filenames, false, false):next(function(updated)
    result.updated = updated
  end, function(err)
    result.err = err
  end)
  tcp.restore()
  result.sent = #tcp.writes
  return result
end

T.section("a write that reads back is sent to Director")
local result = update({ RUNNING })
T.eq("updateAll resolves with the driver", result.updated, { RUNNING })
T.eq("it is sent to Director", result.sent, 1)
T.eq("the release is on disk", root[RUNNING], RELEASE)
T.eq("no copy of the old file is left", root[BACKUP], nil)

T.section("a download takes the streaming path")
T.truthy(
  "it sets maxBytes, well past the plain transfer's 4 MiB",
  tonumber(Select(downloadOptions, "maxBytes") or 0) >= 16 * 1024 * 1024
)

for _, failure in ipairs({ "raise", "partial", "short" }) do
  T.section("a write that fails with '" .. failure .. "' is put back and not sent")
  failWrites({ [RUNNING] = { [RELEASE] = failure } })
  result = update({ RUNNING })
  T.contains("updateAll rejects, saying the old file was put back", tostring(result.err), "the old file was put back")
  T.eq("nothing is sent to Director", result.sent, 0)
  T.eq("the installed file is put back", root[RUNNING], INSTALLED)
  T.eq("no copy is left", root[BACKUP], nil)
end

T.section("a failed restoration keeps the copy and names it")
failWrites({ [RUNNING] = "short" })
result = update({ RUNNING })
T.contains("updateAll rejects, naming the copy", tostring(result.err), BACKUP)
T.eq("nothing is sent to Director", result.sent, 0)
T.eq("the copy holds the installed file", root[BACKUP], INSTALLED)

T.section("a later update over the damaged file starts from the copy")
failWrites({ [RUNNING] = { [RELEASE] = "short" } })
result = update({ RUNNING }, root[RUNNING])
T.truthy("updateAll rejects", result.err)
T.eq("the file from the copy is put back", root[RUNNING], INSTALLED)
T.eq("the copy is removed once it reads back", root[BACKUP], nil)

T.section("a later update that reads back removes the copy")
failWrites({ [RUNNING] = "short" })
update({ RUNNING })
failWrites({})
result = update({ RUNNING }, root[RUNNING])
T.eq("updateAll resolves with the driver", result.updated, { RUNNING })
T.eq("the release is on disk", root[RUNNING], RELEASE)
T.eq("the copy is removed", root[BACKUP], nil)

T.section("a copy that doesn't read back stops the update before the file is touched")
failWrites({ [BACKUP] = "short" })
result = update({ RUNNING })
T.truthy("updateAll rejects", result.err)
T.eq("nothing is sent to Director", result.sent, 0)
T.eq("the installed file is untouched", root[RUNNING], INSTALLED)
T.eq("no copy is left", root[BACKUP], nil)
C4.FileWrite = realFileWrite

T.section("a failed download writes nothing")
local COMPANION = "example_companion.c4z"
updater.getLatestRelease = function()
  return deferred.new():resolve({
    version = semver("2.0.0"),
    assets = {
      { name = RUNNING, browser_download_url = "https://example.invalid/self" },
      { name = COMPANION, browser_download_url = "https://example.invalid/companion" },
    },
  })
end
http.get = function(_, url)
  if url:find("companion", 1, true) then
    return deferred.new():reject({ error = "timeout" })
  end
  return deferred.new():resolve({ body = RELEASE })
end
result = update({ RUNNING, COMPANION })
T.truthy("updateAll rejects", result.err)
T.eq("nothing is sent to Director", result.sent, 0)
T.eq("the driver that did download is not written", root[RUNNING], INSTALLED)

T.finish()
