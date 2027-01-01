# MacWebcamController

A lightweight macOS menu bar app for controlling the image settings exposed by UVC-compatible USB cameras. Adjust brightness, contrast, saturation, white balance, exposure, focus, and other supported controls from the menu bar or a standalone window with a live preview.

<p align="center">
  <img src="docs/images/macwebcamcontroller-ugreen-transparent.png" alt="MacWebcamController window showing a live camera preview, image controls, and presets" width="500">
</p>

> **Inspired by [CameraController](https://github.com/itaybre/CameraController)**,
> which is no longer actively maintained. MacWebcamController is a
> modern, open-source rewrite built with SwiftUI and native IOKit.

> [!NOTE]
> MacWebcamController is still a work in progress. Some features may not work as expected, and bugs are possible. Bug reports and feedback are welcome.
---

## Features

- 📷 **Supports UVC-compliant USB cameras** and automatically shows the controls each device reports
- 🎯 **Zoom, pan and tilt** in the Framing section on compatible UVC cameras
- 🗓️ **App rules and weekly schedules** for automatically applying camera presets
- 🛡️ **Optional Camera Watchdog** to restore settings changed by other apps
- 🖥️ **Menu bar mode** and 🪟 **Standalone window mode**
- 🎥 **Live camera preview** in the full window and, optionally, directly in the menu bar popover
- 🤖 **Auto exposure, auto white balance & auto focus toggles**
- 💾 **Full and partial camera presets**, menu bar favorites, global shortcuts, multi-step undo/redo and optional file sync
- ⚡ **macOS Integration & Automation** — native Apple Shortcuts (App Intents), customizable global keyboard shortcuts, rich menu bar quick actions, `macwebcamcontroller://` URL scheme, bundled `mwc` CLI with local IPC + direct USB fallback, Stream Deck & Raycast integration packs, Auto Adjust & Lock, and an optional macOS Presets Widget
- 🩺 **Camera Diagnostics & Compatibility Center** — inspect manufacturer/model, USB VID/PID, UVC capabilities, ranges, live hardware values, video formats, USB status, permissions, and failed requests, and export sanitized reports for GitHub Issues
- 🔄 **Per-camera settings persistence**, including automatic restore after reconnecting or changing USB ports
- 🔃 **Reset all controls to device defaults** — one-click button in the menu bar and full window
- 🚀 **Launch at Login**
- 🍎 **Native macOS app** — built with SwiftUI + AppKit, no external dependencies
  
---

## Requirements

- **macOS 26 (Tahoe)** or later on Apple Silicon
- An external USB UVC-compliant camera for hardware controls
  _(built-in, Continuity, and virtual cameras may appear for preview, but normally do not expose controls through the direct USB UVC layer)_
- Xcode 26 or later (to build from source)

---

## Installation

### Prebuilt release
Download the latest version from the [GitHub Releases page](https://github.com/CaskLabs/MacWebcamController/releases), move MacWebcamController.app to your Applications folder, and open it.

>[!NOTE]
> Releases use ad-hoc signatures without an Apple Developer ID or notarization.
> macOS may block the first launch. If you trust the download, follow
> [Apple’s Open Anyway instructions](https://support.apple.com/en-us/102445).

### Homebrew
```bash
brew install --cask CaskLabs/tap/macwebcamcontroller
```

The same signing limitation applies to the current Homebrew cask artifact.


### Build from Source
1. Clone the repository.
2. Open `MacWebcamController.xcodeproj` in Xcode 26 or later.
3. Select your Mac and build and run with ⌘R.
   
No additional configuration is needed — the app has the sandbox disabled to allow direct IOKit USB access.

---

## Usage

- **Menu bar icon (left-click)** — opens the compact popover with a camera picker, favorite presets, Auto Adjust & Lock, undo, redo, reset and customizable quick controls. The default sliders are brightness, contrast, white balance, exposure and focus.
- **Menu bar icon (right-click)** — opens the Quick Actions menu with camera switching, favorite & full preset lists, Auto Adjust & Lock, auto-mode toggles, undo, redo, reset, "Open Full Controls", "Automation & Integrations…", "Camera Diagnostics…", "Settings…", and "Quit"
- **Menu bar controls** — in **Settings → Menu Bar Controls**, add or remove controls, drag the handles or use the arrows to reorder them. The layout is saved locally and shared across cameras. The popover only shows supported controls. Choose **Restore Defaults** to return to the original five.
- **Numeric entry** — click the number above a slider in either view and type an integer. Press Return or move focus to apply it, or press Escape to cancel. Values snap to the nearest supported step within the camera's range. Invalid input restores the previous value.
- **Auto toggles** — Auto Exposure appears above the exposure controls in the full window and alongside the first visible exposure, gain or backlight control in the popover. Auto White Balance and Auto Focus appear with their respective controls.
- **Reset button** — the ↺ button in the menu bar and "Reset All" in the full window reset supported manual controls to their device defaults. Controls currently managed by an enabled auto mode are skipped, and the auto modes themselves are not changed.
- **Full controls** — click "Open Full Controls" (or right-click the icon) to open the main window with all UVC controls organised in collapsible sections
- **Menu bar preview** — enable "Show Camera Preview in Menu Bar" in Settings to add a 16:9 live preview to the compact popover
- **Settings** — click the gear icon in the popover footer, the main window, or the menu bar icon's right-click menu to open the settings page (appearance, menu bar preview, launch at login)
- **Text size** — use the minus, plus and reset buttons in **Settings → Appearance** or press `⌘−`, `⌘+` and `⌘0`. The app remembers the size (11–20 pt, default 13 pt) across all windows and the menu bar popover.
- **Camera Diagnostics & Compatibility** — open **Settings → Open Diagnostics…** (or press `⇧⌘D` while the app is active) to inspect live UVC probe results, hardware min/max/default/step values, video formats, permissions, and failed control requests. Use **Export Diagnostic Report** to save a sanitized Markdown report (excluding serial numbers and camera images) for GitHub Issues or [docs/COMPATIBILITY.md](docs/COMPATIBILITY.md).
- **Automation & Integrations** — open **Settings → Open Automation & Integrations…** (or press `⇧⌘A` while the app is active) to configure global keyboard shortcuts, install the bundled `mwc` CLI, enable/inspect the `macwebcamcontroller://` URL scheme, export Raycast Script Commands or an Elgato Stream Deck Helper Pack, and manage the macOS Presets Widget. See [docs/AUTOMATION.md](docs/AUTOMATION.md) for the full reference.

### Automatic camera settings

Save a preset, then open **Settings → Open Automation & Integrations…** (`⇧⌘A`).
Use **Add App Rule…** to associate an installed app with a preset, or **Add Schedule…**
to choose weekdays and a local start time. A matching foreground app takes priority
over today's most recent scheduled preset. Enable **Camera Watchdog** to restore
camera settings if another app changes them. These options are local to the selected
camera and work while MacWebcamController is running. See [rule behavior](docs/AUTOMATION.md#app-rules-schedules-and-camera-watchdog).

### Presets

Click **+** in the main window to capture settings. Turn off **All supported controls** to choose individual groups. For example, save a focus preset and a white balance preset, then apply both. Exposure, gain and backlight compensation share one group. Each group includes its supported auto mode.

- Click a preset name to apply it or choose it from the menu bar. Star favorites for one-click access. A checkmark identifies the last preset applied or captured. **Modified** means its included settings differ from the current app values.
- Drag the handle to reorder presets. The row menu also offers Move Up, Move Down, Edit, Duplicate, Update from Camera and Delete. Editing the name, icon or color preserves the saved values. Changing the capture groups or choosing **Update from Camera** captures fresh values.
- Choose one default per camera with **Apply when camera is selected**. Assign **⌃⌥⌘1–9** for global access while the app runs with that camera selected. A warning triangle indicates an unavailable shortcut.
- Use the undo and redo arrows or press `⌘Z` and `⇧⌘Z` in the camera controls or popover. While editing text, these keys apply to the text field. The app keeps up to 30 camera changes in memory and groups rapid changes to the same slider. A new adjustment clears redo history. Changing cameras clears both stacks.

### Sharing presets

Use the Presets header menu to import or export a JSON library. Import merges presets, skips identical entries with the same ID and keeps a separate copy of conflicting entries. Shortcuts and default assignments stay local.

Open **Settings → Preset Sync** for the selected camera. Choose **Create Shared File** on one Mac and save in iCloud Drive. On the other Mac choose **Merge & Link Existing File** for the corresponding camera. Any writable folder also works. Linking merges both libraries locally. The sync mode is saved per camera.

- **Automatic** (default after linking) checks the file on camera selection, app activation, opening the menu bar popover, preset edits and macOS file change notifications. There is no polling interval.
- **Manual** checks only when you click **Sync Now**. This button also works in automatic mode.

**Last file check** shows the last successful local check. iCloud Drive handles delivery to other devices independently. Remote edits update the library without applying settings immediately. If both copies changed since the last sync, export a backup, disconnect and merge the shared file again. **Disconnect** keeps both copies.

### Camera identity

Settings are restored automatically when the camera is selected again with the same AVFoundation device ID. Across USB ports, automatic migration requires a matching USB serial number, vendor/product IDs, and video-control interface. Camera names alone never trigger migration. Existing destination values and presets are preserved. Cameras without a serial number keep separate settings for each AVFoundation device ID.

---

## Architecture

```
MacWebcamController/
├── MacWebcamControllerApp.swift   # App entry point, owned NSStatusItem/popover, quick actions, URL & IPC wiring
├── Automation/
│   ├── AutomationModels.swift     # Shared commands, control aliases, value specs, IPC DTOs & URL parser/builder
│   ├── CLICommandParser.swift     # Pure argument parser for `mwc`
│   ├── AutomationIPC.swift        # Local-only AF_UNIX socket server/client (0600, no network ports)
│   ├── CameraAutomationService.swift # Unified @MainActor automation & Auto-Lock engine
│   ├── AutomationURLRouter.swift  # Handles incoming macwebcamcontroller:// URLs
│   ├── GlobalShortcuts.swift      # Customizable global Carbon action shortcuts & persistence
│   ├── AppIntentsSupport.swift    # Apple Shortcuts entities, intents & AppShortcutsProvider
│   ├── IntegrationPackExporter.swift # Bundled `mwc` installer + Raycast & Stream Deck pack exporters
│   └── WidgetSnapshotStore.swift  # Shared preset snapshot storage for the macOS widget
├── UVC/
│   ├── UVCConstants.swift         # UVC spec constants (request codes, descriptor types, USB speed)
│   ├── UVCControl.swift           # Enum of all UVC manual & auto controls with selectors and data lengths
│   ├── UVCControlProber.swift     # Hardware capability & range prober powering Camera Diagnostics
│   ├── UVCDescriptorParser.swift  # Parses config descriptors → bcdUVC, PU/CT IDs, and bmControls
│   ├── UVCDevice.swift            # IOUSBHostDevice wrapper: getValue / setValue / getInfo
│   └── UVCDeviceDiscovery.swift   # IOKit matching for Video Control interfaces + discovery diagnostics
├── Diagnostics/
│   ├── CameraDiagnosticsModels.swift    # Diagnostics snapshot, video formats, USB status & failure log
│   ├── DiagnosticReportGenerator.swift  # Sanitized GitHub Issue Markdown & compatibility row generator
│   └── CameraDiagnosticsViewModel.swift # Coordinates live probing, AVFoundation metadata & report export
├── Camera/
│   ├── CameraManager.swift        # AVFoundation discovery + hot-plug detection + video format inspection
│   └── CameraInfo.swift           # Per-camera data model (name, manufacturer, IDs, USB status, UVCDevice)
├── ViewModel/
│   ├── CameraViewModel.swift      # @Observable bridge between UVC hardware and SwiftUI (+ Auto-Lock)
│   ├── PresetActions.swift        # Capture, apply, cycle, undo/redo and library management
│   └── ControlState.swift         # Per-control state: current, min, max, default, resolution
├── Views/
│   ├── MenuBarView.swift          # Compact popover with quick controls & Auto-Lock
│   ├── MainWindowView.swift       # Full control window with collapsible sections
│   ├── DiagnosticsView.swift      # Camera Diagnostics & Compatibility Center window
│   ├── AutomationSettingsView.swift # Global shortcuts, CLI installer, URL scheme, Raycast/Stream Deck & widget settings
│   ├── ShortcutRecorderView.swift # Native macOS global shortcut recorder control
│   ├── ControlSliderView.swift    # Reusable slider with editable numeric values
│   ├── CameraPickerView.swift     # Camera selection dropdown
│   ├── CameraPreviewView.swift    # Shared AVCaptureSession controller and preview view
│   ├── PresetViews.swift          # Preset editor, library, automation links & menu bar favorites
│   ├── PresetHotKeys.swift        # Global shortcuts for the selected camera (⌃⌥⌘1–9)
│   └── SettingsView.swift         # Inline settings (appearance, launch at login, preset sync, automation)
└── Persistence/
    ├── CameraPreset.swift         # Preset groups, PresetLink & portable JSON format
    ├── PresetSync.swift           # Optional shared file synchronization
    └── SettingsPersistence.swift  # UserDefaults persistence + preset JSON storage

MacWebcamCLI/                      # Embedded native `mwc` CLI tool (IPC with running app + direct USB fallback)
MacWebcamWidget/                   # Optional macOS WidgetKit extension for desktop & Notification Center presets
Integrations/                      # Ready-to-use Raycast Script Commands & Elgato Stream Deck setup guides
```

**Tech stack:**
- UI: SwiftUI + AppKit
- Camera discovery: AVFoundation
- UVC control: IOKit / IOUSBHost (direct USB control requests, no external libraries)
- Persistence: UserDefaults (per camera, primarily matched by AVFoundation device ID)
- Concurrency: Swift 6 strict concurrency, dedicated serial queues for IOKit I/O and capture-session management
- Tests: XCTest coverage for UVC descriptor parsing, value encoding, settings persistence, and parts of camera matching

### Tests

On an Apple Silicon Mac with Xcode 26 or later:

```bash
xcodebuild test -project MacWebcamController.xcodeproj \
  -scheme MacWebcamController -destination 'platform=macOS,arch=arm64' \
  CODE_SIGNING_ALLOWED=NO
```

The test target includes mock-camera regression tests for selection cancellation,
restore failures and hardware readback, plus range, migration, matching, and native
slider keyboard/accessibility checks. Live preview and real USB cameras still need
manual verification on macOS.

### Release builds

Run `scripts/ci.sh v0.6.1` on an Apple Silicon Mac to test and package an example
release locally. The verified ZIP and SHA-256 file appear in `build/pipeline/dist/`.
See the [release guide](docs/RELEASING.md) for manual publishing and optional
Homebrew updates.

---

## Supported UVC Controls

| Control                | Unit             | Signed |
|------------------------|------------------|--------|
| Brightness             | Processing Unit  | yes    |
| Contrast               | Processing Unit  | no     |
| Saturation             | Processing Unit  | no     |
| Sharpness              | Processing Unit  | no     |
| Gamma                  | Processing Unit  | no     |
| White Balance (temp)   | Processing Unit  | no     |
| Gain                   | Processing Unit  | no     |
| Backlight Compensation | Processing Unit  | no     |
| Powerline Frequency    | Processing Unit  | no     |
| Exposure (absolute)    | Camera Terminal  | no     |
| Focus (absolute)       | Camera Terminal  | no     |
| Zoom (absolute)        | Camera Terminal  | no     |
| Pan (absolute)         | Camera Terminal  | yes    |
| Tilt (absolute)        | Camera Terminal  | yes    |

Not all cameras support all controls — unsupported controls are automatically hidden in both the menu bar popover and the full window.
**Framing** appears only if the selected camera exposes a usable absolute zoom,
pan or tilt control. Each axis needs read and write support and a valid range.
Values use the camera's native units. Relative-only and vendor-specific controls
are unsupported. You can also add supported axes to the menu bar and presets.

Auto exposure, auto white balance and auto focus toggles are shown only when the camera reports support for them.

---

## Privacy and Security

- Camera frames are only used for the local live view. The app does not record or transmit video.
- Camera settings and presets are stored locally by default. Export and optional sync write a preset file to the location you choose. This file contains names and settings and excludes camera IDs and video frames.
- The app contains no analytics, accounts, network services, or external runtime dependencies.
- Ad-hoc signatures protect bundle integrity. They do not authenticate the developer.

---

## References

- [USB Video Class 1.5 Specification](https://www.usb.org/document-library/video-class-v15-document-set)
- [CameraController](https://github.com/itaybre/CameraController) — original inspiration, Objective-C + IOKit
- [uvc-util](https://github.com/jtfrey/uvc-util) — CLI reference for UVC descriptor parsing

---

## Roadmap

- [x] [Local release builds and checksums](docs/RELEASING.md)
- [ ] Explicit permission, preview, USB-error, and no-UVC states
- [x] Serial-backed physical-camera identity across USB ports and app restarts
- [ ] Explicit user-assisted reassociation for cameras without serial numbers
- [ ] Complete reset semantics for manual and automatic controls
- [ ] Hide all unsupported controls consistently
- [ ] Broader `CameraViewModel`, hardware-mockup, UI, and accessibility test coverage
- [ ] Improved keyboard support for custom controls
- [x] Optional preset sync through a shared iCloud Drive file
- [ ] Optional sync of general app settings

---

## Contributing

Contributions are welcome. Open an issue to discuss ideas or bugs, or submit a pull request directly.
