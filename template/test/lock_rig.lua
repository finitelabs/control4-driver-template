--- The rig interface: what a repo's test/lock_rigs.lua gives the lock conformance run. A rig loads its driver as it
--- ships and fakes only its transport, and the cases drive and read the device it returns. A change to the fields
--- below raises Rig.VERSION, and every repo's rigs follow it.

local Rig = {}

--- The version of the rig interface. A rig file names it.
--- @type integer
Rig.VERSION = 1

--- The device's state, as a case reads and sets it.
--- @class LockRigState
--- @field status "locked"|"unlocked"

--- The device a rig fakes, as the cases drive and read it.
--- @class LockRigDevice
--- @field state fun(): LockRigState Where the device is now.
--- @field set fun(state: LockRigState) Another hand's change at the door, which the device reports.
--- @field drop fun() The connection is lost, and the driver calls lock:lost().
--- @field back fun() The connection is back, and the device reports.

--- What one case holds.
--- @class LockRigHarness
--- @field clock table F.virtualClock's clock.
--- @field proxy LockFakeProxy
--- @field lock Lock|nil The lock the driver's chunk made.
--- @field device LockRigDevice
--- @field errors string[] What the library and the driver logged as errors.
--- @field done fun() Puts back what the case installed.

--- A rig for one lock driver.
--- @class LockRig
--- @field name string|nil What its checks are named by. Default the folder and the rig's index.
--- @field folder string The driver folder, which the runner sets.
--- @field load fun(h: LockRigHarness, state: LockRigState|nil): LockRigDevice Load the driver on h.clock behind
---   h.proxy with the device in `state` (nil: the rig's own start), run OnDriverInit and OnDriverLateInit, and
---   return the device.
--- @field settleMs integer|nil How long the device takes to answer a command and the driver to report it, less
---   5 s. Default 12000.

--- What test/lock_rigs.lua returns.
--- @class LockRigFile
--- @field version integer Rig.VERSION, as the file was written for.
--- @field rigs table<string, LockRig[]> The rigs for each lock driver folder.

return Rig
