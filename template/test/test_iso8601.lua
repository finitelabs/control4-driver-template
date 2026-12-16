-- ParseIso8601 (src/lib/utils.lua): a cloud API's timestamp as seconds since the epoch.
--
-- Run from the driver root:
--   ./test/run_test.sh test_iso8601.lua

local T = require("testlib")

require("c4_shim")
require("lib.utils")

T.section("UTC")
T.eq("the epoch", ParseIso8601("1970-01-01T00:00:00Z"), 0)
T.eq("a time in 2026", ParseIso8601("2026-12-03T20:29:43Z"), 1796329783)

T.section("an offset is the time's own, not the controller's")
T.eq("behind UTC", ParseIso8601("2026-12-03T13:29:43-07:00"), 1796329783)
T.eq("ahead of UTC", ParseIso8601("2026-12-04T05:59:43+09:30"), 1796329783)
T.eq("+00:00 is UTC", ParseIso8601("2026-12-03T20:29:43+00:00"), 1796329783)

T.section("a fraction is kept")
T.eq("with Z", ParseIso8601("1970-01-01T00:00:01.250Z"), 1.25)
T.eq("with an offset", ParseIso8601("1970-01-01T01:00:01.5+01:00"), 1.5)

T.section("leap days")
T.eq("29 February in a leap year", ParseIso8601("2024-02-29T00:00:00Z"), 1709164800)
T.eq("1 March after it", ParseIso8601("2024-03-01T00:00:00Z"), 1709251200)
T.eq("2000 is a leap year", ParseIso8601("2000-02-29T00:00:00Z"), 951782400)
T.eq("29 February in 2025 is not a date", ParseIso8601("2025-02-29T00:00:00Z"), nil)
T.eq("1900 is no leap year, and before 1970 besides", ParseIso8601("1900-02-29T00:00:00Z"), nil)

T.section("anything else is nil")
for _, value in ipairs({
  "2026-12-03T20:29:43",
  "2026-12-03 20:29:43Z",
  "2026-12-03",
  "2026-13-01T00:00:00Z",
  "2026-12-32T00:00:00Z",
  "2026-12-03T24:00:00Z",
  "2026-12-03T23:60:00Z",
  "2026-12-03T23:59:60Z",
  "2026-12-03T20:29:43+24:00",
  "2026-12-03T20:29:43+0700",
  "2026-12-03T20:29:43ZZ",
  "1969-12-31T23:59:59Z",
  "",
}) do
  T.eq(string.format("%q", value), ParseIso8601(value), nil)
end
T.eq("a number", ParseIso8601(1796329783), nil)
T.eq("nil", ParseIso8601(nil), nil)
T.finish()
