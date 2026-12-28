import Carbon
import SwiftUI
import XCTest
import Observation
@testable import MacWebcamController

final class CameraViewModelTests: XCTestCase, @unchecked Sendable {
    @MainActor
    func testManualSyncPersistsAndWaitsForExplicitRefresh() async throws {
        let suite = "Presets.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults))
        let device = TestCameraDevice()
        await load(model, device: device)
        try PresetFile.encode([]).write(to: url)
        let sync = model.presetSync
        sync.connect(to: url, contents: [], automatic: false)
        defer { sync.disconnect() }
        model.savePreset(CameraPreset(name: "Manual", values: [:]), capture: true)
        XCTAssertFalse(sync.isSyncing)
        await load(model, device: device)
        sync.refreshIfAutomatic()
        XCTAssertFalse(sync.isAutomatic)
        XCTAssertFalse(sync.isSyncing)
        XCTAssertNil(sync.link?.lastChecked)
        XCTAssertEqual(try PresetFile.read(url), [])
        sync.refresh()
        try await waitForSync(sync)
        XCTAssertNotNil(sync.link?.lastChecked)
        XCTAssertEqual(try PresetFile.read(url), model.presets.map(\.portable))
        sync.setAutomatic(true)
        try await waitForSync(sync)
        XCTAssertTrue(sync.isAutomatic)
        sync.setAutomatic(false)
        XCTAssertEqual(model.persistence.loadLink(cameraID: "camera")?.automatic, false)
    }

    @MainActor
    func testAutomaticSyncPushesEditsAndObservesCoordinatedFileChanges() async throws {
        let suite = "Presets.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults))
        await load(model, device: TestCameraDevice())
        try PresetFile.encode([]).write(to: url)
        let sync = model.presetSync
        sync.connect(to: url, contents: [])
        defer { sync.disconnect() }
        try await waitForSync(sync)
        model.savePreset(CameraPreset(name: "Local", values: [:]), capture: true)
        try await waitForSync(sync)
        let local = try PresetFile.read(url)
        XCTAssertEqual(local.first?.name, "Local")
        let updated = expectation(description: "Presenter noticed shared file changes")
        withObservationTracking {
            _ = model.presets
        } onChange: {
            updated.fulfill()
        }
        let remote = [CameraPreset(name: "Remote", values: ["brightness": 13])]
        _ = try await Task.detached {
            try PresetLink(url: url, baseline: local).reconcile(remote)
        }.value
        await fulfillment(of: [updated], timeout: 4)
        XCTAssertEqual(model.presets, remote)
        XCTAssertNil(sync.error)
    }

    @MainActor
    private func waitForSync(_ sync: PresetSync) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while sync.isSyncing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(sync.isSyncing)
        XCTAssertNil(sync.error)
    }

    @MainActor
    func testHotKeyDispatchAppliesBoundPreset() async throws {
        let suite = "Presets.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults), ioQueue: queue)
        let device = TestCameraDevice()
        await load(model, device: device)
        var preset = CameraPreset(name: "Shortcut", values: ["brightness": 13])
        preset.shortcut = 8
        model.savePreset(preset, capture: false)
        let keys = PresetHotKeys()
        keys.start(model)
        defer { keys.stop() }
        try XCTSkipIf(model.unavailableShortcuts.contains(8), "Global shortcut already in use")
        // Deliver only to this test process, without synthesizing system keystrokes.
        var event: EventRef?
        XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                   0, 0, &event), noErr)
        let press = try XCTUnwrap(event)
        defer { ReleaseEvent(press) }
        var id = EventHotKeyID(signature: PresetHotKeys.signature, id: 8)
        XCTAssertEqual(SetEventParameter(press, EventParamName(kEventParamDirectObject),
                                         EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id), noErr)
        XCTAssertEqual(SendEventToEventTarget(press, GetApplicationEventTarget()), noErr)
        await drain(queue)
        XCTAssertEqual(model.activePresetID, preset.id)
        XCTAssertEqual(device.writes, [13])
    }

    @MainActor
    func testLinkedLibraryRefreshKeepsLocalBindingsAndDoesNotApplyRemoteEdit() async throws {
        let suite = "Presets.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let persistence = SettingsPersistence(defaults: defaults)
        let model = CameraViewModel(persistence: persistence)
        let device = TestCameraDevice()
        await load(model, device: device)
        var preset = CameraPreset(name: "Local", values: ["brightness": 8])
        preset.isDefault = true
        preset.shortcut = 9
        model.savePreset(preset, capture: true)
        try PresetFile.encode([preset]).write(to: url)
        model.presetSync.connect(to: url, contents: [preset.portable])
        defer { model.presetSync.disconnect() }
        var remote = preset.portable
        remote.values["brightness"] = 23
        try PresetFile.encode([remote]).write(to: url, options: .atomic)
        let pulled = expectation(description: "Remote edit pulled")
        withObservationTracking {
            _ = model.presets
        } onChange: {
            pulled.fulfill()
        }
        model.presetSync.refresh()
        await fulfillment(of: [pulled], timeout: 3)
        XCTAssertNil(model.presetSync.error)
        XCTAssertTrue(model.activePresetModified)
        XCTAssertEqual(model.activePreset?.shortcut, 9)
        XCTAssertEqual(model.activePreset?.isDefault, true)
        XCTAssertTrue(device.writes.isEmpty)
        XCTAssertEqual(persistence.loadPresets(cameraID: "camera").first?.portable, remote)
    }

    @MainActor
    func testPresetViewsLayOutWithMockCamera() async {
        let suite = "Presets.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults))
        await load(model, device: TestCameraDevice())
        var preset = CameraPreset(name: "Meeting", values: [:])
        preset.favorite = true
        preset.groups = [.brightness]
        model.savePreset(preset, capture: true)
        let textSize = AppTextSize(defaults: defaults)
        let panel = NSHostingView(rootView: VStack {
            PresetsSection()
            QuickPresets()
            CameraHistoryButtons()
        }.environment(model).appTextSize(textSize).frame(width: 320))
        XCTAssertGreaterThan(panel.fittingSize.height, 60)
        let settings = NSHostingView(
            rootView: SettingsView(openDiagnostics: {}).environment(model).appTextSize(textSize).frame(width: 420, height: 500)
        )
        XCTAssertGreaterThan(settings.fittingSize.height, 300)
        let editor = NSHostingView(rootView: PresetEditor(draft: preset).environment(model).appTextSize(textSize))
        XCTAssertGreaterThan(editor.fittingSize.height, 300)
    }

    func testQuickControlPreferencesRoundTripAndFilterByDevice() throws {
        var layout = QuickControls()
        XCTAssertEqual(layout.order, [.brightness, .contrast, .whiteBalanceTemperature, .exposureAbsolute, .focusAbsolute])
        layout.remove(.contrast)
        layout.add(.gain)
        layout.add(.gain)
        layout.move(.gain, to: 0)
        XCTAssertEqual(layout.visible(on: [.brightness, .contrast, .gain]), [.gain, .brightness])
        XCTAssertTrue(layout.available.contains(.contrast))
        XCTAssertEqual(QuickControls(rawValue: layout.rawValue), layout)
        XCTAssertEqual(QuickControls(rawValue: "brightness,unknown,brightness")?.order, [.brightness])
        XCTAssertNil(QuickControls(rawValue: "unknown"))
        for control in layout.order { layout.remove(control) }
        XCTAssertEqual(QuickControls(rawValue: layout.rawValue)?.order, [])
    }

    @MainActor
    func testHistoryGroupsSliderEditsRestoresPresetsAndInvalidatesRedo() async throws {
        let suite = "History.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults))
        let device = TestCameraDevice()
        await load(model, device: device)
        let desk = CameraPreset(name: "Desk", values: ["brightness": 23])
        model.savePreset(desk, capture: false)
        model.setValue(13, for: .brightness)
        model.setValue(18, for: .brightness)
        model.applyPreset(desk)
        model.resetToDefaults()
        model.resetToDefaults()
        model.undoCameraChange()
        XCTAssertEqual(model.controls[.brightness]?.currentValue, 23)
        XCTAssertEqual(model.activePresetID, desk.id)
        model.undoCameraChange()
        XCTAssertEqual(model.controls[.brightness]?.currentValue, 18)
        XCTAssertNil(model.activePresetID)
        model.undoCameraChange()
        XCTAssertEqual(model.controls[.brightness]?.currentValue, 8)
        XCTAssertFalse(model.canUndo)
        XCTAssertTrue(model.canRedo)
        model.redoCameraChange()
        model.redoCameraChange()
        await model.drainIOQueue()
        XCTAssertEqual(device.writes.last, 23)
        XCTAssertEqual(model.activePresetID, desk.id)
        XCTAssertTrue(model.canRedo)
        model.setValue(13, for: .brightness)
        XCTAssertFalse(model.canRedo)
        model.undoCameraChange()
        model.selectCamera(nil)
        XCTAssertFalse(model.canUndo)
        XCTAssertFalse(model.canRedo)
    }

    @MainActor
    func testHistoryLimitAndKeyboardShortcuts() async throws {
        let suite = "History.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults))
        await load(model, device: TestCameraDevice())
        for i in 0..<(CameraHistory.limit + 5) {
            model.applyPreset(CameraPreset(name: "Preset", values: ["brightness": i.isMultiple(of: 2) ? 13 : 18]))
        }
        func pressZ(_ flags: NSEvent.ModifierFlags) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: "z", charactersIgnoringModifiers: "z",
                isARepeat: false, keyCode: 6))
            return AppShortcuts.handleHistory(event, model: model)
        }
        XCTAssertFalse(try pressZ([.command, .option]))
        for _ in 0..<CameraHistory.limit { XCTAssertTrue(try pressZ(.command)) }
        XCTAssertFalse(try pressZ(.command))
        for _ in 0..<CameraHistory.limit { XCTAssertTrue(try pressZ([.command, .shift])) }
        XCTAssertFalse(try pressZ([.command, .shift]))
        await model.drainIOQueue()
    }

    @MainActor
    func testPresetCaptureEditApplyModifiedAndUndo() async throws {
        let suite = "Presets.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SettingsPersistence(defaults: defaults)
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: persistence, ioQueue: queue)
        let device = TestCameraDevice()
        await load(model, device: device)
        var preset = CameraPreset(name: " Desk ", values: [:])
        preset.groups = [.brightness]
        preset.shortcut = 1
        model.savePreset(preset, capture: true)
        var edited = try XCTUnwrap(model.activePreset)
        XCTAssertEqual(edited.name, "Desk")
        XCTAssertEqual(edited.values, ["brightness": 8])
        model.setValue(13, for: .brightness)
        model.setValue(18, for: .brightness)
        XCTAssertTrue(model.activePresetModified)
        model.undoCameraChange()
        XCTAssertEqual(model.controls[.brightness]?.currentValue, 8)
        XCTAssertFalse(model.activePresetModified)
        model.setValue(18, for: .brightness)
        edited.name = "Day"
        edited.favorite = true
        model.savePreset(edited, capture: false)
        XCTAssertTrue(model.activePresetModified)
        model.applyPreset(edited)
        await drain(queue)
        XCTAssertEqual(device.writes.last, 8)
        XCTAssertFalse(model.activePresetModified)
        model.undoCameraChange()
        await drain(queue)
        XCTAssertEqual(device.writes.last, 18)
        XCTAssertTrue(model.activePresetModified)
        model.savePreset(edited, capture: true)
        XCTAssertEqual(model.activePreset?.values["brightness"], 18)
        XCTAssertFalse(model.activePresetModified)
        let copy = edited.duplicate()
        XCTAssertNil(copy.shortcut)
        model.savePreset(copy, capture: false)
        model.storePresets(Array(model.presets.reversed()))
        XCTAssertEqual(persistence.loadPresets(cameraID: "camera").map(\.id), [copy.id, edited.id])
        model.selectCamera(nil)
        XCTAssertNil(model.activePreset)
        XCTAssertFalse(model.canUndo)
        XCTAssertFalse(model.canRedo)
    }

    @MainActor
    func testPartialPresetLeavesUnrelatedAutoModeAndValuesUntouched() async {
        let suite = "Presets.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults), ioQueue: queue)
        let device = TestCameraDevice(focusAuto: true)
        await load(model, device: device)
        var light = CameraPreset(name: "Light", values: ["brightness": 17], focusAutoEnabled: false)
        light.groups = [.brightness]
        model.applyPreset(light)
        await drain(queue)
        XCTAssertEqual(device.writes, [18])
        XCTAssertTrue(model.focusAutoEnabled)
        XCTAssertNil(model.snapshot(light).focusAutoEnabled)
        XCTAssertFalse(model.activePresetModified)
        var focus = CameraPreset(name: "Focus", values: ["brightness": 3], focusAutoEnabled: false)
        focus.groups = [.focus]
        model.applyPreset(focus)
        await drain(queue)
        XCTAssertFalse(model.focusAutoEnabled)
        XCTAssertEqual(device.writes, [18])
        XCTAssertTrue(model.snapshot(focus).values.isEmpty)
        model.undoCameraChange()
        await drain(queue)
        XCTAssertTrue(model.focusAutoEnabled)
    }

    @MainActor
    func testDefaultShortcutConflictAndPortableImport() async {
        let suite = "Presets.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults), ioQueue: queue)
        let device = TestCameraDevice()
        await load(model, device: device)
        var first = CameraPreset(name: "First", values: ["brightness": 13])
        first.isDefault = true
        first.shortcut = 2
        model.savePreset(first, capture: false)
        var second = CameraPreset(name: "Second", values: ["brightness": 23])
        second.isDefault = true
        second.shortcut = 2
        model.savePreset(second, capture: false)
        XCTAssertEqual(model.presets, [first])
        second.shortcut = 3
        model.savePreset(second, capture: false)
        model.selectCamera(nil)
        await load(model, device: device)
        await drain(queue)
        XCTAssertEqual(model.activePreset?.id, second.id)
        XCTAssertEqual(device.writes.last, 23)
        model.importPresets([first, second])
        XCTAssertEqual(model.presets.count, 2)
        first.name = "Other"
        model.importPresets([first])
        XCTAssertEqual(model.presets.count, 3)
        XCTAssertEqual(model.presets.filter { $0.isDefault == true }.map(\.id), [second.id])
        XCTAssertNil(model.presets.last?.shortcut)
        XCTAssertNotEqual(model.presets.last?.id, first.id)
        XCTAssertEqual(model.presets.first?.name, "First")
    }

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
