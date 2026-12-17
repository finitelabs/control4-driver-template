<!-- Copyright 2026 Finite Labs, LLC. Licensed under the GNU AGPL-3.0. -->

<style>
@media print {
   .noprint {
      visibility: hidden;
      display: none;
   }
   * {
        -webkit-print-color-adjust: exact;
        print-color-adjust: exact;
    }
}
</style>

# <span style="color:#17BCF2">Example Lock</span>

<img alt="Example Lock" src="./images/header.png" width="240"/>

______________________________________________________________________

# <span style="color:#17BCF2">Overview</span>

This is the template's example lock driver. Continuous integration builds it
with the `lock` token, which proves the lock library bundles into a `.c4z`. It
drives a deadbolt held in memory, so it needs no device, and its `driver.lua` is
the shortest whole adapter over the library.

> [!NOTE]
> The example lock is never installed on a controller.

# <span style="color:#17BCF2">Index</span>

<div style="font-size: small">

- [System Requirements](#system-requirements)
- [Installer Setup](#installer-setup)
  - [Driver Properties](#driver-properties)
    <!-- #ifdef DRIVERCENTRAL -->
    - [Cloud Settings](#cloud-settings)
    <!-- #endif -->
    - [Driver Settings](#driver-settings)
    - [Lock Settings](#lock-settings)
- [Manage Lock](#manage-lock)
- [Programming](#programming)
- [Support](#support)
- [Changelog](#changelog)

</div>

# <span style="color:#17BCF2">System Requirements</span>

- Control4 OS 3.3+

# <span style="color:#17BCF2">Installer Setup</span>

## Driver Properties

<!-- #ifdef DRIVERCENTRAL -->

### Cloud Settings

#### Cloud Status (read-only)

Displays the DriverCentral cloud license status.

#### Automatic Updates \[ Off | **_On_** \]

Enables or disables automatic driver updates via DriverCentral. Changing it on
any Example driver changes it on all of them.

<!-- #endif -->

### Driver Settings

#### Driver Status (read-only)

Displays the current status of the driver.

#### Driver Version (read-only)

Displays the current version of the driver.

<!-- #ifdef DRIVERCENTRAL -->

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug \]

Sets the logging level. Default is `3 - Info`. While a Support Code has
Composer's Lua tab open, it also offers `5 - Trace` and `6 - Ultra`.

<!-- #else -->

#### Log Level \[ 0 - Fatal | 1 - Error | 2 - Warning | **_3 - Info_** | 4 - Debug | 5 - Trace | 6 - Ultra \]

Sets the logging level. Default is `3 - Info`.

<!-- #endif -->

#### Log Mode \[ **_Off_** | Print | Log | Print and Log \]

Sets the logging mode. Default is `Off`. It goes back to `Off` after 3 hours.

<!-- #ifdef DRIVERCENTRAL -->

#### Support Code

Leave it blank unless Finite Labs support gives you a code: for an hour, it
opens Composer's Lua tab to this driver and adds `5 - Trace` and `6 - Ultra` to
Log Level.

<!-- #endif -->

### Lock Settings

#### Lock State (read-only)

Where the lock is: Locked, Unlocked, Jammed, Unknown, or the movement under way.

#### Battery (read-only)

The lock's battery, in percent.

#### Low Battery (read-only)

Whether the lock reports its battery low.

#### Last Update (read-only)

When the lock last reported, in the controller's local time.

#### Command Outcome (read-only)

Where the last lock or unlock from Control4 got to: pending, confirmed, failed
(and why) or expired.

#### Lock Code

Optional. The code the lock needs to lock or unlock. It is sent with each
command and never logged or shown.

#### User Codes (read-only)

Whether this lock's users can be seen and changed from Control4, and how many
there are.

#### Last Command Result (read-only)

What the last user change from Manage Lock did, or why it was refused.

# <span style="color:#17BCF2">Manage Lock</span>

A long press on the lock opens Manage Lock. Users lists the keypad's users with
their codes, and adds, edits and deletes them; each change shows only once the
lock has it. History lists the last week's changes, each named by the code used
for it, and any refused user change of the last day with its reason.

# <span style="color:#17BCF2">Programming</span>

Events: Online, Offline, Low battery (at most once a day), Command confirmed,
Command failed and Code used. The Lock proxy fires its own for each change:
Locked and Unlocked, Locked Manually or Locked Proxy (and Unlocked Manually or
Unlocked Proxy) as the change was made at the door or by Control4, and Fault
when the lock jams.

Conditionals: is online, is locked, is unlocked, is jammed and has low battery.

Variables: `ONLINE`, `LOCK_STATE`, `JAMMED`, `BATTERY_PERCENT`, `LOW_BATTERY`,
`COMMAND_OUTCOME`, `LAST_CODE_USER` and `LAST_CODE_ACTION`.

# <span style="color:#17BCF2">Support</span>

<!-- #ifdef DRIVERCENTRAL -->

If you have any questions or issues integrating this driver with Control4, you
can contact us at [%%SUPPORT_EMAIL%%](mailto:__SUPPORT_EMAIL__) or call/text us
at [%%SUPPORT_PHONE%%](tel:__SUPPORT_PHONE__).

<!-- #else -->

If you have any questions or issues integrating this driver with Control4, you
can file an issue on GitHub:

https://github.com/finitelabs/control4-driver-template/issues/new

<!-- #endif -->

<!-- #embed-changelog -->
