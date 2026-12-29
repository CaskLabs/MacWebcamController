import Foundation

// MARK: - Camera Preset

struct CameraPreset: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var values: [String: Int]  // UVCControl.rawValue → Int
    var autoExposureEnabled: Bool?
    var whiteBalanceAutoEnabled: Bool?
    var focusAutoEnabled: Bool?

    // Missing metadata in a legacy preset means a full-camera snapshot.
    var groups: Set<PresetGroup>?
    var icon: String?
    var tint: PresetTint?
    var favorite: Bool?
    var isDefault: Bool?
    var shortcut: Int?

    init(name: String, values: [String: Int],
         autoExposureEnabled: Bool? = nil,
         whiteBalanceAutoEnabled: Bool? = nil,
         focusAutoEnabled: Bool? = nil) {
        self.id = UUID()
        self.name = name
        self.values = values
        self.autoExposureEnabled = autoExposureEnabled
        self.whiteBalanceAutoEnabled = whiteBalanceAutoEnabled
        self.focusAutoEnabled = focusAutoEnabled
    }
}

enum PresetTint: String, Codable, CaseIterable {
    case blue, purple, pink, red, orange, green, gray
}

enum PresetGroup: String, Codable, CaseIterable {
    case brightness, contrast, saturation, sharpness, gamma, exposure, focus, whiteBalance, antiFlicker, zoom, pan, tilt

    var controls: [UVCControl] {
        switch self {
        case .brightness: [.brightness]
        case .contrast: [.contrast]
        case .saturation: [.saturation]
        case .sharpness: [.sharpness]
        case .gamma: [.gamma]
        case .exposure: [.exposureAbsolute, .gain, .backlightCompensation]
        case .focus: [.focusAbsolute]
        case .zoom: [.zoomAbsolute]
        case .pan: [.panAbsolute]
        case .tilt: [.tiltAbsolute]
        case .whiteBalance: [.whiteBalanceTemperature]
        case .antiFlicker: [.powerlineFrequency]
        }
    }

    var title: String {
        self == .exposure ? "Exposure & Gain" : controls[0].displayName
    }
}

extension CameraPreset {
    static let icons = ["camera", "video", "sun.max", "moon.stars", "house", "briefcase", "person", "mic", "lightbulb", "display"]
    var scope: Set<PresetGroup> { groups ?? Set(PresetGroup.allCases) }
    var includedControls: Set<UVCControl> { Set(scope.flatMap(\.controls)) }

    static func next(in candidates: [CameraPreset], after id: UUID?, reverse: Bool) -> CameraPreset? {
        guard let id, let index = candidates.firstIndex(where: { $0.id == id }) else {
            return reverse ? candidates.last : candidates.first
        }
        let offset = reverse ? -1 : 1
        return candidates[(index + offset + candidates.count) % candidates.count]
    }

    // Keyboard assignments and automatic activation belong to the local camera.
    var portable: Self {
        var copy = self
        copy.shortcut = nil
        copy.isDefault = nil
        return copy
    }

    func duplicate() -> Self {
        var copy = portable
        copy.id = UUID()
        copy.name += " Copy"
        return copy
    }
}

enum PresetFile {
    enum Failure: LocalizedError {
        case invalid, conflict
        var errorDescription: String? {
            switch self {
            case .invalid: "Invalid preset file. Choose a JSON library exported by MacWebcamController."
            case .conflict: "Local and shared presets both changed. Export a backup, disconnect sync and import the shared file to merge."
            }
        }
    }

    static func encode(_ presets: [CameraPreset]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(presets.map(\.portable))
    }

    static func read(_ url: URL) throws -> [CameraPreset] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 4 * 1024 * 1024
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit,
              var presets = try? JSONDecoder().decode([CameraPreset].self, from: data),
              Set(presets.map(\.id)).count == presets.count else { throw Failure.invalid }
        for i in presets.indices {
            var preset = presets[i].portable
            preset.name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !preset.name.isEmpty, !preset.scope.isEmpty,
                  preset.icon.map(CameraPreset.icons.contains) ?? true,
                  preset.values.keys.allSatisfy({ UVCControl(rawValue: $0) != nil }) else { throw Failure.invalid }
            presets[i] = preset
        }
        return presets
    }
}

/// An opt-in file in a user-selected folder (e.g. iCloud Drive). Only the selected
/// camera syncs. Never replace a file if both sides changed since the last sync.
struct PresetLink: Codable, Equatable, Sendable {
    let url: URL
    var baseline: [CameraPreset]

    // A missing value preserves automatic sync for links from older versions.
    var automatic: Bool?
    var lastChecked: Date?

    func reconcile(_ local: [CameraPreset], presenter: NSFilePresenter? = nil) throws -> [CameraPreset] {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordinationError: NSError?
        var result: Result<[CameraPreset], Error> = .failure(PresetFile.Failure.invalid)
        // A read-only check must not announce another write to other presenters.
        if local == baseline {
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
                result = Result { try PresetFile.read(file) }
            }
        } else {
            coordinator.coordinate(writingItemAt: url, options: [], error: &coordinationError) { file in
                result = Result {
                    let remote = try PresetFile.read(file)
                    if remote == local { return remote }
                    guard remote == baseline else { throw PresetFile.Failure.conflict }
                    try PresetFile.encode(local).write(to: file, options: .atomic)
                    return local
                }
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }
}
