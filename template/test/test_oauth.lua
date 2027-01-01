-- The oauth module's two vendored files and their deltas against upstream: auth_code_grant.lua and
-- make_short_link.lua.
--
-- Run from the driver root:
--   make test
-- or:
--   ./test/run_test.sh test_oauth.lua

local T = require("testlib")

require("c4_shim")

-- auth_code_grant.lua against a scripted redirect server and token endpoint: the
-- golden path from state to stored refresh token, the short link getting the
-- redirect duration, and the deltas against upstream AUTH_CODE_GRANT 37
-- (TOKEN_HEADERS guard, bodies that are not tables, retry on a token response that
-- is neither 200 nor 4xx, MakeStateFailed, reported callback errors, retry on a
-- rate-limited refresh after its Retry-After).
do
  local OAuth = require("drivers-common-public.module.auth_code_grant")

  local REDIRECT = "https://apps.control4driversdev.com/"

  -- Every request the grant makes, answered by `respond`, which tests replace. It
  -- returns the error, status, body and response headers.
  local requests = {}
  local respond = function(req)
    return nil, 204, nil
  end
  urlDo = function(method, url, data, headers, callback, context)
    local req = { method = method, url = url, data = data, headers = headers }
    table.insert(requests, req)
    local strError, code, body, responseHeaders = respond(req)
    callback(strError, code, responseHeaders or {}, body, context, url)
  end

  -- Timers are recorded by name rather than run, so a test fires the one it means.
  local timers = {}
  SetTimer = function(name, delay, callback, repeating)
    timers[name] = { delay = delay, callback = callback, repeating = repeating }
  end
  CancelTimer = function(name)
    timers[name] = nil
  end

  local function reset()
    requests, timers = {}, {}
  end

  --- A grant with handlers that record every event.
  local function newGrant(extra)
    local params = {
      NAME = "Test",
      AUTHORIZATION = "c4-oauth-key",
      REDIRECT_URI = REDIRECT,
      AUTH_ENDPOINT_URI = "https://id.example.invalid/connect/authorize",
      TOKEN_ENDPOINT_URI = "https://id.example.invalid/connect/token",
      REDIRECT_DURATION = 300,
      API_CLIENT_ID = "client-" .. tostring(math.random(1e9)),
      API_SECRET = "secret",
      SCOPES = { "openapi", "offline_access" },
    }
    for k, v in pairs(extra or {}) do
      params[k] = v
    end
    local grant = OAuth:new(params)
    local events = {}
    for _, name in ipairs({
      "LinkCodeReceived",
      "LinkCodeConfirmed",
      "LinkCodeDenied",
      "MakeStateFailed",
      "AccessTokenGranted",
      "AccessTokenDenied",
    }) do
      grant.notifyHandler[name] = function(_, ...)
        table.insert(events, { name = name, args = { ... } })
      end
    end
    return grant, events
  end

  local function lastEvent(events, name)
    for i = #events, 1, -1 do
      if events[i].name == name then
        return events[i]
      end
    end
  end

  T.section("golden path: state, link, code, tokens, stored refresh token")
  reset()
  local links = {}
  local grant, events = newGrant({
    LINK_CHANGE_CALLBACK = function(link)
      table.insert(links, link)
    end,
  })
  respond = function(req)
    if req.url:find("state$") then
      return nil, 200, { nonce = "n1", expiresAt = os.time() + 300 }
    end
  end
  grant:MakeState()
  T.eq("the state is posted to the redirect server", requests[1].url, REDIRECT .. "state")
  T.eq("with the C4 OAuth API key", requests[1].headers.Authorization, "c4-oauth-key")
  T.truthy("CheckState polls", timers[grant.timerPrefix .. "CheckState"])
  T.truthy("the link expires", timers[grant.timerPrefix .. "GetCodeStatusExpired"])
  T.contains("the link names the client", links[1], "client_id=" .. grant.API_CLIENT_ID)
  T.contains("and the redirect server's callback", links[1], "redirect_uri=")

  respond = function(req)
    if req.url:find("/state%?") then
      return nil, 200, { code = "the-code" }
    end
    return nil, 200, { access_token = "at1", refresh_token = "rt1", expires_in = 3600 }
  end
  timers[grant.timerPrefix .. "CheckState"].callback()
  T.eq("the code is confirmed", lastEvent(events, "LinkCodeConfirmed").args[1], "the-code")
  local tokenReq = requests[#requests]
  T.eq("then exchanged at the token endpoint", tokenReq.url, "https://id.example.invalid/connect/token")
  T.contains("as an authorization_code grant", tokenReq.data, "grant_type=authorization_code")
  T.eq("polling stops", timers[grant.timerPrefix .. "CheckState"], nil)
  T.eq("the access token is granted", lastEvent(events, "AccessTokenGranted").args[1], "at1")
  T.truthy("a refresh is scheduled", timers[grant.timerPrefix .. "RefreshToken"])

  reset()
  ShimPersistLand()
  local again = OAuth:new({
    NAME = "Again",
    API_CLIENT_ID = grant.API_CLIENT_ID,
    API_SECRET = "secret",
    TOKEN_ENDPOINT_URI = "https://id.example.invalid/connect/token",
  })
  T.truthy("a new grant for the client finds the stored token", timers[again.timerPrefix .. "InitWithToken"])

  T.section("a short link is made for the redirect duration")
  reset()
  local realMakeShortLink = MakeShortLink
  local shortened
  MakeShortLink = function(link, callback, apiKey, duration)
    shortened = { link = link, apiKey = apiKey, duration = duration }
    callback("https://link.example.invalid/abc")
  end
  local shortLinks = {}
  local short = newGrant({
    SHORT_LINK_AUTHORIZATION = "link-key",
    REDIRECT_DURATION = 600,
    LINK_CHANGE_CALLBACK = function(link)
      table.insert(shortLinks, link)
    end,
  })
  respond = function(req)
    if req.url:find("state$") then
      return nil, 200, { nonce = "n1", expiresAt = os.time() + 600 }
    end
  end
  short:MakeState()
  MakeShortLink = realMakeShortLink
  T.truthy("the link is shortened", shortened)
  T.eq("with the link API key", shortened and shortened.apiKey, "link-key")
  T.eq("for the redirect duration", shortened and shortened.duration, 600)
  T.contains("of the authorize link", shortened and shortened.link, "client_id=" .. short.API_CLIENT_ID)
  T.eq("and the short link is shown", shortLinks[1], "https://link.example.invalid/abc")

  T.section("delta 2: TOKEN_HEADERS is merged only when it is a table")
  reset()
  respond = function()
    return nil, 200, { access_token = "a" }
  end
  grant = newGrant({ TOKEN_HEADERS = "not a table" })
  local ok = pcall(grant.GetUserToken, grant, "c")
  T.check("a string TOKEN_HEADERS does not raise", ok)
  grant = newGrant({ TOKEN_HEADERS = { ["X-Extra"] = "1", ["Content-Type"] = "text/plain" } })
  grant:GetUserToken("c")
  T.eq("a table adds its headers", requests[#requests].headers["X-Extra"], "1")
  T.eq(
    "without replacing one already set",
    requests[#requests].headers["Content-Type"],
    "application/x-www-form-urlencoded"
  )

  T.section("delta 3: a body that is not a table is read as empty")
  reset()
  grant, events = newGrant()
  respond = function()
    return nil, 400, { "<html>Bad Request</html>" }
  end
  grant:GetUserToken("c")
  T.truthy("a 400 with a wrapped body is AccessTokenDenied", lastEvent(events, "AccessTokenDenied"))
  respond = function()
    return nil, 403, "<html>Forbidden</html>"
  end
  grant:CheckState("s", nil, "n")
  T.truthy("a 403 with a string body is LinkCodeDenied", lastEvent(events, "LinkCodeDenied"))

  T.section("delta 4: a token response neither 200 nor 4xx retries the refresh")
  for _, code in ipairs({ 500, 503, 302 }) do
    reset()
    grant = newGrant()
    respond = function()
      return nil, code, {}
    end
    grant:RefreshToken(nil, "rt")
    local retry = timers[grant.timerPrefix .. "RefreshToken"]
    T.truthy("HTTP " .. code .. " schedules a retry", retry)
    T.eq("in 30 seconds for " .. code, retry and retry.delay, 30 * ONE_SECOND)
    T.eq("and keeps the refresh token for " .. code, grant.REFRESH_TOKEN, "rt")
  end

  T.section("delta 5: a failed state request notifies MakeStateFailed")
  reset()
  links = {}
  grant, events = newGrant({
    LINK_CHANGE_CALLBACK = function(link)
      table.insert(links, link)
    end,
  })
  respond = function()
    return nil, 401, { message = "Unauthorized" }
  end
  local _, _, out = T.capture(function()
    grant:MakeState()
  end)
  T.eq("with the status", lastEvent(events, "MakeStateFailed").args[1], 401)
  T.contains("and prints why", out, "HTTP 401")
  T.eq("no link is offered", #links, 0)
  T.eq("and nothing polls", timers[grant.timerPrefix .. "CheckState"], nil)
  respond = function()
    return "Couldn't connect", nil, nil
  end
  grant:MakeState()
  T.eq("a transport error too", lastEvent(events, "MakeStateFailed").args[2], "Couldn't connect")

  T.section("delta 7: a token response with no refresh token still grants")
  reset()
  grant, events = newGrant()
  respond = function()
    return nil, 200, { access_token = "only-access", expires_in = 60 }
  end
  ok, _, out = T.capture(function()
    grant:GetUserToken("c")
  end)
  T.excludes("nothing raises inside the response", out, "Lua error")
  T.eq("the access token is granted", lastEvent(events, "AccessTokenGranted").args[1], "only-access")
  T.eq("with no refresh scheduled", timers[grant.timerPrefix .. "RefreshToken"], nil)

  T.section("delta 6: callback errors are reported with a traceback")
  reset()
  grant = newGrant()
  grant.notifyHandler.AccessTokenGranted = function()
    error("handler broke")
  end
  respond = function()
    return nil, 200, { access_token = "a", refresh_token = "r", expires_in = 60 }
  end
  ok, _, out = T.capture(function()
    grant:GetUserToken("c")
  end)
  T.check("the grant does not raise", ok)
  T.contains("the handler's error is printed", out, "handler broke")
  T.contains("with a traceback", out, "stack traceback")

  reset()
  grant = newGrant()
  grant.GetTokenResponse = function()
    error("response handler broke")
  end
  ok, _, out = T.capture(function()
    grant:GetUserToken("c")
  end)
  T.check("a URL callback that raises does not escape", ok)
  T.contains("and is printed, where upstream dropped it", out, "response handler broke")

  T.section("delta 9: a 429 or 408 answering a refresh retries it")
  for _, code in ipairs({ 429, 408 }) do
    reset()
    grant, events = newGrant()
    respond = function()
      return nil, code, { error = "slow_down" }
    end
    grant:RefreshToken(nil, "rt")
    local retry = timers[grant.timerPrefix .. "RefreshToken"]
    T.truthy("HTTP " .. code .. " schedules a retry", retry)
    T.eq("in 30 seconds for " .. code, retry and retry.delay, 30 * ONE_SECOND)
    T.eq("and keeps the refresh token for " .. code, grant.REFRESH_TOKEN, "rt")
    T.eq("with no AccessTokenDenied for " .. code, lastEvent(events, "AccessTokenDenied"), nil)
  end

  reset()
  links = {}
  grant, events = newGrant({
    LINK_CHANGE_CALLBACK = function(link)
      table.insert(links, link)
    end,
  })
  respond = function()
    return nil, 200, { access_token = "at1", refresh_token = "rt1", expires_in = 3600 }
  end
  grant:GetUserToken("c")
  ShimPersistLand()
  local seen, linksSeen = #events, #links
  respond = function()
    return nil, 429, {}
  end
  grant:RefreshToken()
  T.eq("a 429 after a grant notifies nothing", #events, seen)
  T.eq("leaves the link alone", #links, linksSeen)
  T.eq("and keeps the access token", grant.ACCESS_TOKEN, "at1")
  again = OAuth:new({
    NAME = "Again",
    API_CLIENT_ID = grant.API_CLIENT_ID,
    API_SECRET = "secret",
    TOKEN_ENDPOINT_URI = "https://id.example.invalid/connect/token",
  })
  T.truthy("the stored refresh token survives", timers[again.timerPrefix .. "InitWithToken"])
  respond = function()
    return nil, 200, { access_token = "at2", expires_in = 3600 }
  end
  timers[grant.timerPrefix .. "RefreshToken"].callback()
  T.contains("the retry refreshes", requests[#requests].data, "refresh_token=rt1")
  T.eq("and the new access token is granted", lastEvent(events, "AccessTokenGranted").args[1], "at2")

  T.section("delta 9: a retry waits for the response's Retry-After")
  local NOW = 1793707200 -- Tue, 03 Nov 2026 12:00:00 GMT
  local realTime = os.time
  local function retryAfter(code, headers, now)
    reset()
    grant = newGrant()
    respond = function()
      return nil, code, {}, headers
    end
    os.time = function(t)
      return t and realTime(t) or now or NOW
    end
    grant:RefreshToken(nil, "rt")
    os.time = realTime
    local retry = timers[grant.timerPrefix .. "RefreshToken"]
    return retry and retry.delay / ONE_SECOND
  end
  T.eq("seconds", retryAfter(429, { ["Retry-After"] = "120" }), 120)
  T.eq("under a lower-case name", retryAfter(429, { ["retry-after"] = "120" }), 120)
  T.eq("an HTTP date", retryAfter(429, { ["Retry-After"] = "Tue, 03 Nov 2026 12:10:00 GMT" }), 600)
  T.eq(
    "an HTTP date in February of a leap year",
    retryAfter(408, { ["Retry-After"] = "Thu, 29 Feb 2024 00:15:00 GMT" }, 1709164800),
    900
  )
  T.eq("no sooner than 30 seconds", retryAfter(429, { ["Retry-After"] = "5" }), 30)
  T.eq(
    "an HTTP date already past waits 30 seconds",
    retryAfter(429, { ["Retry-After"] = "Sat, 01 Jan 2000 00:00:00 GMT" }),
    30
  )
  T.eq("no later than an hour", retryAfter(429, { ["Retry-After"] = "86400" }), 3600)
  T.eq("a value that is neither waits 30 seconds", retryAfter(429, { ["Retry-After"] = "soon" }), 30)
  T.eq("a 503 retry waits for it too", retryAfter(503, { ["Retry-After"] = "300" }), 300)

  T.section("delta 9: every other 4xx is still a denial")
  for _, code in ipairs({ 400, 401 }) do
    reset()
    grant, events = newGrant()
    respond = function()
      return nil, code, { error = "invalid_grant" }
    end
    grant:RefreshToken(nil, "rt")
    T.truthy("HTTP " .. code .. " is AccessTokenDenied", lastEvent(events, "AccessTokenDenied"))
    T.eq("and forgets the refresh token for " .. code, grant.REFRESH_TOKEN, nil)
    T.eq("with no retry for " .. code, timers[grant.timerPrefix .. "RefreshToken"], nil)
  end
  reset()
  grant, events = newGrant()
  respond = function()
    return nil, 429, {}, { ["Retry-After"] = "60" }
  end
  grant:GetUserToken("c")
  T.truthy("a 429 answering the code exchange is AccessTokenDenied", lastEvent(events, "AccessTokenDenied"))
  T.eq("with no retry", timers[grant.timerPrefix .. "RefreshToken"], nil)

  T.section("delta 10: a refresh answered after its token is gone changes nothing")
  local held
  local function refreshInFlight(code, body)
    reset()
    grant, events = newGrant()
    respond = function()
      return nil, code, body
    end
    local answerNow = urlDo
    urlDo = function(method, url, data, headers, callback, context)
      held = function()
        answerNow(method, url, data, headers, callback, context)
      end
    end
    grant:RefreshToken(nil, "rt-old")
    urlDo = answerNow
  end

  refreshInFlight(200, { access_token = "at-late", refresh_token = "rt-late", expires_in = 3600 })
  grant:DeleteRefreshToken()
  held()
  T.eq("signed out: no access token", grant.ACCESS_TOKEN, nil)
  T.eq("no refresh token", grant.REFRESH_TOKEN, nil)
  T.eq("no AccessTokenGranted", lastEvent(events, "AccessTokenGranted"), nil)
  T.eq("no refresh scheduled", timers[grant.timerPrefix .. "RefreshToken"], nil)

  refreshInFlight(400, { error = "invalid_grant" })
  respond = function()
    return nil, 200, { access_token = "at-new", refresh_token = "rt-new", expires_in = 3600 }
  end
  grant:GetUserToken("c")
  respond = function()
    return nil, 400, { error = "invalid_grant" }
  end
  held()
  T.eq("signed in again: the new refresh token stays", grant.REFRESH_TOKEN, "rt-new")
  T.eq("and the access token", grant.ACCESS_TOKEN, "at-new")
  T.eq("no AccessTokenDenied", lastEvent(events, "AccessTokenDenied"), nil)
end

-- make_short_link.lua's deltas against upstream MAKE_SHORT_LINK 8: a transport error,
-- a body that did not decode or an apiKey that is not a string hands the callback the
-- long link, and a callback that raises is reported rather than dropped. Also the
-- duration it passes to the link service.
do
  require("drivers-common-public.global.make_short_link")

  local LONG = "https://auth.example.invalid/authorize?client_id=x&state=y"

  --- Answer the next urlPost with (strError, responseCode, data) and record the request.
  local function answer(strError, responseCode, data)
    local sent = {}
    urlPost = function(url, body, headers, callback, context)
      sent.url, sent.body, sent.headers = url, body, headers
      callback(strError, responseCode, {}, data, context, url)
    end
    return sent
  end

  --- Shorten LONG and return what the callback received.
  local function shorten()
    local got = {}
    MakeShortLink(LONG, function(link, expiresAt)
      got.link, got.expiresAt, got.calls = link, expiresAt, (got.calls or 0) + 1
    end, "link-key")
    return got
  end

  T.section("a 200 with the service's body gives the short link")
  local sent = answer(nil, 200, { url = "https://link.ctrl4.co/abc", expiresAt = 1700000300 })
  local got = shorten()
  T.eq("the short link", got.link, "https://link.ctrl4.co/abc")
  T.eq("its expiry", got.expiresAt, 1700000300)
  T.eq("the long link is posted, with no duration", sent.body, { url = LONG })
  T.eq("with the API key as Authorization", sent.headers, { Authorization = "link-key" })

  T.section("a duration is posted with the link")
  sent = answer(nil, 200, { url = "s" })
  MakeShortLink(LONG, function() end, "link-key", 600)
  T.eq("in the body", sent.body, { url = LONG, duration = 600 })
  sent = answer(nil, 200, { url = "s" })
  MakeShortLink(LONG, function() end, "link-key", "600")
  T.eq("one that is not a number is left out", sent.body, { url = LONG })

  T.section("the service follows IN_PRODUCTION")
  IN_PRODUCTION = nil
  sent = answer(nil, 200, { url = "s" })
  shorten()
  T.eq("development without it", sent.url, "https://link.control4driversdev.com/new")
  IN_PRODUCTION = true
  sent = answer(nil, 200, { url = "s" })
  shorten()
  T.eq("production with it", sent.url, "https://link.ctrl4.co/new")
  IN_PRODUCTION = nil

  T.section("delta 1: a transport error gives the long link")
  answer("Couldn't resolve host name", nil, nil)
  got = shorten()
  T.eq("the callback runs once", got.calls, 1)
  T.eq("with the long link", got.link, LONG)

  T.section("delta 2: a body that is not the service's gives the long link")
  for label, data in pairs({
    ["a wrapped body"] = { "<html>502 Bad Gateway</html>" },
    ["a string"] = "<html>502</html>",
    ["no url field"] = { error = "nope" },
  }) do
    answer(nil, 200, data)
    T.eq(label, shorten().link, LONG)
  end
  answer(nil, 401, { error = "unauthorized" })
  T.eq("a 401 keeps the long link", shorten().link, LONG)

  T.section("delta 4: an apiKey that is not a string gives the long link")
  sent = answer(nil, 200, { url = "s" })
  sent.url = nil
  got = {}
  MakeShortLink(LONG, function(link)
    got.link, got.calls = link, (got.calls or 0) + 1
  end, nil)
  T.eq("nothing is posted", sent.url, nil)
  T.eq("the callback runs once", got.calls, 1)
  T.eq("with the long link", got.link, LONG)

  T.section("a link that is not a string is refused")
  sent = answer(nil, 200, { url = "s" })
  got = {}
  MakeShortLink(nil, function(link)
    got.link = link
  end, "link-key")
  T.eq("nothing is posted", sent.url, nil)
  T.eq("and no link is given", got.link, nil)

  T.section("delta 3: a callback that raises is reported, not dropped")
  answer(nil, 200, { url = "https://link.ctrl4.co/abc" })
  local ok, _, out = T.capture(function()
    MakeShortLink(LONG, function()
      error("callback broke")
    end, "link-key")
  end)
  T.check("MakeShortLink does not raise", ok)
  T.contains("the error is printed", out, "callback broke")
  T.contains("with a traceback", out, "stack traceback")
end

T.finish()
