--- The lock's standard properties and variables, the same in every lock driver. Properties are driver.xml's (the
--- library's fragment); one a driver.xml leaves out is skipped. Variables are lib.values', restored from
--- OnDriverInit so programming on them survives a restart.

local values = require("lib.values")

require("drivers-common-public.global.handlers")

local Surface = {}

--- The read-only properties the library keeps.
Surface.PROPERTIES = { "Lock State", "Battery", "Low Battery", "Last Update", "Command Outcome" }

--- The variables the library keeps, with their types.
--- @type { name: string, type: string, initial: any }[]
Surface.VARIABLES = {
  { name = "ONLINE", type = "BOOL", initial = false },
  { name = "LOCK_STATE", type = "STRING", initial = "unknown" },
  { name = "JAMMED", type = "BOOL", initial = false },
  { name = "BATTERY_PERCENT", type = "NUMBER", initial = -1 },
  { name = "LOW_BATTERY", type = "BOOL", initial = false },
  { name = "COMMAND_OUTCOME", type = "STRING", initial = "none" },
  { name = "LAST_CODE_USER", type = "STRING", initial = "" },
  { name = "LAST_CODE_ACTION", type = "STRING", initial = "" },
}

local TYPES = {}
for _, v in ipairs(Surface.VARIABLES) do
  TYPES[v.name] = v.type
end

--- Set a property the driver.xml declares.
--- @param name string
--- @param value string
function Surface.property(name, value)
  if Properties and Properties[name] ~= nil then
    UpdateProperty(name, value)
  end
end

--- Set a variable.
--- @param name string
--- @param value any
function Surface.variable(name, value)
  values:update(name, value, TYPES[name], false, nil, { property = false })
end

--- Make each variable that does not exist yet, so programming can test it from the start.
function Surface.start()
  for _, v in ipairs(Surface.VARIABLES) do
    -- A deleted record keeps the ID of a variable an older driver made, which a restart would drop.
    local record = values:getValue(v.name)
    if record == nil or record.deleted then
      Surface.variable(v.name, v.initial)
    end
  end
  -- A command under way when the driver last stopped has no outcome any more.
  local outcome = values:getValue("COMMAND_OUTCOME").value
  if outcome == "queued" or outcome == "pending" then
    Surface.outcome("none")
  end
end

--- Show a report's state.
--- @param status LockStatus
--- @param label string
--- @param online boolean
function Surface.status(status, label, online)
  Surface.property("Lock State", label)
  Surface.variable("ONLINE", online)
  Surface.variable("LOCK_STATE", status)
  Surface.variable("JAMMED", status == "jammed")
end

--- The lock reported its state now, changed or not.
function Surface.heard()
  Surface.property("Last Update", os.date("%Y-%m-%d %H:%M:%S", math.floor(C4:GetTime() / 1000)) --[[@as string]])
end

--- Show the battery.
--- @param percent number|nil
--- @param low boolean|nil
function Surface.battery(percent, low)
  Surface.property("Battery", percent and (tostring(math.floor(percent + 0.5)) .. "%") or "Unknown")
  Surface.property("Low Battery", low == nil and "Unknown" or (low and "Yes" or "No"))
  Surface.variable("BATTERY_PERCENT", percent and math.floor(percent + 0.5) or -1)
  Surface.variable("LOW_BATTERY", low == true)
end

--- Show the newest command's outcome.
--- @param text string
function Surface.outcome(text)
  Surface.property("Command Outcome", text)
  Surface.variable("COMMAND_OUTCOME", text)
end

--- Show a code use.
--- @param user string
--- @param action string
function Surface.code(user, action)
  Surface.variable("LAST_CODE_USER", user)
  Surface.variable("LAST_CODE_ACTION", action)
end

return Surface
