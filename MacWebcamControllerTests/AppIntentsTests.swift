import AppIntents
import SwiftUI
import XCTest
@testable import MacWebcamController

final class AppIntentsTests: XCTestCase, @unchecked Sendable {

    @MainActor
    func testAppIntentsExecuteEndToEndAgainstAutomationService() async throws {
        let suite = "AppIntents.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let queue = DispatchQueue(label: suite)
        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults), ioQueue: queue)
        let device = AutomationMockDevice(identity: "intent-dev", brightness: 45, exposure: 120, autoExposure: false)
        device.settledExposureWhenAutoEnabled = 180
        let cam = CameraInfo(id: "intent-cam", name: "Intent Camera", modelID: "", locationID: 1, vendorID: 1, productID: 1, uvcDevice: device)

        let service = CameraAutomationService(viewModel: model, camerasProvider: { [cam] }, defaults: defaults)
        let previousShared = CameraAutomationService.shared
        CameraAutomationService.shared = service
        defer { CameraAutomationService.shared = previousShared }

        // Entity queries discover cameras
        let suggestedCameras = try await CameraEntityQuery().suggestedEntities()
        XCTAssertEqual(suggestedCameras.map(\.name), ["Intent Camera"])

        // SelectCameraIntent
        let selectIntent = SelectCameraIntent(camera: try XCTUnwrap(suggestedCameras.first))
        _ = try await selectIntent.perform()
        XCTAssertEqual(model.selectedCameraID, "intent-cam")

        // SetCameraControlIntent & GetCameraControlIntent
        let setIntent = SetCameraControlIntent(control: .brightness, value: 80)
        let setResult = try await setIntent.perform()
        XCTAssertEqual(setResult.value, 80)
        XCTAssertEqual(device.currentValue(for: .brightness), 80)

        let adjustIntent = AdjustCameraControlIntent(control: .brightness, delta: -10)
        let adjustResult = try await adjustIntent.perform()
        XCTAssertEqual(adjustResult.value, 70)

        let getIntent = GetCameraControlIntent(control: .brightness)
        let getResult = try await getIntent.perform()
        XCTAssertEqual(getResult.value, 70)

        // Save preset and apply via ApplyCameraPresetIntent + PresetEntityQuery
        var preset = CameraPreset(name: "Call", values: ["brightness": 35])
        preset.favorite = true
        model.savePreset(preset, capture: false)

        let suggestedPresets = try await PresetEntityQuery().suggestedEntities()
        XCTAssertEqual(suggestedPresets.map(\.name), ["Call"])

        let applyIntent = ApplyCameraPresetIntent(preset: try XCTUnwrap(suggestedPresets.first))
        _ = try await applyIntent.perform()
        XCTAssertEqual(device.currentValue(for: .brightness), 35)

        // AutoLockCameraIntent
        let autoLockIntent = AutoLockCameraIntent(mode: .autoExposure, settleMilliseconds: 0)
        _ = try await autoLockIntent.perform()
        XCTAssertEqual(device.currentValue(for: .exposureAbsolute), 180)
        XCTAssertFalse(model.autoExposureEnabled)

        // ResetCameraControlsIntent & UndoCameraChangeIntent
        _ = try await ResetCameraControlsIntent().perform()
        XCTAssertEqual(device.currentValue(for: .brightness), 50)

        _ = try await UndoCameraChangeIntent().perform()
        XCTAssertEqual(device.currentValue(for: .brightness), 35)
        _ = try await RedoCameraChangeIntent().perform()
        XCTAssertEqual(device.currentValue(for: .brightness), 50)
        let empty = await service.execute(.redo(camera: nil))
        XCTAssertEqual(empty.errorCode, "nothing_to_redo")
    }

    @MainActor
    func testAutomationSettingsViewLaysOutCleanly() {
        let suite = "AutomationView.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = CameraViewModel(persistence: SettingsPersistence(defaults: defaults))
        let shortcuts = GlobalShortcutStore(defaults: defaults)
        let textSize = AppTextSize(defaults: defaults)

        let view = NSHostingView(
            rootView: AutomationSettingsView(
                ipcRunning: true,
                ipcSocketPath: "/tmp/test.sock",
                onRefreshWidget: {}
            )
            .environment(model)
            .environment(shortcuts)
            .appTextSize(textSize)
            .frame(width: 600, height: 640)
        )
        XCTAssertGreaterThan(view.fittingSize.height, 200)
    }
}
