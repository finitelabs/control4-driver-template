--- Update settings every item of the repo's drivers keeps the same, in DriverCentral and OSS builds. Only the item
--- someone changed, or that adds another, sends the value, as a command the others set without OnPropertyChanged.
--- Director runs OnPropertyChanged for every UPDATE_PROPERTY, an unchanged value too, so each receiver of a pushed
--- property would push it on.
---
--- Director saves properties about once a minute, and a driver update puts back what it saved. So an OSS build keeps
--- each change itself and puts back one made just before an update, as this file loads. A DriverCentral build leaves
--- Automatic Updates to the cloud client.

require("drivers-common-public.global.handlers")
require("lib.utils")
local driverFilenames = require("lib.driver-filenames")
--#ifndef DRIVERCENTRAL
local persist = require("lib.persist")
--#endif

--- @class UpdateSettings
local UpdateSettings = {}
UpdateSettings.__index = UpdateSettings

--- The settings an item takes from another.
local SHARED = { ["Automatic Updates"] = true, ["Update Channel"] = true }

--#ifndef DRIVERCENTRAL
--- The last change of each setting on this item.
--- @alias KeptSettings table<string, { value: string, at: integer }>

--- @type string
local PERSIST_KEY = "UpdateSettings"

--- How long a change is put back for, in seconds. Director saves one within 90, so a property that reads otherwise
--- after this was changed since, where this build didn't see it.
--- @type integer
local KEPT_FOR = 2 * 60

--- Keeps what a setting reads now, for the next load.
--- @param name string The setting.
local function keep(name)
  local kept = persist:get(PERSIST_KEY, {}) --[[@as KeptSettings]]
  kept[name] = { value = Properties[name], at = os.time() }
  persist:set(PERSIST_KEY, kept)
end

--- Puts back each recent change an update undid, and sends none: every item keeps its own. A change put back is
--- unsaved again, so it is kept again for an update that soon follows.
local function restore()
  local kept = persist:get(PERSIST_KEY, {}) --[[@as KeptSettings]]
  for name, change in pairs(kept) do
    local age = os.time() - change.at
    if Properties[name] ~= nil and Properties[name] ~= change.value and age >= 0 and age < KEPT_FOR then
      UpdateProperty(name, change.value)
      keep(name)
    end
  end
end
--#endif

--- Creates a new `UpdateSettings` instance.
--- @return UpdateSettings updateSettings A new `UpdateSettings` instance.
function UpdateSettings:new()
  return setmetatable({}, self)
end

--- Sends a change made on this item to every other installed item of `filenames`, as `SET_UPDATE_SETTING`.
--- @param name string The setting.
--- @param value string Its new value.
--- @param filenames? string[] The drivers that keep the setting the same: every driver the repo builds unless given.
function UpdateSettings:share(name, value, filenames)
  --#ifndef DRIVERCENTRAL
  keep(name)
  --#endif
  local myId = C4:GetDeviceID()
  for _, filename in ipairs(filenames or driverFilenames) do
    for id in pairs(C4:GetDevicesByC4iName(filename) or {}) do
      if tonumber(id) ~= myId then
        SendToDevice(tonumber(id), "SET_UPDATE_SETTING", { Name = name, Value = value })
      end
    end
  end
end

--- Sends this item's own settings to an item just added, as `SET_UPDATE_SETTING`: it would start with its defaults,
--- and a setting is shared only when someone changes it.
--- @param deviceId integer The new item.
function UpdateSettings:give(deviceId)
  for name in pairs(SHARED) do
    if Properties[name] ~= nil then
      SendToDevice(deviceId, "SET_UPDATE_SETTING", { Name = name, Value = Properties[name] })
    end
  end
end

--- Sets an update setting another item sent with `SET_UPDATE_SETTING`, if this item has it: a companion with no
--- update settings of its own is sent them too.
--- @param params table The command's parameters: `Name` the setting, `Value` its value.
function UpdateSettings:take(params)
  if SHARED[params.Name] and Properties[params.Name] ~= nil then
    UpdateProperty(params.Name, params.Value)
    --#ifndef DRIVERCENTRAL
    keep(params.Name)
    --#endif
  end
end

--#ifndef DRIVERCENTRAL
restore()
--#endif

return UpdateSettings:new()
