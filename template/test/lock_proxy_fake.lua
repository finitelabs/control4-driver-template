--- A fake Lock proxy for tests of a lock driver. It records every notify to the proxy and the relay, and keeps what
--- the proxy shows: the status, online state, battery band and the capabilities it was told.
---
--- It is the driver's library-independent view of the proxy: it knows no lib.lock internals.

local P = {}

P.PROXY = 5001
P.RELAY = 10

--- @class LockFakeProxy
--- @field notes { id: integer, cmd: string, params: table }[] Every notify, in order.
--- @field status string|nil The LOCK_STATUS last told.
--- @field online string|nil The ONLINE_CHANGED STATE last told.
--- @field band string|nil
--- @field caps table<string, string>
--- @field binding integer The Lock proxy's binding: P.PROXY unless the driver declares another.
--- @field prior function The C4:SendToProxy it replaced.
local Proxy = {}
Proxy.__index = Proxy

--- Install the fake.
--- @param binding integer|nil The Lock proxy's binding, P.PROXY by default.
--- @return LockFakeProxy
function P.install(binding)
  local p = setmetatable({ notes = {}, caps = {}, binding = binding or P.PROXY }, Proxy)
  p.prior = C4.SendToProxy
  C4.SendToProxy = function(_, id, cmd, params)
    params = type(params) == "table" and params or { _ = params }
    p.notes[#p.notes + 1] = { id = id, cmd = cmd, params = params }
    if id ~= p.binding then
      return
    end
    if cmd == "LOCK_STATUS_INITIALIZE" or cmd == "LOCK_STATUS_CHANGED" then
      p.status = params.LOCK_STATUS
    elseif cmd == "ONLINE_CHANGED" then
      p.online = params.STATE
    elseif cmd == "BATTERY_STATUS_CHANGED" then
      p.band = params.BATTERY_STATUS
    elseif cmd == "CAPABILITY_CHANGED" then
      p.caps[params.NAME] = params.VALUE
    end
  end
  return p
end

--- Put back what install replaced.
function Proxy:restore()
  C4.SendToProxy = self.prior
end

--- The notifies to `id` (the proxy's binding by default) named `cmd`, in order.
--- @param cmd string
--- @param id integer|nil
--- @return table[]
function Proxy:told(cmd, id)
  local out = {}
  for _, n in ipairs(self.notes) do
    if n.id == (id or self.binding) and n.cmd == cmd then
      out[#out + 1] = n.params
    end
  end
  return out
end

--- The last params told for `cmd`, or nil.
--- @param cmd string
--- @param id integer|nil
--- @return table|nil
function Proxy:last(cmd, id)
  local all = self:told(cmd, id)
  return all[#all]
end

--- Forget the notes, keeping what the proxy shows.
function Proxy:clear()
  self.notes = {}
end

--- A command from Control4 on the proxy's binding (or `id`).
--- @param cmd string
--- @param params table|nil
--- @param id integer|nil
function Proxy:command(cmd, params, id)
  ReceivedFromProxy(id or self.binding, cmd, params or {})
end

return P
