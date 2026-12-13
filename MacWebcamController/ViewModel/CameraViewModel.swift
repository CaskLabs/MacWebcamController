import Foundation
import Observation

/// Bridges UVC camera hardware state to SwiftUI.
/// All IOKit I/O is dispatched on a dedicated serial queue; UI state is updated on the main actor.
@Observable
@MainActor
final class CameraViewModel {
    var selectedCamera: CameraInfo?
    var selectedCameraID: String?
    var showingSettings: Bool = false
    /// Tracks the last explicitly selected camera so it can be auto-reselected on reconnect.
    /// A serial-backed identity permits safe reselection across USB ports.
    private(set) var lastSelectedCameraID: String?
    private(set) var lastSelectedCameraName: String?
    private(set) var lastSelectedPhysicalCameraID: String?
    var controls: [UVCControl: ControlState] = [:]
    private(set) var supportedControls: Set<UVCControl> = []
    private(set) var hasSupportedControls: Bool = false
    var errorMessage: String?
    var isLoading: Bool = false
    var isAutoLocking: Bool = false

    // Auto-mode state
    var autoExposureEnabled: Bool = false
    var autoExposureSupported: Bool = false
    var whiteBalanceAutoEnabled: Bool = false
    var whiteBalanceAutoSupported: Bool = false
    var focusAutoEnabled: Bool = false
    var focusAutoSupported: Bool = false

    var hasAnyAutoModeSupported: Bool {
        autoExposureSupported || whiteBalanceAutoSupported || focusAutoSupported
    }

    // Presets
    var presets: [CameraPreset] = []
    var activePresetID: UUID?
    var undoSnapshot: (settings: CameraPreset, activeID: UUID?)?
    var lastManualChange: (control: UVCControl, at: ContinuousClock.Instant)?
    var applyingSnapshot = false
    let presetSync = PresetSync()
    var unavailableShortcuts: Set<Int> = []

    // Diagnostics: runtime failed UVC requests
    private(set) var failedControlRequests: [FailedControlRequest] = []

    @ObservationIgnored private let controlBoxes: [UVCControl: ControlStateBox]
    @ObservationIgnored private let ioQueue: DispatchQueue
    @ObservationIgnored private let capabilityCache = DeviceCapabilityCache()
    @ObservationIgnored private let writeCoalescer = WriteCoalescer()
    @ObservationIgnored private let failureLog = ControlFailureLog()

    @ObservationIgnored private var loadRequest: CameraLoadRequest?
    @ObservationIgnored private var loadWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored let persistence: SettingsPersistence
    @ObservationIgnored private var potentiallyDriftedControls: Set<UVCControl> = []

    init(persistence: SettingsPersistence = SettingsPersistence(),
         ioQueue: DispatchQueue = DispatchQueue(label: "com.macwebcamcontroller.uvc", qos: .userInitiated)) {
        self.ioQueue = ioQueue
        self.persistence = persistence
        self.controlBoxes = Dictionary(uniqueKeysWithValues:
            UVCControl.allCases.map { ($0, ControlStateBox()) }
        )
        let (savedID, savedName, physicalID) = persistence.loadLastSelectedCamera()
        self.lastSelectedCameraID = savedID
        self.lastSelectedCameraName = savedName
        self.lastSelectedPhysicalCameraID = physicalID
        resetControls()
    }

    func controlBox(for control: UVCControl) -> ControlStateBox {
        controlBoxes[control] ?? ControlStateBox()
    }

    func failedRequests(for cameraID: String) -> [FailedControlRequest] {
        failedControlRequests.filter { $0.cameraID == cameraID }
    }

    func clearFailedControlRequests(for cameraID: String? = nil) {
        failedControlRequests = failureLog.clear(for: cameraID)
    }

    /// Dispatches diagnostic hardware work on the same serial UVC I/O queue as regular controls.
    func runOnIOQueue(_ work: @escaping @Sendable () -> Void) {
        ioQueue.async(execute: work)
    }

    nonisolated private func recordFailure(_ entry: FailedControlRequest) {
        failureLog.record(entry)
        Task { @MainActor [weak self] in
            // A clear may have happened since the I/O queue recorded this request.
            guard let self else { return }
            self.failedControlRequests = self.failureLog.entries()
        }
    }

    // MARK: - Camera Selection

    func selectCamera(_ camera: CameraInfo?, bypassCache: Bool = false) {
        loadRequest?.cancel()
        writeCoalescer.invalidateAll()
        let request = CameraLoadRequest()
        loadRequest = request
        isLoading = false
        if let camera {
            lastSelectedCameraID = camera.id
            lastSelectedCameraName = camera.name
            lastSelectedPhysicalCameraID = camera.uvcDevice?.persistentIdentity
            persistence.saveLastSelectedCamera(id: camera.id, name: camera.name,
                                               physicalID: lastSelectedPhysicalCameraID)
        }
        selectedCamera = camera
        selectedCameraID = camera?.id
        errorMessage = nil
        resetControls()
        autoExposureEnabled = false
        autoExposureSupported = false
        whiteBalanceAutoEnabled = false
        whiteBalanceAutoSupported = false
        focusAutoEnabled = false
        focusAutoSupported = false

        activePresetID = nil
        undoSnapshot = nil
        lastManualChange = nil
        presets = camera.map { persistence.loadPresets(cameraID: $0.id) } ?? []

        presetSync.select(camera?.id, model: self)

        guard let camera, let device = camera.uvcDevice else {
            #if DEBUG
            print("[ViewModel] selectCamera: no UVC device for '\(camera?.name ?? "nil")'")
            #endif
            resumeLoadWaiters()
            return
        }

        #if DEBUG
        print("[ViewModel] selectCamera: '\(camera.name)' PU:\(device.processingUnitID) CT:\(device.cameraTerminalID) puControls:0x\(String(device.supportedPUControls, radix: 16)) ctControls:0x\(String(device.supportedCTControls, radix: 16))")
        #endif
        isLoading = true
        let cameraID = camera.id
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.loadControls(from: device, cameraID: cameraID, request: request, bypassCache: bypassCache, applyDefault: !bypassCache)
        }
    }

    func reloadControls() {
        selectCamera(selectedCamera, bypassCache: true)
    }

    // MARK: - Control Loading

    private func resetControls() {
        let empty = ControlState()
        var resetMap: [UVCControl: ControlState] = [:]
        resetMap.reserveCapacity(UVCControl.allCases.count)
        for control in UVCControl.allCases {
            resetMap[control] = empty
            if let box = controlBoxes[control], box.state != empty {
                box.state = empty
            }
        }
        controls = resetMap
        potentiallyDriftedControls.removeAll(keepingCapacity: true)
        if !supportedControls.isEmpty { supportedControls = [] }
        if hasSupportedControls { hasSupportedControls = false }
    }

    private func applyLoadedControls(_ loadedControls: [UVCControl: ControlState]) {
        var supported: Set<UVCControl> = []
        supported.reserveCapacity(loadedControls.count)
        for control in UVCControl.allCases {
            let state = loadedControls[control] ?? ControlState()
            if state.isSupported {
                supported.insert(control)
            }
            if let box = controlBoxes[control], box.state != state {
                box.state = state
            }
        }
        controls = loadedControls
        if supportedControls != supported { supportedControls = supported }
        let hasAny = !supported.isEmpty
        if hasSupportedControls != hasAny { hasSupportedControls = hasAny }
    }

    private func updateSingleControl(_ control: UVCControl, value: Int? = nil, error: String?? = nil) {
        guard var state = controls[control] else { return }
        if let value { state.currentValue = value }
        if let error { state.error = error }
        controls[control] = state
        if let box = controlBoxes[control], box.state != state {
            box.state = state
        }
    }

    /// Reads all control values and ranges from the UVC device (runs on ioQueue).
    nonisolated private func loadControls(
        from device: any CameraControlling,
        cameraID: String,
        request: CameraLoadRequest,
        bypassCache: Bool = false,
        applyDefault: Bool,
        retryCount: Int = 0
    ) {
        var updated: [UVCControl: ControlState] = [:]
        updated.reserveCapacity(UVCControl.allCases.count)

        guard !request.isCancelled else { return }

        let deviceIdentity = device.identity
        var cached = bypassCache ? nil : capabilityCache.entry(for: deviceIdentity)
        if cached == nil, !bypassCache, let persistedRanges = persistence.loadRanges(forDeviceIdentity: deviceIdentity) {
            cached = DeviceCapabilityCache.Entry(ranges: persistedRanges)
        }
        var workingRanges = cached?.ranges ?? [:]
        var rangesChanged = false

        // Probe directly as well: some cameras omit valid descriptor capability bits.
        // Skip probing a unit that doesn't exist (unitID == 0) or unadvertised controls
        // already known to be unsupported on this device.
        var loadFailures: [FailedControlRequest] = []

        let shouldProbeAE = device.cameraTerminalID != 0 && (device.isAutoExposureSupported || cached?.unadvertisedAESupported != false)
        var aeMode: Int?
        if shouldProbeAE {
            do {
                aeMode = try device.getAutoExposureMode()
            } catch {
                if device.isAutoExposureSupported {
                    loadFailures.append(FailedControlRequest(
                        cameraID: cameraID,
                        controlName: UVCAutoControl.autoExposure.displayName,
                        controlKey: UVCAutoControl.autoExposure.rawValue,
                        requestCode: FailedControlRequest.requestCode(from: error, defaultCode: "GET_CUR"),
                        source: .runtimeLoad,
                        errorDescription: error.localizedDescription
                    ))
                }
            }
        }
        let aeSupported = device.isAutoExposureSupported || aeMode != nil
        let aeEnabled = aeMode.map { $0 != 1 } ?? aeSupported

        let shouldProbeWB = device.processingUnitID != 0 && (device.isWhiteBalanceAutoSupported || cached?.unadvertisedWBSupported != false)
        var wbMode: Bool?
        if shouldProbeWB {
            do {
                wbMode = try device.getWhiteBalanceAuto()
            } catch {
                if device.isWhiteBalanceAutoSupported {
                    loadFailures.append(FailedControlRequest(
                        cameraID: cameraID,
                        controlName: UVCAutoControl.autoWhiteBalance.displayName,
                        controlKey: UVCAutoControl.autoWhiteBalance.rawValue,
                        requestCode: FailedControlRequest.requestCode(from: error, defaultCode: "GET_CUR"),
                        source: .runtimeLoad,
                        errorDescription: error.localizedDescription
                    ))
                }
            }
        }
        let wbAutoSupported = device.isWhiteBalanceAutoSupported || wbMode != nil
        let wbAutoEnabled = wbMode ?? wbAutoSupported

        let shouldProbeFocus = device.cameraTerminalID != 0 && (device.isFocusAutoSupported || cached?.unadvertisedFocusSupported != false)
        var focusMode: Bool?
        if shouldProbeFocus {
            do {
                focusMode = try device.getFocusAuto()
            } catch {
                if device.isFocusAutoSupported {
                    loadFailures.append(FailedControlRequest(
                        cameraID: cameraID,
                        controlName: UVCAutoControl.autoFocus.displayName,
                        controlKey: UVCAutoControl.autoFocus.rawValue,
                        requestCode: FailedControlRequest.requestCode(from: error, defaultCode: "GET_CUR"),
                        source: .runtimeLoad,
                        errorDescription: error.localizedDescription
                    ))
                }
            }
        }
        let focusAutoSupported = device.isFocusAutoSupported || focusMode != nil
        let focusAutoEnabled = focusMode ?? focusAutoSupported

        var newlyUnsupported = cached?.unsupportedControls ?? []

        for control in UVCControl.allCases {
            guard !request.isCancelled else { return }
            var state = ControlState()
            let unitPresent = control.unitType == .processingUnit
                ? device.processingUnitID != 0
                : device.cameraTerminalID != 0
            state.isSupported = unitPresent && device.isSupported(control) && !newlyUnsupported.contains(control)

            guard state.isSupported else {
                updated[control] = state
                continue
            }

            // Read live hardware value once, reusing cached static ranges when valid.
            do {
                let hardwareCurrent = try device.getValue(for: control)
                let range: UVCControlRange
                if let cachedRange = workingRanges[control],
                   hardwareCurrent >= cachedRange.minimum && hardwareCurrent <= cachedRange.maximum {
                    range = cachedRange
                } else {
                    let probed = try device.getRange(for: control, currentValue: hardwareCurrent)
                    range = probed
                    workingRanges[control] = probed
                    rangesChanged = true
                }
                state.range = range
                state.currentValue = hardwareCurrent

                let isAutomatic = control.isManagedAutomatically(
                    autoExposure: aeEnabled, autoWhiteBalance: wbAutoEnabled,
                    autoFocus: focusAutoEnabled
                )
                guard !request.isCancelled else { return }
                if !isAutomatic {
                    if let persisted = persistence.load(for: control, cameraID: cameraID) {
                        let target = range.normalized(persisted)
                        if target != hardwareCurrent {
                            do {
                                try device.setValue(target, for: control)
                                // Some cameras quantize or silently ignore a SET_CUR.
                                state.currentValue = try device.getValue(for: control)
                                persistence.save(value: state.currentValue, for: control, cameraID: cameraID)
                            } catch {
                                state.currentValue = (try? device.getValue(for: control)) ?? hardwareCurrent
                                state.error = "Could not restore saved value: \(error.localizedDescription)"
                                loadFailures.append(FailedControlRequest(
                                    cameraID: cameraID,
                                    controlName: control.displayName,
                                    controlKey: control.rawValue,
                                    requestCode: FailedControlRequest.requestCode(from: error, defaultCode: "SET_CUR"),
                                    source: .runtimeRestore,
                                    attemptedValue: target,
                                    errorDescription: error.localizedDescription
                                ))
                            }
                        }
                    } else {
                        persistence.save(value: hardwareCurrent, for: control, cameraID: cameraID)
                    }
                }
            } catch {
                #if DEBUG
                print("[UVC] \(control.rawValue) probe failed: \(error)")
                #endif
                loadFailures.append(FailedControlRequest(
                    cameraID: cameraID,
                    controlName: control.displayName,
                    controlKey: control.rawValue,
                    requestCode: FailedControlRequest.requestCode(from: error, defaultCode: "GET_CUR"),
                    source: .runtimeLoad,
                    errorDescription: error.localizedDescription
                ))
                state.isSupported = false
                if workingRanges.removeValue(forKey: control) != nil {
                    rangesChanged = true
                }
                newlyUnsupported.insert(control)
            }

            updated[control] = state
        }

        // If every single control failed on the first attempt, the camera's USB endpoint
        // may still be initializing after plug-in. Wait briefly and retry once.
        let anySupported = updated.values.contains { $0.isSupported }
        if !anySupported && retryCount == 0 {
            #if DEBUG
            print("[UVC] All controls failed on first attempt — retrying in 0.4s...")
            #endif
            ioQueue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard !request.isCancelled else { return }
                self?.loadControls(from: device, cameraID: cameraID, request: request, bypassCache: true, applyDefault: applyDefault, retryCount: 1)
            }
            return
        }

        if anySupported {
            let entry = DeviceCapabilityCache.Entry(
                ranges: workingRanges,
                unsupportedControls: newlyUnsupported,
                unadvertisedAESupported: device.isAutoExposureSupported ? nil : (aeMode != nil),
                unadvertisedWBSupported: device.isWhiteBalanceAutoSupported ? nil : (wbMode != nil),
                unadvertisedFocusSupported: device.isFocusAutoSupported ? nil : (focusMode != nil)
            )
            capabilityCache.store(entry, for: deviceIdentity)
            if rangesChanged {
                persistence.saveRanges(workingRanges, forDeviceIdentity: deviceIdentity)
            }
        }

        let failures = loadFailures
        let loadedControls = updated
        Task { @MainActor [weak self] in
            guard let self, !request.isCancelled, self.loadRequest === request else { return }
            if !failures.isEmpty {
                for failure in failures { self.failureLog.record(failure) }
                self.failedControlRequests = self.failureLog.entries()
            }
            self.applyLoadedControls(loadedControls)
            self.autoExposureSupported = aeSupported
            self.autoExposureEnabled = aeEnabled
            self.whiteBalanceAutoSupported = wbAutoSupported
            self.whiteBalanceAutoEnabled = wbAutoEnabled
            self.focusAutoSupported = focusAutoSupported
            self.focusAutoEnabled = focusAutoEnabled
            self.isLoading = false
            self.resumeLoadWaiters()
            if applyDefault, let preset = self.presets.first(where: { $0.isDefault == true }) {
                self.applyPreset(preset)
            }
        }
    }

    // MARK: - Control Modification

    func setValue(_ value: Int, for control: UVCControl) {
        guard let camera = selectedCamera,
              let device = camera.uvcDevice,
              let state = controls[control],
              state.isSupported else { return }

        guard !control.isManagedAutomatically(
            autoExposure: autoExposureEnabled,
            autoWhiteBalance: whiteBalanceAutoEnabled,
            autoFocus: focusAutoEnabled
        ) else { return }
        let value = state.range.normalized(value)

        // Skip redundant USB writes and view invalidations when the value is already applied cleanly.
        let wasDrifted = potentiallyDriftedControls.remove(control) != nil
        if !wasDrifted && state.currentValue == value && state.error == nil {
            return
        }

        rememberForUndo(control)
        // Optimistic UI update (scoped to this control's observable box)
        updateSingleControl(control, value: value, error: .some(nil))
        let cameraID = camera.id
        let persistence = self.persistence
        let request = loadRequest
        let coalescer = writeCoalescer
        let generation = coalescer.nextGeneration(for: control)

        ioQueue.async { [weak self] in
            guard request?.isCancelled == false,
                  coalescer.isLatest(generation, for: control) else { return }
            do {
                try device.setValue(value, for: control)
                persistence.save(value: value, for: control, cameraID: cameraID)
            } catch {
                #if DEBUG
                print("[UVC] setValue failed for \(control.rawValue): \(error)")
                #endif

                // Check whether an automatic mode is locking this control
                var autoLocked = false
                switch control {
                case .whiteBalanceTemperature:
                    if let isAuto = try? device.getWhiteBalanceAuto(), isAuto {
                        autoLocked = true
                        Task { @MainActor [weak self] in
                            guard let self, request?.isCancelled == false, self.selectedCamera?.id == cameraID else { return }
                            self.whiteBalanceAutoEnabled = true
                        }
                    }
                case .exposureAbsolute:
                    if let mode = try? device.getAutoExposureMode(), mode != 1 {
                        autoLocked = true
                        Task { @MainActor [weak self] in
                            guard let self, request?.isCancelled == false, self.selectedCamera?.id == cameraID else { return }
                            self.autoExposureEnabled = true
                        }
                    }
                case .focusAbsolute:
                    if let isAuto = try? device.getFocusAuto(), isAuto {
                        autoLocked = true
                        Task { @MainActor [weak self] in
                            guard let self, request?.isCancelled == false, self.selectedCamera?.id == cameraID else { return }
                            self.focusAutoSupported = true
                            self.focusAutoEnabled = true
                        }
                    }
                default:
                    break
                }

                // Revert optimistic update and show an appropriate error message
                let errorMessage = autoLocked
                    ? "Disable auto mode first to adjust manually."
                    : "Set failed: \(error.localizedDescription)"
                let requestCode = FailedControlRequest.requestCode(from: error, defaultCode: "SET_CUR")
                if let actualValue = try? device.getValue(for: control) {
                    if actualValue == value && !autoLocked {
                        // Camera applied the value despite the USB error (firmware quirk) — treat as success.
                        persistence.save(value: value, for: control, cameraID: cameraID)
                        Task { @MainActor [weak self] in
                            guard let self, request?.isCancelled == false,
                                  coalescer.isLatest(generation, for: control),
                                  self.selectedCamera?.id == cameraID else { return }
                            self.updateSingleControl(control, value: actualValue, error: .some(nil))
                        }
                    } else {
                        self?.recordFailure(FailedControlRequest(
                            cameraID: cameraID,
                            controlName: control.displayName,
                            controlKey: control.rawValue,
                            requestCode: requestCode,
                            source: .runtimeWrite,
                            attemptedValue: value,
                            errorDescription: errorMessage
                        ))
                        Task { @MainActor [weak self] in
                            guard let self, request?.isCancelled == false,
                                  coalescer.isLatest(generation, for: control),
                                  self.selectedCamera?.id == cameraID else { return }
                            self.updateSingleControl(control, value: actualValue, error: .some(errorMessage))
                        }
                    }
                } else {
                    self?.recordFailure(FailedControlRequest(
                        cameraID: cameraID,
                        controlName: control.displayName,
                        controlKey: control.rawValue,
                        requestCode: requestCode,
                        source: .runtimeWrite,
                        attemptedValue: value,
                        errorDescription: errorMessage
                    ))
                    Task { @MainActor [weak self] in
                        guard let self, request?.isCancelled == false,
                              coalescer.isLatest(generation, for: control),
                              self.selectedCamera?.id == cameraID else { return }
                        self.updateSingleControl(control, error: .some(errorMessage))
                    }
                }
            }
        }
    }

    func setAutoExposure(_ enabled: Bool) {
        guard let camera = selectedCamera,
              let device = camera.uvcDevice,
              autoExposureSupported,
              autoExposureEnabled != enabled else { return }
        rememberForUndo()
        autoExposureEnabled = enabled
        if !enabled {
            potentiallyDriftedControls.formUnion([.exposureAbsolute, .gain, .backlightCompensation])
        }
        let cameraID = camera.id
        let request = loadRequest

        ioQueue.async { [weak self] in
            guard request?.isCancelled == false else { return }
            do {
                try device.setAutoExposure(enabled: enabled)
            } catch {
                #if DEBUG
                print("[UVC] setAutoExposure failed: \(error)")
                #endif
                self?.recordFailure(FailedControlRequest(
                    cameraID: cameraID,
                    controlName: UVCAutoControl.autoExposure.displayName,
                    controlKey: UVCAutoControl.autoExposure.rawValue,
                    requestCode: FailedControlRequest.requestCode(from: error, defaultCode: "SET_CUR"),
                    source: .runtimeAutoMode,
                    attemptedValue: enabled ? 2 : 1,
                    errorDescription: error.localizedDescription
                ))
                Task { @MainActor [weak self] in
                    guard let self, request?.isCancelled == false, self.selectedCamera?.id == cameraID else { return }
                    self.autoExposureEnabled = !enabled
                }
            }
        }
    }

    func setWhiteBalanceAuto(_ enabled: Bool) {
        guard let camera = selectedCamera,
              let device = camera.uvcDevice,
              whiteBalanceAutoSupported,
              whiteBalanceAutoEnabled != enabled else { return }
        rememberForUndo()
        whiteBalanceAutoEnabled = enabled
        if !enabled {
            potentiallyDriftedControls.insert(.whiteBalanceTemperature)
        }
        let cameraID = camera.id
        let request = loadRequest

        ioQueue.async { [weak self] in
            guard request?.isCancelled == false else { return }
            do {
                try device.setWhiteBalanceAuto(enabled)
            } catch {
                #if DEBUG
                print("[UVC] setWhiteBalanceAuto failed: \(error)")
                #endif
                self?.recordFailure(FailedControlRequest(
                    cameraID: cameraID,
                    controlName: UVCAutoControl.autoWhiteBalance.displayName,
                    controlKey: UVCAutoControl.autoWhiteBalance.rawValue,
                    requestCode: FailedControlRequest.requestCode(from: error, defaultCode: "SET_CUR"),
                    source: .runtimeAutoMode,
                    attemptedValue: enabled ? 1 : 0,
                    errorDescription: error.localizedDescription
                ))
                Task { @MainActor [weak self] in
                    guard let self, request?.isCancelled == false, self.selectedCamera?.id == cameraID else { return }
                    self.whiteBalanceAutoEnabled = !enabled
                }
            }
        }
    }

    func setFocusAuto(_ enabled: Bool) {
        guard let camera = selectedCamera,
              let device = camera.uvcDevice,
              focusAutoSupported,
              focusAutoEnabled != enabled else { return }
        rememberForUndo()
        focusAutoEnabled = enabled
        if !enabled {
            potentiallyDriftedControls.insert(.focusAbsolute)
        }
        let cameraID = camera.id
        let request = loadRequest

        ioQueue.async { [weak self] in
            guard request?.isCancelled == false else { return }
            do {
                try device.setFocusAuto(enabled)
            } catch {
                #if DEBUG
                print("[UVC] setFocusAuto failed: \(error)")
                #endif
                self?.recordFailure(FailedControlRequest(
                    cameraID: cameraID,
                    controlName: UVCAutoControl.autoFocus.displayName,
                    controlKey: UVCAutoControl.autoFocus.rawValue,
                    requestCode: FailedControlRequest.requestCode(from: error, defaultCode: "SET_CUR"),
                    source: .runtimeAutoMode,
                    attemptedValue: enabled ? 1 : 0,
                    errorDescription: error.localizedDescription
                ))
                Task { @MainActor [weak self] in
                    guard let self, request?.isCancelled == false, self.selectedCamera?.id == cameraID else { return }
                    self.focusAutoEnabled = !enabled
                }
            }
        }
    }

    func resetToDefaults() {
        rememberForUndo()
        applyingSnapshot = true
        defer { applyingSnapshot = false }
        for control in UVCControl.allCases {
            guard let state = controls[control], state.isSupported else { continue }
            guard !control.isManagedAutomatically(
                autoExposure: autoExposureEnabled,
                autoWhiteBalance: whiteBalanceAutoEnabled,
                autoFocus: focusAutoEnabled
            ) else { continue }
            setValue(state.defaultValue, for: control)
        }
    }

    func resetControl(_ control: UVCControl) {
        guard let state = controls[control], state.isSupported else { return }
        guard !control.isManagedAutomatically(
            autoExposure: autoExposureEnabled,
            autoWhiteBalance: whiteBalanceAutoEnabled,
            autoFocus: focusAutoEnabled
        ) else { return }
        setValue(state.defaultValue, for: control)
    }

    // MARK: - Async Coordination & Auto-Lock

    /// Suspends until the current camera control load completes (or times out).
    @discardableResult
    func waitUntilLoaded(timeout: Duration = .seconds(5)) async -> Bool {
        if !isLoading { return true }
        let waiterID = UUID()
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.loadWaiters.removeValue(forKey: waiterID)?.resume()
        }
        defer { timeoutTask.cancel() }
        await withCheckedContinuation { continuation in
            if !self.isLoading {
                continuation.resume()
            } else {
                self.loadWaiters[waiterID] = continuation
            }
        }
        return !isLoading
    }

    /// Waits for all previously dispatched serial UVC I/O operations to finish.
    func drainIOQueue() async {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                continuation.resume()
            }
        }
    }

    private func resumeLoadWaiters() {
        guard !loadWaiters.isEmpty else { return }
        let waiters = Array(loadWaiters.values)
        loadWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
    }

    enum AutoLockError: Error, LocalizedError, Equatable {
        case noCameraSelected
        case noUVCDevice
        case stillLoading
        case alreadyInProgress
        case noSupportedAutoModes
        case cameraChanged

        var errorDescription: String? {
            switch self {
            case .noCameraSelected:    "No camera is currently selected."
            case .noUVCDevice:         "The selected camera does not expose USB UVC controls."
            case .stillLoading:        "Camera controls are still loading."
            case .alreadyInProgress:   "Auto Adjust & Lock is already running."
            case .noSupportedAutoModes: "This camera does not support any requested automatic modes."
            case .cameraChanged:       "Camera selection changed before Auto Adjust & Lock finished."
            }
        }
    }

    /// Enables supported auto modes, waits for hardware stabilization, reads back settled values,
    /// disables auto modes, and locks the captured manual values on hardware.
    func autoLock(
        modes: [UVCAutoControl]? = nil,
        settleMilliseconds: Int = 1200
    ) async -> Result<AutomationAutoLockSummary, AutoLockError> {
        guard let camera = selectedCamera else { return .failure(.noCameraSelected) }
        guard let device = camera.uvcDevice else { return .failure(.noUVCDevice) }
        guard !isLoading else { return .failure(.stillLoading) }
        guard !isAutoLocking else { return .failure(.alreadyInProgress) }

        let requestedModes = modes ?? Array(UVCAutoControl.allCases)
        var targetModes: [UVCAutoControl] = []
        var skippedModes: [String] = []
        for mode in requestedModes {
            let supported: Bool
            switch mode {
            case .autoExposure:     supported = autoExposureSupported
            case .autoWhiteBalance: supported = whiteBalanceAutoSupported
            case .autoFocus:        supported = focusAutoSupported
            }
            if supported {
                targetModes.append(mode)
            } else {
                skippedModes.append(mode.cliName)
            }
        }
        guard !targetModes.isEmpty else { return .failure(.noSupportedAutoModes) }

        rememberForUndo()
        isAutoLocking = true
        defer { isAutoLocking = false }

        let initialRequest = loadRequest
        let cameraID = camera.id
        let cameraName = camera.name
        let clampedSettleMs = max(0, min(10_000, settleMilliseconds))
        let supportedSnapshot = supportedControls
        let rangesSnapshot = controls.mapValues(\.range)
        let persistence = self.persistence
        let modesToEnable = targetModes

        // Phase 1: Enable requested auto modes on hardware.
        let enableResult: (enabled: [UVCAutoControl], errors: [String]) = await withCheckedContinuation { continuation in
            ioQueue.async {
                var enabled: [UVCAutoControl] = []
                var errors: [String] = []
                for mode in modesToEnable {
                    do {
                        switch mode {
                        case .autoExposure:     try device.setAutoExposure(enabled: true)
                        case .autoWhiteBalance: try device.setWhiteBalanceAuto(true)
                        case .autoFocus:        try device.setFocusAuto(true)
                        }
                        enabled.append(mode)
                    } catch {
                        errors.append("Enable \(mode.displayName): \(error.localizedDescription)")
                    }
                }
                continuation.resume(returning: (enabled, errors))
            }
        }

        guard loadRequest === initialRequest, selectedCamera?.id == cameraID else {
            return .failure(.cameraChanged)
        }

        for mode in enableResult.enabled {
            switch mode {
            case .autoExposure:     autoExposureEnabled = true
            case .autoWhiteBalance: whiteBalanceAutoEnabled = true
            case .autoFocus:        focusAutoEnabled = true
            }
        }

        // Phase 2: Allow camera hardware algorithms to converge without blocking the UI or USB queue.
        if clampedSettleMs > 0 && !enableResult.enabled.isEmpty {
            try? await Task.sleep(for: .milliseconds(clampedSettleMs))
        }

        guard !Task.isCancelled, loadRequest === initialRequest, selectedCamera?.id == cameraID else {
            return .failure(.cameraChanged)
        }

        // Phase 3: Sample settled hardware values, disable auto modes, and write/lock values.
        struct LockPhaseResult: Sendable {
            let lockedModes: [UVCAutoControl]
            let entries: [AutomationAutoLockEntry]
            let finalValues: [UVCControl: Int]
            let errors: [String]
        }

        let lockResult: LockPhaseResult = await withCheckedContinuation { continuation in
            ioQueue.async {
                var lockedModes: [UVCAutoControl] = []
                var entries: [AutomationAutoLockEntry] = []
                var finalValues: [UVCControl: Int] = [:]
                var errors = enableResult.errors

                for mode in enableResult.enabled {
                    // Read current hardware values while settled before switching back to manual.
                    var captured: [(UVCControl, Int)] = []
                    for control in mode.managedControls where supportedSnapshot.contains(control) {
                        if let current = try? device.getValue(for: control) {
                            let target = rangesSnapshot[control]?.normalized(current) ?? current
                            captured.append((control, target))
                        }
                    }

                    // Disable auto mode.
                    do {
                        switch mode {
                        case .autoExposure:     try device.setAutoExposure(enabled: false)
                        case .autoWhiteBalance: try device.setWhiteBalanceAuto(false)
                        case .autoFocus:        try device.setFocusAuto(false)
                        }
                    } catch {
                        errors.append("Disable \(mode.displayName): \(error.localizedDescription)")
                        continue
                    }

                    // Lock captured values explicitly on hardware and read back final quantized values.
                    var lockedMap: [String: Int] = [:]
                    for (control, target) in captured {
                        do {
                            try device.setValue(target, for: control)
                            let actual = (try? device.getValue(for: control)) ?? target
                            persistence.save(value: actual, for: control, cameraID: cameraID)
                            finalValues[control] = actual
                            lockedMap[control.cliName] = actual
                        } catch {
                            let fallback = (try? device.getValue(for: control)) ?? target
                            finalValues[control] = fallback
                            lockedMap[control.cliName] = fallback
                            errors.append("Lock \(control.displayName): \(error.localizedDescription)")
                        }
                    }

                    lockedModes.append(mode)
                    entries.append(AutomationAutoLockEntry(mode: mode.cliName, lockedValues: lockedMap))
                }

                continuation.resume(returning: LockPhaseResult(
                    lockedModes: lockedModes,
                    entries: entries,
                    finalValues: finalValues,
                    errors: errors
                ))
            }
        }

        guard loadRequest === initialRequest, selectedCamera?.id == cameraID else {
            return .failure(.cameraChanged)
        }

        applyingSnapshot = true
        defer { applyingSnapshot = false }
        for mode in lockResult.lockedModes {
            switch mode {
            case .autoExposure:     autoExposureEnabled = false
            case .autoWhiteBalance: whiteBalanceAutoEnabled = false
            case .autoFocus:        focusAutoEnabled = false
            }
        }
        for (control, value) in lockResult.finalValues {
            potentiallyDriftedControls.remove(control)
            updateSingleControl(control, value: value, error: .some(nil))
        }

        return .success(AutomationAutoLockSummary(
            cameraID: cameraID,
            cameraName: cameraName,
            settleMilliseconds: clampedSettleMs,
            lockedModes: lockResult.entries,
            skippedModes: skippedModes,
            errors: lockResult.errors
        ))
    }

}

/// Cancellation is read on the USB queue and written by the main actor.
private final class CameraLoadRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

/// Thread-safe in-memory cache of static hardware ranges and probed capabilities per device identity.
private final class DeviceCapabilityCache: @unchecked Sendable {
    struct Entry: Sendable {
        var ranges: [UVCControl: UVCControlRange] = [:]
        var unsupportedControls: Set<UVCControl> = []
        var unadvertisedAESupported: Bool?
        var unadvertisedWBSupported: Bool?
        var unadvertisedFocusSupported: Bool?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func entry(for identity: String) -> Entry? {
        guard !identity.isEmpty else { return nil }
        return lock.withLock { entries[identity] }
    }

    func store(_ entry: Entry, for identity: String) {
        guard !identity.isEmpty else { return }
        lock.withLock { entries[identity] = entry }
    }
}

/// Coalesces rapid per-control write requests so only the latest value is transmitted over USB.
private final class WriteCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var generations: [UVCControl: UInt64] = [:]
    private var counter: UInt64 = 0

    func nextGeneration(for control: UVCControl) -> UInt64 {
        lock.withLock {
            counter &+= 1
            generations[control] = counter
            return counter
        }
    }

    func isLatest(_ generation: UInt64, for control: UVCControl) -> Bool {
        lock.withLock { generations[control] == generation }
    }

    func invalidateAll() {
        lock.withLock {
            generations.removeAll(keepingCapacity: true)
        }
    }
}
