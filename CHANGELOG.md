# Changelog

## 1.3.1 (build 11) — 2026-12-19

Accuracy of the outage record, from reading the app's own log of
2026-09-25 to 10-02.

- A lost route only counts as losing the internet after 5 seconds, so
  switching networks no longer logs an outage. The outage still starts
  when the route was lost. Ethernet drops are reported at once, as before.
- After a wake, nothing is judged for 30 seconds (was 10, and a route
  change during that time bypassed it).
- Going to sleep is recorded and ends any open outage, so hours asleep
  aren't counted as downtime in the grade, History or the receipt. Rows
  recorded by earlier versions are not changed.
- "ISP outage suspected" needs a working route. WiFi without one now
  reads "WiFi connected, no network access".
- An outage that already ended no longer labels a later drop "Internet
  went out first".
- The text report names SignalDrop instead of Dropout.
- Privacy manifest added.
- `SignalDrop -outageSelfTest` (Debug) covers these through the real timers.

## 1.3.0 (build 10) — 2026-09-29

Ethernet support, requested by a customer comparing an Ethernet-only Mac
mini with a MacBook Pro on WiFi.

- An outage on a Mac whose internet runs over Ethernet is now recorded as
  an outage on the "Ethernet" network: an alert when it goes down (link
  lost, or connected but the internet isn't responding), an alert with the
  downtime when it's back, and a row in History, the grade, today's stats,
  the ISP report and the receipt. Previously it was only logged, and only
  while WiFi was off.
- Unplugging a laptop from Ethernet onto working WiFi is not an outage.
- With WiFi also connected, an ISP outage over Ethernet raises one alert,
  not a WiFi one as well.
- Outages are paired per connection everywhere they're counted, so a WiFi
  reconnect can't close an Ethernet outage or the reverse.
- The menu reads "Online via Ethernet" (or the tether's name, such as
  "iPhone USB") instead of "WiFi Off — Online via Ethernet or Tether".
- `SignalDrop -ethernetSelfTest` (Debug) covers the outage decisions and
  the pairing.

## 1.1.0 (build 7) — 2026-05-18

App Review compliance fix for Guideline 5.1.1(iv) — Privacy. The
pre-permission explainer screens (Location, Notifications) previously
used a directional "Allow"/"Enable" inner button and offered an exit
via a "Skip" footer button. Apple's guidance requires that pre-prompt
screens use neutral button labels ("Continue", "Next") and that the
user always proceed to the OS permission prompt after seeing the
explainer.

- Renamed step titles "Allow location access" → "Location access" and
  "Allow notifications" → "Notifications".
- Removed the inner "Allow"/"Enable" call-to-action; the only path
  forward is now the footer "Continue" button.
- Removed the "Skip" footer label; on permission steps the footer
  button is always "Continue" and tapping it directly triggers the
  CoreLocation / UNUserNotificationCenter authorization request.
- The post-onboarding "done" step still surfaces an honest summary
  when the user declined either permission in the OS prompt.

No functional WiFi-monitoring changes. Build 6 (previous submission)
is superseded.

## 1.0.2 — 2026-05-11

Fixes a stale-status bug where the menu header could keep showing
"Connected to <SSID>" hours after the connection actually changed,
plus a complete first-launch onboarding redesign.

### WiFi monitoring

- Restart CoreWLAN event monitoring on system wake. `CWWiFiClient`
  delegate callbacks can go silent across sleep/wake and never recover
  on their own; SignalDrop now re-registers all monitored events from
  `NSWorkspace.didWakeNotification`.
- Self-heal the status header from the 30 s periodic refresh by
  re-reading `currentState()` every tick instead of relying purely on
  delegate events.
- Require both `powerOn()` and a non-nil `ssid()` before reporting
  "connected" — guards against stale SSID strings while the radio is
  logically off.
- Detect non-WiFi internet paths via `NWPathMonitor` and render
  "WiFi Off — Online via Tether" / "Online via Ethernet" instead of
  silently showing a stale SSID when the active path bypasses WiFi.

### First-launch experience

- Replaced the legacy `NSAlert` welcome with a proper SwiftUI
  onboarding window (welcome → location → notifications → done) so
  the two permission prompts no longer race each other at startup.
- Onboarding includes a "Skip" path and explicit "Open System
  Settings" affordances for re-granting denied permissions.

### Build + distribution

- Universal binary (arm64 + x86_64) for Release builds — Intel Mac
  users can now run SignalDrop.
- About dialog reads version + build from `Info.plist` dynamically.
- `build-app.sh` and `package-dmg.sh` now read the version from
  `project.yml` (single source of truth) and hard-fail on missing
  notarization credentials. Both scripts run a `spctl --assess` check
  before declaring success.
- `uninstall.sh` now correctly removes the `signaldrop` binary and
  the `/Applications/SignalDrop.app` bundle (previous version
  referenced a stale `dropout` binary name).

## 1.0.0 — 2026-03-26

Initial release.

- Event-driven WiFi monitoring via CoreWLAN (zero polling)
- Instant disconnect/reconnect notifications with downtime duration
- Signal degradation warnings (-75 dBm threshold with hysteresis)
- SSID change detection
- Dead network auto-disconnect (leaves without forgetting the network)
- "Connected but no internet" detection via NWPathMonitor
- Manual disconnect from menu bar (Cmd+D)
- Notification throttling to prevent spam during WiFi flapping
- Event hooks — run custom scripts on any WiFi event
- SQLite event log with CSV export
- Menu bar status icon with daily stats
- Location Services support for SSID access on macOS 14+
- Developer ID signed and notarized by Apple
- Launch at login via SMAppService
