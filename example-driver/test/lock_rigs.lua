-- example_lock's rig for the conformance run (test/test_lock_conformance.lua). A lock repo writes its own: one or
-- more rigs per lock driver, each loading the driver as it ships and faking only its transport. example_lock's
-- transport is the deadbolt its adapter holds, which the rig reaches through the lock the chunk made.

local C = require("lock_conformance")
local D = require("lock_drivers")
local F = require("c4_fixtures")
local Lock = require("lib.lock")

local DRIVER = D.path(D.root(), "example_lock")

--- @type LockRig
local rig = { name = "example_lock", folder = "example_lock", settleMs = 1000 }

--- Load the driver afresh, with the deadbolt in `state`, and run its init.
--- @param h LockRigHarness
--- @param state LockRigState|nil
--- @return LockRigDevice
function rig.load(h, state)
  F.dofileBuild(DRIVER, "oss")
  local lock = Lock.made[#Lock.made]
  h.lock = lock
  --- @type ExampleLockAdapter
  local adapter = lock.adapter
  local bolt = adapter.bolt
  if state and state.status then
    bolt.status = state.status
  end
  OnDriverInit()
  OnDriverLateInit()
  return {
    state = function()
      return { status = bolt.status }
    end,
    set = function(change)
      bolt.status = change.status
      adapter:report()
    end,
    drop = function()
      lock:lost()
    end,
    back = function()
      adapter:report()
    end,
  }
end

return { version = C.RIG_VERSION, rigs = { example_lock = { rig } } }
