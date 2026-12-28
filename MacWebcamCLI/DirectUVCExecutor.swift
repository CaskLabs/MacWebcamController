import AVFoundation
import Foundation
#if MWC_TESTS
@testable import MacWebcamController
#endif

enum CLIAppInfo {
    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
    }
}

/// Standalone headless executor used by `mwc` when `MacWebcamController.app` is not running
/// (or when `--direct` is passed). Reuses the app's exact UVC discovery, camera matching, and
/// `com.macwebcamcontroller.app` UserDefaults preset storage.
enum DirectUVCExecutor {
    static let appDefaultsSuite = "com.macwebcamcontroller.app"

    static func execute(_ command: AutomationCommand) -> AutomationResponse {
        let defaults: UserDefaults = if Bundle.main.bundleIdentifier == appDefaultsSuite {
            .standard
        } else {
            UserDefaults(suiteName: appDefaultsSuite) ?? .standard
        }
        if case .openWindow(let target) = command {
            return openViaURLScheme(.openWindow(target: target))
        }

        return execute(command, cameras: discoverCameras(), defaults: defaults)
    }

    static func execute(_ command: AutomationCommand, cameras: [CameraInfo], defaults: UserDefaults) -> AutomationResponse {
        let persistence = SettingsPersistence(defaults: defaults)

        switch command {
        case .status:
            let last = persistence.loadLastSelectedCamera()
            let selected = selectDefaultCamera(from: cameras, persistence: persistence)
            let status = AutomationAppStatus(
                appVersion: CLIAppInfo.version,
                ipcConnected: false,
                selectedCameraID: selected?.id ?? last.id,
                selectedCameraName: selected?.name ?? last.name,
                cameraCount: cameras.count,
                activePresetName: nil,
                activePresetModified: false,
                urlSchemeEnabled: defaults.object(forKey: AutomationURLScheme.urlSchemeEnabledDefaultsKey) == nil
                    ? true
                    : defaults.bool(forKey: AutomationURLScheme.urlSchemeEnabledDefaultsKey)
            )
            return .success("Direct hardware mode (app not running).", payload: .status(status))

        case .listCameras:
            let selectedID = selectDefaultCamera(from: cameras, persistence: persistence)?.id
            let summaries = cameras.map { camera in
                AutomationCameraSummary(
                    id: camera.id,
                    name: camera.name,
                    manufacturer: camera.resolvedManufacturer,
                    vendorID: camera.resolvedVendorID,
                    productID: camera.resolvedProductID,
                    isUVCReady: camera.uvcDevice != nil,
                    isSelected: camera.id == selectedID,
                    presetCount: persistence.loadPresets(cameraID: camera.id).count
                )
            }
            let message = summaries.isEmpty
                ? "No cameras detected."
                : "Found \(summaries.count) camera\(summaries.count == 1 ? "" : "s")."
            return .success(message, payload: .cameras(summaries))

        case .selectCamera(let query):
            switch resolveCamera(query: query, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                persistence.saveLastSelectedCamera(
                    id: camera.id,
                    name: camera.name,
                    physicalID: camera.uvcDevice?.persistentIdentity
                )
                let summary = AutomationCameraSummary(
                    id: camera.id,
                    name: camera.name,
                    manufacturer: camera.resolvedManufacturer,
                    vendorID: camera.resolvedVendorID,
                    productID: camera.resolvedProductID,
                    isUVCReady: camera.uvcDevice != nil,
                    isSelected: true,
                    presetCount: persistence.loadPresets(cameraID: camera.id).count
                )
                return .success("Selected camera \"\(camera.name)\".", payload: .camera(summary))
            }

        case .listControls(let cameraQuery):
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (camera, device)):
                let snapshot = readControlsSnapshot(camera: camera, device: device)
                return .success(
                    "\(snapshot.controls.count) control\(snapshot.controls.count == 1 ? "" : "s") supported on \"\(camera.name)\".",
                    payload: .controls(snapshot)
                )
            }

        case .getControl(let controlQuery, let cameraQuery):
            guard let control = UVCControl.resolve(controlQuery) else {
                return .failure("Unknown control '\(controlQuery)'.", code: "unknown_control")
            }
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (_, device)):
                guard let summary = readSingleControl(control, from: device) else {
                    return .failure("\(control.displayName) is not supported by this camera.", code: "unsupported_control")
                }
                return .success("\(control.displayName): \(summary.currentValue)", payload: .control(summary))
            }

        case .setControl(let controlQuery, let spec, let disableAuto, let cameraQuery):
            guard let control = UVCControl.resolve(controlQuery) else {
                return .failure("Unknown control '\(controlQuery)'.", code: "unknown_control")
            }
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (camera, device)):
                return setSingleControl(
                    control,
                    spec: spec,
                    disableAuto: disableAuto,
                    camera: camera,
                    device: device,
                    persistence: persistence
                )
            }

        case .resetControl(let controlQuery, let cameraQuery):
            guard let control = UVCControl.resolve(controlQuery) else {
                return .failure("Unknown control '\(controlQuery)'.", code: "unknown_control")
            }
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (camera, device)):
                guard let summary = readSingleControl(control, from: device) else {
                    return .failure("\(control.displayName) is not supported by this camera.", code: "unsupported_control")
                }
                if summary.managedByAuto {
                    return .failure("\(control.displayName) is managed by an active automatic mode.", code: "auto_mode_locked")
                }
                return setSingleControl(
                    control,
                    spec: .absolute(summary.defaultValue),
                    disableAuto: false,
                    camera: camera,
                    device: device,
                    persistence: persistence
                )
            }

        case .resetAll(let cameraQuery):
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (camera, device)):
                let snapshot = readControlsSnapshot(camera: camera, device: device)
                guard !snapshot.controls.isEmpty else {
                    return .failure("No controllable UVC settings available on \"\(camera.name)\".", code: "no_uvc_controls")
                }
                var errors: [String] = []
                for item in snapshot.controls where !item.managedByAuto {
                    guard let control = UVCControl(rawValue: item.key) else { continue }
                    do {
                        _ = try device.writeAndReadBack(item.defaultValue, for: control,
                                                        cameraID: camera.id, persistence: persistence)
                    } catch {
                        errors.append("Reset \(control.displayName): \(error.localizedDescription)")
                    }
                }
                if !errors.isEmpty {
                    return .failure(errors.joined(separator: "\n"), code: "hardware_error")
                }
                return .success(
                    "Reset supported manual controls on \"\(camera.name)\" to device defaults.",
                    payload: .controls(readControlsSnapshot(camera: camera, device: device))
                )
            }

        case .setAutoMode(let modeStrings, let action, let cameraQuery):
            var modes: [UVCAutoControl] = []
            for raw in modeStrings {
                guard let list = UVCAutoControl.resolveList(raw) else {
                    return .failure("Unknown auto mode '\(raw)'.", code: "unknown_auto_mode")
                }
                for mode in list where !modes.contains(mode) {
                    modes.append(mode)
                }
            }
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (_, device)):
                return setAutoModes(modes, action: action, on: device)
            }

        case .autoLock(let modeStrings, let settleMilliseconds, let cameraQuery):
            var requested: [UVCAutoControl]?
            if let modeStrings, !modeStrings.isEmpty {
                var parsed: [UVCAutoControl] = []
                for raw in modeStrings {
                    guard let list = UVCAutoControl.resolveList(raw) else {
                        return .failure("Unknown auto mode '\(raw)'.", code: "unknown_auto_mode")
                    }
                    for mode in list where !parsed.contains(mode) {
                        parsed.append(mode)
                    }
                }
                requested = parsed
            }
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (camera, device)):
                return executeDirectAutoLock(
                    modes: requested ?? Array(UVCAutoControl.allCases),
                    settleMilliseconds: settleMilliseconds,
                    camera: camera,
                    device: device,
                    persistence: persistence
                )
            }

        case .listPresets(let cameraQuery):
            switch resolveCamera(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                let presets = persistence.loadPresets(cameraID: camera.id)
                let summaries = presets.map { summarizePreset($0) }
                let msg = summaries.isEmpty
                    ? "No presets saved for \"\(camera.name)\"."
                    : "\(summaries.count) preset\(summaries.count == 1 ? "" : "s") on \"\(camera.name)\"."
                return .success(msg, payload: .presets(summaries))
            }

        case .applyPreset(let query, let cameraQuery):
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (camera, device)):
                let presets = persistence.loadPresets(cameraID: camera.id)
                guard let preset = matchPreset(query: query, in: presets) else {
                    return .failure("Preset '\(query)' not found for \"\(camera.name)\".", code: "preset_not_found")
                }
                let plan = DirectPresetPlan(preset, device: device, autos: readAutoStates(on: device))
                guard plan.isApplicable else {
                    return .failure("Preset \"\(preset.name)\" has no applicable controls.", code: "preset_not_applicable")
                }
                return applyDirectPreset(plan, camera: camera, device: device, persistence: persistence)
            }

        case .savePreset(let name, let cameraQuery):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure("Preset name must not be empty.", code: "invalid_preset_name")
            }
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (camera, device)):
                let snapshot = readControlsSnapshot(camera: camera, device: device)
                var values: [String: Int] = [:]
                for control in snapshot.controls where !control.managedByAuto {
                    values[control.key] = control.currentValue
                }
                let ae = snapshot.autoModes.first { $0.key == UVCAutoControl.autoExposure.rawValue }
                let wb = snapshot.autoModes.first { $0.key == UVCAutoControl.autoWhiteBalance.rawValue }
                let af = snapshot.autoModes.first { $0.key == UVCAutoControl.autoFocus.rawValue }

                var presets = persistence.loadPresets(cameraID: camera.id)
                var preset: CameraPreset
                if let existingIdx = presets.firstIndex(where: {
                    $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }) {
                    preset = presets[existingIdx]
                    preset.values = values
                    preset.autoExposureEnabled = ae?.isSupported == true ? ae?.isEnabled : nil
                    preset.whiteBalanceAutoEnabled = wb?.isSupported == true ? wb?.isEnabled : nil
                    preset.focusAutoEnabled = af?.isSupported == true ? af?.isEnabled : nil
                    presets[existingIdx] = preset
                } else {
                    preset = CameraPreset(
                        name: trimmed,
                        values: values,
                        autoExposureEnabled: ae?.isSupported == true ? ae?.isEnabled : nil,
                        whiteBalanceAutoEnabled: wb?.isSupported == true ? wb?.isEnabled : nil,
                        focusAutoEnabled: af?.isSupported == true ? af?.isEnabled : nil
                    )
                    presets.append(preset)
                }
                persistence.savePresets(presets, cameraID: camera.id)
                persistence.saveDirectPresetID(preset.id, cameraID: camera.id)
                return .success(
                    "Saved preset \"\(preset.name)\" on \"\(camera.name)\".",
                    payload: .preset(summarizePreset(preset, isActive: true))
                )
            }

        case .cyclePreset(let favoritesOnly, let reverse, let cameraQuery):
            switch resolveCameraWithUVC(query: cameraQuery, from: cameras, persistence: persistence) {
            case .failure(let error):
                return error.response
            case .success(let (camera, device)):
                let presets = persistence.loadPresets(cameraID: camera.id)
                let autos = readAutoStates(on: device)
                let candidates = presets.filter {
                    (!favoritesOnly || $0.favorite == true) && DirectPresetPlan($0, device: device, autos: autos).isApplicable
                }
                let last = persistence.directPresetID(cameraID: camera.id)
                guard let chosen = CameraPreset.next(in: candidates, after: last, reverse: reverse) else {
                    return .failure("No applicable presets to cycle on \"\(camera.name)\".", code: "no_presets")
                }
                let plan = DirectPresetPlan(chosen, device: device, autos: autos)
                return applyDirectPreset(plan, camera: camera, device: device, persistence: persistence)
            }

        case .redo:
            return .failure("Redo requires the running MacWebcamController app.", code: "app_not_running")

        case .undo:
            return .failure("Undo requires the running MacWebcamController app.", code: "app_not_running")

        case .openWindow:
            return openViaURLScheme(command)
        }
    }

    // MARK: - Discovery & Matching

    private static func discoverCameras() -> [CameraInfo] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        let snapshots = session.devices.map { device in
            CameraManager.AVDeviceSnapshot(
                uniqueID: device.uniqueID,
                localizedName: device.localizedName,
                modelID: device.modelID,
                manufacturer: device.manufacturer,
                deviceTypeName: CameraManager.deviceTypeDescription(device.deviceType),
                transportType: device.transportType
            )
        }
        let discovery = UVCDeviceDiscovery.discoverDevicesWithDiagnostics()
        let uvcDevices = discovery.devices
        let candidates = uvcDevices.map {
            CameraMatchCandidate(name: $0.name, locationID: $0.locationID,
                                 vendorID: $0.vendorID, productID: $0.productID)
        }
        var infos = snapshots.map { snapshot in
            CameraManager.matchCameraFrom(
                snapshot: snapshot,
                uvcDevices: uvcDevices,
                candidates: candidates,
                discoverySummary: discovery.summary
            )
        }
        let counts = infos.compactMap { $0.uvcDevice }.reduce(into: [ObjectIdentifier: Int]()) {
            $0[ObjectIdentifier($1), default: 0] += 1
        }
        infos = infos.map { info in
            guard let device = info.uvcDevice, counts[ObjectIdentifier(device)] != 1 else { return info }
            return info.withUVCDevice(nil, usbConnectionStatus: .uvcMatchAmbiguous)
        }

        // If AVFoundation returned nothing (e.g., terminal process lacks camera TCC permission),
        // still expose raw IOKit UVC devices so direct hardware CLI commands remain usable!
        if infos.isEmpty && !uvcDevices.isEmpty {
            return uvcDevices.map { dev in
                CameraInfo(
                    id: dev.persistentIdentity ?? dev.identity,
                    name: dev.name,
                    modelID: String(format: "VID_%04X&PID_%04X", dev.vendorID, dev.productID),
                    manufacturer: dev.manufacturerName ?? "",
                    deviceTypeName: "External",
                    transportTypeName: "USB",
                    locationID: dev.locationID,
                    vendorID: dev.vendorID,
                    productID: dev.productID,
                    uvcDevice: dev
                )
            }
        }

        return infos
    }

    private static func selectDefaultCamera(
        from cameras: [CameraInfo],
        persistence: SettingsPersistence
    ) -> CameraInfo? {
        let last = persistence.loadLastSelectedCamera()
        if let physical = last.physicalID,
           let match = cameras.first(where: { $0.uvcDevice?.persistentIdentity == physical }) {
            return match
        }
        if let id = last.id, let match = cameras.first(where: { $0.id == id }) {
            return match
        }
        let uvcOnly = cameras.filter { $0.uvcDevice != nil }
        if uvcOnly.count == 1 { return uvcOnly.first }
        if cameras.count == 1 { return cameras.first }
        return uvcOnly.first ?? cameras.first
    }

    private static func resolveCamera(
        query: String?,
        from cameras: [CameraInfo],
        persistence: SettingsPersistence
    ) -> Result<CameraInfo, AutomationResponseError> {
        guard !cameras.isEmpty else {
            return .failure(AutomationResponseError(response: .failure("No cameras detected.", code: "no_camera")))
        }
        guard let query else {
            guard let chosen = selectDefaultCamera(from: cameras, persistence: persistence) else {
                return .failure(AutomationResponseError(response: .failure("No camera selected. Specify --camera <name-or-id>.", code: "no_camera")))
            }
            return .success(chosen)
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exactID = cameras.first(where: { $0.id == trimmed }) {
            return .success(exactID)
        }
        let exactName = cameras.filter {
            $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        if exactName.count == 1 { return .success(exactName[0]) }
        let partial = cameras.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        if partial.count == 1 { return .success(partial[0]) }
        if partial.count > 1 {
            return .failure(AutomationResponseError(response: .failure("Multiple cameras match '\(trimmed)': \(partial.map(\.name).joined(separator: ", ")).", code: "ambiguous_camera")))
        }
        return .failure(AutomationResponseError(response: .failure("Camera '\(trimmed)' not found.", code: "camera_not_found")))
    }

    private static func resolveCameraWithUVC(
        query: String?,
        from cameras: [CameraInfo],
        persistence: SettingsPersistence
    ) -> Result<(CameraInfo, any CameraControlling), AutomationResponseError> {
        switch resolveCamera(query: query, from: cameras, persistence: persistence) {
        case .failure(let error):
            return .failure(error)
        case .success(let camera):
            guard let device = camera.uvcDevice else {
                return .failure(AutomationResponseError(response: .failure("Camera \"\(camera.name)\" does not expose USB UVC controls.", code: "no_uvc_controls")))
            }
            return .success((camera, device))
        }
    }

    // MARK: - Direct Hardware Operations

    private typealias AutoStates = (ae: (Bool, Bool), wb: (Bool, Bool), af: (Bool, Bool))

    private static func readAutoStates(on device: any CameraControlling) -> AutoStates {
        let aeMode = device.cameraTerminalID != 0 ? (try? device.getAutoExposureMode()) : nil
        let aeSupported = device.isAutoExposureSupported || aeMode != nil
        let aeEnabled = aeMode.map { $0 != 1 } ?? false

        let wbMode = device.processingUnitID != 0 ? (try? device.getWhiteBalanceAuto()) : nil
        let wbSupported = device.isWhiteBalanceAutoSupported || wbMode != nil
        let wbEnabled = wbMode ?? false

        let afMode = device.cameraTerminalID != 0 ? (try? device.getFocusAuto()) : nil
        let afSupported = device.isFocusAutoSupported || afMode != nil
        let afEnabled = afMode ?? false

        return ((aeSupported, aeEnabled), (wbSupported, wbEnabled), (afSupported, afEnabled))
    }

    private static func readControlsSnapshot(camera: CameraInfo, device: any CameraControlling) -> AutomationControlsSnapshot {
        let autos = readAutoStates(on: device)
        var controls: [AutomationControlSummary] = []

        for control in UVCControl.allCases {
            let unitPresent = control.unitType == .processingUnit
                ? device.processingUnitID != 0
                : device.cameraTerminalID != 0
            guard unitPresent, device.isSupported(control) else { continue }
            guard let current = try? device.getValue(for: control),
                  let range = try? device.getRange(for: control, currentValue: current) else { continue }
            controls.append(AutomationControlSummary(
                key: control.rawValue,
                slug: control.cliName,
                displayName: control.displayName,
                currentValue: current,
                minimum: range.minimum,
                maximum: range.maximum,
                defaultValue: range.defaultValue,
                resolution: range.resolution,
                managedByAuto: control.isManagedAutomatically(
                    autoExposure: autos.ae.1,
                    autoWhiteBalance: autos.wb.1,
                    autoFocus: autos.af.1
                ),
                error: nil
            ))
        }

        let autoModes: [AutomationAutoModeSummary] = [
            AutomationAutoModeSummary(
                key: UVCAutoControl.autoExposure.rawValue,
                slug: UVCAutoControl.autoExposure.cliName,
                displayName: UVCAutoControl.autoExposure.displayName,
                isSupported: autos.ae.0,
                isEnabled: autos.ae.1
            ),
            AutomationAutoModeSummary(
                key: UVCAutoControl.autoWhiteBalance.rawValue,
                slug: UVCAutoControl.autoWhiteBalance.cliName,
                displayName: UVCAutoControl.autoWhiteBalance.displayName,
                isSupported: autos.wb.0,
                isEnabled: autos.wb.1
            ),
            AutomationAutoModeSummary(
                key: UVCAutoControl.autoFocus.rawValue,
                slug: UVCAutoControl.autoFocus.cliName,
                displayName: UVCAutoControl.autoFocus.displayName,
                isSupported: autos.af.0,
                isEnabled: autos.af.1
            )
        ]

        return AutomationControlsSnapshot(
            cameraID: camera.id,
            cameraName: camera.name,
            controls: controls,
            autoModes: autoModes
        )
    }

    private static func readSingleControl(_ control: UVCControl, from device: any CameraControlling) -> AutomationControlSummary? {
        let unitPresent = control.unitType == .processingUnit
            ? device.processingUnitID != 0
            : device.cameraTerminalID != 0
        guard unitPresent, device.isSupported(control),
              let current = try? device.getValue(for: control),
              let range = try? device.getRange(for: control, currentValue: current) else {
            return nil
        }
        let autos = readAutoStates(on: device)
        return AutomationControlSummary(
            key: control.rawValue,
            slug: control.cliName,
            displayName: control.displayName,
            currentValue: current,
            minimum: range.minimum,
            maximum: range.maximum,
            defaultValue: range.defaultValue,
            resolution: range.resolution,
            managedByAuto: control.isManagedAutomatically(
                autoExposure: autos.ae.1,
                autoWhiteBalance: autos.wb.1,
                autoFocus: autos.af.1
            ),
            error: nil
        )
    }

    private static func setSingleControl(
        _ control: UVCControl,
        spec: ControlValueSpec,
        disableAuto: Bool,
        camera: CameraInfo,
        device: any CameraControlling,
        persistence: SettingsPersistence
    ) -> AutomationResponse {
        guard let before = readSingleControl(control, from: device) else {
            return .failure("\(control.displayName) is not supported by this camera.", code: "unsupported_control")
        }
        if before.managedByAuto {
            guard disableAuto else {
                return .failure(
                    "\(control.displayName) is managed by an active automatic mode. Pass --disable-auto first.",
                    code: "auto_mode_locked"
                )
            }
            do {
                switch control {
                case .exposureAbsolute, .gain, .backlightCompensation:
                    try device.setAutoExposure(enabled: false)
                case .whiteBalanceTemperature:
                    try device.setWhiteBalanceAuto(false)
                case .focusAbsolute:
                    try device.setFocusAuto(false)
                default:
                    break
                }
            } catch {
                return .failure("Failed to disable auto mode: \(error.localizedDescription)", code: "hardware_error")
            }
        }

        let range = UVCControlRange(
            minimum: before.minimum,
            maximum: before.maximum,
            resolution: before.resolution,
            defaultValue: before.defaultValue
        )
        let target = spec.resolve(current: before.currentValue, range: range)
        do {
            let actual = try device.writeAndReadBack(target, for: control, cameraID: camera.id, persistence: persistence)
            let summary = AutomationControlSummary(
                key: control.rawValue,
                slug: control.cliName,
                displayName: control.displayName,
                currentValue: actual,
                minimum: range.minimum,
                maximum: range.maximum,
                defaultValue: range.defaultValue,
                resolution: range.resolution,
                managedByAuto: false,
                error: nil
            )
            return .success("Set \(control.displayName) to \(actual).", payload: .control(summary))
        } catch {
            return .failure("Failed to set \(control.displayName): \(error.localizedDescription)", code: "hardware_error")
        }
    }

    private static func setAutoModes(
        _ modes: [UVCAutoControl],
        action: AutoModeAction,
        on device: any CameraControlling
    ) -> AutomationResponse {
        let autos = readAutoStates(on: device)
        var results: [AutomationAutoModeSummary] = []
        var anySupported = false

        for mode in modes {
            let state: (Bool, Bool) = switch mode {
            case .autoExposure: autos.ae
            case .autoWhiteBalance: autos.wb
            case .autoFocus: autos.af
            }
            guard state.0 else {
                results.append(AutomationAutoModeSummary(
                    key: mode.rawValue, slug: mode.cliName, displayName: mode.displayName,
                    isSupported: false, isEnabled: false
                ))
                continue
            }
            anySupported = true
            let desired: Bool
            switch action {
            case .status: desired = state.1
            case .on:     desired = true
            case .off:    desired = false
            case .toggle: desired = !state.1
            }
            if action != .status {
                do {
                    switch mode {
                    case .autoExposure:     try device.setAutoExposure(enabled: desired)
                    case .autoWhiteBalance: try device.setWhiteBalanceAuto(desired)
                    case .autoFocus:        try device.setFocusAuto(desired)
                    }
                } catch {
                    return .failure("Failed to update \(mode.displayName): \(error.localizedDescription)", code: "hardware_error")
                }
            }
            results.append(AutomationAutoModeSummary(
                key: mode.rawValue, slug: mode.cliName, displayName: mode.displayName,
                isSupported: true, isEnabled: desired
            ))
        }

        guard anySupported else {
            return .failure("Requested automatic mode(s) are not supported by this camera.", code: "unsupported_auto_mode")
        }
        let desc = results.filter(\.isSupported).map { "\($0.displayName): \($0.isEnabled ? "On" : "Off")" }.joined(separator: ", ")
        return .success(desc, payload: .autoModes(results))
    }

    private static func executeDirectAutoLock(
        modes: [UVCAutoControl],
        settleMilliseconds: Int,
        camera: CameraInfo,
        device: any CameraControlling,
        persistence: SettingsPersistence
    ) -> AutomationResponse {
        let autos = readAutoStates(on: device)
        var targetModes: [UVCAutoControl] = []
        var skipped: [String] = []

        for mode in modes {
            let supported: Bool = switch mode {
            case .autoExposure:     autos.ae.0
            case .autoWhiteBalance: autos.wb.0
            case .autoFocus:        autos.af.0
            }
            if supported { targetModes.append(mode) } else { skipped.append(mode.cliName) }
        }
        guard !targetModes.isEmpty else {
            return .failure("This camera does not support any requested automatic modes.", code: "auto_lock_failed")
        }

        var result = AutoLockHardware(enabling: targetModes, on: device)
        let clampedMs = max(0, min(10_000, settleMilliseconds))
        if clampedMs > 0 && !result.enabled.isEmpty {
            Thread.sleep(forTimeInterval: Double(clampedMs) / 1000.0)
        }

        let supported = Set(UVCControl.allCases.filter { device.isSupported($0) })
        result.finish(on: device, cameraID: camera.id, persistence: persistence, supported: supported)
        return AutomationAutoLockSummary(
            cameraID: camera.id,
            cameraName: camera.name,
            settleMilliseconds: clampedMs,
            lockedModes: result.entries,
            skippedModes: skipped,
            errors: result.errors
        ).response
    }

    private static func matchPreset(query: String, in presets: [CameraPreset]) -> CameraPreset? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: trimmed),
           let byID = presets.first(where: { $0.id == uuid }) {
            return byID
        }
        if let exact = presets.first(where: {
            $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            return exact
        }
        let partial = presets.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        return partial.count == 1 ? partial[0] : nil
    }

    /// Compute applicable writes without changing the camera while filtering the library.
    private struct DirectPresetPlan {
        let preset: CameraPreset
        var modes: [(UVCAutoControl, Bool)] = []
        var values: [(UVCControl, Int)] = []
        var isApplicable: Bool { !modes.isEmpty || !values.isEmpty }

        init(_ preset: CameraPreset, device: any CameraControlling, autos: AutoStates) {
            self.preset = preset
            let scope = preset.scope
            var ae = autos.ae.1, wb = autos.wb.1, af = autos.af.1
            if scope.contains(.exposure), autos.ae.0, let enabled = preset.autoExposureEnabled {
                modes.append((.autoExposure, enabled))
                ae = enabled
            }
            if scope.contains(.whiteBalance), autos.wb.0, let enabled = preset.whiteBalanceAutoEnabled {
                modes.append((.autoWhiteBalance, enabled))
                wb = enabled
            }
            if scope.contains(.focus), autos.af.0, let enabled = preset.focusAutoEnabled {
                modes.append((.autoFocus, enabled))
                af = enabled
            }
            for control in preset.includedControls {
                guard let value = preset.values[control.rawValue], device.isSupported(control),
                      !control.isManagedAutomatically(autoExposure: ae, autoWhiteBalance: wb, autoFocus: af)
                else { continue }
                values.append((control, value))
            }
        }
    }

    private static func applyDirectPreset(
        _ plan: DirectPresetPlan,
        camera: CameraInfo,
        device: any CameraControlling,
        persistence: SettingsPersistence
    ) -> AutomationResponse {
        var errors: [String] = []
        var blocked: Set<UVCControl> = []
        for (mode, enabled) in plan.modes {
            do {
                try device.setAutoMode(mode, enabled: enabled)
            } catch {
                errors.append("\(mode.displayName): \(error.localizedDescription)")
                blocked.formUnion(mode.managedControls)
            }
        }
        for (control, desired) in plan.values where !blocked.contains(control) {
            do {
                let range = try device.getRange(for: control)
                _ = try device.writeAndReadBack(range.normalized(desired), for: control,
                                                cameraID: camera.id, persistence: persistence)
            } catch {
                errors.append("\(control.displayName): \(error.localizedDescription)")
            }
        }
        if !errors.isEmpty {
            return .failure(errors.joined(separator: "\n"), code: "hardware_error")
        }
        persistence.saveDirectPresetID(plan.preset.id, cameraID: camera.id)
        return .success(
            "Applied preset \"\(plan.preset.name)\" on \"\(camera.name)\".",
            payload: .preset(summarizePreset(plan.preset, isActive: true))
        )
    }

    private static func summarizePreset(_ preset: CameraPreset, isActive: Bool = false) -> AutomationPresetSummary {
        AutomationPresetSummary(
            id: preset.id,
            name: preset.name,
            icon: preset.icon ?? "camera",
            tint: (preset.tint ?? .blue).rawValue,
            favorite: preset.favorite == true,
            isDefault: preset.isDefault == true,
            shortcut: preset.shortcut,
            isActive: isActive,
            isModified: false,
            canApply: true,
            groups: preset.scope.map(\.rawValue).sorted()
        )
    }

    private static func openViaURLScheme(_ command: AutomationCommand) -> AutomationResponse {
        guard let url = AutomationURLScheme.url(for: command) else {
            return .failure("Could not construct URL for open command.", code: "invalid_url")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [url.absoluteString]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
                ? .success("Opened \(url.absoluteString).")
                : .failure("Failed to open MacWebcamController via URL scheme.", code: "open_failed")
        } catch {
            return .failure("Failed to invoke open: \(error.localizedDescription)", code: "open_failed")
        }
    }
}
