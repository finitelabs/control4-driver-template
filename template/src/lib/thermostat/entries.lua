--- Entries: a weekly schedule the device keeps, shown in the proxy's schedule editor.
---
--- The proxy is told each entry with whole-number setpoints in the display scale and that scale as Units, so
--- an entry lands on the editor's grid. Its edits come back in tenths of a kelvin. An edit is shown at once
--- and stays shown until the device's schedule agrees or feedback.waitMs passes.

local Scale = require("lib.thermostat.scale")
local Timer = require("lib.thermostat.timer")

--- The cool setpoint told for a device with none: the editor reads 0 as unset.
local COOL_PLACEHOLDER = 35

--- @class ThermostatPendingEntry
--- @field entry ThermostatEntry
--- @field deadline integer C4:GetTime() ms.

--- @class ThermostatEntries
--- @field reported table<integer, ThermostatEntry> The device's entries, by key.
--- @field pending table<integer, ThermostatPendingEntry> Edits not yet confirmed, by key.
--- @field onExpired fun()
local Entries = {}
Entries.__index = Entries

Entries.COOL_PLACEHOLDER = COOL_PLACEHOLDER

--- @param day integer
--- @param index integer
--- @return integer
local function key(day, index)
  return day * 1000 + index
end

--- @param onExpired fun() An edit's time ran out: the device's entry is shown again.
--- @return ThermostatEntries
function Entries.new(onExpired)
  return setmetatable({ reported = {}, pending = {}, onExpired = onExpired }, Entries)
end

--- A setpoint as the editor shows it: a whole number in the display scale.
--- @param c number
--- @param D "C"|"F"
--- @return number
function Entries.shownSetpoint(c, D)
  return Scale.roundTo(Scale.toScale(c, D), 1)
end

--- Whether two entries show the same in the editor.
--- @param a ThermostatEntry
--- @param b ThermostatEntry
--- @param D "C"|"F"
--- @return boolean
local function same(a, b, D)
  --- @param x number|nil
  --- @param y number|nil
  local function sp(x, y)
    if x == nil or y == nil then
      return x == y
    end
    return Entries.shownSetpoint(x, D) == Entries.shownSetpoint(y, D)
  end
  return a.minutes == b.minutes and a.enabled == b.enabled and sp(a.heat, b.heat) and sp(a.cool, b.cool)
end

--- The device's entries, whole or the ones that changed. An edit the device now shows is confirmed.
--- @param list ThermostatEntry[]
--- @param D "C"|"F"
function Entries:report(list, D)
  for _, e in ipairs(list) do
    local k = key(e.day, e.index)
    self.reported[k] = e
    local p = self.pending[k]
    if p and same(p.entry, e, D) then
      self.pending[k] = nil
    end
  end
  self:_arm()
end

--- The entries shown, by day then index.
--- @return ThermostatEntry[]
function Entries:shown()
  local keys = {}
  for k in pairs(self.reported) do
    keys[#keys + 1] = k
  end
  for k in pairs(self.pending) do
    if not self.reported[k] then
      keys[#keys + 1] = k
    end
  end
  table.sort(keys)
  local out = {}
  for _, k in ipairs(keys) do
    out[#out + 1] = self.pending[k] and self.pending[k].entry or self.reported[k]
  end
  return out
end

--- Edits from the editor. A setpoint the editor shows unchanged keeps the stored value, so an edit to one
--- field never moves another by a rounding.
--- @param edits ThermostatEntry[] Each with what the editor sent; a field it did not send is nil.
--- @param D "C"|"F"
--- @param waitMs integer
--- @return ThermostatEntry[] changed
function Entries:edit(edits, D, waitMs)
  local changed = {}
  local now = C4:GetTime()
  for _, e in ipairs(edits) do
    local k = key(e.day, e.index)
    local base = self.pending[k] and self.pending[k].entry or self.reported[k] or {}
    --- @param new number|nil
    --- @param old number|nil
    local function keep(new, old)
      if new == nil then
        return old
      end
      if old ~= nil and Entries.shownSetpoint(new, D) == Entries.shownSetpoint(old, D) then
        return old
      end
      return new
    end
    local entry = {
      day = e.day,
      index = e.index,
      minutes = e.minutes or base.minutes or 0,
      enabled = e.enabled,
      heat = keep(e.heat, base.heat),
      cool = keep(e.cool, base.cool),
    }
    if entry.enabled == nil then
      entry.enabled = base.enabled ~= false
    end
    if base.day == nil or not same(entry, base, D) then
      self.pending[k] = { entry = entry, deadline = now + waitMs }
      changed[#changed + 1] = entry
    end
  end
  self:_arm()
  return changed
end

--- Every edit ends; the device's entries stay.
function Entries:reset()
  self.pending = {}
  Timer.cancel("Thermostat.entries")
end

--- @private
function Entries:_arm()
  local earliest
  for _, p in pairs(self.pending) do
    if earliest == nil or p.deadline < earliest then
      earliest = p.deadline
    end
  end
  if earliest == nil then
    Timer.cancel("Thermostat.entries")
    return
  end
  Timer.arm("Thermostat.entries", earliest - C4:GetTime(), function()
    local now, closed = C4:GetTime(), false
    for k, p in pairs(self.pending) do
      if p.deadline <= now then
        self.pending[k], closed = nil, true
      end
    end
    self:_arm()
    if closed then
      self.onExpired()
    end
  end)
end

return Entries
