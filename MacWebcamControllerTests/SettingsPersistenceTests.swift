import XCTest
@testable import MacWebcamController

final class SettingsPersistenceTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var persistence: SettingsPersistence!

    override func setUp() {
        super.setUp()
        suiteName = "SettingsPersistenceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        persistence = SettingsPersistence(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        persistence = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testPortablePresetFileRoundTripAndValidation() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var preset = CameraPreset(name: "Portrait", values: ["brightness": 8])
        preset.favorite = true
        preset.groups = [.brightness]
        preset.tint = .green
        preset.icon = "person"
        preset.isDefault = true
        preset.shortcut = 8
        persistence.savePresets([preset], cameraID: "local")
        XCTAssertEqual(persistence.loadPresets(cameraID: "local"), [preset])
        try PresetFile.encode([preset]).write(to: url)
        let loaded = try PresetFile.read(url)
        XCTAssertEqual(loaded, [preset.portable])
        XCTAssertNil(loaded.first?.shortcut)
        XCTAssertNil(loaded.first?.isDefault)
        try PresetFile.encode([preset, preset]).write(to: url)
        XCTAssertThrowsError(try PresetFile.read(url))
        preset.groups = []
        try PresetFile.encode([preset]).write(to: url)
        XCTAssertThrowsError(try PresetFile.read(url))
        try Data("bad json".utf8).write(to: url)
        XCTAssertThrowsError(try PresetFile.read(url))
    }

    func testSyncPullPushConflictAndDisconnect() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = CameraPreset(name: "Original", values: ["brightness": 8])
        var local = original
        local.name = "Local"
        var remote = original
        remote.name = "Remote"
        let link = PresetLink(url: url, baseline: [original])
        persistence.saveLink(link, cameraID: "camera")
        XCTAssertEqual(persistence.loadLink(cameraID: "camera"), link)
        try PresetFile.encode([original]).write(to: url)
        XCTAssertEqual(try link.reconcile([local]), [local])
        XCTAssertEqual(try PresetFile.read(url), [local])
        try PresetFile.encode([remote]).write(to: url)
        XCTAssertEqual(try link.reconcile([original]), [remote])
        XCTAssertThrowsError(try link.reconcile([local]))
        XCTAssertEqual(try PresetFile.read(url), [remote])
        persistence.saveLink(nil, cameraID: "camera")
        XCTAssertNil(persistence.loadLink(cameraID: "camera"))
    }

    func testMigrationKeepsOnlyOneDefaultAndShortcut() {
        var old = CameraPreset(name: "Old", values: [:])
        old.isDefault = true
        old.shortcut = 1
        var new = old.duplicate()
        new.isDefault = true
        new.shortcut = 1
        persistence.savePresets([old], cameraID: "old")
        persistence.savePresets([new], cameraID: "new")
        persistence.migrateCameraData(from: "old", to: "new")
        XCTAssertEqual(persistence.loadPresets(cameraID: "new"), [new, old.portable])
    }

    func testSavesLoadsAndClearsControlValuesPerCamera() {
        persistence.save(value: -12, for: .brightness, cameraID: "camera-a")

        XCTAssertEqual(persistence.load(for: .brightness, cameraID: "camera-a"), -12)
        XCTAssertNil(persistence.load(for: .brightness, cameraID: "camera-b"))

        persistence.clearAll(cameraID: "camera-a")
        XCTAssertNil(persistence.load(for: .brightness, cameraID: "camera-a"))
    }

    func testMigratesValuesAndPresetsWithoutDeletingSource() throws {
        persistence.save(value: 42, for: .contrast, cameraID: "old-port")
        persistence.savePresets([
            CameraPreset(name: "Desk", values: [UVCControl.contrast.rawValue: 42])
        ], cameraID: "old-port")

        persistence.migrateCameraData(from: "old-port", to: "new-port")

        XCTAssertEqual(persistence.load(for: .contrast, cameraID: "new-port"), 42)
        XCTAssertEqual(persistence.load(for: .contrast, cameraID: "old-port"), 42)
        let migrated = persistence.loadPresets(cameraID: "new-port")
        XCTAssertEqual(migrated.count, 1)
        XCTAssertEqual(migrated.first?.name, "Desk")
        XCTAssertEqual(migrated.first?.values[UVCControl.contrast.rawValue], 42)
    }

    func testPresetRoundTripPreservesAllAutoModes() throws {
        let preset = CameraPreset(
            name: "Automatic",
            values: [UVCControl.brightness.rawValue: 12],
            autoExposureEnabled: true,
            whiteBalanceAutoEnabled: true,
            focusAutoEnabled: true
        )

        persistence.savePresets([preset], cameraID: "camera-a")

        let loaded = try XCTUnwrap(persistence.loadPresets(cameraID: "camera-a").first)
        XCTAssertEqual(loaded.autoExposureEnabled, true)
        XCTAssertEqual(loaded.whiteBalanceAutoEnabled, true)
        XCTAssertEqual(loaded.focusAutoEnabled, true)
    }

    func testLoadsLegacyPresetWithoutFocusAutoMode() throws {
        let id = UUID()
        let data = try JSONSerialization.data(withJSONObject: [[
            "id": id.uuidString,
            "name": "Legacy",
            "values": [UVCControl.focusAbsolute.rawValue: 25],
            "autoExposureEnabled": true,
            "whiteBalanceAutoEnabled": true
        ]])
        defaults.set(data, forKey: "presets.camera-a")

        let loaded = try XCTUnwrap(persistence.loadPresets(cameraID: "camera-a").first)
        XCTAssertEqual(loaded.id, id)
        XCTAssertNil(loaded.focusAutoEnabled)
    }

    func testAutomaticModesIdentifyOnlyTheirManualControls() {
        XCTAssertTrue(UVCControl.exposureAbsolute.isManagedAutomatically(
            autoExposure: true, autoWhiteBalance: false, autoFocus: false
        ))
        XCTAssertTrue(UVCControl.gain.isManagedAutomatically(
            autoExposure: true, autoWhiteBalance: false, autoFocus: false
        ))
        XCTAssertTrue(UVCControl.backlightCompensation.isManagedAutomatically(
            autoExposure: true, autoWhiteBalance: false, autoFocus: false
        ))
        XCTAssertTrue(UVCControl.whiteBalanceTemperature.isManagedAutomatically(
            autoExposure: false, autoWhiteBalance: true, autoFocus: false
        ))
        XCTAssertTrue(UVCControl.focusAbsolute.isManagedAutomatically(
            autoExposure: false, autoWhiteBalance: false, autoFocus: true
        ))
        XCTAssertFalse(UVCControl.brightness.isManagedAutomatically(
            autoExposure: true, autoWhiteBalance: true, autoFocus: true
        ))
    }

    func testSavesAndLoadsLastSelectedCamera() {
        let initial = persistence.loadLastSelectedCamera()
        XCTAssertNil(initial.id)
        XCTAssertNil(initial.name)

        persistence.saveLastSelectedCamera(id: "camera-xyz", name: "Logitech Brio")
        let loaded = persistence.loadLastSelectedCamera()
        XCTAssertEqual(loaded.id, "camera-xyz")
        XCTAssertEqual(loaded.name, "Logitech Brio")
    }
    func testMigrationPreservesTargetValuesAndMergesPresetsIdempotently() {
        let source = CameraPreset(name: "Source", values: ["brightness": 2])
        var target = source
        target.name = "Edited on target"
        let extra = CameraPreset(name: "Extra", values: [:])
        persistence.save(value: 12, for: .brightness, cameraID: "old")
        persistence.save(value: 99, for: .brightness, cameraID: "new")
        persistence.save(value: 42, for: .contrast, cameraID: "old")
        persistence.savePresets([source, extra], cameraID: "old")
        persistence.savePresets([target], cameraID: "new")

        persistence.migrateCameraData(from: "old", to: "new")
        persistence.migrateCameraData(from: "old", to: "new")

        XCTAssertEqual(persistence.load(for: .brightness, cameraID: "new"), 99)
        XCTAssertEqual(persistence.load(for: .contrast, cameraID: "new"), 42)
        let presets = persistence.loadPresets(cameraID: "new")
        XCTAssertEqual(presets.count, 2)
        XCTAssertEqual(presets.first?.name, "Edited on target")
        XCTAssertEqual(presets.last?.id, extra.id)
    }

    func testMigrationDoesNotReplaceCorruptTargetPresets() {
        let invalid = Data("invalid-json".utf8)
        defaults.set(invalid, forKey: "presets.new")
        persistence.savePresets([CameraPreset(name: "Source", values: [:])], cameraID: "old")
        persistence.migrateCameraData(from: "old", to: "new")
        XCTAssertEqual(defaults.data(forKey: "presets.new"), invalid)
    }

    func testLastPhysicalIdentityIsClearedForCamerasWithoutSerialNumber() {
        persistence.saveLastSelectedCamera(id: "a", name: "Webcam", physicalID: "serial-a")
        XCTAssertEqual(persistence.loadLastSelectedCamera().physicalID, "serial-a")
        persistence.saveLastSelectedCamera(id: "b", name: "Webcam")
        XCTAssertNil(persistence.loadLastSelectedCamera().physicalID)
    }

    func testSavesAndLoadsCachedControlRangesByDeviceIdentity() {
        let ranges: [UVCControl: UVCControlRange] = [
            .brightness: UVCControlRange(minimum: -64, maximum: 64, resolution: 1, defaultValue: 0),
            .whiteBalanceTemperature: UVCControlRange(minimum: 2800, maximum: 6500, resolution: 10, defaultValue: 4600)
        ]
        XCTAssertNil(persistence.loadRanges(forDeviceIdentity: "dev-1"))
        persistence.saveRanges(ranges, forDeviceIdentity: "dev-1")
        XCTAssertEqual(persistence.loadRanges(forDeviceIdentity: "dev-1"), ranges)
        XCTAssertNil(persistence.loadRanges(forDeviceIdentity: "dev-2"))
    }

}
