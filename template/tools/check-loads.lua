#!/usr/bin/env lua
--- Loads a packaged driver with nothing but the modules it bundles, as a controller does, and fails when one of its
--- requires finds no module that the build has. Its start-up runs too, for the requires made there. A module the build
--- doesn't have either, as an optional one a driver tries with pcall or one the controller provides, is not counted.
---
--- Usage: from the driver's build directory, as gen-squishy is run:
---   cd build/oss/drivers/<name>
---   luajit ../../../../tools/check-loads.lua ../../../../dist/oss/source/<name>.lua

local packaged = assert(arg[1], "usage: check-loads.lua <packaged driver.lua>")

package.path = table.concat({
  "../../src/?.lua",
  "../../src/?/init.lua",
  "../../vendor/?.lua",
  "../../vendor/?/init.lua",
  "./?.lua",
  "./?/init.lua",
}, ";")

local before_shim = {}
for k in pairs(package.loaded) do
  before_shim[k] = true
end
dofile("../../../../test/c4_shim.lua")
package.loaded["c4_shim"] = true
do
  local fixtures = dofile("../../../../test/c4_fixtures.lua")
  local f = assert(io.open("driver.xml"))
  local xml = f:read("*a")
  f:close()
  fixtures.answerConfig(xml)
  fixtures.seedProperties(xml)
end

-- Only the package's own preloads are left to find a module in.
for k in pairs(package.loaded) do
  if not before_shim[k] and k ~= "c4_shim" then
    package.loaded[k] = nil
  end
end
local build_path = package.path
package.path, package.cpath = "", ""

local missing = {}
local require_ = require
require = function(name)
  local ok, loaded = pcall(require_, name)
  if not ok then
    if
      tostring(loaded):find("module '" .. tostring(name) .. "' not found", 1, true)
      and package.searchpath(name, build_path)
    then
      missing[name] = true
    end
    error(loaded, 2)
  end
  return loaded
end

-- The C4 functions the driver looked for that the shim lacks.
local unshimmed = {}
setmetatable(C4, {
  __index = function(_, name)
    unshimmed[name] = true
  end,
})

--- Runs one step of start-up, and says when it stops on an error, since no require after that was checked. An error a
--- controller wouldn't have, from a C4 function the shim lacks or a module that isn't here, is left out.
--- @param step string
--- @param run fun()
local function start(step, run)
  local ok, err = pcall(run)
  if ok then
    return
  end
  local message = tostring(err):match("^[^\n]*")
  local called = message:match("attempt to call %a+ '([^']+)' %(a nil value%)")
  if unshimmed[called] or message:find("module '[^']+' not found") then
    return
  end
  io.stderr:write(
    string.format("%s: %s stopped on an error, so requires after it weren't checked: %s\n", packaged, step, message)
  )
end

start("driver.lua", assert(loadfile(packaged)))
if OnDriverInit then
  start("OnDriverInit", OnDriverInit)
end
if OnDriverLateInit then
  start("OnDriverLateInit", function()
    -- lib.diagnostics' wrapLateInit reports the late init's error instead of raising it.
    local diagnostics, reported = package.loaded["lib.diagnostics"], nil
    if type(diagnostics) == "table" then
      local captureError = diagnostics.captureError
      diagnostics.captureError = function(self, message, traceback, source)
        reported = reported or source == "OnDriverLateInit" and message
        return captureError(self, message, traceback, source)
      end
    end
    OnDriverLateInit()
    if reported then
      error(reported, 0)
    end
  end)
end

local names = {}
for name in pairs(missing) do
  names[#names + 1] = name
end
table.sort(names)
if #names > 0 then
  io.stderr:write(string.format("%s requires modules it doesn't bundle: %s\n", packaged, table.concat(names, ", ")))
  os.exit(1)
end
