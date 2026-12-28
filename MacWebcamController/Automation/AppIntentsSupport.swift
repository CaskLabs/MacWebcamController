import AppIntents
import Foundation

// MARK: - Intent Error

struct AutomationIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: message)
    }
}

@MainActor
private enum AutomationIntentRuntime {
    static func requireService() throws -> CameraAutomationService {
        guard let service = CameraAutomationService.shared else {
            throw AutomationIntentError(message: "MacWebcamController is still starting up. Please try again.")
        }
        return service
    }

    static func run(_ command: AutomationCommand) async throws -> AutomationResponse {
        let service = try requireService()
        let response = await service.execute(command)
        guard response.ok else {
            throw AutomationIntentError(message: response.message)
        }
        return response
    }
}

// MARK: - App Enums

enum CameraControlAppEnum: String, AppEnum, Sendable {
    case brightness
    case contrast
    case saturation
    case sharpness
    case gamma
    case whiteBalanceTemperature
    case gain
    case backlightCompensation
    case powerlineFrequency
    case exposureAbsolute
    case focusAbsolute

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Camera Control")

    static let caseDisplayRepresentations: [CameraControlAppEnum: DisplayRepresentation] = [
        .brightness:              "Brightness",
        .contrast:                "Contrast",
        .saturation:              "Saturation",
        .sharpness:               "Sharpness",
        .gamma:                   "Gamma",
        .whiteBalanceTemperature: "White Balance",
        .gain:                    "Gain",
        .backlightCompensation:   "Backlight Compensation",
        .powerlineFrequency:      "Anti-Flicker",
        .exposureAbsolute:        "Exposure",
        .focusAbsolute:           "Focus"
    ]

    var uvcControl: UVCControl {
        switch self {
        case .brightness:              .brightness
        case .contrast:                .contrast
        case .saturation:              .saturation
        case .sharpness:               .sharpness
        case .gamma:                   .gamma
        case .whiteBalanceTemperature: .whiteBalanceTemperature
        case .gain:                    .gain
        case .backlightCompensation:   .backlightCompensation
        case .powerlineFrequency:      .powerlineFrequency
        case .exposureAbsolute:        .exposureAbsolute
        case .focusAbsolute:           .focusAbsolute
        }
    }
}

enum AutoModeAppEnum: String, AppEnum, Sendable {
    case autoExposure
    case autoWhiteBalance
    case autoFocus
    case all

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Automatic Mode")

    static let caseDisplayRepresentations: [AutoModeAppEnum: DisplayRepresentation] = [
        .autoExposure:     "Auto Exposure",
        .autoWhiteBalance: "Auto White Balance",
        .autoFocus:        "Auto Focus",
        .all:              "All Auto Modes"
    ]

    var modeSlugs: [String] {
        switch self {
        case .autoExposure:     [UVCAutoControl.autoExposure.cliName]
        case .autoWhiteBalance: [UVCAutoControl.autoWhiteBalance.cliName]
        case .autoFocus:        [UVCAutoControl.autoFocus.cliName]
        case .all:              UVCAutoControl.allCases.map(\.cliName)
        }
    }
}

enum AutoModeActionAppEnum: String, AppEnum, Sendable {
    case on
    case off
    case toggle

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Auto Mode Action")

    static let caseDisplayRepresentations: [AutoModeActionAppEnum: DisplayRepresentation] = [
        .on:     "Turn On",
        .off:    "Turn Off",
        .toggle: "Toggle"
    ]

    var automationAction: AutoModeAction {
        switch self {
        case .on:     .on
        case .off:    .off
        case .toggle: .toggle
        }
    }
}

enum AppWindowTargetAppEnum: String, AppEnum, Sendable {
    case controls
    case settings
    case diagnostics
    case automation

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Window")

    static let caseDisplayRepresentations: [AppWindowTargetAppEnum: DisplayRepresentation] = [
        .controls:    "Camera Controls",
        .settings:    "Settings",
        .diagnostics: "Camera Diagnostics",
        .automation:  "Automation & Integrations"
    ]

    var target: AppWindowTarget {
        switch self {
        case .controls:    .controls
        case .settings:    .settings
        case .diagnostics: .diagnostics
        case .automation:  .automation
        }
    }
}

// MARK: - App Entities

struct CameraAppEntity: AppEntity, Sendable, Equatable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Camera")
    static let defaultQuery = CameraEntityQuery()

    let id: String
    let name: String
    let isUVCReady: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: isUVCReady ? "USB UVC Ready" : "Preview Only",
            image: .init(systemName: isUVCReady ? "camera.fill" : "camera")
        )
    }
}

struct CameraEntityQuery: EntityStringQuery, Sendable {
    func entities(for identifiers: [CameraAppEntity.ID]) async throws -> [CameraAppEntity] {
        let all = await fetchAllCameras()
        let set = Set(identifiers)
        return all.filter { set.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [CameraAppEntity] {
        let all = await fetchAllCameras()
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.id == trimmed
        }
    }

    func suggestedEntities() async throws -> [CameraAppEntity] {
        await fetchAllCameras()
    }

    private func fetchAllCameras() async -> [CameraAppEntity] {
        await MainActor.run {
            guard let service = CameraAutomationService.shared else { return [] }
            return service.currentCameras().map { camera in
                CameraAppEntity(id: camera.id, name: camera.name, isUVCReady: camera.uvcDevice != nil)
            }
        }
    }
}

struct PresetAppEntity: AppEntity, Sendable, Equatable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Camera Preset")
    static let defaultQuery = PresetEntityQuery()

    /// Encodes both camera ID and preset UUID so applying works even across multiple cameras.
    let id: String
    let presetID: String
    let cameraID: String
    let cameraName: String
    let name: String
    let iconName: String
    let isFavorite: Bool

    init(cameraID: String, cameraName: String, preset: CameraPreset) {
        self.id = "\(cameraID)::\(preset.id.uuidString)"
        self.presetID = preset.id.uuidString
        self.cameraID = cameraID
        self.cameraName = cameraName
        self.name = preset.name
        self.iconName = preset.icon ?? "camera"
        self.isFavorite = preset.favorite == true
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(cameraName)",
            image: .init(systemName: iconName)
        )
    }
}

struct PresetEntityQuery: EntityStringQuery, Sendable {
    func entities(for identifiers: [PresetAppEntity.ID]) async throws -> [PresetAppEntity] {
        let all = await fetchAllPresets()
        let set = Set(identifiers)
        return all.filter { set.contains($0.id) || set.contains($0.presetID) }
    }

    func entities(matching string: String) async throws -> [PresetAppEntity] {
        let all = await fetchAllPresets()
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.cameraName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    func suggestedEntities() async throws -> [PresetAppEntity] {
        await fetchAllPresets()
    }

    private func fetchAllPresets() async -> [PresetAppEntity] {
        await MainActor.run {
            guard let service = CameraAutomationService.shared else { return [] }
            return service.allPresetsAcrossCameras().map { entry in
                PresetAppEntity(cameraID: entry.cameraID, cameraName: entry.cameraName, preset: entry.preset)
            }
        }
    }
}

// MARK: - App Intents

struct ListCamerasIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "List Connected Cameras"
    static let description = IntentDescription("Returns all cameras currently detected by MacWebcamController.")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<[CameraAppEntity]> & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(.listCameras)
        let cameras: [CameraAppEntity]
        if case .cameras(let list) = response.payload {
            cameras = list.map { CameraAppEntity(id: $0.id, name: $0.name, isUVCReady: $0.isUVCReady) }
        } else {
            cameras = []
        }
        return .result(value: cameras, dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct SelectCameraIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Select Camera"
    static let description = IntentDescription("Selects the active camera in MacWebcamController.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Camera")
    var camera: CameraAppEntity

    init() {}
    init(camera: CameraAppEntity) { self.camera = camera }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(.selectCamera(query: camera.id))
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct ApplyCameraPresetIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Apply Camera Preset"
    static let description = IntentDescription("Applies a saved preset to your webcam.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Preset")
    var preset: PresetAppEntity

    init() {}
    init(preset: PresetAppEntity) { self.preset = preset }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(
            .applyPreset(query: preset.presetID, camera: preset.cameraID)
        )
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct ApplyCameraPresetByNameIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Apply Camera Preset by Name"
    static let description = IntentDescription("Applies a saved preset matching the given name on the selected or chosen camera.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Preset Name")
    var presetName: String

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(presetName: String, camera: CameraAppEntity? = nil) {
        self.presetName = presetName
        self.camera = camera
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(
            .applyPreset(query: presetName, camera: camera?.id)
        )
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct CycleCameraPresetIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Cycle Camera Preset"
    static let description = IntentDescription("Switches to the next or previous saved preset for your camera.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Favorites Only", default: true)
    var favoritesOnly: Bool

    @Parameter(title: "Previous Preset", default: false)
    var reverse: Bool

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(favoritesOnly: Bool = true, reverse: Bool = false, camera: CameraAppEntity? = nil) {
        self.favoritesOnly = favoritesOnly
        self.reverse = reverse
        self.camera = camera
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(
            .cyclePreset(favoritesOnly: favoritesOnly, reverse: reverse, camera: camera?.id)
        )
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct GetCameraControlIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Get Camera Control Value"
    static let description = IntentDescription("Reads the current value of a UVC camera control.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Control")
    var control: CameraControlAppEnum

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(control: CameraControlAppEnum, camera: CameraAppEntity? = nil) {
        self.control = control
        self.camera = camera
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(
            .getControl(control: control.uvcControl.cliName, camera: camera?.id)
        )
        let value: Int
        if case .control(let summary) = response.payload {
            value = summary.currentValue
        } else {
            value = 0
        }
        return .result(value: value, dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct SetCameraControlIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Set Camera Control"
    static let description = IntentDescription("Sets a UVC camera control (such as brightness, exposure, white balance, or focus) to an absolute value.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Control")
    var control: CameraControlAppEnum

    @Parameter(title: "Value")
    var value: Int

    @Parameter(title: "Disable Auto Mode If Locked", default: false)
    var disableAuto: Bool

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(control: CameraControlAppEnum, value: Int, disableAuto: Bool = false, camera: CameraAppEntity? = nil) {
        self.control = control
        self.value = value
        self.disableAuto = disableAuto
        self.camera = camera
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(
            .setControl(
                control: control.uvcControl.cliName,
                value: .absolute(value),
                disableAuto: disableAuto,
                camera: camera?.id
            )
        )
        let applied: Int
        if case .control(let summary) = response.payload {
            applied = summary.currentValue
        } else {
            applied = value
        }
        return .result(value: applied, dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct AdjustCameraControlIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Adjust Camera Control"
    static let description = IntentDescription("Increases or decreases a UVC camera control relative to its current value.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Control")
    var control: CameraControlAppEnum

    @Parameter(title: "Change By", default: 10)
    var delta: Int

    @Parameter(title: "Disable Auto Mode If Locked", default: false)
    var disableAuto: Bool

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(control: CameraControlAppEnum, delta: Int, disableAuto: Bool = false, camera: CameraAppEntity? = nil) {
        self.control = control
        self.delta = delta
        self.disableAuto = disableAuto
        self.camera = camera
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(
            .setControl(
                control: control.uvcControl.cliName,
                value: .delta(delta),
                disableAuto: disableAuto,
                camera: camera?.id
            )
        )
        let applied: Int
        if case .control(let summary) = response.payload {
            applied = summary.currentValue
        } else {
            applied = 0
        }
        return .result(value: applied, dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct SetCameraAutoModeIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Set Camera Auto Mode"
    static let description = IntentDescription("Turns Auto Exposure, Auto White Balance, or Auto Focus on, off, or toggles it.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Auto Mode", default: .autoExposure)
    var mode: AutoModeAppEnum

    @Parameter(title: "Action", default: .toggle)
    var action: AutoModeActionAppEnum

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(mode: AutoModeAppEnum, action: AutoModeActionAppEnum, camera: CameraAppEntity? = nil) {
        self.mode = mode
        self.action = action
        self.camera = camera
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(
            .setAutoMode(modes: mode.modeSlugs, action: action.automationAction, camera: camera?.id)
        )
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct AutoLockCameraIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Auto Adjust & Lock Camera"
    static let description = IntentDescription("Enables supported auto modes briefly to converge, then locks the resulting values manually.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Mode", default: .all)
    var mode: AutoModeAppEnum

    @Parameter(title: "Stabilization Delay (ms)", default: 1200)
    var settleMilliseconds: Int

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(mode: AutoModeAppEnum = .all, settleMilliseconds: Int = 1200, camera: CameraAppEntity? = nil) {
        self.mode = mode
        self.settleMilliseconds = settleMilliseconds
        self.camera = camera
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let modes: [String]? = (mode == .all) ? nil : mode.modeSlugs
        let response = try await AutomationIntentRuntime.run(
            .autoLock(modes: modes, settleMilliseconds: settleMilliseconds, camera: camera?.id)
        )
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct ResetCameraControlsIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Reset Camera Controls"
    static let description = IntentDescription("Resets all supported manual camera controls to device defaults.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(camera: CameraAppEntity? = nil) { self.camera = camera }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(.resetAll(camera: camera?.id))
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct UndoCameraChangeIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Undo Last Camera Change"
    static let description = IntentDescription("Restores the previous camera settings before the last preset or manual change.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(camera: CameraAppEntity? = nil) { self.camera = camera }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(.undo(camera: camera?.id))
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct RedoCameraChangeIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Redo Last Camera Change"
    static let description = IntentDescription("Reapplies the last camera change you undid.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Camera")
    var camera: CameraAppEntity?

    init() {}
    init(camera: CameraAppEntity? = nil) { self.camera = camera }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(.redo(camera: camera?.id))
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

struct OpenAppWindowIntent: AppIntent, Sendable {
    static let title: LocalizedStringResource = "Open MacWebcamController Window"
    static let description = IntentDescription("Opens the full camera controls, settings, diagnostics, or automation view.")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Window", default: .controls)
    var target: AppWindowTargetAppEnum

    init() {}
    init(target: AppWindowTargetAppEnum = .controls) { self.target = target }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let response = try await AutomationIntentRuntime.run(.openWindow(target: target.target))
        return .result(dialog: IntentDialog(stringLiteral: response.message))
    }
}

// MARK: - App Shortcuts Provider (Spotlight & Shortcuts Discovery)

struct MacWebcamAppShortcutsProvider: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .blue }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ApplyCameraPresetIntent(),
            phrases: [
                "Apply \(\.$preset) in \(.applicationName)",
                "Apply camera preset \(\.$preset) with \(.applicationName)",
                "Switch webcam preset to \(\.$preset) in \(.applicationName)"
            ],
            shortTitle: "Apply Camera Preset",
            systemImageName: "slider.horizontal.3"
        )
        AppShortcut(
            intent: CycleCameraPresetIntent(),
            phrases: [
                "Next camera preset in \(.applicationName)",
                "Cycle camera preset in \(.applicationName)"
            ],
            shortTitle: "Cycle Camera Preset",
            systemImageName: "arrow.trianglehead.2.clockwise"
        )
        AppShortcut(
            intent: AutoLockCameraIntent(),
            phrases: [
                "Auto lock camera in \(.applicationName)",
                "Auto adjust and lock camera in \(.applicationName)"
            ],
            shortTitle: "Auto Adjust & Lock",
            systemImageName: "lock.rotation"
        )
        AppShortcut(
            intent: ResetCameraControlsIntent(),
            phrases: [
                "Reset camera controls in \(.applicationName)",
                "Reset webcam in \(.applicationName)"
            ],
            shortTitle: "Reset Camera Controls",
            systemImageName: "arrow.counterclockwise"
        )
    }
}
