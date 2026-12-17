--- The lock's bindings: one RFP function for the proxy binding and, with a relay, one for it and its OBC. No
--- command-keyed RFP is set, so a driver's own one for a command the library does not handle runs first.

local log = require("lib.logging")

require("drivers-common-public.global.handlers")

local Handlers = {}

--- What each relay command asks of the lock.
Handlers.RELAY = { CLOSE = "lock", OPEN = "unlock", TOGGLE = "toggle", TRIGGER = "toggle", PULSE = "toggle" }

--- The Manage Lock commands, whose parameters can hold a PIN: their trace never shows the parameters.
Handlers.SECRET = { "ADD_USER", "EDIT_USER", "DELETE_USER", "USERS", "SET_ADMIN_CODE", "SET_CUSTOM_SETTINGS" }

--- The lock commands the library handles on the proxy binding.
local ACTIONS = { LOCK = "lock", UNLOCK = "unlock", TOGGLE = "toggle" }

--- @param lock Lock
function Handlers.register(lock)
  local given = lock.given
  RFP.suppressDebug = RFP.suppressDebug or {}
  RFP.suppressDebug[given.proxy] = RFP.suppressDebug[given.proxy] or {}
  for _, command in ipairs(Handlers.SECRET) do
    RFP.suppressDebug[given.proxy][command] = true
  end
  RFP[given.proxy] = function(_idBinding, strCommand, tParams, _args)
    local action = ACTIONS[strCommand]
    if action then
      log:debug("Lock: %s from Control4", strCommand)
      lock:command(action)
      return
    end
    return lock:manage(strCommand, type(tParams) == "table" and tParams or {})
  end
  if given.relay then
    RFP[given.relay] = function(_idBinding, strCommand, _tParams, _args)
      local action = Handlers.RELAY[strCommand]
      if action then
        lock:command(action)
      end
    end
    OBC[given.relay] = function(_idBinding, _strClass, bIsBound)
      if bIsBound then
        lock.proxy:relayBound(lock.settled)
      end
    end
  end
  if given.commandCode then
    OPC.suppressDebug = OPC.suppressDebug or {}
    OPC.suppressDebug["Lock Code"] = true
  end
end

return Handlers
