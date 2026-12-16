--- The lock drivers of a repo, each loaded as its OSS build compiles it, for the conformance run: which drivers are
--- locks, the one lock each one's chunk makes, and what its driver.xml must hold for that lock.

local F = require("c4_fixtures")
local Lock = require("lib.lock")

local D = {}

--- @param path string
--- @return string|nil
local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local text = f:read("*a")
  f:close()
  return text
end

D.root = F.repoRoot

--- driver.xml with each #embed replaced by the fragment it names, as the build's preprocessor does.
--- @param root string
--- @param folder string
--- @return string|nil
function D.xml(root, folder)
  local dir = string.format("%s/drivers/%s/", root, folder)
  local xml = read(dir .. "driver.xml")
  if not xml then
    return nil
  end
  return (
    xml:gsub("<!%-%-%s*#embed%s+(%S+)%s*%-%->", function(rel)
      return read(dir .. rel) or ("<!-- missing " .. rel .. " -->")
    end)
  )
end

--- Every driver folder under drivers/ whose driver.xml names the lock proxy, sorted.
--- @param root string
--- @return string[] folders
function D.locks(root)
  local folders = {}
  local pipe = assert(io.popen(string.format("cd %q && ls -d drivers/*/ 2>/dev/null", root)))
  for line in pipe:lines() do
    local folder = line:match("^drivers/([^/]+)/$")
    local xml = folder and read(string.format("%s/drivers/%s/driver.xml", root, folder))
    if xml and xml:match("<proxy[^>]*>%s*lock%s*</proxy>") then
      folders[#folders + 1] = folder
    end
  end
  pipe:close()
  table.sort(folders)
  return folders
end

--- The driver's driver.lua path.
--- @param root string
--- @param folder string
--- @return string
function D.path(root, folder)
  return string.format("%s/drivers/%s/driver.lua", root, folder)
end

--- Load a driver's chunk as its OSS build compiles it, and the one lock it made there.
--- @param root string
--- @param folder string
--- @return Lock|nil lock
--- @return string|nil err Why there is none: the chunk raised, made no lock, or made more than one.
function D.load(root, folder)
  local before = #Lock.made
  local ok, err = pcall(F.dofileBuild, D.path(root, folder), "oss")
  if not ok then
    return nil, tostring(err)
  end
  local made = #Lock.made - before
  if made == 0 then
    return nil, "driver.lua makes no lock in its main chunk: call Lock.new at the top level"
  elseif made > 1 then
    return nil, string.format("driver.lua makes %d locks: one lock per driver", made)
  end
  return Lock.made[#Lock.made], nil
end

--- A capability's text in driver.xml, or nil.
--- @param xml string
--- @param name string
--- @return string|nil
local function capability(xml, name)
  local block = xml:match("<capabilities>(.-)</capabilities>") or ""
  local value = block:match("<" .. name .. ">%s*(.-)%s*</" .. name .. ">")
  return value
end

--- Whether driver.xml has a connection `id` of class `class`.
--- @param xml string
--- @param id integer
--- @param class string
--- @return boolean
local function hasConnection(xml, id, class)
  for body in xml:gmatch("<connection>(.-)</connection>") do
    local cid = tonumber(body:match("<id>%s*(%d+)%s*</id>"))
    if cid == id and body:match("<classname>%s*" .. class .. "%s*</classname>") then
      return true
    end
  end
  return false
end

--- A property's body in driver.xml, or nil.
--- @param xml string
--- @param name string
--- @return string|nil
local function property(xml, name)
  for body in xml:gmatch("<property>(.-)</property>") do
    if body:match("<name>%s*(.-)%s*</name>") == name then
      return body
    end
  end
  return nil
end

--- What driver.xml gets wrong for `lock`, empty when nothing.
--- @param lock Lock
--- @param xml string
--- @return string[]
function D.problems(lock, xml)
  local problems = {}
  local given, adapter = lock.given, lock.adapter
  if not hasConnection(xml, given.proxy, "LOCK") then
    problems[#problems + 1] = string.format("no LOCK connection with id %d, the profile's proxy", given.proxy)
  end
  if given.relay and not hasConnection(xml, given.relay, "RELAY") then
    problems[#problems + 1] = string.format("no RELAY connection with id %d, the profile's relay", given.relay)
  end
  if given.commandCode then
    local code = property(xml, "Lock Code")
    if not code then
      problems[#problems + 1] = "commandCode, but no Lock Code property"
    elseif not code:match("<password>%s*true%s*</password>") then
      problems[#problems + 1] = "the Lock Code property is not a password"
    end
  end
  for _, name in ipairs(require("lib.lock.surface").PROPERTIES) do
    if not property(xml, name) then
      problems[#problems + 1] = string.format("no %s property (embed src/lib/lock/xml/properties.xml)", name)
    end
  end
  if adapter.users ~= nil then
    for _, name in ipairs({ "User Codes", "Last Command Result" }) do
      if not property(xml, name) then
        problems[#problems + 1] = string.format("users, but no %s property (embed src/lib/lock/xml/manage.xml)", name)
      end
    end
  end
  if (capability(xml, "has_internal_history") or ""):lower() == "true" and adapter.history == nil then
    problems[#problems + 1] = "has_internal_history is True, but the adapter gives no history"
  end
  local users = tonumber(capability(xml, "max_users") or "0") or 0
  if users > 0 and adapter.users == nil then
    problems[#problems + 1] = "max_users is above 0, but the adapter gives no users"
  end
  for _, name in ipairs({ "can_add_remove_user", "can_edit_user", "can_edit_user_pin" }) do
    if (capability(xml, name) or ""):lower() == "true" and adapter.users == nil then
      problems[#problems + 1] = string.format("%s is True, but the adapter gives no users", name)
    end
  end
  return problems
end

D.answerConfig = F.answerConfig
D.seedProperties = F.seedProperties

return D
