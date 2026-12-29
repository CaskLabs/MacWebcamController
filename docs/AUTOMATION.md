# macOS Integration & Automation Guide

MacWebcamController provides native macOS automation across **Apple Shortcuts**, **Global Keyboard Shortcuts**, **Menu Bar Quick Actions**, a **Custom URL Scheme**, the **`mwc` Command-Line Tool**, **Stream Deck**, **Raycast**, and an optional **macOS Presets Widget**.

All automation surfaces share the same local automation engine — zero network ports, zero cloud accounts, and full synchronization with the running app.

---

## App rules, schedules and Camera Watchdog

Select a camera and save at least one preset. Press **⇧⌘A** to open Automation & Integrations.
These settings are per camera and stay on this Mac when presets are exported or synced.

- **Add App Rule…** pairs an installed application with a preset by bundle identifier. Bringing that app to the foreground triggers the rule, even when it is not using video. The app does not inspect calls or camera usage.
- **Add Schedule…** pairs a preset with a local start time and one or more weekdays. Add another start time for a different preset later in the day. A weekday and start time can belong to only one rule.
- The frontmost app takes priority. When it stops matching, the most recent enabled schedule for today resumes. If nothing matches, the current settings remain in place. The default preset is used on camera selection when no rule matches.
- Rules run when the camera loads, on app activation, after wake and at roughly 15-second intervals while the controller runs. Manual edits persist until a different rule takes effect. Disabled rules and missing or incompatible presets are skipped.
- **Camera Watchdog** is off by default. Enable it independently of rules to check the selected camera every 15 seconds and after wake, or use **Check Now**. It compares live USB values with the controller's current settings and verifies corrections by reading them back. It respects automatic exposure, focus and white balance. Disable it if you want another app to control the camera.

## 1. Apple Shortcuts (App Intents)

MacWebcamController exposes native actions in the macOS **Shortcuts** app and **Spotlight**:

| Action | Description |
|---|---|
| **List Connected Cameras** | Returns detected cameras (`CameraAppEntity`) |
| **Select Camera** | Switches the active camera |
| **Apply Camera Preset** | Applies a saved preset (with searchable preset picker) |
| **Apply Camera Preset by Name** | Applies a preset by dynamic text name |
| **Cycle Camera Preset** | Cycles next/previous preset (optionally favorites only) |
| **Get Camera Control Value** | Reads the current integer value of any UVC control |
| **Set Camera Control** | Sets a control to an absolute value (optionally disabling auto mode) |
| **Adjust Camera Control** | Increments or decrements a control by a relative delta |
| **Set Camera Auto Mode** | Turns Auto Exposure, Auto White Balance, or Auto Focus on, off, or toggles it |
| **Auto Adjust & Lock Camera** | Enables auto modes briefly to settle, reads hardware values, and locks them manually |
| **Reset Camera Controls** | Resets supported manual controls to device defaults |
| **Undo Last Camera Change** | Restores the previous settings snapshot |
| **Redo Last Camera Change** | Reapplies the last undone camera change |
| **Open MacWebcamController Window** | Opens Controls, Settings, Diagnostics, or Automation |

---

## 2. Global Keyboard Shortcuts

- **Per-Camera Presets**: Assign `⌃⌥⌘1–9` inside any preset's editor.
- **Global Action Shortcuts**: Open **Settings → Automation & Integrations** (`⇧⌘A`) to record custom system-wide shortcuts for:
  - Toggle Menu Bar Popover
  - Next / Previous Favorite Preset
  - Auto Adjust & Lock
  - Toggle Auto Exposure / Auto White Balance / Auto Focus
  - Reset All Controls / Undo Last Change / Redo Last Change
  - Open Full Controls / Open Camera Diagnostics

---

## 3. Menu Bar Quick Actions

- **Left-click** the menu bar icon for quick sliders, favorite presets, **Auto Adjust & Lock**, Undo, Redo, and Reset.
- **Right-click** the menu bar icon for instant Quick Actions without opening the popover:
  - Switch Camera submenu
  - Favorite presets & All Presets submenu + Next Favorite Preset
  - Auto Adjust & Lock
  - Auto Exposure / Auto White Balance / Auto Focus checkmarks
  - Undo Last Change, Redo Last Change & Reset All Controls
  - Open Full Controls (`⌘O`), Automation & Integrations (`⇧⌘A`), Camera Diagnostics (`⇧⌘D`), Settings (`⌘,`)

---

## 4. Custom URL Scheme (`macwebcamcontroller://`)

URL scheme automation is enabled by default and can be toggled in **Settings → Automation & Integrations**. Actions execute silently in the background without stealing focus from your active app (except `open/...` routes).

| Route | Example |
|---|---|
| Apply preset | `macwebcamcontroller://preset/apply?name=Meeting` |
| Apply preset by UUID | `macwebcamcontroller://preset/apply?id=<UUID>&camera=Logitech%20Brio` |
| Cycle presets | `macwebcamcontroller://preset/cycle?favorites=true` |
| Cycle previous | `macwebcamcontroller://preset/cycle?favorites=true&direction=previous` |
| Save current as preset | `macwebcamcontroller://preset/save?name=Desk` |
| Set control (absolute) | `macwebcamcontroller://control/set?control=brightness&value=75` |
| Set control (signed negative) | `macwebcamcontroller://control/set?control=brightness&value==-10` or `&value=-10&absolute=true` |
| Set control (relative delta) | `macwebcamcontroller://control/set?control=brightness&delta=10` or `&value=+10` |
| Set control (percentage) | `macwebcamcontroller://control/set?control=exposure&value=40%25&disableAuto=true` |
| Reset one control | `macwebcamcontroller://control/reset?control=brightness` |
| Reset all controls | `macwebcamcontroller://reset` |
| Toggle / set auto mode | `macwebcamcontroller://auto?mode=exposure&state=toggle` (`on`/`off`/`toggle`) |
| Auto Adjust & Lock | `macwebcamcontroller://auto-lock` (optional `&mode=exposure,focus&settleMs=1200`) |
| Select camera | `macwebcamcontroller://camera/select?name=Logitech%20Brio` |
| Undo last change | `macwebcamcontroller://undo` |
| Redo last change | `macwebcamcontroller://redo` |
| Open window / popover | `macwebcamcontroller://open/controls` (`settings`, `diagnostics`, `automation`, `popover`) |

Tip: From any preset's `…` menu in the main window, choose **Copy Automation URL** or **Copy CLI Command**.

---

## 5. Command-Line Tool (`mwc`)

The native `mwc` CLI is bundled inside `MacWebcamController.app/Contents/MacOS/mwc`.

### Install
Open **Settings → Automation & Integrations** (`⇧⌘A`) to link `mwc` to `~/.local/bin/mwc` or `/usr/local/bin/mwc`, or run:

```bash
sudo ln -sf /Applications/MacWebcamController.app/Contents/MacOS/mwc /usr/local/bin/mwc
```

### How It Works
- When **MacWebcamController.app** is running, `mwc` talks to it over a user-private local Unix domain socket (`AF_UNIX`, permissions `0600`) so the GUI, active preset badge, undo history, and widget stay instantly in sync.
- When the app is not running (or when `--direct` is passed), `mwc` automatically falls back to direct USB UVC communication using the app's shared preferences domain (`com.macwebcamcontroller.app`).

`mwc undo` and `mwc redo` require the running app. They share the current camera selection's 30-step history with the UI, Apple Shortcuts and the URL scheme. Selecting another camera clears the history. Use `--json` to check for `nothing_to_undo`, `nothing_to_redo` or `app_not_running`.

In direct mode, `preset cycle` remembers the last successfully applied or saved preset separately for each camera across CLI invocations. It wraps in either direction and skips presets with no applicable settings. If the last preset is missing or outside the current filter, cycling starts with the first match, or the last match with `--previous`. The running app uses its own active preset.

Hardware failures return exit status 1. Use `--json` to inspect `errorCode` and `message`. When only some changes succeed, those changes remain on the camera. A failed direct preset application leaves the cycle position unchanged. Auto Adjust & Lock reports partial failures with `auto_lock_failed` and includes confirmed values and errors in `payload.autoLock` when available.

### Framing controls

Run `mwc controls list` to see which of `zoom`, `pan` and `tilt` are available and their
native ranges. On a compatible camera, `mwc set zoom 50%` selects the midpoint of
the zoom range. `mwc set pan 0` changes the horizontal position while preserving tilt.

### Examples
```bash
mwc cameras list
mwc cameras select "Logitech Brio"
mwc controls list
mwc controls list --json
mwc get brightness
mwc set brightness 75
mwc set brightness +10
mwc set brightness =-15
mwc set exposure 40% --disable-auto
mwc auto exposure toggle
mwc auto-lock
mwc auto-lock --mode exposure,white-balance --settle-ms 1500
mwc preset list
mwc preset apply "Meeting"
mwc preset save "Studio"
mwc preset cycle --favorites
mwc preset cycle --direct --favorites --previous
mwc reset
mwc reset brightness
mwc undo
mwc redo
mwc open diagnostics
mwc status --json
```

---

## 6. Stream Deck & Raycast

- **Raycast**: See [Integrations/Raycast/README.md](../Integrations/Raycast/README.md) or click **Export Raycast Script Pack…** in **Settings → Automation & Integrations**.
- **Stream Deck**: See [Integrations/StreamDeck/README.md](../Integrations/StreamDeck/README.md) or click **Export Stream Deck Helper Pack…** in **Settings → Automation & Integrations**.

---

## 7. Optional macOS Presets Widget

MacWebcamController bundles a WidgetKit extension (`MacWebcamWidget.appex`) providing Small, Medium, and Large **Camera Presets** widgets for the macOS Desktop and Notification Center:
- Shows your selected camera and presets (configurable to **Favorites Only** via **Edit Widget**).
- Clicking any preset applies it in the background via `macwebcamcontroller://`.
- Medium and Large widgets include quick buttons for **Auto-Lock**, **Cycle**, and **Reset**.

> [!NOTE]
> macOS requires a signed build (e.g. signed with your Apple ID / Development Team in Xcode) for Notification Center to load WidgetKit extensions.
