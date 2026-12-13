import Foundation

/// Probes a UVC device to determine which controls and auto modes are actually supported,
/// combining descriptor bitmasks with live `GET_INFO`, `GET_CUR`, `GET_MIN`, `GET_MAX`,
/// `GET_DEF`, and `GET_RES` hardware queries.
///
/// Some cameras claim controls in `bmControls` that they don't actually support,
/// and vice versa. Probing both descriptors and live USB requests surfaces these quirks
/// cleanly for the Camera Diagnostics & Compatibility Center.
enum UVCControlProber {

    /// How the USB Video Control descriptor advertised a control.
    enum DescriptorSupportStatus: String, Sendable, Equatable {
        case advertised = "Advertised"
        case notAdvertised = "Not Advertised"
        case descriptorMaskEmpty = "Mask Empty (Fallback)"

        var displayName: String { rawValue }
    }

    /// Individual failed UVC request recorded while probing a control.
    struct RequestFailureDetail: Sendable, Equatable, Identifiable {
        var id: String { "\(requestCode):\(message)" }
        let requestCode: String
        let message: String
    }

    /// Detailed diagnostic probe result for a single manual UVC control.
    struct ControlProbeResult: Sendable, Equatable, Identifiable {
        var id: UVCControl { control }
        let control: UVCControl
        let unitPresent: Bool
        let descriptorStatus: DescriptorSupportStatus
        let wasProbed: Bool
        let infoCapabilities: UVCInfoCapabilities?
        let infoError: String?
        let currentValue: Int?
        let currentError: String?
        let minimum: Int?
        let minimumError: String?
        let maximum: Int?
        let maximumError: String?
        let defaultValue: Int?
        let defaultError: String?
        let resolution: Int?
        let resolutionError: String?
        let isAutoSupported: Bool
        let isAutoEnabled: Bool

        var isReadable: Bool {
            if currentValue != nil { return true }
            return infoCapabilities?.contains(.supportsGet) ?? false
        }

        var isWritable: Bool {
            if let caps = infoCapabilities {
                return caps.contains(.supportsSet) && !caps.contains(.disabled)
            }
            return isUsable
        }

        var hasValidRange: Bool {
            guard let minimum, let maximum else { return false }
            return maximum > minimum
        }

        /// True when the control returned a live value and a valid min < max range.
        var isUsable: Bool {
            currentValue != nil && hasValidRange
        }

        /// True when a deep probe discovered a live control that was not advertised in `bmControls`.
        var isUnadvertisedDiscovery: Bool {
            descriptorStatus == .notAdvertised && (isUsable || currentValue != nil)
        }

        /// Effective range matching `UVCControlRange.read` fallback semantics when min/max exist.
        var effectiveRange: UVCControlRange? {
            guard let minimum, let maximum, maximum > minimum else { return nil }
            let effectiveStep = max(1, resolution ?? 1)
            let rawDefault = defaultValue ?? currentValue ?? minimum
            let base = UVCControlRange(
                minimum: minimum,
                maximum: maximum,
                resolution: effectiveStep,
                defaultValue: rawDefault
            )
            return UVCControlRange(
                minimum: minimum,
                maximum: maximum,
                resolution: effectiveStep,
                defaultValue: base.normalized(rawDefault)
            )
        }

        var requestErrors: [RequestFailureDetail] {
            var errors: [RequestFailureDetail] = []
            if let infoError { errors.append(.init(requestCode: "GET_INFO", message: infoError)) }
            if let currentError { errors.append(.init(requestCode: "GET_CUR", message: currentError)) }
            if let minimumError { errors.append(.init(requestCode: "GET_MIN", message: minimumError)) }
            if let maximumError { errors.append(.init(requestCode: "GET_MAX", message: maximumError)) }
            if let defaultError { errors.append(.init(requestCode: "GET_DEF", message: defaultError)) }
            if let resolutionError { errors.append(.init(requestCode: "GET_RES", message: resolutionError)) }
            if let minimum, let maximum, maximum <= minimum {
                errors.append(.init(
                    requestCode: "RANGE",
                    message: "Invalid range reported (min: \(minimum), max: \(maximum))."
                ))
            }
            return errors
        }

        var statusLabel: String {
            if !unitPresent {
                return "Unit Missing"
            }
            if !wasProbed {
                return "Not Advertised"
            }
            if isUnadvertisedDiscovery {
                return isUsable ? "Unadvertised (Active)" : "Unadvertised (Partial)"
            }
            if isUsable {
                if let caps = infoCapabilities, caps.contains(.disabled) {
                    return "Supported (Disabled)"
                }
                if let caps = infoCapabilities, !caps.contains(.supportsSet) {
                    return "Read-Only"
                }
                return "Supported"
            }
            if currentValue != nil {
                return "Partial (Invalid Range)"
            }
            if descriptorStatus == .advertised {
                return "Advertised (Failed)"
            }
            return "Unsupported"
        }
    }

    /// Detailed diagnostic probe result for an automatic mode UVC control.
    struct AutoControlProbeResult: Sendable, Equatable, Identifiable {
        var id: UVCAutoControl { control }
        let control: UVCAutoControl
        let unitPresent: Bool
        let advertisedInDescriptor: Bool
        let wasProbed: Bool
        let infoCapabilities: UVCInfoCapabilities?
        let infoError: String?
        let isSupported: Bool
        let isEnabled: Bool?
        let rawCurrentValue: Int?
        let currentValueDescription: String?
        let supportedModesBitmask: UInt8?
        let supportedModeNames: [String]
        let currentError: String?

        var statusLabel: String {
            if !unitPresent { return "Unit Missing" }
            if isSupported {
                if !advertisedInDescriptor {
                    return "Unadvertised (Active)"
                }
                return "Supported"
            }
            if advertisedInDescriptor {
                return "Advertised (Failed)"
            }
            return "Unsupported"
        }
    }

    /// Complete hardware probe report for a single UVC device.
    struct DeviceProbeReport: Sendable, Equatable {
        let probedAt: Date
        let includedUnadvertisedControls: Bool
        let controls: [ControlProbeResult]
        let autoControls: [AutoControlProbeResult]
        let probeFailures: [FailedControlRequest]
    }

    /// Summary result of probing a single control (compact API for `ControlState`).
    struct ProbeResult: Sendable, Equatable {
        let control: UVCControl
        let isReadable: Bool
        let isWritable: Bool
        let isAutoSupported: Bool   // auto mode available
        let isAutoEnabled: Bool     // currently in auto mode
    }

    /// Performs a complete diagnostic probe of all UVC controls and auto modes on `device`.
    static func probeDevice(
        _ device: any CameraControlling,
        cameraID: String = "",
        includeUnadvertised: Bool = false,
        now: Date = Date()
    ) -> DeviceProbeReport {
        probeDevice(device, cameraID: cameraID, includeUnadvertised: includeUnadvertised,
                    now: now, checkCancellation: {})
    }

    /// Check cancellation between synchronous transfers, outside the error handlers so
    /// a cancelled probe stops immediately and never reports a spurious USB failure.
    static func probeDevice(
        _ device: any CameraControlling,
        cameraID: String = "",
        includeUnadvertised: Bool = false,
        now: Date = Date(),
        checkCancellation: () throws -> Void
    ) rethrows -> DeviceProbeReport {
        var failures: [FailedControlRequest] = []

        // 1. Probe auto-mode controls first so manual controls can reflect live auto state.
        let autoResults = try UVCAutoControl.allCases.map { autoControl in
            try probeAutoControl(
                autoControl,
                on: device,
                cameraID: cameraID,
                now: now,
                failures: &failures,
                checkCancellation: checkCancellation
            )
        }
        let autoByControl = Dictionary(uniqueKeysWithValues: autoResults.map { ($0.control, $0) })

        // 2. Probe all manual UVC controls.
        let bothMasksEmpty = device.supportedPUControls == 0 && device.supportedCTControls == 0
        let controlResults = try UVCControl.allCases.map { control in
            try probeManualControl(
                control,
                on: device,
                cameraID: cameraID,
                bothMasksEmpty: bothMasksEmpty,
                includeUnadvertised: includeUnadvertised,
                autoByControl: autoByControl,
                now: now,
                failures: &failures,
                checkCancellation: checkCancellation
            )
        }

        return DeviceProbeReport(
            probedAt: now,
            includedUnadvertisedControls: includeUnadvertised,
            controls: controlResults,
            autoControls: autoResults,
            probeFailures: failures
        )
    }

    /// Probes all controls on the device and returns compact per-control results.
    /// Should be called on a background queue.
    static func probeAll(device: any CameraControlling) -> [UVCControl: ProbeResult] {
        let report = probeDevice(device, includeUnadvertised: false)
        var results: [UVCControl: ProbeResult] = [:]
        results.reserveCapacity(report.controls.count)

        for entry in report.controls {
            results[entry.control] = ProbeResult(
                control: entry.control,
                isReadable: entry.isReadable,
                isWritable: entry.isWritable,
                isAutoSupported: entry.isAutoSupported,
                isAutoEnabled: entry.isAutoEnabled
            )
        }

        return results
    }

    // MARK: - Private Probing Helpers

    private static func probeAutoControl(
        _ autoControl: UVCAutoControl,
        on device: any CameraControlling,
        cameraID: String,
        now: Date,
        failures: inout [FailedControlRequest],
        checkCancellation: () throws -> Void
    ) rethrows -> AutoControlProbeResult {
        let unitPresent = autoControl.unitType == .processingUnit
            ? device.processingUnitID != 0
            : device.cameraTerminalID != 0
        let advertised: Bool
        switch autoControl {
        case .autoExposure:     advertised = device.isAutoExposureSupported
        case .autoWhiteBalance: advertised = device.isWhiteBalanceAutoSupported
        case .autoFocus:        advertised = device.isFocusAutoSupported
        }

        guard unitPresent else {
            return AutoControlProbeResult(
                control: autoControl,
                unitPresent: false,
                advertisedInDescriptor: advertised,
                wasProbed: false,
                infoCapabilities: nil,
                infoError: nil,
                isSupported: false,
                isEnabled: nil,
                rawCurrentValue: nil,
                currentValueDescription: nil,
                supportedModesBitmask: nil,
                supportedModeNames: [],
                currentError: nil
            )
        }

        var infoCapabilities: UVCInfoCapabilities?
        var infoError: String?
        try checkCancellation()
        do {
            infoCapabilities = try device.getInfo(for: autoControl)
        } catch {
            infoError = error.localizedDescription
            if advertised {
                failures.append(FailedControlRequest(
                    timestamp: now,
                    cameraID: cameraID,
                    controlName: autoControl.displayName,
                    controlKey: autoControl.rawValue,
                    requestCode: "GET_INFO",
                    source: .diagnosticProbe,
                    errorDescription: error.localizedDescription
                ))
            }
        }

        var isEnabled: Bool?
        var rawCurrentValue: Int?
        var currentDescription: String?
        var supportedModesBitmask: UInt8?
        var supportedModeNames: [String] = []
        var currentError: String?

        try checkCancellation()
        switch autoControl {
        case .autoExposure:
            do {
                let mode = try device.getAutoExposureMode()
                rawCurrentValue = mode
                isEnabled = (mode != 1)
                currentDescription = "\(UVCAutoExposureMode.modeName(for: mode)) (\(mode))"
            } catch {
                currentError = error.localizedDescription
            }
            if advertised || rawCurrentValue != nil {
                try checkCancellation()
                let bitmask = device.getAutoExposureSupportedModes()
                if bitmask != 0 {
                    supportedModesBitmask = bitmask
                    supportedModeNames = UVCAutoExposureMode.supportedModeNames(for: bitmask)
                }
            }
        case .autoWhiteBalance:
            do {
                let enabled = try device.getWhiteBalanceAuto()
                rawCurrentValue = enabled ? 1 : 0
                isEnabled = enabled
                currentDescription = enabled ? "Enabled (1)" : "Disabled (0)"
            } catch {
                currentError = error.localizedDescription
            }
        case .autoFocus:
            do {
                let enabled = try device.getFocusAuto()
                rawCurrentValue = enabled ? 1 : 0
                isEnabled = enabled
                currentDescription = enabled ? "Enabled (1)" : "Disabled (0)"
            } catch {
                currentError = error.localizedDescription
            }
        }

        if let currentError, advertised || (infoCapabilities?.contains(.supportsGet) == true) {
            failures.append(FailedControlRequest(
                timestamp: now,
                cameraID: cameraID,
                controlName: autoControl.displayName,
                controlKey: autoControl.rawValue,
                requestCode: "GET_CUR",
                source: .diagnosticProbe,
                errorDescription: currentError
            ))
        }

        let isSupported = rawCurrentValue != nil || (advertised && infoCapabilities?.contains(.supportsGet) == true)

        return AutoControlProbeResult(
            control: autoControl,
            unitPresent: true,
            advertisedInDescriptor: advertised,
            wasProbed: true,
            infoCapabilities: infoCapabilities,
            infoError: advertised || rawCurrentValue != nil ? infoError : nil,
            isSupported: isSupported,
            isEnabled: isEnabled,
            rawCurrentValue: rawCurrentValue,
            currentValueDescription: currentDescription,
            supportedModesBitmask: supportedModesBitmask,
            supportedModeNames: supportedModeNames,
            currentError: advertised || infoCapabilities != nil ? currentError : nil
        )
    }

    private static func probeManualControl(
        _ control: UVCControl,
        on device: any CameraControlling,
        cameraID: String,
        bothMasksEmpty: Bool,
        includeUnadvertised: Bool,
        autoByControl: [UVCAutoControl: AutoControlProbeResult],
        now: Date,
        failures: inout [FailedControlRequest],
        checkCancellation: () throws -> Void
    ) rethrows -> ControlProbeResult {
        let unitPresent = control.unitType == .processingUnit
            ? device.processingUnitID != 0
            : device.cameraTerminalID != 0

        let descriptorStatus: DescriptorSupportStatus
        if bothMasksEmpty {
            descriptorStatus = .descriptorMaskEmpty
        } else if device.isAdvertisedInDescriptor(control) {
            descriptorStatus = .advertised
        } else {
            descriptorStatus = .notAdvertised
        }

        let (autoSupported, autoEnabled) = autoState(for: control, autoByControl: autoByControl)

        let shouldProbe = unitPresent && (descriptorStatus != .notAdvertised || includeUnadvertised)
        guard shouldProbe else {
            return ControlProbeResult(
                control: control,
                unitPresent: unitPresent,
                descriptorStatus: descriptorStatus,
                wasProbed: false,
                infoCapabilities: nil,
                infoError: nil,
                currentValue: nil,
                currentError: nil,
                minimum: nil,
                minimumError: nil,
                maximum: nil,
                maximumError: nil,
                defaultValue: nil,
                defaultError: nil,
                resolution: nil,
                resolutionError: nil,
                isAutoSupported: autoSupported,
                isAutoEnabled: autoEnabled
            )
        }

        var infoCapabilities: UVCInfoCapabilities?
        var infoError: String?
        try checkCancellation()
        do {
            infoCapabilities = try device.getInfo(for: control)
        } catch {
            infoError = error.localizedDescription
        }

        var currentValue: Int?
        var currentError: String?
        try checkCancellation()
        do {
            currentValue = try device.getValue(for: control, request: .getCurrent)
        } catch {
            currentError = error.localizedDescription
        }

        var minimum: Int?
        var minimumError: String?
        var maximum: Int?
        var maximumError: String?
        var defaultValue: Int?
        var defaultError: String?
        var resolution: Int?
        var resolutionError: String?

        // For unadvertised deep probes, only query min/max/def/res if GET_INFO or GET_CUR succeeded.
        let shouldQueryRange = descriptorStatus != .notAdvertised || currentValue != nil || infoCapabilities != nil
        if shouldQueryRange {
            try checkCancellation()
            do {
                minimum = try device.getValue(for: control, request: .getMinimum)
            } catch {
                minimumError = error.localizedDescription
            }

            try checkCancellation()
            do {
                maximum = try device.getValue(for: control, request: .getMaximum)
            } catch {
                maximumError = error.localizedDescription
            }

            try checkCancellation()
            do {
                defaultValue = try device.getValue(for: control, request: .getDefault)
            } catch {
                defaultError = error.localizedDescription
            }

            try checkCancellation()
            do {
                resolution = try device.getValue(for: control, request: .getResolution)
            } catch {
                resolutionError = error.localizedDescription
            }
        }

        // Record genuine failures (advertised controls that failed, or active controls with missing metadata).
        let isRelevantFailureTarget = descriptorStatus == .advertised || currentValue != nil || infoCapabilities != nil
        if isRelevantFailureTarget {
            func recordFailure(_ requestCode: String, _ message: String?) {
                guard let message else { return }
                failures.append(FailedControlRequest(
                    timestamp: now,
                    cameraID: cameraID,
                    controlName: control.displayName,
                    controlKey: control.rawValue,
                    requestCode: requestCode,
                    source: .diagnosticProbe,
                    errorDescription: message
                ))
            }

            recordFailure("GET_INFO", infoError)
            recordFailure("GET_CUR", currentError)
            recordFailure("GET_MIN", minimumError)
            recordFailure("GET_MAX", maximumError)
            recordFailure("GET_DEF", defaultError)
            recordFailure("GET_RES", resolutionError)

            if let minimum, let maximum, maximum <= minimum {
                recordFailure("RANGE", "Invalid range reported (min: \(minimum), max: \(maximum)).")
            }
        }

        // Suppress expected STALL noise for unadvertised controls that did not respond at all.
        let keepErrors = isRelevantFailureTarget
        return ControlProbeResult(
            control: control,
            unitPresent: true,
            descriptorStatus: descriptorStatus,
            wasProbed: true,
            infoCapabilities: infoCapabilities,
            infoError: keepErrors ? infoError : nil,
            currentValue: currentValue,
            currentError: keepErrors ? currentError : nil,
            minimum: minimum,
            minimumError: keepErrors ? minimumError : nil,
            maximum: maximum,
            maximumError: keepErrors ? maximumError : nil,
            defaultValue: defaultValue,
            defaultError: keepErrors ? defaultError : nil,
            resolution: resolution,
            resolutionError: keepErrors ? resolutionError : nil,
            isAutoSupported: autoSupported,
            isAutoEnabled: autoEnabled
        )
    }

    private static func autoState(
        for control: UVCControl,
        autoByControl: [UVCAutoControl: AutoControlProbeResult]
    ) -> (supported: Bool, enabled: Bool) {
        switch control {
        case .exposureAbsolute:
            guard let result = autoByControl[.autoExposure] else { return (false, false) }
            return (result.isSupported, result.isEnabled ?? false)
        case .whiteBalanceTemperature:
            guard let result = autoByControl[.autoWhiteBalance] else { return (false, false) }
            return (result.isSupported, result.isEnabled ?? false)
        case .focusAbsolute:
            guard let result = autoByControl[.autoFocus] else { return (false, false) }
            return (result.isSupported, result.isEnabled ?? false)
        default:
            return (false, false)
        }
    }
}

/// Applies probe results to ControlState, overriding descriptor-based isSupported.
extension ControlState {
    mutating func applyProbeResult(_ result: UVCControlProber.ProbeResult) {
        isSupported = result.isReadable
        isAutoSupported = result.isAutoSupported
        isAutoEnabled = result.isAutoEnabled
        if !result.isReadable {
            error = "Not supported by this camera"
        }
    }
}
