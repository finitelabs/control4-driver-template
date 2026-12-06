-- MakeURL carrying a URL's own query into its args. Upstream URL 29 raised "table index
-- is nil" on a key whose value was empty and on a key with no "=".
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_url_query.lua

local T = require("testlib")

require("c4_shim")
require("drivers-common-public.global.url")

DEFAULT_URL_ARGS = nil

T.section("A query key with an empty value is kept")
T.eq("a= survives", MakeURL("https://h.example.com/p?a=&b=2"), "https://h.example.com/p?a=&b=2")

T.section("A query key with no = is kept as an empty value")
local ok, url = pcall(MakeURL, "https://h.example.com/p?debug&b=2")
T.check("does not raise", ok, url)
T.eq("written as debug=", url, "https://h.example.com/p?b=2&debug=")

T.section("Ordinary pairs are unchanged")
T.eq("k=v pairs, sorted", MakeURL("https://h.example.com/p?z=1&a=2"), "https://h.example.com/p?a=2&z=1")
T.eq(
  "args passed in win over the query's",
  MakeURL("https://h.example.com/p?a=1", { a = "2" }),
  "https://h.example.com/p?a=2"
)

T.finish()
