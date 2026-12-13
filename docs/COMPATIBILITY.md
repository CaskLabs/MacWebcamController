# Webcam Compatibility List

This document tracks tested USB UVC cameras with **MacWebcamController** on macOS.

## How to Contribute Your Camera

1. Open **MacWebcamController** and open **Camera Diagnostics & Compatibility** (`⇧⌘D`, the stethoscope icon in the menu bar popover / main window, or via the menu bar right-click menu).
2. Select your camera and click **Refresh** (optionally enable **Deep Probe** if your camera hides controls from its USB descriptor).
3. Click **Copy Table Row** to copy a pre-formatted row for the table below, or click **Export Diagnostic Report** to save a sanitized Markdown report for a GitHub Issue or Pull Request.

> [!NOTE]
> Diagnostic reports exported from the app are automatically sanitized: **serial numbers, raw device unique IDs, local user paths, and camera images are never included.**

## Compatibility Ratings

- **Full** — USB UVC device matched, advertised controls responded cleanly with valid ranges and no probe errors.
- **Partial** — USB UVC device matched and some controls work, but one or more advertised controls or requests failed.
- **Preview Only** — Camera is detected via AVFoundation for live preview, but no usable USB UVC hardware controls are available (typical for built-in, Continuity, or virtual cameras).

## Tested Models

| Manufacturer | Model | VID:PID | UVC Version | Supported Controls | Auto Modes | Status | macOS |
|---|---|---|---|---|---|---|---|
| _Submit yours!_ | _Export via Camera Diagnostics_ | `0x0000:0x0000` | — | _Use "Copy Table Row" in Diagnostics_ | — | — | — |
