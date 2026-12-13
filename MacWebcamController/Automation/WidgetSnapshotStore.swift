import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Shared Widget Data Models

struct WidgetPresetItem: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let icon: String
    let tint: String
    let favorite: Bool
    let isActive: Bool
    let isModified: Bool
    let applyURL: String
}

struct WidgetPresetSnapshot: Codable, Equatable, Sendable {
    let updatedAt: Date
    let cameraID: String?
    let cameraName: String?
    let hasAnyAutoModeSupported: Bool
    let presets: [WidgetPresetItem]

    static let placeholder = WidgetPresetSnapshot(
        updatedAt: Date(),
        cameraID: nil,
        cameraName: "USB Webcam",
        hasAnyAutoModeSupported: true,
        presets: [
            WidgetPresetItem(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                name: "Meeting",
                icon: "briefcase",
                tint: "blue",
                favorite: true,
                isActive: true,
                isModified: false,
                applyURL: "macwebcamcontroller://preset/apply?name=Meeting"
            ),
            WidgetPresetItem(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                name: "Evening",
                icon: "moon.stars",
                tint: "purple",
                favorite: true,
                isActive: false,
                isModified: false,
                applyURL: "macwebcamcontroller://preset/apply?name=Evening"
            ),
            WidgetPresetItem(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
                name: "Daylight",
                icon: "sun.max",
                tint: "orange",
                favorite: true,
                isActive: false,
                isModified: false,
                applyURL: "macwebcamcontroller://preset/apply?name=Daylight"
            ),
            WidgetPresetItem(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
                name: "Streaming",
                icon: "video",
                tint: "green",
                favorite: false,
                isActive: false,
                isModified: false,
                applyURL: "macwebcamcontroller://preset/apply?name=Streaming"
            )
        ]
    )
}

// MARK: - Shared Snapshot Persistence

enum WidgetSnapshotStore {
    static let widgetKind = "MacWebcamPresetsWidget"
    static let appGroupID = "group.com.macwebcamcontroller.shared"
    private static let filename = "widget-presets-snapshot.json"

    static func snapshotFileURL(overrideDirectory: URL? = nil) -> URL {
        if let overrideDirectory {
            return overrideDirectory.appendingPathComponent(filename)
        }
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return groupURL.appendingPathComponent(filename)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("MacWebcamController", isDirectory: true)
            .appendingPathComponent(filename)
    }

    static func save(_ snapshot: WidgetPresetSnapshot, overrideDirectory: URL? = nil) {
        let url = snapshotFileURL(overrideDirectory: overrideDirectory)
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func load(overrideDirectory: URL? = nil) -> WidgetPresetSnapshot? {
        let url = snapshotFileURL(overrideDirectory: overrideDirectory)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetPresetSnapshot.self, from: data)
    }

    static func reloadWidgets() {
        #if canImport(WidgetKit)
        guard NSClassFromString("XCTestCase") == nil else { return }
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        #endif
    }
}
