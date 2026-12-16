--- What the Lock proxy and the relay are told. Each notify goes once per change: the part remembers what it told.

require("lib.utils")

local LockProxy = {}
LockProxy.__index = LockProxy

--- @class LockProxy
--- @field binding integer
--- @field relay integer|nil
--- @field told { online: boolean|nil, band: string|nil, relay: string|nil, caps: table<string, string> }

--- @param binding integer
--- @param relay integer|nil
--- @return LockProxy
function LockProxy.new(binding, relay)
  return setmetatable({ binding = binding, relay = relay, told = { caps = {} } }, LockProxy)
end

--- @private
--- @param command string
--- @param params table
function LockProxy:_notify(command, params)
  C4:SendToProxy(self.binding, command, params, "NOTIFY")
end

--- Forget what was told, as after a restart: the next of each is told again.
function LockProxy:forget()
  self.told = { caps = {} }
end

--- The lock's status. `initialize` sets it without a change: the first after start or reconnection, or a loss.
--- @param initialize boolean
--- @param params table LOCK_STATUS, and LAST_ACTION_DESCRIPTION, MANUAL and SOURCE as known.
function LockProxy:status(initialize, params)
  self:_notify(initialize and "LOCK_STATUS_INITIALIZE" or "LOCK_STATUS_CHANGED", params)
end

--- @param online boolean
function LockProxy:online(online)
  if self.told.online ~= online then
    self.told.online = online
    self:_notify("ONLINE_CHANGED", { STATE = online and "true" or "false" })
  end
end

--- @param band "normal"|"warning"|"critical"
function LockProxy:battery(band)
  if self.told.band ~= band then
    self.told.band = band
    self:_notify("BATTERY_STATUS_CHANGED", { BATTERY_STATUS = band })
  end
end

--- A capability the proxy keeps across driver updates, so it is told at start whatever it was before.
--- @param name string
--- @param value boolean|integer
function LockProxy:capability(name, value)
  local text = type(value) == "boolean" and (value and "True" or "False") or tostring(value)
  if self.told.caps[name] ~= text then
    self.told.caps[name] = text
    self:_notify("CAPABILITY_CHANGED", { NAME = name, VALUE = text })
  end
end

--- The relay follows the lock: closed while locked, open while unlocked. `transition` is a change the lock made,
--- else the state is set, as at a bind.
--- @param status LockStatus
--- @param transition boolean
function LockProxy:relayState(status, transition)
  if not self.relay then
    return
  end
  local state = status == "locked" and "CLOSED" or status == "unlocked" and "OPENED" or nil
  if state == nil or (transition and self.told.relay == state) then
    return
  end
  self.told.relay = state
  C4:SendToProxy(self.relay, transition and state or ("STATE_" .. state), {}, "NOTIFY")
end

--- The relay was bound: it is told the lock's state as it is.
--- @param status LockStatus
function LockProxy:relayBound(status)
  self.told.relay = nil
  self:relayState(status, false)
end

return LockProxy
