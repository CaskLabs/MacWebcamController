import Foundation

enum CLIAppInfo {
    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.0"
    }
}

private func writeStderr(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

private func printJSON(_ response: AutomationResponse) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(response), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

private func printHumanReadable(_ response: AutomationResponse) {
    guard response.ok else {
        writeStderr("Error: \(response.message)")
        return
    }

    switch response.payload {
    case .none:
        print(response.message)

    case .status(let status):
        print("MacWebcamController \(status.appVersion)")
        print("  IPC Mode:    \(status.ipcConnected ? "Connected to running app" : "Direct USB hardware")")
        print("  Cameras:     \(status.cameraCount)")
        print("  Selected:    \(status.selectedCameraName ?? "None")")
        if let preset = status.activePresetName {
            print("  Preset:      \(preset)\(status.activePresetModified ? " (Modified)" : "")")
        }
        print("  URL Scheme:  \(status.urlSchemeEnabled ? "Enabled (macwebcamcontroller://)" : "Disabled")")

    case .cameras(let cameras):
        if cameras.isEmpty {
            print("No cameras detected.")
            return
        }
        for camera in cameras {
            let marker = camera.isSelected ? "*" : " "
            let uvc = camera.isUVCReady ? "UVC" : "Preview Only"
            let vidPid = (camera.vendorID != 0 || camera.productID != 0)
                ? String(format: "0x%04X:0x%04X", camera.vendorID, camera.productID)
                : "—"
            print("\(marker) \(camera.name)  [\(uvc)]  \(vidPid)  presets=\(camera.presetCount)")
            print("    id: \(camera.id)")
        }

    case .camera(let camera):
        print("Selected: \(camera.name) (\(camera.isUVCReady ? "UVC Ready" : "Preview Only"))")

    case .controls(let snapshot):
        print("Camera: \(snapshot.cameraName)")
        if !snapshot.controls.isEmpty {
            print("Controls:")
            for control in snapshot.controls {
                let lockTag = control.managedByAuto ? " [auto]" : ""
                let slug = control.slug.padding(toLength: 14, withPad: " ", startingAt: 0)
                print("  \(slug) \(control.currentValue)  (min: \(control.minimum), max: \(control.maximum), def: \(control.defaultValue), step: \(control.resolution))\(lockTag)")
            }
        } else {
            print("Controls: none supported")
        }
        let supportedAutos = snapshot.autoModes.filter(\.isSupported)
        if !supportedAutos.isEmpty {
            print("Auto Modes:")
            for mode in supportedAutos {
                let slug = mode.slug.padding(toLength: 14, withPad: " ", startingAt: 0)
                print("  \(slug) \(mode.isEnabled ? "on" : "off")")
            }
        }

    case .control(let control):
        let lockTag = control.managedByAuto ? " [auto]" : ""
        print("\(control.slug): \(control.currentValue) (min: \(control.minimum), max: \(control.maximum), def: \(control.defaultValue), step: \(control.resolution))\(lockTag)")

    case .autoModes(let modes):
        for mode in modes where mode.isSupported {
            print("\(mode.slug): \(mode.isEnabled ? "on" : "off")")
        }

    case .autoLock(let summary):
        print(response.message)
        for entry in summary.lockedModes {
            if entry.lockedValues.isEmpty {
                print("  \(entry.mode): locked")
            } else {
                let pairs = entry.lockedValues.sorted(by: { $0.key < $1.key })
                    .map { "\($0.key)=\($0.value)" }
                    .joined(separator: ", ")
                print("  \(entry.mode): locked (\(pairs))")
            }
        }
        if !summary.errors.isEmpty {
            for err in summary.errors {
                writeStderr("Warning: \(err)")
            }
        }

    case .presets(let presets):
        if presets.isEmpty {
            print(response.message)
            return
        }
        for preset in presets {
            let active = preset.isActive ? (preset.isModified ? "*" : "✓") : " "
            let star = preset.favorite ? "★" : " "
            let def = preset.isDefault ? " [default]" : ""
            let shortcut = preset.shortcut.map { " [⌃⌥⌘\($0)]" } ?? ""
            print("\(active) \(star) \(preset.name)\(def)\(shortcut)")
        }

    case .preset:
        print(response.message)
    }
}

func runCLI() -> Int32 {
    let args = Array(CommandLine.arguments.dropFirst())
    let parsed: ParsedCLICommand
    do {
        parsed = try CLICommandParser.parse(args)
    } catch {
        writeStderr("Error: \(error.localizedDescription)")
        return 2
    }

    switch parsed.mode {
    case .help:
        print(CLICommandParser.usageText)
        return 0

    case .version:
        print("mwc \(CLIAppInfo.version)")
        return 0

    case .execute(let command):
        let response: AutomationResponse
        if parsed.directHardware {
            response = DirectUVCExecutor.execute(command)
        } else {
            let socketPath = parsed.socketPathOverride ?? AutomationIPC.defaultSocketPath()
            let client = AutomationIPCClient(socketPath: socketPath)
            if let ipcResponse = try? client.send(command) {
                response = ipcResponse
            } else {
                response = DirectUVCExecutor.execute(command)
            }
        }

        if parsed.jsonOutput {
            printJSON(response)
        } else {
            printHumanReadable(response)
        }
        return response.ok ? 0 : 1
    }
}

exit(runCLI())
