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

--- A whole-line `<!-- #embed path -->` directive's path, or nil: the build's preprocessor (tools/preprocess.py)
--- expands only a directive alone on its line, so neither does the kit.
--- @param line string
--- @return string|nil
local function embedPath(line)
  return line:match("^%s*<!%-%-%s*#embed%s+(%S+)%s*%-%->%s*$")
end

--- `raw` with each whole-line #embed replaced by the fragment it names, relative to `dir`, as the build's
--- preprocessor does.
--- @param raw string
--- @param dir string
--- @return string
function D.expand(raw, dir)
  local out = {}
  for line in (raw .. "\n"):gmatch("(.-)\r?\n") do
    local rel = embedPath(line)
    if rel then
      out[#out + 1] = read(dir .. rel) or ("<!-- missing " .. rel .. " -->")
    else
      out[#out + 1] = line
    end
  end
  return table.concat(out, "\n")
end

--- The driver's driver.xml as written, before any #embed is expanded.
--- @param root string
--- @param folder string
--- @return string|nil
function D.raw(root, folder)
  return read(string.format("%s/drivers/%s/driver.xml", root, folder))
end

--- driver.xml with each #embed replaced by the fragment it names, as the build's preprocessor does.
--- @param root string
--- @param folder string
--- @return string|nil
function D.xml(root, folder)
  local raw = D.raw(root, folder)
  if not raw then
    return nil
  end
  return D.expand(raw, string.format("%s/drivers/%s/", root, folder))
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

--- The binding driver.xml declares for its Lock proxy, or nil.
--- @param xml string
--- @return integer|nil
function D.proxyBinding(xml)
  for attrs in xml:gmatch("<proxy(%s[^>]*)>%s*lock%s*</proxy>") do
    local id = tonumber(attrs:match('proxybindingid="(%d+)"'))
    if id then
      return id
    end
  end
  return nil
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

--- Whether driver.xml sets capability `name` True, read as the shim's C4:GetCapabilityById answers it.
--- @param caps table<string, string> F.capabilities(xml)
--- @param name string
--- @return boolean
local function on(caps, name)
  return (caps[name] or ""):match("^%s*(.-)%s*$"):lower() == "true"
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

--- The library's fragments a whole line of `raw` embeds, by name (`properties` for src/lib/lock/xml/properties.xml).
--- @param raw string
--- @return table<string, boolean>
local function embedded(raw)
  local names = {}
  for line in (raw .. "\n"):gmatch("(.-)\r?\n") do
    local name = (embedPath(line) or ""):match("src/lib/lock/xml/([%w%-]+)%.xml$")
    if name then
      names[name] = true
    end
  end
  return names
end

--- The library's fragments `lock` needs its driver.xml to embed: a fragment pasted in place of its #embed passes
--- every name check today and goes stale at the library's next change.
--- @param lock Lock
--- @return string[]
function D.fragments(lock)
  local given, adapter = lock.given, lock.adapter
  local names = { "properties", "capabilities" }
  if given.proxy == 5001 then
    names[#names + 1] = "connection"
  end
  if given.relay == 10 then
    names[#names + 1] = "relay"
  end
  if given.commandCode then
    names[#names + 1] = "lock-code"
  end
  if adapter.users ~= nil then
    names[#names + 1] = "manage"
  end
  return names
end

--- What driver.xml gets wrong for `lock`, empty when nothing.
--- @param lock Lock
--- @param xml string driver.xml with its #embed directives expanded (D.xml).
--- @param raw string driver.xml as written (D.raw).
--- @return string[]
function D.problems(lock, xml, raw)
  local problems = {}
  local given, adapter = lock.given, lock.adapter
  local has = embedded(raw)
  for _, name in ipairs(D.fragments(lock)) do
    if not has[name] then
      problems[#problems + 1] =
        string.format("no whole-line <!-- #embed ../../src/lib/lock/xml/%s.xml --> (a pasted copy goes stale)", name)
    end
  end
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
  local caps = F.capabilities(xml)
  if on(caps, "has_internal_history") and adapter.history == nil then
    problems[#problems + 1] = "has_internal_history is True, but the adapter gives no history"
  end
  local users = tonumber((caps.max_users or ""):match("^%s*(.-)%s*$")) or 0
  if users > 0 and adapter.users == nil then
    problems[#problems + 1] = "max_users is above 0, but the adapter gives no users"
  end
  for _, name in ipairs({ "can_add_remove_user", "can_edit_user", "can_edit_user_pin" }) do
    if on(caps, name) and adapter.users == nil then
      problems[#problems + 1] = string.format("%s is True, but the adapter gives no users", name)
    end
  end
  return problems
end

D.answerConfig = F.answerConfig
D.seedProperties = F.seedProperties

return D
