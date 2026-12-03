-- example_thermostat's rig for the conformance run (test/test_thermostat_conformance.lua). A thermostat repo
-- writes its own: one or more rigs per thermostatV2 driver, each loading the driver as it ships and faking
-- only its transport. example_thermostat's transport is the heat pump its adapter holds, which the rig reaches
-- through the thermostat the chunk made.

local C = require("thermostat_conformance")
local D = require("thermostat_drivers")
local F = require("c4_fixtures")
local Thermostat = require("lib.thermostat")

local DRIVER = D.path(D.root(), "example_thermostat")

local ASPECTS = { "temperature", "heat", "cool", "hvacMode", "fanMode" }

--- @type ThermostatRig
local rig = { name = "example_thermostat", folder = "example_thermostat", settleMs = 1000 }

--- Load the driver afresh, with the heat pump in `state`, and run its init.
--- @param h ThermostatRigHarness
--- @param state ThermostatRigState|nil
--- @return ThermostatRigDevice
function rig.load(h, state)
  F.dofileBuild(DRIVER, "oss")
  local thermostat = Thermostat.made[#Thermostat.made]
  h.thermostat = thermostat
  --- @type ExampleThermostatAdapter
  local adapter = thermostat.adapter
  local unit = adapter.unit
  for _, aspect in ipairs(ASPECTS) do
    if state and state[aspect] ~= nil then
      unit[aspect] = state[aspect]
    end
  end
  OnDriverInit()
  OnDriverLateInit()
  return {
    state = function()
      local out = {}
      for _, aspect in ipairs(ASPECTS) do
        out[aspect] = unit[aspect]
      end
      return out
    end,
    set = function(change)
      for _, aspect in ipairs(ASPECTS) do
        if change[aspect] ~= nil then
          unit[aspect] = change[aspect]
        end
      end
      adapter:report()
    end,
    drop = function()
      thermostat:lost()
    end,
    back = function()
      thermostat:declare(thermostat.device)
      adapter:report()
    end,
  }
end

return { version = C.RIG_VERSION, rigs = { example_thermostat = { rig } } }
