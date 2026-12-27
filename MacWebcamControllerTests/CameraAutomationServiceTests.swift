import XCTest
@testable import MacWebcamController

final class CameraAutomationServiceTests: XCTestCase, @unchecked Sendable {

    @MainActor
    func testListSelectControlsSetDeltaPercentAutoModesAndUndo() async throws {
        let suite = "AutomationService.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults), ioQueue: queue)
        let deviceA = AutomationMockDevice(identity: "dev-a", brightness: 50, exposure: 100, autoExposure: true)
        let deviceB = AutomationMockDevice(identity: "dev-b", brightness: 20, exposure: 80, autoExposure: false)
        let camA = CameraInfo(id: "cam-a", name: "Logitech Brio", modelID: "", locationID: 1, vendorID: 0x046D, productID: 0x085E, uvcDevice: deviceA)
        let camB = CameraInfo(id: "cam-b", name: "Elgato Facecam", modelID: "", locationID: 2, vendorID: 0x0FD9, productID: 0x0078, uvcDevice: deviceB)

        var openedTargets: [AppWindowTarget] = []
        let service = CameraAutomationService(
            viewModel: model,
            camerasProvider: { [camA, camB] },
            openWindow: { openedTargets.append($0) },
            defaults: defaults
        )

        // List cameras
        let listResp = await service.execute(.listCameras)
        XCTAssertTrue(listResp.ok)
        if case .cameras(let list) = listResp.payload {
            XCTAssertEqual(list.map(\.name), ["Logitech Brio", "Elgato Facecam"])
        } else {
            XCTFail("Expected cameras payload")
        }

        // Select camera by partial case-insensitive name
        let selectResp = await service.execute(.selectCamera(query: "brio"))
        XCTAssertTrue(selectResp.ok)
        XCTAssertEqual(model.selectedCameraID, "cam-a")

        // List controls
        let controlsResp = await service.execute(.listControls(camera: nil))
        XCTAssertTrue(controlsResp.ok)
        if case .controls(let snap) = controlsResp.payload {
            XCTAssertEqual(snap.cameraName, "Logitech Brio")
            XCTAssertTrue(snap.controls.contains(where: { $0.slug == "brightness" && $0.currentValue == 50 }))
            XCTAssertTrue(snap.controls.contains(where: { $0.slug == "exposure" && $0.managedByAuto }))
        } else {
            XCTFail("Expected controls payload")
        }

        // Set brightness absolute, then delta, then percent
        let setAbs = await service.execute(.setControl(control: "brightness", value: .absolute(75), disableAuto: false, camera: nil))
        XCTAssertTrue(setAbs.ok)
        XCTAssertEqual(deviceA.currentValue(for: .brightness), 75)

        let setDelta = await service.execute(.setControl(control: "brightness", value: .delta(-15), disableAuto: false, camera: nil))
        XCTAssertTrue(setDelta.ok)
        XCTAssertEqual(deviceA.currentValue(for: .brightness), 60)

        let setPct = await service.execute(.setControl(control: "brightness", value: .percentage(100), disableAuto: false, camera: nil))
        XCTAssertTrue(setPct.ok)
        XCTAssertEqual(deviceA.currentValue(for: .brightness), 100)

        // Exposure is locked by autoExposure == true unless disableAuto is passed
        let blocked = await service.execute(.setControl(control: "exposure", value: .absolute(140), disableAuto: false, camera: nil))
        XCTAssertFalse(blocked.ok)
        XCTAssertEqual(blocked.errorCode, "auto_mode_locked")

        let forced = await service.execute(.setControl(control: "exposure", value: .absolute(140), disableAuto: true, camera: nil))
        XCTAssertTrue(forced.ok)
        XCTAssertFalse(model.autoExposureEnabled)
        XCTAssertEqual(deviceA.currentValue(for: .exposureAbsolute), 140)

        // Toggle auto mode back on via automation
        let toggleAuto = await service.execute(.setAutoMode(modes: ["exposure"], action: .toggle, camera: nil))
        XCTAssertTrue(toggleAuto.ok)
        XCTAssertTrue(model.autoExposureEnabled)

        // Reset single control
        let resetBrightness = await service.execute(.resetControl(control: "brightness", camera: nil))
        XCTAssertTrue(resetBrightness.ok)
        XCTAssertEqual(deviceA.currentValue(for: .brightness), 50)

        // Undo restores brightness before reset (100)
        let undoResp = await service.execute(.undo(camera: nil))
        XCTAssertTrue(undoResp.ok)
        XCTAssertEqual(deviceA.currentValue(for: .brightness), 100)

        // Target second camera directly via camera query
        let otherCam = await service.execute(.getControl(control: "brightness", camera: "Facecam"))
        XCTAssertTrue(otherCam.ok)
        XCTAssertEqual(model.selectedCameraID, "cam-b")
        if case .control(let ctrl) = otherCam.payload {
            XCTAssertEqual(ctrl.currentValue, 20)
        } else {
            XCTFail("Expected control payload")
        }

        // Open window routes invoke callback without touching cameras
        let openResp = await service.execute(.openWindow(target: .automation))
        XCTAssertTrue(openResp.ok)
        XCTAssertEqual(openedTargets, [.automation])
    }

    @MainActor
    func testAutoLockStabilizesCapturesHardwareValuesAndLocksManually() async throws {
        let suite = "AutoLock.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults), ioQueue: queue)
        let device = AutomationMockDevice(
            identity: "dev-lock",
            brightness: 50,
            exposure: 100,
            whiteBalance: 4500,
            autoExposure: false,
            autoWhiteBalance: false
        )
        // Simulate hardware converging to exposure=165 and whiteBalance=5200 once auto modes turn on!
        device.settledExposureWhenAutoEnabled = 165
        device.settledWhiteBalanceWhenAutoEnabled = 5200

        let cam = CameraInfo(id: "cam-lock", name: "Desk Cam", modelID: "", locationID: 1, vendorID: 1, productID: 1, uvcDevice: device)
        let service = CameraAutomationService(viewModel: model, camerasProvider: { [cam] }, defaults: defaults)

        _ = await service.execute(.selectCamera(query: "Desk Cam"))
        XCTAssertFalse(model.autoExposureEnabled)
        XCTAssertFalse(model.whiteBalanceAutoEnabled)

        let lockResp = await service.execute(.autoLock(modes: nil, settleMilliseconds: 0, camera: nil))
        XCTAssertTrue(lockResp.ok, lockResp.message)
        XCTAssertFalse(model.autoExposureEnabled)
        XCTAssertFalse(model.whiteBalanceAutoEnabled)
        XCTAssertEqual(model.controls[.exposureAbsolute]?.currentValue, 165)
        XCTAssertEqual(model.controls[.whiteBalanceTemperature]?.currentValue, 5200)
        XCTAssertEqual(device.currentValue(for: .exposureAbsolute), 165)
        XCTAssertEqual(device.currentValue(for: .whiteBalanceTemperature), 5200)

        if case .autoLock(let summary) = lockResp.payload {
            XCTAssertEqual(summary.lockedModes.map(\.mode), ["exposure", "white-balance"])
            XCTAssertEqual(summary.skippedModes, ["focus"])
            XCTAssertTrue(summary.errors.isEmpty)
        } else {
            XCTFail("Expected autoLock payload")
        }

        // Undo should revert the entire Auto-Lock operation back to pre-lock manual values!
        let undoResp = await service.execute(.undo(camera: nil))
        XCTAssertTrue(undoResp.ok)
        XCTAssertEqual(model.controls[.exposureAbsolute]?.currentValue, 100)
        XCTAssertEqual(model.controls[.whiteBalanceTemperature]?.currentValue, 4500)
    }

    @MainActor
    func testRedoRestoresGroupedAutoModesAndCommandsKeepSeparateHistory() async throws {
        let suite = "HistoryService.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults))
        let device = AutomationMockDevice(whiteBalance: 4500, autoWhiteBalance: false)
        let camera = CameraInfo(id: "cam", name: "Cam", modelID: "", locationID: 1, vendorID: 1, productID: 1, uvcDevice: device)
        let service = CameraAutomationService(viewModel: model, camerasProvider: { [camera] }, defaults: defaults)
        for value in [65, 75] {
            let response = await service.execute(.setControl(control: "brightness", value: .absolute(value), disableAuto: false, camera: nil))
            XCTAssertTrue(response.ok)
        }
        _ = await service.execute(.setAutoMode(modes: ["all"], action: .on, camera: nil))
        XCTAssertTrue(model.autoExposureEnabled && model.whiteBalanceAutoEnabled)
        _ = await service.execute(.undo(camera: nil))
        XCTAssertFalse(model.autoExposureEnabled || model.whiteBalanceAutoEnabled)
        _ = await service.execute(.undo(camera: nil))
        XCTAssertEqual(device.currentValue(for: .brightness), 65)
        _ = await service.execute(.redo(camera: nil))
        XCTAssertEqual(device.currentValue(for: .brightness), 75)
        _ = await service.execute(.redo(camera: nil))
        XCTAssertTrue(model.autoExposureEnabled && model.whiteBalanceAutoEnabled)
    }

    @MainActor
    func testCommandReportsOnlyItsOwnHardwareFailures() async throws {
        let suite = "CommandFailures.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults))
        let device = AutomationMockDevice(brightness: 20)
        let camera = CameraInfo(id: "cam", name: "Cam", modelID: "", locationID: 1, vendorID: 1, productID: 1, uvcDevice: device)
        let service = CameraAutomationService(viewModel: model, camerasProvider: { [camera] }, defaults: defaults)
        _ = await service.execute(.selectCamera(query: "Cam"))
        model.presets = [CameraPreset(name: "Desk", values: ["brightness": 70])]
        device.failedWrite = .brightness
        let apply = await service.execute(.applyPreset(query: "Desk", camera: nil))
        XCTAssertEqual(apply.errorCode, "hardware_error")
        XCTAssertTrue(apply.message.contains("Brightness"))
        let cycle = await service.execute(.cyclePreset(favoritesOnly: false, reverse: false, camera: nil))
        XCTAssertEqual(cycle.errorCode, "hardware_error")
        let reset = await service.execute(.resetAll(camera: nil))
        XCTAssertEqual(reset.errorCode, "hardware_error")
        device.failedWrite = nil
        let retry = await service.execute(.applyPreset(query: "Desk", camera: nil))
        XCTAssertTrue(retry.ok, retry.message)
        device.failExposureModeChange = true
        let mode = await service.execute(.setAutoMode(modes: ["exposure"], action: .on, camera: nil))
        XCTAssertEqual(mode.errorCode, "hardware_error")
    }

    @MainActor
    func testAutoLockShowsPartialFailureAndClearsItAfterRetry() async throws {
        let suite = "AutoLockFailure.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults))
        let missing = await model.performAutoLock(settleMilliseconds: 0)
        XCTAssertFalse(missing.ok)
        XCTAssertEqual(model.errorMessage, missing.message)

        let device = AutomationMockDevice(whiteBalance: 4500, autoWhiteBalance: false)
        let camera = CameraInfo(id: "cam", name: "Cam", modelID: "", locationID: 1, vendorID: 1, productID: 1, uvcDevice: device)
        let service = CameraAutomationService(viewModel: model, camerasProvider: { [camera] }, defaults: defaults)
        _ = await service.execute(.selectCamera(query: "Cam"))
        device.failedWrite = .exposureAbsolute
        let result = await service.execute(.autoLock(modes: nil, settleMilliseconds: 0, camera: nil))
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.errorCode, "auto_lock_failed")
        XCTAssertEqual(model.errorMessage, result.message)
        XCTAssertTrue(result.message.contains(UVCControl.exposureAbsolute.displayName))
        XCTAssertFalse(model.autoExposureEnabled)
        guard case .autoLock(let summary) = result.payload else { return XCTFail("Missing partial results") }
        XCTAssertEqual(summary.lockedModes.map(\.mode), ["white-balance"])
        XCTAssertEqual(summary.errors.count, 1)
        device.failedWrite = nil
        let retry = await model.performAutoLock(settleMilliseconds: 0)
        XCTAssertTrue(retry.ok)
        XCTAssertNil(model.errorMessage)
    }

    @MainActor
    func testPresetSaveApplyCycleAndURLRouterToggle() async throws {
        let suite = "PresetAuto.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults), ioQueue: queue)
        let device = AutomationMockDevice(identity: "dev-p", brightness: 30, exposure: 100, autoExposure: false)
        let cam = CameraInfo(id: "cam-p", name: "Studio Cam", modelID: "", locationID: 1, vendorID: 1, productID: 1, uvcDevice: device)
        let service = CameraAutomationService(viewModel: model, camerasProvider: { [cam] }, defaults: defaults)
        let router = AutomationURLRouter(service: service)

        _ = await service.execute(.selectCamera(query: "Studio Cam"))

        // Save preset 1 via automation
        let save1 = await service.execute(.savePreset(name: "Dim", camera: nil))
        XCTAssertTrue(save1.ok)
        // Star it as favorite
        if var p = model.presets.first {
            p.favorite = true
            model.savePreset(p, capture: false)
        }

        // Change brightness and save preset 2
        _ = await service.execute(.setControl(control: "brightness", value: .absolute(85), disableAuto: false, camera: nil))
        let save2 = await service.execute(.savePreset(name: "Bright", camera: nil))
        XCTAssertTrue(save2.ok)
        if var p = model.presets.last {
            p.favorite = true
            model.savePreset(p, capture: false)
        }

        // Cycle favorite preset via URL scheme
        let cycleURL = try XCTUnwrap(URL(string: "macwebcamcontroller://preset/cycle?favorites=true"))
        let cycleResp = await router.handle(cycleURL)
        XCTAssertTrue(cycleResp.ok)
        XCTAssertEqual(model.activePreset?.name, "Dim")
        XCTAssertEqual(device.currentValue(for: .brightness), 30)

        // Apply by name via URL scheme
        let applyURL = try XCTUnwrap(URL(string: "macwebcamcontroller://preset/apply?name=Bright"))
        let applyResp = await router.handle(applyURL)
        XCTAssertTrue(applyResp.ok)
        XCTAssertEqual(model.activePreset?.name, "Bright")
        XCTAssertEqual(device.currentValue(for: .brightness), 85)

        // Disabling URL scheme blocks incoming URLs cleanly
        defaults.set(false, forKey: AutomationURLScheme.urlSchemeEnabledDefaultsKey)
        let blocked = await router.handle(cycleURL)
        XCTAssertFalse(blocked.ok)
        XCTAssertEqual(blocked.errorCode, "url_scheme_disabled")
    }
}

/// Deterministic multi-control mock UVC device for automation and App Intents tests.
final class AutomationMockDevice: CameraControlling, @unchecked Sendable {
    enum MockError: Error { case unsupported }

    let identity: String
    let persistentIdentity: String? = nil
    let processingUnitID: UInt8 = 1
    let cameraTerminalID: UInt8 = 2
    let supportedPUControls: UInt32
    let supportedCTControls: UInt32
    let isAutoExposureSupported: Bool
    let isWhiteBalanceAutoSupported: Bool
    let isFocusAutoSupported: Bool

    var failedWrite: UVCControl?
    var ignoredWrite: UVCControl?
    var failExposureModeChange = false
    var failReadAfterWrite: UVCControl?
    private var failedRead: UVCControl?
    var settledExposureWhenAutoEnabled: Int?
    var settledWhiteBalanceWhenAutoEnabled: Int?

    private let lock = NSLock()
    private var values: [UVCControl: Int]
    private var ranges: [UVCControl: UVCControlRange]
    private var aeEnabled: Bool
    private var wbAutoEnabled: Bool?

    init(
        identity: String = "mock-auto",
        brightness: Int = 50,
        exposure: Int = 100,
        whiteBalance: Int? = nil,
        autoExposure: Bool = false,
        autoWhiteBalance: Bool? = nil
    ) {
        self.identity = identity
        var vals: [UVCControl: Int] = [
            .brightness: brightness,
            .exposureAbsolute: exposure
        ]
        var rngs: [UVCControl: UVCControlRange] = [
            .brightness: UVCControlRange(minimum: 0, maximum: 100, resolution: 5, defaultValue: 50),
            .exposureAbsolute: UVCControlRange(minimum: 10, maximum: 500, resolution: 5, defaultValue: 100)
        ]
        var puMask: UInt32 = (1 << 0) // brightness
        if let whiteBalance {
            vals[.whiteBalanceTemperature] = whiteBalance
            rngs[.whiteBalanceTemperature] = UVCControlRange(minimum: 2800, maximum: 6500, resolution: 50, defaultValue: 4500)
            puMask |= (1 << 6)
        }
        if autoWhiteBalance != nil {
            puMask |= (1 << 12)
        }
        self.supportedPUControls = puMask
        self.supportedCTControls = (1 << 1) | (1 << 3) // AE + exposureAbsolute
        self.isAutoExposureSupported = true
        self.isWhiteBalanceAutoSupported = autoWhiteBalance != nil
        self.isFocusAutoSupported = false
        self.values = vals
        self.ranges = rngs
        self.aeEnabled = autoExposure
        self.wbAutoEnabled = autoWhiteBalance
    }

    func currentValue(for control: UVCControl) -> Int? {
        lock.withLock { values[control] }
    }

    func isSupported(_ control: UVCControl) -> Bool {
        lock.withLock { values[control] != nil }
    }

    func getRange(for control: UVCControl) throws -> UVCControlRange {
        try lock.withLock {
            guard let range = ranges[control] else { throw MockError.unsupported }
            return range
        }
    }

    func getValue(for control: UVCControl, request: UVCRequest) throws -> Int {
        try lock.withLock {
            guard control != failedRead, let val = values[control] else { throw MockError.unsupported }
            return val
        }
    }

    func setValue(_ value: Int, for control: UVCControl) throws {
        try lock.withLock {
            guard control != failedWrite, values[control] != nil else { throw MockError.unsupported }
            if control == ignoredWrite { return }
            if control == failReadAfterWrite { failedRead = control }
            values[control] = value
        }
    }

    func getAutoExposureMode() throws -> Int {
        lock.withLock { aeEnabled ? 2 : 1 }
    }

    func getWhiteBalanceAuto() throws -> Bool {
        try lock.withLock {
            guard let wb = wbAutoEnabled else { throw MockError.unsupported }
            return wb
        }
    }

    func getFocusAuto() throws -> Bool {
        throw MockError.unsupported
    }

    func setAutoExposure(enabled: Bool) throws {
        if failExposureModeChange { throw MockError.unsupported }
        lock.withLock {
            aeEnabled = enabled
            if enabled, let settled = settledExposureWhenAutoEnabled {
                values[.exposureAbsolute] = settled
            }
        }
    }

    func setWhiteBalanceAuto(_ enabled: Bool) throws {
        try lock.withLock {
            guard wbAutoEnabled != nil else { throw MockError.unsupported }
            wbAutoEnabled = enabled
            if enabled, let settled = settledWhiteBalanceWhenAutoEnabled {
                values[.whiteBalanceTemperature] = settled
            }
        }
    }

    func setFocusAuto(_ enabled: Bool) throws {
        throw MockError.unsupported
    }
}
