import Foundation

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

    func rememberForUndo(_ control: UVCControl? = nil) {
        guard !applyingSnapshot else { return }
        let now = ContinuousClock.now
        defer { lastManualChange = control.map { ($0, now) } }
        // Coalesce consecutive ticks from the same slider into a single undo.
        if let control, let lastManualChange, lastManualChange.control == control,
           now - lastManualChange.at < .milliseconds(500) { return }
        undoSnapshot = (snapshot(CameraPreset(name: "", values: [:])), activePresetID)
    }

    func undoCameraChange() {
        guard let undoSnapshot else { return }
        self.undoSnapshot = nil
        lastManualChange = nil
        restore(undoSnapshot.settings)
        activePresetID = undoSnapshot.activeID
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
        rememberForUndo()
        restore(preset)
        activePresetID = preset.id
    }

    /// Cycles to the next (or previous) applicable preset, optionally restricted to favorites.
    @discardableResult
    func cyclePreset(favoritesOnly: Bool = false, reverse: Bool = false) -> CameraPreset? {
        let candidates = presets.filter { preset in
            (!favoritesOnly || preset.favorite == true) && canApply(preset)
        }
        guard !candidates.isEmpty else { return nil }
        let target: CameraPreset
        if let activeID = activePresetID,
           let currentIndex = candidates.firstIndex(where: { $0.id == activeID }) {
            let offset = reverse ? -1 : 1
            let nextIndex = (currentIndex + offset + candidates.count) % candidates.count
            target = candidates[nextIndex]
        } else {
            target = reverse ? candidates[candidates.count - 1] : candidates[0]
        }
        applyPreset(target)
        return target
    }

    private func restore(_ preset: CameraPreset) {
        applyingSnapshot = true
        defer { applyingSnapshot = false }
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
