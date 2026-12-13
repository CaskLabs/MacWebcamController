import Foundation

/// Central `@MainActor` automation command engine shared across Apple Shortcuts (App Intents),
/// custom URL scheme, local IPC (`mwc` CLI), global shortcuts, and menu bar quick actions.
@MainActor
final class CameraAutomationService {
    private let viewModel: CameraViewModel
    private let camerasProvider: @MainActor () -> [CameraInfo]
    private let ensureReadyHandler: @MainActor () async -> Void
    private let openWindowHandler: @MainActor (AppWindowTarget) -> Void
    private let defaults: UserDefaults

    /// Callback invoked after presets or camera state changes via automation (e.g. to refresh widgets).
    var onStateChanged: (@MainActor () -> Void)?

    /// Shared runtime instance wired by `AppDelegate` (and swappable in unit tests).
    static var shared: CameraAutomationService?

    init(
        viewModel: CameraViewModel,
        camerasProvider: @escaping @MainActor () -> [CameraInfo],
        ensureReady: @escaping @MainActor () async -> Void = {},
        openWindow: @escaping @MainActor (AppWindowTarget) -> Void = { _ in },
        defaults: UserDefaults = .standard
    ) {
        self.viewModel = viewModel
        self.camerasProvider = camerasProvider
        self.ensureReadyHandler = ensureReady
        self.openWindowHandler = openWindow
        self.defaults = defaults
    }

    convenience init(
        cameraManager: CameraManager,
        viewModel: CameraViewModel,
        openWindow: @escaping @MainActor (AppWindowTarget) -> Void,
        defaults: UserDefaults = .standard
    ) {
        self.init(
            viewModel: viewModel,
            camerasProvider: { cameraManager.cameras },
            ensureReady: {
                await cameraManager.waitForInitialDiscovery()
                if viewModel.isLoading {
                    await viewModel.waitUntilLoaded()
                }
            },
            openWindow: openWindow,
            defaults: defaults
        )
    }

    var urlSchemeEnabled: Bool {
        if defaults.object(forKey: AutomationURLScheme.urlSchemeEnabledDefaultsKey) == nil {
            return true
        }
        return defaults.bool(forKey: AutomationURLScheme.urlSchemeEnabledDefaultsKey)
    }

    // MARK: - Command Dispatch

    func execute(_ command: AutomationCommand) async -> AutomationResponse {
        switch command {
        case .openWindow(let target):
            openWindowHandler(target)
            return .success("Opened \(target.rawValue).")

        case .status:
            await ensureReadyHandler()
            return buildStatusResponse()

        case .listCameras:
            await ensureReadyHandler()
            let cameras = currentCameras()
            let summaries = cameras.map { summarizeCamera($0) }
            let message = summaries.isEmpty
                ? "No cameras detected."
                : "Found \(summaries.count) camera\(summaries.count == 1 ? "" : "s")."
            return .success(message, payload: .cameras(summaries))

        case .selectCamera(let query):
            await ensureReadyHandler()
            switch await resolveAndSelectCamera(query: query) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                onStateChanged?()
                return .success("Selected camera \"\(camera.name)\".", payload: .camera(summarizeCamera(camera)))
            }

        case .listControls(let cameraQuery):
            await ensureReadyHandler()
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                let snapshot = buildControlsSnapshot(for: camera)
                return .success(
                    "\(snapshot.controls.count) control\(snapshot.controls.count == 1 ? "" : "s") supported on \"\(camera.name)\".",
                    payload: .controls(snapshot)
                )
            }

        case .getControl(let controlQuery, let cameraQuery):
            await ensureReadyHandler()
            guard let control = UVCControl.resolve(controlQuery) else {
                return .failure("Unknown control '\(controlQuery)'.", code: "unknown_control")
            }
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success:
                guard let state = viewModel.controls[control], state.isSupported else {
                    return .failure("\(control.displayName) is not supported by this camera.", code: "unsupported_control")
                }
                let summary = summarizeControl(control, state: state)
                return .success("\(control.displayName): \(summary.currentValue)", payload: .control(summary))
            }

        case .setControl(let controlQuery, let spec, let disableAuto, let cameraQuery):
            await ensureReadyHandler()
            guard let control = UVCControl.resolve(controlQuery) else {
                return .failure("Unknown control '\(controlQuery)'.", code: "unknown_control")
            }
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success:
                return await executeSetControl(control, spec: spec, disableAuto: disableAuto)
            }

        case .resetControl(let controlQuery, let cameraQuery):
            await ensureReadyHandler()
            guard let control = UVCControl.resolve(controlQuery) else {
                return .failure("Unknown control '\(controlQuery)'.", code: "unknown_control")
            }
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success:
                guard let state = viewModel.controls[control], state.isSupported else {
                    return .failure("\(control.displayName) is not supported by this camera.", code: "unsupported_control")
                }
                if isManagedByAuto(control) {
                    return .failure(
                        "\(control.displayName) is managed by an active automatic mode. Disable auto mode first.",
                        code: "auto_mode_locked"
                    )
                }
                viewModel.resetControl(control)
                await settleIO()
                let updated = viewModel.controls[control] ?? state
                if let err = updated.error {
                    return .failure(err, code: "hardware_error")
                }
                onStateChanged?()
                return .success(
                    "Reset \(control.displayName) to default (\(updated.currentValue)).",
                    payload: .control(summarizeControl(control, state: updated))
                )
            }

        case .resetAll(let cameraQuery):
            await ensureReadyHandler()
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                guard viewModel.hasSupportedControls else {
                    return .failure("No controllable UVC settings available on \"\(camera.name)\".", code: "no_uvc_controls")
                }
                viewModel.resetToDefaults()
                await settleIO()
                onStateChanged?()
                return .success(
                    "Reset supported manual controls on \"\(camera.name)\" to device defaults.",
                    payload: .controls(buildControlsSnapshot(for: camera))
                )
            }

        case .setAutoMode(let modeStrings, let action, let cameraQuery):
            await ensureReadyHandler()
            var modes: [UVCAutoControl] = []
            for raw in modeStrings {
                guard let resolved = UVCAutoControl.resolveList(raw) else {
                    return .failure("Unknown auto mode '\(raw)'.", code: "unknown_auto_mode")
                }
                for m in resolved where !modes.contains(m) {
                    modes.append(m)
                }
            }
            guard !modes.isEmpty else {
                return .failure("Specify an auto mode: exposure, white-balance, focus, or all.", code: "missing_auto_mode")
            }
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success:
                return await executeSetAutoModes(modes, action: action)
            }

        case .autoLock(let modeStrings, let settleMilliseconds, let cameraQuery):
            await ensureReadyHandler()
            var requestedModes: [UVCAutoControl]?
            if let modeStrings, !modeStrings.isEmpty {
                var parsed: [UVCAutoControl] = []
                for raw in modeStrings {
                    guard let resolved = UVCAutoControl.resolveList(raw) else {
                        return .failure("Unknown auto mode '\(raw)'.", code: "unknown_auto_mode")
                    }
                    for m in resolved where !parsed.contains(m) {
                        parsed.append(m)
                    }
                }
                requestedModes = parsed
            }
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success:
                let result = await viewModel.autoLock(modes: requestedModes, settleMilliseconds: settleMilliseconds)
                switch result {
                case .success(let summary):
                    onStateChanged?()
                    let modeList = summary.lockedModes.map(\.mode).joined(separator: ", ")
                    let msg = summary.lockedModes.isEmpty
                        ? "Auto Adjust & Lock completed with no modes locked."
                        : "Auto Adjust & Lock locked \(modeList) on \"\(summary.cameraName)\"."
                    return .success(msg, payload: .autoLock(summary))
                case .failure(let error):
                    return .failure(error.localizedDescription, code: "auto_lock_failed")
                }
            }

        case .listPresets(let cameraQuery):
            await ensureReadyHandler()
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                let list = viewModel.presets.map { summarizePreset($0) }
                let msg = list.isEmpty
                    ? "No presets saved for \"\(camera.name)\"."
                    : "\(list.count) preset\(list.count == 1 ? "" : "s") on \"\(camera.name)\"."
                return .success(msg, payload: .presets(list))
            }

        case .applyPreset(let query, let cameraQuery):
            await ensureReadyHandler()
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                switch resolvePreset(query: query, in: viewModel.presets) {
                case .failure(let error):
                    return error.response
                case .success(let preset):
                    guard viewModel.canApply(preset) else {
                        return .failure(
                            "Preset \"\(preset.name)\" has no controls supported by \"\(camera.name)\".",
                            code: "preset_not_applicable"
                        )
                    }
                    viewModel.applyPreset(preset)
                    await settleIO()
                    onStateChanged?()
                    return .success(
                        "Applied preset \"\(preset.name)\" on \"\(camera.name)\".",
                        payload: .preset(summarizePreset(preset))
                    )
                }
            }

        case .savePreset(let rawName, let cameraQuery):
            await ensureReadyHandler()
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure("Preset name must not be empty.", code: "invalid_preset_name")
            }
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                guard !viewModel.availableGroups.isEmpty else {
                    return .failure("No controllable settings available to save on \"\(camera.name)\".", code: "no_uvc_controls")
                }
                let existing = viewModel.presets.first {
                    $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }
                let draft = existing ?? CameraPreset(name: trimmed, values: [:])
                viewModel.savePreset(draft, capture: true)
                onStateChanged?()
                if let saved = viewModel.presets.first(where: { $0.id == draft.id }) {
                    let verb = existing == nil ? "Saved" : "Updated"
                    return .success(
                        "\(verb) preset \"\(saved.name)\" on \"\(camera.name)\".",
                        payload: .preset(summarizePreset(saved))
                    )
                }
                return .failure("Could not save preset \"\(trimmed)\".", code: "save_preset_failed")
            }

        case .cyclePreset(let favoritesOnly, let reverse, let cameraQuery):
            await ensureReadyHandler()
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                guard let applied = viewModel.cyclePreset(favoritesOnly: favoritesOnly, reverse: reverse) else {
                    let scope = favoritesOnly ? "favorite presets" : "presets"
                    return .failure("No applicable \(scope) found on \"\(camera.name)\".", code: "no_presets")
                }
                await settleIO()
                onStateChanged?()
                return .success(
                    "Applied preset \"\(applied.name)\" on \"\(camera.name)\".",
                    payload: .preset(summarizePreset(applied))
                )
            }

        case .undo(let cameraQuery):
            await ensureReadyHandler()
            switch await resolveAndSelectCamera(query: cameraQuery) {
            case .failure(let error):
                return error.response
            case .success(let camera):
                guard viewModel.undoSnapshot != nil else {
                    return .failure("Nothing to undo on \"\(camera.name)\".", code: "nothing_to_undo")
                }
                viewModel.undoCameraChange()
                await settleIO()
                onStateChanged?()
                return .success(
                    "Undid last camera change on \"\(camera.name)\".",
                    payload: .controls(buildControlsSnapshot(for: camera))
                )
            }
        }
    }

    // MARK: - Helpers for App Intents & Direct Callers

    func currentCameras() -> [CameraInfo] {
        let discovered = camerasProvider()
        if !discovered.isEmpty { return discovered }
        if let selected = viewModel.selectedCamera { return [selected] }
        return []
    }

    func allPresetsAcrossCameras() -> [(cameraID: String, cameraName: String, preset: CameraPreset)] {
        let cameras = currentCameras()
        var results: [(String, String, CameraPreset)] = []
        var seenCameraIDs: Set<String> = []

        if let selected = viewModel.selectedCamera {
            seenCameraIDs.insert(selected.id)
            for preset in viewModel.presets {
                results.append((selected.id, selected.name, preset))
            }
        }
        for camera in cameras where !seenCameraIDs.contains(camera.id) {
            seenCameraIDs.insert(camera.id)
            for preset in viewModel.persistence.loadPresets(cameraID: camera.id) {
                results.append((camera.id, camera.name, preset))
            }
        }
        return results
    }

    // MARK: - Private Execution Helpers

    private func executeSetControl(
        _ control: UVCControl,
        spec: ControlValueSpec,
        disableAuto: Bool
    ) async -> AutomationResponse {
        guard let state = viewModel.controls[control], state.isSupported else {
            return .failure("\(control.displayName) is not supported by this camera.", code: "unsupported_control")
        }

        if isManagedByAuto(control) {
            guard disableAuto else {
                return .failure(
                    "\(control.displayName) is managed by an active automatic mode. Pass --disable-auto or disable auto mode first.",
                    code: "auto_mode_locked"
                )
            }
            switch control {
            case .exposureAbsolute, .gain, .backlightCompensation:
                viewModel.setAutoExposure(false)
            case .whiteBalanceTemperature:
                viewModel.setWhiteBalanceAuto(false)
            case .focusAbsolute:
                viewModel.setFocusAuto(false)
            default:
                break
            }
            await settleIO()
            if isManagedByAuto(control) {
                return .failure(
                    "Could not disable automatic mode for \(control.displayName).",
                    code: "auto_mode_locked"
                )
            }
        }

        let target = spec.resolve(current: state.currentValue, range: state.range)
        viewModel.setValue(target, for: control)
        await settleIO()

        let updated = viewModel.controls[control] ?? state
        if let error = updated.error {
            return .failure(error, code: "hardware_error")
        }
        onStateChanged?()
        return .success(
            "Set \(control.displayName) to \(updated.currentValue).",
            payload: .control(summarizeControl(control, state: updated))
        )
    }

    private func executeSetAutoModes(
        _ modes: [UVCAutoControl],
        action: AutoModeAction
    ) async -> AutomationResponse {
        var appliedAny = false
        var unsupportedNames: [String] = []

        for mode in modes {
            let (supported, current) = autoState(for: mode)
            guard supported else {
                unsupportedNames.append(mode.displayName)
                continue
            }
            appliedAny = true
            switch action {
            case .status:
                break
            case .on:
                setAuto(mode, enabled: true)
            case .off:
                setAuto(mode, enabled: false)
            case .toggle:
                setAuto(mode, enabled: !current)
            }
        }

        guard appliedAny else {
            return .failure(
                "Requested automatic mode(s) not supported by this camera (\(unsupportedNames.joined(separator: ", "))).",
                code: "unsupported_auto_mode"
            )
        }

        if action != .status {
            await settleIO()
            onStateChanged?()
        }

        let summaries = modes.map { summarizeAutoMode($0) }
        let description = summaries
            .filter(\.isSupported)
            .map { "\($0.displayName): \($0.isEnabled ? "On" : "Off")" }
            .joined(separator: ", ")
        return .success(description, payload: .autoModes(summaries))
    }

    private func autoState(for mode: UVCAutoControl) -> (supported: Bool, enabled: Bool) {
        switch mode {
        case .autoExposure:     (viewModel.autoExposureSupported, viewModel.autoExposureEnabled)
        case .autoWhiteBalance: (viewModel.whiteBalanceAutoSupported, viewModel.whiteBalanceAutoEnabled)
        case .autoFocus:        (viewModel.focusAutoSupported, viewModel.focusAutoEnabled)
        }
    }

    private func setAuto(_ mode: UVCAutoControl, enabled: Bool) {
        switch mode {
        case .autoExposure:     viewModel.setAutoExposure(enabled)
        case .autoWhiteBalance: viewModel.setWhiteBalanceAuto(enabled)
        case .autoFocus:        viewModel.setFocusAuto(enabled)
        }
    }

    private func isManagedByAuto(_ control: UVCControl) -> Bool {
        control.isManagedAutomatically(
            autoExposure: viewModel.autoExposureEnabled,
            autoWhiteBalance: viewModel.whiteBalanceAutoEnabled,
            autoFocus: viewModel.focusAutoEnabled
        )
    }

    private func settleIO() async {
        await viewModel.drainIOQueue()
        // Allow MainActor Tasks enqueued at the end of ioQueue operations (e.g. error readbacks) to run.
        await Task.yield()
    }

    private func resolveAndSelectCamera(query: String?) async -> Result<CameraInfo, AutomationResponseError> {
        let cameras = currentCameras()

        if let query {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .failure(AutomationResponseError(response: .failure("Camera name or ID must not be empty.", code: "invalid_camera")))
            }
            guard !cameras.isEmpty else {
                return .failure(AutomationResponseError(response: .failure("No cameras are currently connected.", code: "no_camera")))
            }
            let matched: CameraInfo
            if let exactID = cameras.first(where: { $0.id == trimmed }) {
                matched = exactID
            } else {
                let exactName = cameras.filter {
                    $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }
                if exactName.count == 1 {
                    matched = exactName[0]
                } else if exactName.count > 1 {
                    let names = exactName.map(\.name).joined(separator: ", ")
                    return .failure(AutomationResponseError(response: .failure("Multiple cameras match '\(trimmed)': \(names). Use a camera ID instead.", code: "ambiguous_camera")))
                } else {
                    let partial = cameras.filter {
                        $0.name.localizedCaseInsensitiveContains(trimmed)
                    }
                    if partial.count == 1 {
                        matched = partial[0]
                    } else if partial.count > 1 {
                        let names = partial.map(\.name).joined(separator: ", ")
                        return .failure(AutomationResponseError(response: .failure("Multiple cameras match '\(trimmed)': \(names).", code: "ambiguous_camera")))
                    } else {
                        return .failure(AutomationResponseError(response: .failure("Camera '\(trimmed)' not found.", code: "camera_not_found")))
                    }
                }
            }

            if viewModel.selectedCamera?.id != matched.id {
                viewModel.selectCamera(matched)
            }
            if viewModel.isLoading {
                await viewModel.waitUntilLoaded()
            }
            return .success(matched)
        }

        if let selected = viewModel.selectedCamera {
            if viewModel.isLoading {
                await viewModel.waitUntilLoaded()
            }
            return .success(selected)
        }

        if let singleUVC = cameras.first(where: { $0.uvcDevice != nil }),
           cameras.filter({ $0.uvcDevice != nil }).count == 1 {
            viewModel.selectCamera(singleUVC)
            if viewModel.isLoading {
                await viewModel.waitUntilLoaded()
            }
            return .success(singleUVC)
        }

        if cameras.count == 1, let only = cameras.first {
            viewModel.selectCamera(only)
            if viewModel.isLoading {
                await viewModel.waitUntilLoaded()
            }
            return .success(only)
        }

        return .failure(AutomationResponseError(response: .failure("No camera is selected. Specify --camera <name-or-id> or select one in the app.", code: "no_camera")))
    }

    private func resolvePreset(
        query: String,
        in presets: [CameraPreset]
    ) -> Result<CameraPreset, AutomationResponseError> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(AutomationResponseError(response: .failure("Preset name or ID must not be empty.", code: "invalid_preset")))
        }
        if let uuid = UUID(uuidString: trimmed),
           let byID = presets.first(where: { $0.id == uuid }) {
            return .success(byID)
        }
        let exact = presets.filter {
            $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        if exact.count == 1 {
            return .success(exact[0])
        }
        if exact.count > 1 {
            return .failure(AutomationResponseError(response: .failure("Multiple presets named '\(trimmed)'. Use the preset UUID instead.", code: "ambiguous_preset")))
        }
        let partial = presets.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        if partial.count == 1 {
            return .success(partial[0])
        }
        if partial.count > 1 {
            let names = partial.map(\.name).joined(separator: ", ")
            return .failure(AutomationResponseError(response: .failure("Multiple presets match '\(trimmed)': \(names).", code: "ambiguous_preset")))
        }
        return .failure(AutomationResponseError(response: .failure("Preset '\(trimmed)' not found.", code: "preset_not_found")))
    }

    // MARK: - DTO Builders

    private func buildStatusResponse() -> AutomationResponse {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.4.0"
        let cameras = currentCameras()
        let status = AutomationAppStatus(
            appVersion: version,
            ipcConnected: true,
            selectedCameraID: viewModel.selectedCamera?.id,
            selectedCameraName: viewModel.selectedCamera?.name,
            cameraCount: cameras.count,
            activePresetName: viewModel.activePreset?.name,
            activePresetModified: viewModel.activePresetModified,
            urlSchemeEnabled: urlSchemeEnabled
        )
        let summaryText = viewModel.selectedCamera.map { "Selected camera: \($0.name)" } ?? "No camera selected"
        return .success(summaryText, payload: .status(status))
    }

    private func summarizeCamera(_ camera: CameraInfo) -> AutomationCameraSummary {
        let presetCount = (camera.id == viewModel.selectedCamera?.id)
            ? viewModel.presets.count
            : viewModel.persistence.loadPresets(cameraID: camera.id).count
        return AutomationCameraSummary(
            id: camera.id,
            name: camera.name,
            manufacturer: camera.resolvedManufacturer,
            vendorID: camera.resolvedVendorID,
            productID: camera.resolvedProductID,
            isUVCReady: camera.uvcDevice != nil,
            isSelected: camera.id == viewModel.selectedCamera?.id,
            presetCount: presetCount
        )
    }

    private func buildControlsSnapshot(for camera: CameraInfo) -> AutomationControlsSnapshot {
        let controls = UVCControl.allCases.compactMap { control -> AutomationControlSummary? in
            guard let state = viewModel.controls[control], state.isSupported else { return nil }
            return summarizeControl(control, state: state)
        }
        let autoModes = UVCAutoControl.allCases.map { summarizeAutoMode($0) }
        return AutomationControlsSnapshot(
            cameraID: camera.id,
            cameraName: camera.name,
            controls: controls,
            autoModes: autoModes
        )
    }

    private func summarizeControl(_ control: UVCControl, state: ControlState) -> AutomationControlSummary {
        AutomationControlSummary(
            key: control.rawValue,
            slug: control.cliName,
            displayName: control.displayName,
            currentValue: state.currentValue,
            minimum: state.minimum,
            maximum: state.maximum,
            defaultValue: state.defaultValue,
            resolution: state.resolution,
            managedByAuto: isManagedByAuto(control),
            error: state.error
        )
    }

    private func summarizeAutoMode(_ mode: UVCAutoControl) -> AutomationAutoModeSummary {
        let (supported, enabled) = autoState(for: mode)
        return AutomationAutoModeSummary(
            key: mode.rawValue,
            slug: mode.cliName,
            displayName: mode.displayName,
            isSupported: supported,
            isEnabled: enabled
        )
    }

    private func summarizePreset(_ preset: CameraPreset) -> AutomationPresetSummary {
        AutomationPresetSummary(
            id: preset.id,
            name: preset.name,
            icon: preset.icon ?? "camera",
            tint: (preset.tint ?? .blue).rawValue,
            favorite: preset.favorite == true,
            isDefault: preset.isDefault == true,
            shortcut: preset.shortcut,
            isActive: viewModel.activePresetID == preset.id,
            isModified: viewModel.activePresetID == preset.id && viewModel.activePresetModified,
            canApply: viewModel.canApply(preset),
            groups: preset.scope.map(\.rawValue).sorted()
        )
    }
}
