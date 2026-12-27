import Foundation

extension CameraControlling {
    func setAutoMode(_ mode: UVCAutoControl, enabled: Bool) throws {
        switch mode {
        case .autoExposure: try setAutoExposure(enabled: enabled)
        case .autoWhiteBalance: try setWhiteBalanceAuto(enabled)
        case .autoFocus: try setFocusAuto(enabled)
        }
    }

    /// Targets are already snapped to the hardware grid. Some devices silently
    /// ignore writes, so a successful USB transfer alone cannot confirm a change.
    func writeAndReadBack(_ value: Int, for control: UVCControl,
                          cameraID: String, persistence: SettingsPersistence) throws -> Int {
        try setValue(value, for: control)
        let actual = try getValue(for: control)
        guard actual == value else {
            throw UVCDeviceError.unexpectedValue(expected: value, actual: actual)
        }
        persistence.save(value: actual, for: control, cameraID: cameraID)
        return actual
    }
}

/// Synchronous USB phases shared by the app's serial queue and the standalone CLI.
/// The caller controls how to wait for stabilization between phases.
struct AutoLockHardware: Sendable {
    private(set) var enabled: [UVCAutoControl] = []
    private(set) var disabled: [UVCAutoControl] = []
    private(set) var entries: [AutomationAutoLockEntry] = []
    private(set) var finalValues: [UVCControl: Int] = [:]
    private(set) var errors: [String] = []

    init(enabling modes: [UVCAutoControl], on device: any CameraControlling) {
        for mode in modes {
            do {
                try device.setAutoMode(mode, enabled: true)
                enabled.append(mode)
            } catch {
                errors.append("Enable \(mode.displayName): \(error.localizedDescription)")
            }
        }
    }

    mutating func finish(on device: any CameraControlling, cameraID: String,
                         persistence: SettingsPersistence, supported: Set<UVCControl>,
                         ranges: [UVCControl: UVCControlRange] = [:]) {
        for mode in enabled {
            // Capture before disabling automatic adjustment, even for cameras that
            // discard the settled values when switching back to manual control.
            let controls = mode.managedControls.filter { supported.contains($0) }
            var captured: [(UVCControl, Int)] = []
            for control in controls {
                do {
                    let current = try device.getValue(for: control)
                    captured.append((control, current))
                } catch {
                    errors.append("Read \(control.displayName): \(error.localizedDescription)")
                }
            }
            do {
                try device.setAutoMode(mode, enabled: false)
                disabled.append(mode)
            } catch {
                errors.append("Disable \(mode.displayName): \(error.localizedDescription)")
                continue
            }
            if controls.isEmpty {
                errors.append("No manual controls available for \(mode.displayName).")
            }
            var locked: [String: Int] = [:]
            for (control, current) in captured {
                do {
                    let range = try ranges[control] ?? device.getRange(for: control, currentValue: current)
                    let actual = try device.writeAndReadBack(range.normalized(current), for: control,
                                                             cameraID: cameraID, persistence: persistence)
                    finalValues[control] = actual
                    locked[control.cliName] = actual
                } catch {
                    errors.append("Lock \(control.displayName): \(error.localizedDescription)")
                }
            }
            if !locked.isEmpty {
                entries.append(AutomationAutoLockEntry(mode: mode.cliName, lockedValues: locked))
            }
        }
    }
}

extension AutomationAutoLockSummary {
    var response: AutomationResponse {
        let locked = lockedModes.map(\.mode).joined(separator: ", ")
        if !errors.isEmpty || lockedModes.isEmpty {
            let prefix = locked.isEmpty ? "Auto Adjust & Lock failed." : "Auto Adjust & Lock partially succeeded (\(locked))."
            return AutomationResponse(ok: false, message: ([prefix] + errors).joined(separator: "\n"),
                                      errorCode: "auto_lock_failed", payload: .autoLock(self))
        }
        return .success("Auto Adjust & Lock locked \(locked) on \"\(cameraName)\".", payload: .autoLock(self))
    }
}
