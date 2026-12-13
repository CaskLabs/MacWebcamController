import XCTest
@testable import MacWebcamController

final class IntegrationPackExporterTests: XCTestCase {

    func testRaycastAndStreamDeckPacksWriteExecutableFilesAndSanitizeSlugs() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("IntegrationPacks.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var p1 = CameraPreset(name: "Meeting (Evening)", values: ["brightness": 65])
        p1.favorite = true
        let p2 = CameraPreset(name: "Meeting (Evening)", values: ["brightness": 40]) // duplicate name collision check

        let raycastFiles = IntegrationPackExporter.generateRaycastPack(presets: [p1, p2], cameraName: "Logitech Brio")
        let raycastDir = dir.appendingPathComponent("raycast", isDirectory: true)
        try IntegrationPackExporter.write(raycastFiles, to: raycastDir)

        XCTAssertTrue(raycastFiles.contains(where: { $0.relativePath == "mwc-apply-preset.sh" }))
        XCTAssertTrue(raycastFiles.contains(where: { $0.relativePath == "mwc-preset-meeting-evening.sh" }))
        XCTAssertTrue(raycastFiles.contains(where: { $0.relativePath == "mwc-preset-meeting-evening-2.sh" }))

        let scriptURL = raycastDir.appendingPathComponent("mwc-preset-meeting-evening.sh")
        let attrs = try FileManager.default.attributesOfItem(atPath: scriptURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertNotEqual(perms & 0o111, 0, "Raycast scripts must be executable")
        let content = try String(contentsOf: scriptURL, encoding: .utf8)
        XCTAssertTrue(content.contains("@raycast.schemaVersion 1"))
        XCTAssertTrue(content.contains("macwebcamcontroller://preset/apply"))

        let sdFiles = IntegrationPackExporter.generateStreamDeckPack(presets: [p1], cameraName: "Logitech Brio")
        let sdDir = dir.appendingPathComponent("streamdeck", isDirectory: true)
        try IntegrationPackExporter.write(sdFiles, to: sdDir)

        let guideURL = sdDir.appendingPathComponent("STREAM_DECK_SETUP.md")
        let guide = try String(contentsOf: guideURL, encoding: .utf8)
        XCTAssertTrue(guide.contains("Meeting (Evening)"))
        XCTAssertTrue(guide.contains("mwc set brightness +5"))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: sdDir.appendingPathComponent("scripts/auto-lock.sh").path))
    }

    func testWidgetSnapshotStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetSnapshot.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let snapshot = WidgetPresetSnapshot(
            updatedAt: Date(timeIntervalSince1970: 1_750_000_000),
            cameraID: "cam-1",
            cameraName: "Desk Webcam",
            hasAnyAutoModeSupported: true,
            presets: [
                WidgetPresetItem(
                    id: UUID(),
                    name: "Meeting",
                    icon: "briefcase",
                    tint: "blue",
                    favorite: true,
                    isActive: true,
                    isModified: false,
                    applyURL: "macwebcamcontroller://preset/apply?name=Meeting"
                )
            ]
        )

        WidgetSnapshotStore.save(snapshot, overrideDirectory: dir)
        let loaded = try XCTUnwrap(WidgetSnapshotStore.load(overrideDirectory: dir))
        XCTAssertEqual(loaded, snapshot)
    }
}
