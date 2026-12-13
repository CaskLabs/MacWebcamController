import XCTest
import Observation
@testable import MacWebcamController

final class CameraViewModelTests: XCTestCase, @unchecked Sendable {
    @MainActor
    func testSwitchingToPreviewOnlyCameraClearsLoadingAndCancelsQueuedRestore() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        persistence.save(value: 18, for: .brightness, cameraID: "old")
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: persistence, ioQueue: queue)
        let device = TestCameraDevice()
        queue.suspend()
        model.selectCamera(camera("old", device: device))
        XCTAssertTrue(model.isLoading)
        model.selectCamera(camera("preview", device: nil))
        XCTAssertFalse(model.isLoading)
        queue.resume()
        await drain(queue)
        XCTAssertEqual(model.selectedCameraID, "preview")
        XCTAssertFalse(model.hasSupportedControls)
        XCTAssertTrue(device.writes.isEmpty)
    }

    @MainActor
    func testFailedRestoreKeepsHardwareValueAndReportsError() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        persistence.save(value: 18, for: .brightness, cameraID: "camera")
        let model = CameraViewModel(persistence: persistence)
        let device = TestCameraDevice(writeBehavior: .fail)
        await load(model, device: device)
        XCTAssertEqual(model.controls[.brightness]?.currentValue, 8)
        XCTAssertNotNil(model.controls[.brightness]?.error)
        XCTAssertEqual(persistence.load(for: .brightness, cameraID: "camera"), 18)
    }

    @MainActor
    func testIgnoredRestoreUsesReadbackRatherThanRequestedValue() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        persistence.save(value: 18, for: .brightness, cameraID: "camera")
        let model = CameraViewModel(persistence: persistence)
        await load(model, device: TestCameraDevice(writeBehavior: .ignore))
        XCTAssertEqual(model.controls[.brightness]?.currentValue, 8)
        XCTAssertEqual(persistence.load(for: .brightness, cameraID: "camera"), 8)
    }

    @MainActor
    func testRestoreSnapsToHardwareGrid() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        persistence.save(value: 17, for: .brightness, cameraID: "camera")
        let model = CameraViewModel(persistence: persistence)
        let device = TestCameraDevice()
        await load(model, device: device)
        XCTAssertEqual(device.writes, [18])
        XCTAssertEqual(model.controls[.brightness]?.currentValue, 18)
    }

    @MainActor
    func testUnadvertisedAutofocusIsDetectedAndManualRestoreIsSkipped() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        persistence.save(value: 18, for: .focusAbsolute, cameraID: "camera")
        let model = CameraViewModel(persistence: persistence)
        let device = TestCameraDevice(control: .focusAbsolute, focusAuto: true)
        await load(model, device: device)
        XCTAssertTrue(model.focusAutoSupported)
        XCTAssertTrue(model.focusAutoEnabled)
        XCTAssertEqual(model.controls[.focusAbsolute]?.currentValue, 8)
        XCTAssertTrue(device.writes.isEmpty)
    }

    @MainActor
    private func load(_ model: CameraViewModel, device: TestCameraDevice) async {
        model.selectCamera(camera("camera", device: device))
        let loaded = expectation(description: "Camera controls loaded")
        withObservationTracking {
            _ = model.isLoading
        } onChange: {
            loaded.fulfill()
        }
        await fulfillment(of: [loaded], timeout: 3)
    }

    private func camera(_ id: String, device: (any CameraControlling)?) -> CameraInfo {
        CameraInfo(id: id, name: "Test Camera", modelID: "", locationID: 1,
                   vendorID: 1, productID: 1, uvcDevice: device)
    }

    private func drain(_ queue: DispatchQueue) async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    @MainActor
    func testCachesStaticRangesAcrossReselectionAndRelaunchAndBypassesOnReload() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: persistence, ioQueue: queue)
        let device = TestCameraDevice()

        // First load probes range once.
        await load(model, device: device)
        XCTAssertEqual(device.rangeReads, 1)

        // Reselecting the same camera reuses the in-memory range cache.
        await load(model, device: device)
        XCTAssertEqual(device.rangeReads, 1)

        // A fresh ViewModel instance (simulating relaunch) reuses persisted ranges.
        let relaunched = CameraViewModel(persistence: persistence, ioQueue: queue)
        await load(relaunched, device: device)
        XCTAssertEqual(device.rangeReads, 1)

        // Explicit reload bypasses cached ranges and re-probes hardware.
        let reloaded = expectation(description: "Reloaded camera controls")
        relaunched.reloadControls()
        withObservationTracking {
            _ = relaunched.isLoading
        } onChange: {
            reloaded.fulfill()
        }
        await fulfillment(of: [reloaded], timeout: 3)
        XCTAssertEqual(device.rangeReads, 2)
    }

    @MainActor
    func testCoalescesRapidWritesToLatestValue() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: persistence, ioQueue: queue)
        let device = TestCameraDevice()

        await load(model, device: device)
        XCTAssertTrue(device.writes.isEmpty)

        queue.suspend()
        model.setValue(13, for: .brightness)
        model.setValue(18, for: .brightness)
        model.setValue(23, for: .brightness)
        queue.resume()
        await drain(queue)

        XCTAssertEqual(device.writes, [23])
        XCTAssertEqual(model.controls[.brightness]?.currentValue, 23)
    }

    @MainActor
    func testDeduplicatesUnchangedWritesButAppliesAfterDisablingAutoMode() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: persistence, ioQueue: queue)
        let device = TestCameraDevice(control: .focusAbsolute, focusAuto: true)

        await load(model, device: device)
        XCTAssertEqual(model.controls[.focusAbsolute]?.currentValue, 8)

        // Disable auto focus, then write the same UI value (hardware may have drifted while auto was on).
        model.setFocusAuto(false)
        model.setValue(8, for: .focusAbsolute)
        await drain(queue)
        XCTAssertEqual(device.writes, [8])

        // A subsequent identical write with no error is deduplicated.
        model.setValue(8, for: .focusAbsolute)
        await drain(queue)
        XCTAssertEqual(device.writes, [8])
    }

    @MainActor
    func testPerControlBoxIsolatesObservationInvalidations() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: persistence, ioQueue: queue)
        let device = TestCameraDevice()

        await load(model, device: device)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func increment() { lock.withLock { count += 1 } }
            var value: Int { lock.withLock { count } }
        }

        let brightnessHits = Counter()
        let otherHits = Counter()

        for control in UVCControl.allCases {
            withObservationTracking {
                _ = model.controlBox(for: control).state.currentValue
            } onChange: {
                if control == .brightness {
                    brightnessHits.increment()
                } else {
                    otherHits.increment()
                }
            }
        }
        withObservationTracking {
            _ = model.hasSupportedControls
        } onChange: {
            otherHits.increment()
        }

        model.setValue(18, for: .brightness)
        await drain(queue)

        XCTAssertEqual(brightnessHits.value, 1)
        XCTAssertEqual(otherHits.value, 0)
    }

    @MainActor
    func testClearedRuntimeFailuresStayClearedWhenProbeFinishes() async throws {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        persistence.save(value: 18, for: .brightness, cameraID: "camera")
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: persistence, ioQueue: queue)
        let device = TestCameraDevice(writeBehavior: .fail)
        await load(model, device: device)
        XCTAssertEqual(model.failedRequests(for: "camera").count, 1)

        let diagnostics = CameraDiagnosticsViewModel(cameraViewModel: model)
        queue.suspend()
        diagnostics.runDiagnostics(camera: model.selectedCamera, permissionStatus: .authorized,
                                   discoverySummary: nil, avDiagnostics: nil)
        diagnostics.clearRuntimeFailures()
        let done = expectation(description: "Probe completed")
        withObservationTracking {
            _ = diagnostics.isProbing
        } onChange: {
            done.fulfill()
        }
        queue.resume()
        await fulfillment(of: [done], timeout: 3)
        XCTAssertTrue(try XCTUnwrap(diagnostics.snapshot).runtimeFailedRequests.isEmpty)
        XCTAssertFalse(try XCTUnwrap(diagnostics.sanitizedMarkdownReport()).contains("| Restore |"))

        // Later failures and clears must be reflected without another hardware probe.
        await load(model, device: device)
        XCTAssertEqual(diagnostics.snapshot?.runtimeFailedRequests.count, 1)
        diagnostics.clearRuntimeFailures()
        XCTAssertTrue(try XCTUnwrap(diagnostics.snapshot).runtimeFailedRequests.isEmpty)
    }

    @MainActor
    func testRecordsAndClearsFailedControlRequestsForDiagnostics() async {
        let suite = "CameraViewModelTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        persistence.save(value: 18, for: .brightness, cameraID: "camera")
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: persistence, ioQueue: queue)
        let device = TestCameraDevice(writeBehavior: .fail)

        await load(model, device: device)
        await drain(queue)
        await Task.yield()

        let failures = model.failedRequests(for: "camera")
        XCTAssertFalse(failures.isEmpty)
        XCTAssertEqual(failures.first?.source, .runtimeRestore)
        XCTAssertEqual(failures.first?.controlKey, UVCControl.brightness.rawValue)

        model.clearFailedControlRequests(for: "camera")
        XCTAssertTrue(model.failedRequests(for: "camera").isEmpty)
    }
}

/// Immutable configuration, with hardware value and write history protected by a lock.
private final class TestCameraDevice: CameraControlling, @unchecked Sendable {
    enum WriteBehavior { case apply, ignore, fail }
    enum TestError: Error { case unsupported, rejected }
    let identity = "test-device"
    let persistentIdentity: String? = nil
    let processingUnitID: UInt8 = 1
    let cameraTerminalID: UInt8 = 2
    let supportedPUControls: UInt32 = 1
    let supportedCTControls: UInt32 = 0
    let isAutoExposureSupported = false
    let isWhiteBalanceAutoSupported = false
    let isFocusAutoSupported = false
    private let control: UVCControl
    private let focusAuto: Bool?
    private let writeBehavior: WriteBehavior
    private let lock = NSLock()
    private var value = 8
    private var history: [Int] = []
    private var rangeReadCount = 0

    init(control: UVCControl = .brightness, focusAuto: Bool? = nil,
         writeBehavior: WriteBehavior = .apply) {
        self.control = control
        self.focusAuto = focusAuto
        self.writeBehavior = writeBehavior
    }

    var writes: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return history
    }

    var rangeReads: Int {
        lock.withLock { rangeReadCount }
    }

    func isSupported(_ control: UVCControl) -> Bool { control == self.control }
    func getRange(for control: UVCControl) throws -> UVCControlRange {
        lock.withLock { rangeReadCount += 1 }
        return UVCControlRange(minimum: 3, maximum: 23, resolution: 5, defaultValue: 8)
    }
    func getValue(for control: UVCControl, request: UVCRequest) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func setValue(_ value: Int, for control: UVCControl) throws {
        lock.lock()
        defer { lock.unlock() }
        history.append(value)
        switch writeBehavior {
        case .apply: self.value = value
        case .ignore: break
        case .fail: throw TestError.rejected
        }
    }
    func getAutoExposureMode() throws -> Int { throw TestError.unsupported }
    func getWhiteBalanceAuto() throws -> Bool { throw TestError.unsupported }
    func getFocusAuto() throws -> Bool {
        guard let focusAuto else { throw TestError.unsupported }
        return focusAuto
    }
    func setAutoExposure(enabled: Bool) throws { throw TestError.unsupported }
    func setWhiteBalanceAuto(_ enabled: Bool) throws { throw TestError.unsupported }
    func setFocusAuto(_ enabled: Bool) throws {
        guard focusAuto != nil else { throw TestError.unsupported }
    }
}
