-- Tests that src/lib/github-updater.lua picks the highest version the channel allows, not the
-- first release the API lists, and that a forced update never installs an older release.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_github_updater_release_order.lua

local T = require("testlib")

local updater = require("lib.github-updater")
require("drivers-common-public.global.lib")
JSON = require("JSON")
local deferred = require("deferred")
local http = require("lib.http")

local DRIVER = C4:GetDriverFileName()

local function release(tag, prerelease, draft)
  return {
    name = tag,
    tag_name = tag,
    prerelease = prerelease,
    draft = draft or false,
    assets = { { name = DRIVER, browser_download_url = "https://example.invalid/" .. tag } },
  }
end

-- Creation order, as the API lists it: the stable was cut after betas that carry later versions.
local RELEASES = {
  release("v2026120406-beta.1", true, true),
  release("v2026120402", false),
  release("v2026120405-beta.1", true),
  release("not-a-version", false),
  release("v2026120404-beta.1", true),
  release("v2026120401", false),
}
http.get = function()
  return deferred.new():resolve({ body = RELEASES })
end

local function latestTag(includePrereleases)
  local tag, failure
  updater:getLatestRelease("example-org/example", includePrereleases):next(function(latest)
    tag = latest.tag_name
  end, function(err)
    failure = err
  end)
  return tag, failure
end

local productionTag, productionErr = latestTag(false)
T.check(
  "Production picks the highest stable release",
  productionTag == "v2026120402",
  string.format("got %s (%s)", tostring(productionTag), tostring(productionErr))
)

local prereleaseTag, prereleaseErr = latestTag(true)
T.check(
  "Prerelease picks the highest release, beta included, over an older stable listed first",
  prereleaseTag == "v2026120405-beta.1",
  string.format("got %s (%s)", tostring(prereleaseTag), tostring(prereleaseErr))
)

local function outdatedAssets(installed, includePrereleases, forceUpdate)
  GetDriverVersion = function()
    return installed
  end
  local count, failure
  updater
    :getOutdatedDriverAssets("example-org/example", { DRIVER }, includePrereleases, forceUpdate)
    :next(function(assets)
      count = #assets
    end, function(err)
      failure = err
    end)
  return count, failure
end

local function checkAssets(name, expected, count, failure)
  T.check(name, count == expected, string.format("got %s asset(s) (%s)", tostring(count), tostring(failure)))
end

checkAssets(
  "a forced update on Production from a newer beta does not downgrade",
  0,
  outdatedAssets("2026120405-beta.1", false, true)
)
checkAssets(
  "a forced update reinstalls the same version",
  1,
  outdatedAssets("2026120402", false, true)
)
checkAssets("an unforced update skips the same version", 0, outdatedAssets("2026120402", false, false))
checkAssets("an unforced update installs a newer release", 1, outdatedAssets("2026120401", false, false))
checkAssets(
  "Prerelease moves a stable install up to the newer beta",
  1,
  outdatedAssets("2026120402", true, false)
)

T.finish()
