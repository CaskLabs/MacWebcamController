import XCTest
@testable import MacWebcamController

final class DirectUVCExecutorTests: XCTestCase {
    private let suite = "DirectUVC.\(UUID())"
    private let device = AutomationMockDevice(brightness: 25)
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private var persistence: SettingsPersistence { SettingsPersistence(defaults: defaults) }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func runCommand(_ command: AutomationCommand, id: String = "cam") -> AutomationResponse {
        let camera = CameraInfo(id: id, name: "Camera", modelID: "", locationID: 1,
                                vendorID: 1, productID: 1, uvcDevice: device)
        return DirectUVCExecutor.execute(command, cameras: [camera], defaults: defaults)
    }

    private func cycle(favorites: Bool = false, reverse: Bool = false, id: String = "cam") -> AutomationResponse {
        runCommand(.cyclePreset(favoritesOnly: favorites, reverse: reverse, camera: nil), id: id)
    }

    func testCyclesAcrossInvocationsAndCamerasWithFilteringAndWraparound() {
        var a = CameraPreset(name: "A", values: ["brightness": 10])
        a.favorite = true
        let b = CameraPreset(name: "B", values: ["brightness": 20])
        var c = CameraPreset(name: "C", values: ["brightness": 30])
        c.favorite = true
        let unsupported = CameraPreset(name: "Focus", values: ["focusAbsolute": 40])
        for id in ["cam", "second"] {
            persistence.savePresets([a, unsupported, b, c], cameraID: id)
        }
        XCTAssertTrue(cycle().ok)
        XCTAssertEqual(device.currentValue(for: .brightness), 10)
        XCTAssertTrue(cycle().ok)
        XCTAssertEqual(device.currentValue(for: .brightness), 20)
        XCTAssertTrue(cycle(reverse: true, id: "second").ok)
        XCTAssertEqual(persistence.directPresetID(cameraID: "second"), c.id)
        XCTAssertTrue(cycle().ok)
        XCTAssertEqual(persistence.directPresetID(cameraID: "cam"), c.id)
        XCTAssertTrue(cycle().ok)
        XCTAssertEqual(device.currentValue(for: .brightness), 10)
        XCTAssertTrue(cycle(reverse: true).ok)
        XCTAssertEqual(device.currentValue(for: .brightness), 30)
        XCTAssertTrue(cycle(favorites: true).ok)
        XCTAssertEqual(device.currentValue(for: .brightness), 10)
        XCTAssertTrue(cycle(favorites: true).ok)
        XCTAssertEqual(device.currentValue(for: .brightness), 30)
        persistence.savePresets([a, b], cameraID: "cam")
        XCTAssertTrue(cycle(reverse: true).ok)
        XCTAssertEqual(device.currentValue(for: .brightness), 20)
        XCTAssertTrue(runCommand(.applyPreset(query: "A", camera: nil)).ok)
        XCTAssertTrue(cycle().ok)
        XCTAssertEqual(device.currentValue(for: .brightness), 20)
        persistence.savePresets([unsupported], cameraID: "cam")
        XCTAssertEqual(cycle().errorCode, "no_presets")
    }

    func testFailedCycleRetriesSamePresetAndDoesNotSaveFailedWrite() {
        let a = CameraPreset(name: "A", values: ["brightness": 10])
        let b = CameraPreset(name: "B", values: ["brightness": 20])
        persistence.savePresets([a, b], cameraID: "cam")
        XCTAssertTrue(cycle().ok)
        device.failedWrite = .brightness
        let failed = cycle()
        XCTAssertEqual(failed.errorCode, "hardware_error")
        XCTAssertTrue(failed.message.contains("Brightness"))
        XCTAssertEqual(persistence.load(for: .brightness, cameraID: "cam"), 10)
        XCTAssertEqual(persistence.directPresetID(cameraID: "cam"), a.id)
        device.failedWrite = nil
        XCTAssertTrue(cycle().ok)
        XCTAssertEqual(device.currentValue(for: .brightness), 20)
    }

    func testFailedAutoModeBlocksDependentWritesButAllowsOtherControls() {
        let preset = CameraPreset(name: "Desk", values: ["brightness": 40, "exposureAbsolute": 125],
                                  autoExposureEnabled: false)
        persistence.savePresets([preset], cameraID: "cam")
        device.failExposureModeChange = true
        let response = runCommand(.applyPreset(query: "Desk", camera: nil))
        XCTAssertEqual(response.errorCode, "hardware_error")
        XCTAssertEqual(device.currentValue(for: .exposureAbsolute), 100)
        XCTAssertEqual(device.currentValue(for: .brightness), 40)
        XCTAssertNil(persistence.directPresetID(cameraID: "cam"))
    }

    func testResetReportsFailedControlAndKeepsConfirmedValues() {
        device.failedWrite = .brightness
        let response = runCommand(.resetAll(camera: nil))
        XCTAssertEqual(response.errorCode, "hardware_error")
        XCTAssertTrue(response.message.contains("Brightness"))
        XCTAssertNil(persistence.load(for: .brightness, cameraID: "cam"))
        XCTAssertEqual(persistence.load(for: .exposureAbsolute, cameraID: "cam"), 100)
    }

    func testIgnoredWriteFailsInsteadOfAdvancingCycle() {
        let preset = CameraPreset(name: "Desk", values: ["brightness": 40])
        persistence.savePresets([preset], cameraID: "cam")
        device.ignoredWrite = .brightness
        XCTAssertEqual(cycle().errorCode, "hardware_error")
        XCTAssertNil(persistence.directPresetID(cameraID: "cam"))
        XCTAssertNil(persistence.load(for: .brightness, cameraID: "cam"))
    }

    func testReadbackFailureNeverPersistsRequestedValue() {
        device.failReadAfterWrite = .brightness
        let response = runCommand(.setControl(control: "brightness", value: .absolute(70), disableAuto: false, camera: nil))
        XCTAssertEqual(response.errorCode, "hardware_error")
        XCTAssertNil(persistence.load(for: .brightness, cameraID: "cam"))
    }

    func testAutoLockDoesNotClaimFailedModeWasLocked() {
        device.failedWrite = .exposureAbsolute
        let response = runCommand(.autoLock(modes: nil, settleMilliseconds: 0, camera: nil))
        XCTAssertEqual(response.errorCode, "auto_lock_failed")
        guard case .autoLock(let summary) = response.payload else { return XCTFail("Missing auto-lock result") }
        XCTAssertTrue(summary.lockedModes.isEmpty)
        XCTAssertEqual(summary.errors.count, 1)
        XCTAssertNil(persistence.load(for: .exposureAbsolute, cameraID: "cam"))
    }
}
