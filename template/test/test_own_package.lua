-- lib.own-package: one file of a driver's own package changed, and the rest left as it is.
-- The template owns this file.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_own_package.lua

local T = require("testlib")
require("c4_shim")
require("lib.utils")
local ownPackage = require("lib.own-package")

local STANDARD = "Home,Away,Night,Vacation,Custom Bypass"
local XML = "<devicedata><capabilities><arm_states>" .. STANDARD .. "</arm_states></capabilities></devicedata>\n"
-- LICENSE, driver.xml and driver.lua, compressed by the zip library `make package` uses.
local ZIP = C4:Base64Decode(
  "UEsDBBQAAAAIAABwml30rOPfDQAAAKAAAAAHAAAATElDRU5TRcvJTE7NK07lyhmkNABQSwMEFAAAAAgAAHCaXTkTlNZZAAAAdgAA"
    .. "AAoAAABkcml2ZXIueG1ss0lJLctMTk1JLEm0s0lOLEhMyszJLMlMLbazSSzKjS8uSSwBsj3yc1N1HMsTK3X8MtMzSnTCEpMTSzLz"
    .. "83ScS4tL8nMVnCoLEouLbfSRtNjoo5qmj2QRFwBQSwMEFAAAAAgAAHCaXaRmsUoUAAAAlgAAAAoAAABkcml2ZXIubHVhKyjKzCvR"
    .. "UErMSSzKVdLkKhgcXABQSwECFAMUAAAACAAAcJpd9Kzj3w0AAACgAAAABwAAAAAAAAAAAAAApAEAAAAATElDRU5TRVBLAQIUAxQA"
    .. "AAAIAABwml05E5TWWQAAAHYAAAAKAAAAAAAAAAAAAACkATIAAABkcml2ZXIueG1sUEsBAhQDFAAAAAgAAHCaXaRmsUoUAAAAlgAA"
    .. "AAoAAAAAAAAAAAAAAKQBswAAAGRyaXZlci5sdWFQSwUGAAAAAAMAAwClAAAA7wAAAAAA"
)

-- The same files from Python's zipfile, with driver.xml's names changed and stored uncompressed.
local CHANGED = C4:Base64Decode(
  "UEsDBBQAAAAIAABwml30rOPfDQAAAKAAAAAHAAAATElDRU5TRcvJTE7NK07lyhmkNABQSwMEFAAAAAAAAHCaXb/tjRJ7AAAAewAAAAoA"
    .. "AABkcml2ZXIueG1sPGRldmljZWRhdGE+PGNhcGFiaWxpdGllcz48YXJtX3N0YXRlcz5GYW1pbHksTGVhdmluZyxOaWdodCxWYWNhdGlv"
    .. "bixDdXN0b20gQnlwYXNzPC9hcm1fc3RhdGVzPjwvY2FwYWJpbGl0aWVzPjwvZGV2aWNlZGF0YT4KUEsDBBQAAAAIAABwml2kZrFKFAAA"
    .. "AJYAAAAKAAAAZHJpdmVyLmx1YSsoyswr0VBKzEksylXS5CoYHFwAUEsBAhQDFAAAAAgAAHCaXfSs498NAAAAoAAAAAcAAAAAAAAAAAAA"
    .. "AKQBAAAAAExJQ0VOU0VQSwECFAMUAAAAAAAAcJpdv+2NEnsAAAB7AAAACgAAAAAAAAAAAAAApAEyAAAAZHJpdmVyLnhtbFBLAQIUAxQA"
    .. "AAAIAABwml2kZrFKFAAAAJYAAAAKAAAAAAAAAAAAAACkAdUAAABkcml2ZXIubHVhUEsFBgAAAAADAAMApQAAABEBAAAAAA=="
)
local RENAMED = XML:gsub("Home,Away", "Family,Leaving")

T.section("One file of a package is replaced")
T.eq("as a zip library writes it", ownPackage.replaced(ZIP, "driver.xml", RENAMED), CHANGED)
T.eq("again with the same contents changes nothing", ownPackage.replaced(CHANGED, "driver.xml", RENAMED), CHANGED)
for _, case in ipairs({
  { "a file that is not there", ZIP, "missing.xml" },
  { "a package cut short", ZIP:sub(1, -40), "driver.xml" },
  { "a missing package", "", "driver.xml" },
  { "sizes kept after the data", (ZIP:gsub("(PK\1\2....)%z", "%1\8")), "driver.xml" },
}) do
  T.falsy(case[1] .. " is refused", (pcall(ownPackage.replaced, case[2], case[3], RENAMED)))
end

T.section("This driver is installed again with the file changed")
local installed, reason
function InstallDrivers(packages)
  installed = packages
  return resolve({})
end
local function install(contents)
  installed, reason = nil, nil
  ownPackage.install("example.c4z", "driver.xml", contents):next(nil, function(why)
    reason = why
  end)
end
ShimFiles("C4Z")["driver.xml"] = XML
T.eq("the running driver's file is read", ownPackage.read("driver.xml"), XML)
T.eq("a missing one is empty", ownPackage.read("missing.xml"), "")
ShimFiles("C4Z_ROOT")["example.c4z"] = ZIP
install(RENAMED)
T.eq("from the package in the driver store", installed, { { name = "example.c4z", body = CHANGED } })

T.section("Nothing is installed when the package can't be changed")
install("")
T.contains("empty contents", reason, "is empty")
T.eq("are not installed", installed, nil)
ShimFiles("C4Z_ROOT")["example.c4z"] = "not a zip"
install(RENAMED)
T.contains("a file that is not a zip", reason, "not a plain zip")
T.eq("is not installed", installed, nil)
T.finish()
