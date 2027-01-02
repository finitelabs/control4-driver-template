--- The lock library's contract: what a lock driver gives the library and what it gets back.
---
--- A driver writes an adapter for its transport (LockAdapter), gives what only it knows (LockProfile) and hands
--- the lock every device state (LockReport). The library owns everything the Lock proxy is told, the lock's
--- programming, its standard properties and variables, and, with the users or history hooks, the Manage Lock
--- screen.
---
--- Everything above "The library's own shapes" is the contract. A change of meaning there bumps Types.API, and
--- every lock driver's adapter follows it; an added optional fact keeps it. tests/lock/test_contract.lua holds a
--- hash of that text, so no edit to it goes unnoticed. The shapes below that line are the library's own.
---
--- Every fact states its default, so no field's absence selects a behavior.

local Types = {}

--- The contract's version. A profile names it, and Lock.new raises on any other.
--- @type integer
Types.API = 1

-----------------------------------------------------------------------------------------------------
-- Values
-----------------------------------------------------------------------------------------------------

--- Where the lock is. "jammed" shows on the proxy as fault. "unknown" takes no commands.
--- @alias LockStatus "locked"|"unlocked"|"jammed"|"unknown"

--- A movement the device reports. While it lasts, the proxy keeps the lock's last settled status.
--- @alias LockMoving "locking"|"unlocking"

--- What the adapter is asked to do.
--- @alias LockOp "lock"|"unlock"

--- What the adapter says of a command: taken by the device, refused, or refused for its code.
--- @alias LockAnswer "accepted"|"refused"|"invalid_code"

--- What a code use did: the operation a keypad or credential reports, "unknown" when it does not say.
--- @alias LockCodeOperation "lock"|"unlock"|"unknown"

-----------------------------------------------------------------------------------------------------
-- The profile: what only the driver knows, static
-----------------------------------------------------------------------------------------------------

--- The limits of a user's name and PIN. Default: names of 1 to 64 characters, PINs of 4 to 8 digits.
--- @class LockUserLimits
--- @field pin { min: integer, max: integer }|nil
--- @field nameMax integer|nil

--- What the driver gives Lock.new.
--- @class LockProfile
--- @field api integer Must equal Types.API.
--- @field backend string The name the lock's own changes go by when nothing names who made one, as "Schlage" or
---   "Home Assistant". Required.
--- @field proxy integer|nil The Lock proxy binding. Default 5001.
--- @field windowMs integer|nil How long after Control4 asks a change still counts as Control4's, and a command is
---   waited for. Default 30000.
--- @field relay integer|nil A RELAY binding that follows the lock: closed while locked. nil: none.
--- @field commandCode boolean|nil Default false. true: a password Lock Code property's code goes with each command.
--- @field unexplainedManual boolean|nil Default true: a change neither Control4 asked for nor anything names goes as
---   MANUAL true, so the proxy fires Locked/Unlocked Manually, and Control4's own fire Locked/Unlocked Proxy. false,
---   for a driver that cannot tell its commands from other changes: MANUAL false, so it fires Locked/Unlocked Proxy.
--- @field users LockUserLimits|nil The limits Manage Lock holds names and PINs to. Read only with adapter.users.

-----------------------------------------------------------------------------------------------------
-- The adapter: the transport
-----------------------------------------------------------------------------------------------------

--- One command to the device.
--- @class LockCommand
--- @field id integer The library's; the adapter's answer names it.
--- @field op LockOp
--- @field code string|nil The Lock Code, with profile.commandCode only and only when one is set. Never logged.

--- A user as the backend holds them.
--- @class LockUser
--- @field key string|integer The backend's own id for the user. An integer key is the user's ID in Control4.
--- @field revision any|nil Changes when the backend's record changes. A user listed with one revision and changed
---   under another is refused as stale. nil: one whose name or active state changed since it was listed is, and
---   a PIN changed elsewhere stays unless the edit sets another.
--- @field name string
--- @field pin string|nil Digits. Given only to a read asked withPins.
--- @field active boolean

--- What a users read found.
--- @class LockUsers
--- @field available boolean The backend holds users for this lock.
--- @field writable boolean|nil Default false. Users can be added, edited and deleted.
--- @field users LockUser[]
--- @field note string|nil What else User Codes should say, as who manages the users. Shown after the count.

--- A user change. `desired` is the whole user the app asked for; `diff` only what differs from the user as just
--- read: a PIN equal to the one the user has, or to the one Users showed, is not in it. An add has no key; a delete
--- has neither desired nor diff.
--- @class LockUserChange
--- @field action "add"|"edit"|"delete"
--- @field key string|integer|nil
--- @field revision any|nil The revision the user was listed under.
--- @field desired { name: string, pin: string|nil, active: boolean }|nil
--- @field diff { name: string|nil, pin: string|nil, active: boolean|nil }|nil

--- The backend's answer to a change: the resulting user (final), done (the library reads the users again to
--- confirm), or refused with a reason the installer reads.
--- @class LockChangeAnswer
--- @field user LockUser|nil
--- @field done boolean|nil
--- @field refused string|nil
--- @field unsure boolean|nil With refused: the backend may have made it, so it reads "not confirmed", not "failed".
--- @field forbidden boolean|nil The backend will not let this lock's users be changed at all.

--- One History entry.
--- @class LockHistoryEntry
--- @field at number Seconds since the epoch.
--- @field message string What happened, as History shows it: "Unlocked", "Forced entry detected".
--- @field source string|nil Who or what did it. nil: the code use that matches, else the backend's name.
--- @field status LockStatus|nil The status it left the lock in, when it moved the lock; a code use can then name it.

--- The users hooks. Both are required for Users.
--- @class LockUsersHooks
--- @field read fun(withPins: boolean, done: fun(found: LockUsers|nil, reason: string|nil))
--- @field change fun(change: LockUserChange, done: fun(answer: LockChangeAnswer))

--- The driver's adapter: a plain table with send and refresh. Lock.new raises if one is missing.
---
--- An adapter holds transport state only. It keeps no status, battery or user the library keeps.
--- @class LockAdapter
--- @field send fun(self: LockAdapter, cmd: LockCommand) Put one command on the wire, and answer it with
---   lock:answered(cmd.id, answer), here or later. Must not raise. Called only while online.
--- @field refresh fun(self: LockAdapter) Ask for the whole state, which comes back through lock:report. Called by
---   start and reset.
--- @field users LockUsersHooks|nil The backend's users. nil: Users is not offered.
--- @field history fun(since: number, done: fun(entries: LockHistoryEntry[]|nil, reason: string|nil))|nil The
---   backend's history since `since`, seconds since the epoch, any order. nil: History is empty.
--- @field lowBattery fun(self: LockAdapter, percent: number|nil)|nil Called with the Low battery event, at most once
---   a controller-local day: a driver's push service. nil: the event alone.

-----------------------------------------------------------------------------------------------------
-- The device's state
-----------------------------------------------------------------------------------------------------

--- One device state. Every field but status is optional and means "not reported".
--- @class LockReport
--- @field status LockStatus
--- @field moving LockMoving|nil
--- @field battery number|nil Percent, 0 to 100.
--- @field lowBattery boolean|nil The device's own low-battery flag. Default: the battery's band is critical.
--- @field by string|nil Who changed the lock, as the backend says it.

-----------------------------------------------------------------------------------------------------
-- The driver's calls
-----------------------------------------------------------------------------------------------------
--
-- Lock.new(adapter, profile): Lock
--   Once, at the driver chunk's top level. Raises on a profile.api other than Types.API, a profile that fails its
--   checks, or an adapter without send and refresh. It owns the proxy binding, the relay and, with
--   commandCode, the Lock Code property.
--
-- values:restoreValues()
--   From OnDriverInit: the library writes the lock's variables, and only ones restored there keep their ids and
--   the programming on them across a Director restart.
--
-- lock:start()
--   From OnDriverLateInit. Restores the lock's events, tells the proxy the lock is offline, and asks refresh()
--   once. Reports given before it are taken then, in order.
--
-- lock:report(report)
--   Every device state. The first one after start or a loss puts the lock online. A report made inside send or
--   refresh waits until the library is free.
--
-- lock:answered(id, answer, reason)
--   The device's answer to command id. "accepted" waits for the lock to get there; "refused" and "invalid_code"
--   fail it. `reason` is the installer's.
--
-- lock:used(user, operation)
--   A code use: `user` used their code at the lock. Names the change it made, and fires Code used. A use may come
--   up to HOLD_MS (1 s) after the change: a change nothing names reaches the proxy only then, so History names it once.
--
-- lock:rebound()
--   The adapter now speaks for another lock, as when the installer chooses a different one. Nothing kept of the
--   last lock stays: its status, battery reading, code uses, users and History. The proxy keeps showing the last
--   battery band until the new lock reports a battery. Call it as soon as the adapter's hooks reach the new lock,
--   before its first report: until then, Users open on the last lock's users can change the new lock's.
--
-- lock:usersChanged()
--   The backend's users changed outside Control4. Users is read again.
--
-- lock:lost()
--   The connection is gone. The proxy is told the lock is offline and unknown; commands are refused until the
--   next report. Idempotent.
--
-- lock:reset()
--   Reset Driver: the commands end, the lock is offline until the next report, and refresh() is asked once.
--
-- lock:stop()
--   From OnDriverDestroyed, before the transport is torn down: nothing more is told or fired, so a driver update
--   leaves the proxy showing the lock's status rather than a loss.

-----------------------------------------------------------------------------------------------------
-- The library's own shapes
-----------------------------------------------------------------------------------------------------

--- Where a command is: made, sent, the lock got there, it did not, or the window ended first.
--- @alias LockOutcome "queued"|"pending"|"confirmed"|"failed"|"expired"

--- A command the library made.
--- @class LockRequest
--- @field id integer
--- @field op LockOp
--- @field status LockStatus The status it asks for.
--- @field at integer C4:GetTime() ms when it was made.
--- @field outcome LockOutcome
--- @field waits boolean A change to its status is waited for: the lock was not there, or another request moves it.

--- The settled status of each LockStatus on the proxy.
--- @type table<LockStatus, string>
Types.PROXY_STATUS = { locked = "locked", unlocked = "unlocked", jammed = "fault", unknown = "unknown" }

--- How each status and movement reads in properties, History and LAST_ACTION_DESCRIPTION.
--- @type table<string, string>
Types.LABEL = {
  locked = "Locked",
  unlocked = "Unlocked",
  jammed = "Jammed",
  unknown = "Unknown",
  locking = "Locking…",
  unlocking = "Unlocking…",
}

return Types
