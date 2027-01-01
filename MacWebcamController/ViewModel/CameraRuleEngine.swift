import AppKit
import Observation

@MainActor
@Observable
final class CameraRuleEngine {
    private(set) var settings = CameraRules()
    private(set) var current: CameraRules.Match?
    private(set) var watchdogStatus: String?
    private(set) var checking = false

    @ObservationIgnored private weak var model: CameraViewModel?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var session = CameraLoadRequest()

    func select(_ model: CameraViewModel) {
        self.model = model
        current = nil
        settings = model.selectedCameraID.map(model.persistence.loadRules(cameraID:)) ?? CameraRules()
        resetMonitoring()
    }

    func update(_ settings: CameraRules) {
        guard let model, let id = model.selectedCameraID else { return }
        self.settings = settings
        model.persistence.saveRules(settings, cameraID: id)
        resetMonitoring()
        start()
    }

    private func resetMonitoring() {
        session.cancel()
        session = CameraLoadRequest()
        timer?.cancel()
        timer = nil
        checking = false
        watchdogStatus = nil
    }

    func start() {
        guard let model, !model.isLoading, model.selectedCamera?.uvcDevice != nil else { return }
        evaluate()
        guard timer == nil, settings.watchdog || settings.rules.contains(where: { $0.enabled }) else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15), tolerance: .seconds(1)) }
                catch { return }
                guard let self else { return }
                self.evaluate()
                await self.checkCamera()
            }
        }
    }

    func evaluate() {
        guard !settings.rules.isEmpty else { current = nil; return }
        let needsApp = settings.rules.contains { rule in
            if case .application = rule.trigger { return rule.enabled }
            return false
        }
        let appID = needsApp ? NSWorkspace.shared.frontmostApplication?.bundleIdentifier : nil
        evaluate(appID: appID, now: Date())
    }

    func evaluate(appID: String?, now: Date, calendar: Calendar = .current) {
        guard let model, !model.isLoading, !model.isAutoLocking else { return }
        let applicable = Set(model.presets.filter { model.canApply($0) }.map(\.id))
        let match = settings.match(appID: appID, now: now, calendar: calendar, applicable: applicable)
        guard match != current else { return }
        current = match
        if let match, let preset = model.presets.first(where: { $0.id == match.rule.presetID }) {
            model.applyPreset(preset)
        }
    }

    func checkCamera() async {
        guard settings.watchdog, !checking, let model, !model.isLoading, !model.isAutoLocking,
              let device = model.selectedCamera?.uvcDevice else { return }
        checking = true
        let request = session
        let target = model.snapshot(CameraPreset(name: "", values: [:]))
        let result = await withCheckedContinuation { continuation in
            model.runOnIOQueue {
                continuation.resume(returning: CameraWatchdog.check(device, target: target, request: request))
            }
        }
        guard !request.isCancelled else { return }
        checking = false
        watchdogStatus = result
    }
}

private enum CameraWatchdog {
    /// Runs on the same serial queue as slider writes. Preserve the user's target,
    /// preset selection and undo history even when the device rejects a correction.
    static func check(_ device: any CameraControlling, target: CameraPreset, request: CameraLoadRequest) -> String {
        var restored = 0
        var failed: [String] = []
        var blocked: Set<UVCControl> = []

        func checkMode(_ mode: UVCAutoControl, _ expected: Bool?, read: () throws -> Bool) {
            guard let expected, !request.isCancelled else { return }
            do {
                guard try read() != expected, !request.isCancelled else { return }
                try device.setAutoMode(mode, enabled: expected)
                guard try read() == expected else { throw UVCDeviceError.stall }
                restored += 1
            } catch {
                blocked.formUnion(mode.managedControls)
                failed.append(mode.displayName)
            }
        }

        checkMode(.autoExposure, target.autoExposureEnabled) { try device.getAutoExposureMode() != 1 }
        checkMode(.autoWhiteBalance, target.whiteBalanceAutoEnabled, read: device.getWhiteBalanceAuto)
        checkMode(.autoFocus, target.focusAutoEnabled, read: device.getFocusAuto)
        for control in UVCControl.allCases where !blocked.contains(control) {
            guard !request.isCancelled else { break }
            guard let expected = target.values[control.rawValue] else { continue }
            do {
                guard try device.getValue(for: control) != expected, !request.isCancelled else { continue }
                try device.setValue(expected, for: control)
                let actual = try device.getValue(for: control)
                guard actual == expected else { throw UVCDeviceError.unexpectedValue(expected: expected, actual: actual) }
                restored += 1
            } catch {
                failed.append(control.displayName)
            }
        }
        if !failed.isEmpty { return "Will retry \(failed.joined(separator: ", "))." }
        if target.values.isEmpty && target.autoExposureEnabled == nil &&
            target.whiteBalanceAutoEnabled == nil && target.focusAutoEnabled == nil {
            return "No supported controls to monitor."
        }
        return restored == 0 ? "Camera settings match." : "Restored \(restored) camera setting\(restored == 1 ? "" : "s")."
    }
}
