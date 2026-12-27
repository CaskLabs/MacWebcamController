import Foundation

/// In-memory history belongs to a single camera selection. Both directions
/// share the same limit because navigating only transfers entries between stacks.
struct CameraHistory {
    struct Entry: Equatable {
        let settings: CameraPreset
        let activeID: UUID?
    }

    static let limit = 30
    private var past: [Entry] = []
    private var future: [Entry] = []
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func record(_ entry: Entry) {
        future.removeAll()
        if past.last != entry { past.append(entry) }
        if past.count > Self.limit { past.removeFirst() }
    }

    mutating func undo(current: Entry) -> Entry? {
        guard let entry = past.popLast() else { return nil }
        future.append(current)
        return entry
    }

    mutating func redo(current: Entry) -> Entry? {
        guard let entry = future.popLast() else { return nil }
        past.append(current)
        return entry
    }
}

extension CameraViewModel {
    var availableGroups: [PresetGroup] {
        PresetGroup.allCases.filter { group in
            !supportedControls.isDisjoint(with: group.controls)
                || (group == .focus && focusAutoSupported)
                || (group == .exposure && autoExposureSupported)
                || (group == .whiteBalance && whiteBalanceAutoSupported)
        }
    }

    var activePreset: CameraPreset? { presets.first { $0.id == activePresetID } }

    func snapshot(_ template: CameraPreset) -> CameraPreset {
        var result = template
        let scope = template.scope
        result.autoExposureEnabled = scope.contains(.exposure) && autoExposureSupported ? autoExposureEnabled : nil
        result.whiteBalanceAutoEnabled = scope.contains(.whiteBalance) && whiteBalanceAutoSupported ? whiteBalanceAutoEnabled : nil
        result.focusAutoEnabled = scope.contains(.focus) && focusAutoSupported ? focusAutoEnabled : nil
        result.values = [:]
        for control in template.includedControls where supportedControls.contains(control) {
            guard !control.isManagedAutomatically(autoExposure: autoExposureEnabled,
                autoWhiteBalance: whiteBalanceAutoEnabled, autoFocus: focusAutoEnabled) else { continue }
            result.values[control.rawValue] = controls[control]?.currentValue
        }
        return result
    }

    var activePresetModified: Bool {
        guard let preset = activePreset else { return false }
        let current = snapshot(preset)
        if let mode = preset.autoExposureEnabled, let actual = current.autoExposureEnabled, mode != actual { return true }
        if let mode = preset.whiteBalanceAutoEnabled, let actual = current.whiteBalanceAutoEnabled, mode != actual { return true }
        if let mode = preset.focusAutoEnabled, let actual = current.focusAutoEnabled, mode != actual { return true }
        for control in preset.includedControls where supportedControls.contains(control) {
            guard let value = preset.values[control.rawValue], let state = controls[control] else { continue }
            if state.error != nil || current.values[control.rawValue] != state.range.normalized(value) { return true }
        }
        return false
    }

    var canUndo: Bool { !isLoading && !isAutoLocking && history.canUndo }
    var canRedo: Bool { !isLoading && !isAutoLocking && history.canRedo }

    // Reuse the same template ID so equal hardware snapshots compare equal.
    private static let historyTemplate = CameraPreset(name: "", values: [:])
    var historyEntry: CameraHistory.Entry {
        .init(settings: snapshot(Self.historyTemplate), activeID: activePresetID)
    }

    func rememberForUndo(_ control: UVCControl? = nil) {
        guard !applyingSnapshot else { return }
        let now = ContinuousClock.now
        defer { lastManualChange = control.map { ($0, now) } }
        if let control, let lastManualChange, lastManualChange.control == control,
           now - lastManualChange.at < .milliseconds(500) { return }
        history.record(historyEntry)
    }

    /// Presets, resets and combined auto-mode changes each count as one edit.
    func groupedChange(_ change: () -> Void) {
        let before = historyEntry
        applyingSnapshot = true
        change()
        applyingSnapshot = false
        lastManualChange = nil
        if before != historyEntry { history.record(before) }
    }

    func undoCameraChange() {
        guard canUndo else { return }
        let current = historyEntry
        if let entry = history.undo(current: current) { restoreHistory(entry) }
    }

    func redoCameraChange() {
        guard canRedo else { return }
        let current = historyEntry
        if let entry = history.redo(current: current) { restoreHistory(entry) }
    }

    private func restoreHistory(_ entry: CameraHistory.Entry) {
        lastManualChange = nil
        applyingSnapshot = true
        defer { applyingSnapshot = false }
        restore(entry.settings)
        activePresetID = presets.first { $0.id == entry.activeID }?.id
    }

    func canApply(_ preset: CameraPreset) -> Bool {
        guard !isLoading else { return false }
        let scope = preset.scope
        return (scope.contains(.exposure) && autoExposureSupported && preset.autoExposureEnabled != nil)
            || (scope.contains(.whiteBalance) && whiteBalanceAutoSupported && preset.whiteBalanceAutoEnabled != nil)
            || (scope.contains(.focus) && focusAutoSupported && preset.focusAutoEnabled != nil)
            || preset.includedControls.contains { supportedControls.contains($0) && preset.values[$0.rawValue] != nil }
    }

    func applyPreset(_ preset: CameraPreset) {
        guard canApply(preset) else { return }
        groupedChange {
            restore(preset)
            activePresetID = preset.id
        }
    }

    /// Cycles to the next (or previous) applicable preset, optionally restricted to favorites.
    @discardableResult
    func cyclePreset(favoritesOnly: Bool = false, reverse: Bool = false) -> CameraPreset? {
        let candidates = presets.filter { preset in
            (!favoritesOnly || preset.favorite == true) && canApply(preset)
        }
        guard let target = CameraPreset.next(in: candidates, after: activePresetID, reverse: reverse) else { return nil }
        applyPreset(target)
        return target
    }

    private func restore(_ preset: CameraPreset) {
        // Queue mode changes first. setValue skips controls still managed by auto mode.
        let scope = preset.scope
        if scope.contains(.exposure), let mode = preset.autoExposureEnabled { setAutoExposure(mode) }
        if scope.contains(.whiteBalance), let mode = preset.whiteBalanceAutoEnabled { setWhiteBalanceAuto(mode) }
        if scope.contains(.focus), let mode = preset.focusAutoEnabled { setFocusAuto(mode) }
        for control in preset.includedControls {
            if let value = preset.values[control.rawValue] { setValue(value, for: control) }
        }
    }

    func savePreset(_ preset: CameraPreset, capture: Bool) {
        guard selectedCamera != nil else { return }
        var edited = capture ? snapshot(preset) : preset
        edited.name = edited.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edited.name.isEmpty, !edited.scope.isEmpty else { return }
        var library = presets
        if edited.isDefault == true {
            for i in library.indices { library[i].isDefault = nil }
        }
        if let key = edited.shortcut, library.contains(where: { $0.id != edited.id && $0.shortcut == key }) { return }
        if let index = library.firstIndex(where: { $0.id == edited.id }) {
            library[index] = edited
        } else {
            library.append(edited)
        }
        if capture { activePresetID = edited.id }
        storePresets(library)
    }

    func importPresets(_ incoming: [CameraPreset]) {
        var library = presets
        for item in incoming {
            var copy = item.portable
            if let existing = library.first(where: { $0.id == copy.id }) {
                if existing.portable == copy { continue }
                copy = copy.duplicate()
            }
            library.append(copy)
        }
        storePresets(library)
    }

    func storePresets(_ library: [CameraPreset], fromSync: Bool = false) {
        guard let id = selectedCamera?.id else { return }
        presets = library
        if activePreset == nil { activePresetID = nil }
        persistence.savePresets(library, cameraID: id)
        if !fromSync { presetSync.refreshIfAutomatic() }
    }
}
