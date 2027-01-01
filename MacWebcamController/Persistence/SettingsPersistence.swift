import Foundation

// MARK: - Settings Persistence

/// Saves and restores per-camera UVC control values using UserDefaults.
/// Key format: "camera.<uniqueID>.<control.rawValue>"
// UserDefaults supports concurrent access; this value exposes no mutable state.
struct SettingsPersistence: @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(for control: UVCControl, cameraID: String) -> String {
        "camera.\(cameraID).\(control.rawValue)"
    }

    func save(value: Int, for control: UVCControl, cameraID: String) {
        defaults.set(value, forKey: key(for: control, cameraID: cameraID))
    }

    func load(for control: UVCControl, cameraID: String) -> Int? {
        guard let raw = defaults.object(forKey: key(for: control, cameraID: cameraID)) else { return nil }
        if let value = raw as? Int { return value }
        if let number = raw as? NSNumber { return number.intValue }
        if let string = raw as? String, let value = Int(string) { return value }
        return nil
    }

    func saveAll(controls: [UVCControl: Int], cameraID: String) {
        for (control, value) in controls {
            save(value: value, for: control, cameraID: cameraID)
        }
    }

    func loadAll(cameraID: String) -> [UVCControl: Int] {
        let prefix = "camera.\(cameraID)."
        var result: [UVCControl: Int] = [:]
        result.reserveCapacity(UVCControl.allCases.count)
        for control in UVCControl.allCases {
            guard let raw = defaults.object(forKey: prefix + control.rawValue) else { continue }
            if let value = raw as? Int {
                result[control] = value
            } else if let number = raw as? NSNumber {
                result[control] = number.intValue
            } else if let string = raw as? String, let value = Int(string) {
                result[control] = value
            }
        }
        return result
    }

    func loadRules(cameraID: String) -> CameraRules {
        guard let data = defaults.data(forKey: "camera.\(cameraID).rules"),
              let rules = try? JSONDecoder().decode(CameraRules.self, from: data) else { return CameraRules() }
        return rules
    }

    func saveRules(_ rules: CameraRules, cameraID: String) {
        if let data = try? JSONEncoder().encode(rules) {
            defaults.set(data, forKey: "camera.\(cameraID).rules")
        }
    }

    func clearAll(cameraID: String) {
        let prefix = "camera.\(cameraID)."
        for control in UVCControl.allCases {
            defaults.removeObject(forKey: prefix + control.rawValue)
        }
    }

    /// Copies persisted values and presets when the same camera reconnects with a
    /// different AVFoundation ID, for example after moving it to another USB port.
    /// The caller must establish physical identity first. Existing target values
    /// and preset IDs win; source data remains available on the original port.
    func migrateCameraData(from oldCameraID: String, to newCameraID: String) {
        guard !oldCameraID.isEmpty,
              !newCameraID.isEmpty,
              oldCameraID != newCameraID else { return }

        for control in UVCControl.allCases {
            guard load(for: control, cameraID: newCameraID) == nil,
                  let value = load(for: control, cameraID: oldCameraID) else { continue }
            save(value: value, for: control, cameraID: newCameraID)
        }

        if defaults.object(forKey: "camera.\(newCameraID).rules") == nil,
           let data = defaults.data(forKey: "camera.\(oldCameraID).rules") {
            defaults.set(data, forKey: "camera.\(newCameraID).rules")
        }
        if loadLink(cameraID: newCameraID) == nil, let link = loadLink(cameraID: oldCameraID) {
            saveLink(link, cameraID: newCameraID)
        }
        let oldPresets = loadPresets(cameraID: oldCameraID)
        guard !oldPresets.isEmpty else { return }
        // Never replace unreadable target data with a partial migration.
        let targetPresets: [CameraPreset]
        if let existing = defaults.object(forKey: presetsKey(for: newCameraID)) {
            guard let data = existing as? Data,
                  let decoded = try? JSONDecoder().decode([CameraPreset].self, from: data) else { return }
            targetPresets = decoded
        } else {
            targetPresets = []
        }
        let existingIDs = Set(targetPresets.map(\.id))
        var merged = targetPresets
        for var preset in oldPresets where !existingIDs.contains(preset.id) {
            if merged.contains(where: { $0.isDefault == true }) { preset.isDefault = nil }
            if merged.contains(where: { $0.shortcut == preset.shortcut }) { preset.shortcut = nil }
            merged.append(preset)
        }
        savePresets(merged, cameraID: newCameraID)
    }

    // MARK: - Cached Hardware Control Ranges

    private func rangesKey(for deviceIdentity: String) -> String { "ranges.\(deviceIdentity)" }

    func loadRanges(forDeviceIdentity deviceIdentity: String) -> [UVCControl: UVCControlRange]? {
        guard !deviceIdentity.isEmpty,
              let data = defaults.data(forKey: rangesKey(for: deviceIdentity)),
              let raw = try? JSONDecoder().decode([String: UVCControlRange].self, from: data)
        else { return nil }
        var result: [UVCControl: UVCControlRange] = [:]
        result.reserveCapacity(raw.count)
        for (key, range) in raw {
            if let control = UVCControl(rawValue: key) {
                result[control] = range
            }
        }
        return result.isEmpty ? nil : result
    }

    func saveRanges(_ ranges: [UVCControl: UVCControlRange], forDeviceIdentity deviceIdentity: String) {
        guard !deviceIdentity.isEmpty, !ranges.isEmpty else { return }
        var raw: [String: UVCControlRange] = [:]
        raw.reserveCapacity(ranges.count)
        for (control, range) in ranges {
            raw[control.rawValue] = range
        }
        guard let data = try? JSONEncoder().encode(raw) else { return }
        defaults.set(data, forKey: rangesKey(for: deviceIdentity))
    }

    // MARK: - Named Presets

    private func presetsKey(for cameraID: String) -> String { "presets.\(cameraID)" }

    // Each direct CLI invocation runs in a new process. Store the position by ID
    // so reordering or removing presets cannot silently select a different item.
    func directPresetID(cameraID: String) -> UUID? {
        defaults.string(forKey: "directPresetID.\(cameraID)").flatMap(UUID.init(uuidString:))
    }

    func saveDirectPresetID(_ id: UUID, cameraID: String) {
        defaults.set(id.uuidString, forKey: "directPresetID.\(cameraID)")
    }

    func loadPresets(cameraID: String) -> [CameraPreset] {
        guard let data = defaults.data(forKey: presetsKey(for: cameraID)),
              let presets = try? JSONDecoder().decode([CameraPreset].self, from: data)
        else { return [] }
        return presets
    }

    func savePresets(_ presets: [CameraPreset], cameraID: String) {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        defaults.set(data, forKey: presetsKey(for: cameraID))
    }

    func loadLink(cameraID: String) -> PresetLink? {
        guard let data = defaults.data(forKey: "presetLink.\(cameraID)") else { return nil }
        return try? JSONDecoder().decode(PresetLink.self, from: data)
    }

    func saveLink(_ link: PresetLink?, cameraID: String) {
        defaults.set(link.flatMap { try? JSONEncoder().encode($0) }, forKey: "presetLink.\(cameraID)")
    }

    // MARK: - Last Selected Camera

    private let lastSelectedCameraIDKey = "lastSelectedCameraID"
    private let lastSelectedCameraNameKey = "lastSelectedCameraName"

    func saveLastSelectedCamera(id: String, name: String, physicalID: String? = nil) {
        defaults.set(id, forKey: lastSelectedCameraIDKey)
        defaults.set(name, forKey: lastSelectedCameraNameKey)
        defaults.set(physicalID, forKey: "lastSelectedPhysicalCameraID")
    }

    func loadLastSelectedCamera() -> (id: String?, name: String?, physicalID: String?) {
        let id = defaults.string(forKey: lastSelectedCameraIDKey)
        let name = defaults.string(forKey: lastSelectedCameraNameKey)
        return (id, name, defaults.string(forKey: "lastSelectedPhysicalCameraID"))
    }
}
