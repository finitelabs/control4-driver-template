--- Changes one file inside this driver's own installed package. A .c4z is a zip and the template has no zip writer, so
--- the other files are copied as they are and the changed one goes in uncompressed.

local bit = require("bit")
require("drivers-common-public.global.lib")
require("lib.utils")

local OwnPackage = {}

-- What each part of a zip starts with: a file, its entry in the list at the end, and the end of that list.
local LOCAL, CENTRAL, FINISH = "PK\3\4", "PK\1\2", "PK\5\6"

--- The number of `size` bytes at `at`, lowest byte first.
--- @param zip string
--- @param at integer
--- @param size integer
--- @return integer
local function number(zip, at, size)
  local value = 0
  for i = size - 1, 0, -1 do
    value = value * 256 + assert(zip:byte(at + i), "the package is cut short")
  end
  return value
end

--- @param value integer
--- @param size integer
--- @return string bytes Lowest byte first.
local function bytes(value, size)
  local out = {}
  for i = 1, size do
    out[i] = string.char(value % 256)
    value = math.floor(value / 256)
  end
  return table.concat(out)
end

--- @param text string
--- @return integer
local function crc32(text)
  local crc = -1
  for i = 1, #text do
    crc = bit.bxor(crc, text:byte(i))
    for _ = 1, 8 do
      crc = bit.bxor(bit.rshift(crc, 1), bit.band(-bit.band(crc, 1), 0xEDB88320))
    end
  end
  return bit.bnot(crc) % 2 ^ 32
end

--- A zip with one file's contents changed. Raises when the zip has no such file, or when it has a comment or keeps
--- sizes after the data, which `make package` never writes.
--- @param zip string
--- @param name string The file's path in the zip.
--- @param contents string
--- @return string zip
function OwnPackage.replaced(zip, name, contents)
  local finish = #zip - 21
  assert(finish > 0 and zip:sub(finish, finish + 3) == FINISH, "the package is missing or not a plain zip")
  local at, files, directory, offset, found = number(zip, finish + 16, 4) + 1, {}, {}, 0, false
  for _ = 1, number(zip, finish + 10, 2) do
    assert(zip:sub(at, at + 3) == CENTRAL, "the package's file list is damaged")
    local nameSize = number(zip, at + 28, 2)
    local size = 46 + nameSize + number(zip, at + 30, 2) + number(zip, at + 32, 2)
    local entry, start = zip:sub(at, at + size - 1), number(zip, at + 42, 4) + 1
    assert(zip:sub(start, start + 3) == LOCAL, "the package's file list is damaged")
    -- With flag bit 3 the sizes follow the data, and this copy would leave them out.
    assert(bit.band(number(entry, 9, 2), 8) == 0, "the package is packed in an unsupported way")
    local head = 30 + number(zip, start + 26, 2) + number(zip, start + 28, 2)
    local file = zip:sub(start, start + head + number(entry, 21, 4) - 1)
    if entry:sub(47, 46 + nameSize) == name then
      found = true
      -- Method 0 is stored; the date and time between it and the checksum stay.
      local sums = bytes(crc32(contents), 4) .. bytes(#contents, 4):rep(2)
      file = file:sub(1, 8) .. bytes(0, 2) .. file:sub(11, 14) .. sums .. file:sub(27, head) .. contents
      entry = entry:sub(1, 10) .. bytes(0, 2) .. entry:sub(13, 16) .. sums .. entry:sub(29)
    end
    files[#files + 1] = file
    directory[#directory + 1] = entry:sub(1, 42) .. bytes(offset, 4) .. entry:sub(47)
    offset, at = offset + #file, at + size
  end
  assert(found, "the package has no " .. name)
  local list = table.concat(directory)
  local tail = zip:sub(finish, finish + 11) .. bytes(#list, 4) .. bytes(offset, 4) .. zip:sub(finish + 20)
  return table.concat(files) .. list .. tail
end

--- Reads a file of the running driver. Its package in the controller's driver store can be newer, when an update was
--- written there but Director has not loaded it.
--- @param name string The file's path in the package.
--- @return string contents Empty when there is no such file.
function OwnPackage.read(name)
  C4:FileSetDir("C4Z")
  return FileRead(name)
end

--- Installs this driver's package again with one file changed. This reloads every item of this driver in the project:
--- they share the package, so let one of them decide what is in it. A driver update puts the built file back. To keep
--- the change, compare `read` with it when the driver starts, and install again only when they differ.
--- @param package string This driver's own file name. C4:GetDriverFileName gives it, but some OS versions lack that.
--- @param name string The file's path in the package.
--- @param contents string
--- @return Deferred<string[], string> installed As InstallDrivers gives it. Rejects, with nothing installed, when the
--- package can't be changed.
function OwnPackage.install(package, name, contents)
  local ok, body = pcall(function()
    assert(contents ~= "", "the new " .. name .. " is empty")
    UnlockC4ZRoot()
    C4:FileSetDir("C4Z_ROOT")
    return OwnPackage.replaced(FileRead(package), name, contents)
  end)
  if not ok then
    return reject(body)
  end
  return InstallDrivers({ { name = package, body = body } })
end

return OwnPackage
