-- The lock conformance run over every lock driver in this repo. The template owns this file: a new case reaches every
-- lock repo at its next copier update.
--
-- For each driver whose driver.xml names the lock proxy, its chunk makes one lock at its top level, its driver.xml
-- holds what that lock needs, and it sets no command-keyed RFP for a command the library handles. Then every rig
-- test/lock_rigs.lua gives for it runs the cases in test/lock_conformance.lua.
--
-- test/lock_rigs.lua is the repo's own: { version = C.RIG_VERSION, rigs = { [folder] = { LockRig, ... } } }, each rig
-- loading its driver as it ships and faking only its transport.

local T = require("testlib")

require("c4_shim")

local C = require("lock_conformance")
local D = require("lock_drivers")
local Lock = require("lib.lock")

-- The commands lib.lock handles on the proxy binding.
local LIBRARY_COMMANDS = { "LOCK", "UNLOCK", "TOGGLE" }
for command in pairs(require("lib.lock.manage").COMMANDS) do
  LIBRARY_COMMANDS[#LIBRARY_COMMANDS + 1] = command
end
table.sort(LIBRARY_COMMANDS)

local root = D.root()
local locks = D.locks(root)
local rigsFile = io.open(root .. "/test/lock_rigs.lua")
local hasRigs = rigsFile ~= nil
if rigsFile then
  rigsFile:close()
end

-- A repo with no lock driver yet has nothing to prove, unless it gives rigs.
if #locks == 0 and not hasRigs then
  print("No lock driver under drivers/ and no test/lock_rigs.lua: nothing to prove.")
  T.finish()
  return
end

for _, folder in ipairs(locks) do
  T.section(
    folder .. ": its chunk makes one lock at its top level, its driver.xml holds it, and it takes no library command"
  )
  for _, cmd in ipairs(LIBRARY_COMMANDS) do
    RFP[cmd] = nil
  end
  local xml = D.xml(root, folder) or ""
  D.seedProperties(xml)
  local restoreConfig = D.answerConfig(xml)
  local lock, err = D.load(root, folder)
  T.check(folder .. ": driver.lua loads and makes its lock", lock ~= nil, err)
  if lock then
    T.eq(folder .. ": driver.xml holds what the lock needs", D.problems(lock, xml), {})
  end
  restoreConfig()
  local taken = {}
  for _, cmd in ipairs(LIBRARY_COMMANDS) do
    if RFP[cmd] ~= nil then
      taken[#taken + 1] = cmd
    end
  end
  T.eq(folder .. ": no command-keyed RFP names a command the library handles", taken, {})
end

local ok, rigsOrErr = pcall(require, "lock_rigs")
T.section("test/lock_rigs.lua")
T.check("test/lock_rigs.lua loads", ok, not ok and tostring(rigsOrErr) or nil)
if not ok then
  T.finish()
  return
end
local file = rigsOrErr
T.eq(
  "it is written for the rig interface these cases take",
  type(file) == "table" and file.version or nil,
  C.RIG_VERSION
)
local rigs = type(file) == "table" and type(file.rigs) == "table" and file.rigs or {}

local isLock = {}
for _, folder in ipairs(locks) do
  isLock[folder] = true
  local list = rigs[folder]
  T.check(folder .. ": has at least one rig", type(list) == "table" and #list > 0, "test/lock_rigs.lua gives none")
end
for folder in pairs(rigs) do
  T.check(folder .. ": a rig is for a lock driver", isLock[folder] == true, "drivers/" .. folder .. " is not one")
end

if file.version == C.RIG_VERSION then
  for _, folder in ipairs(locks) do
    for index, rig in ipairs(rigs[folder] or {}) do
      rig.folder = folder
      rig.name = rig.name or string.format("%s rig %d", folder, index)
      C.run(T, rig)
    end
  end
end

T.finish()
