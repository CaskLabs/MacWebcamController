import AppKit
import Carbon
import Foundation
import Observation

// MARK: - Global Shortcut Actions

enum GlobalShortcutAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case togglePopover
    case nextFavoritePreset
    case previousFavoritePreset
    case autoLock
    case toggleAutoExposure
    case toggleAutoWhiteBalance
    case toggleAutoFocus
    case resetControls
    case undoChange
    case redoChange
    case openFullControls
    case openDiagnostics

    var id: String { rawValue }

    /// Stable numeric Carbon hotkey ID (1-based).
    var carbonHotKeyID: UInt32 {
        switch self {
        case .togglePopover:          1
        case .nextFavoritePreset:     2
        case .previousFavoritePreset: 3
        case .autoLock:               4
        case .toggleAutoExposure:     5
        case .toggleAutoWhiteBalance: 6
        case .toggleAutoFocus:        7
        case .resetControls:          8
        case .undoChange:             9
        case .redoChange:             12
        case .openFullControls:       10
        case .openDiagnostics:        11
        }
    }

    static func from(carbonHotKeyID: UInt32) -> GlobalShortcutAction? {
        allCases.first { $0.carbonHotKeyID == carbonHotKeyID }
    }

    var title: String {
        switch self {
        case .togglePopover:          "Toggle Menu Bar Popover"
        case .nextFavoritePreset:     "Next Favorite Preset"
        case .previousFavoritePreset: "Previous Favorite Preset"
        case .autoLock:               "Auto Adjust & Lock"
        case .toggleAutoExposure:     "Toggle Auto Exposure"
        case .toggleAutoWhiteBalance: "Toggle Auto White Balance"
        case .toggleAutoFocus:        "Toggle Auto Focus"
        case .resetControls:          "Reset All Controls"
        case .undoChange:             "Undo Last Camera Change"
        case .redoChange:             "Redo Last Camera Change"
        case .openFullControls:       "Open Full Controls Window"
        case .openDiagnostics:        "Open Camera Diagnostics"
        }
    }

    var systemImage: String {
        switch self {
        case .togglePopover:          "menubar.rectangle"
        case .nextFavoritePreset:     "forward.end"
        case .previousFavoritePreset: "backward.end"
        case .autoLock:               "lock.rotation"
        case .toggleAutoExposure:     "sun.max"
        case .toggleAutoWhiteBalance: "thermometer.medium"
        case .toggleAutoFocus:        "viewfinder"
        case .resetControls:          "arrow.counterclockwise"
        case .undoChange:             "arrow.uturn.backward"
        case .redoChange:             "arrow.uturn.forward"
        case .openFullControls:       "macwindow"
        case .openDiagnostics:        "stethoscope"
        }
    }

    var automationCommand: AutomationCommand {
        switch self {
        case .togglePopover:
            return .openWindow(target: .popover)
        case .nextFavoritePreset:
            return .cyclePreset(favoritesOnly: true, reverse: false, camera: nil)
        case .previousFavoritePreset:
            return .cyclePreset(favoritesOnly: true, reverse: true, camera: nil)
        case .autoLock:
            return .autoLock(modes: nil, settleMilliseconds: CLICommandParser.defaultAutoLockSettleMs, camera: nil)
        case .toggleAutoExposure:
            return .setAutoMode(modes: [UVCAutoControl.autoExposure.cliName], action: .toggle, camera: nil)
        case .toggleAutoWhiteBalance:
            return .setAutoMode(modes: [UVCAutoControl.autoWhiteBalance.cliName], action: .toggle, camera: nil)
        case .toggleAutoFocus:
            return .setAutoMode(modes: [UVCAutoControl.autoFocus.cliName], action: .toggle, camera: nil)
        case .resetControls:
            return .resetAll(camera: nil)
        case .redoChange:
            return .redo(camera: nil)
        case .undoChange:
            return .undo(camera: nil)
        case .openFullControls:
            return .openWindow(target: .controls)
        case .openDiagnostics:
            return .openWindow(target: .diagnostics)
        }
    }
}

// MARK: - Key Combination Model

struct GlobalShortcutBinding: Codable, Equatable, Hashable, Sendable {
    let keyCode: UInt32
    let carbonModifiers: UInt32

    static let allowedCarbonMask: UInt32 = UInt32(cmdKey | optionKey | controlKey | shiftKey)

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers & Self.allowedCarbonMask
    }

    init(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) {
        self.init(keyCode: UInt32(keyCode), carbonModifiers: Self.carbonModifiers(from: modifierFlags))
    }

    /// Requires at least one non-shift modifier (Command, Option, or Control), unless a function key (F1–F20) is used.
    var isValid: Bool {
        if Self.functionKeyNames[keyCode] != nil {
            return true
        }
        let primaryMask = UInt32(cmdKey | optionKey | controlKey)
        return (carbonModifiers & primaryMask) != 0 && Self.keyLabel(for: keyCode) != nil
    }

    /// Returns the preset hotkey slot (1...9) if this binding matches `⌃⌥⌘1–9`.
    var matchingPresetShortcutSlot: Int? {
        let presetMask = UInt32(cmdKey | optionKey | controlKey)
        guard carbonModifiers == presetMask else { return nil }
        let presetCodes: [UInt32] = [
            UInt32(kVK_ANSI_1), UInt32(kVK_ANSI_2), UInt32(kVK_ANSI_3),
            UInt32(kVK_ANSI_4), UInt32(kVK_ANSI_5), UInt32(kVK_ANSI_6),
            UInt32(kVK_ANSI_7), UInt32(kVK_ANSI_8), UInt32(kVK_ANSI_9)
        ]
        guard let idx = presetCodes.firstIndex(of: keyCode) else { return nil }
        return idx + 1
    }

    var displayString: String {
        var result = ""
        if carbonModifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0  { result += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0   { result += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0     { result += "⌘" }
        result += Self.keyLabel(for: keyCode) ?? "Key\(keyCode)"
        return result
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.option)  { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.shift)   { mask |= UInt32(shiftKey) }
        return mask
    }

    static let functionKeyNames: [UInt32: String] = [
        UInt32(kVK_F1): "F1",   UInt32(kVK_F2): "F2",   UInt32(kVK_F3): "F3",   UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5",   UInt32(kVK_F6): "F6",   UInt32(kVK_F7): "F7",   UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9",   UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
        UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15", UInt32(kVK_F16): "F16",
        UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18", UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20"
    ]

    static func keyLabel(for keyCode: UInt32) -> String? {
        if let fKey = functionKeyNames[keyCode] { return fKey }
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default: return nil
        }
    }
}

// MARK: - Persistent Store

@Observable
@MainActor
final class GlobalShortcutStore {
    static let defaultsKey = "globalActionShortcuts.v1"

    private let defaults: UserDefaults
    private(set) var bindings: [GlobalShortcutAction: GlobalShortcutBinding] = [:]
    var unavailableActions: Set<GlobalShortcutAction> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.bindings = Self.load(from: defaults)
    }

    func binding(for action: GlobalShortcutAction) -> GlobalShortcutBinding? {
        bindings[action]
    }

    /// Assigns `binding` to `action`, clearing any duplicate assignment on another action.
    @discardableResult
    func setBinding(_ binding: GlobalShortcutBinding?, for action: GlobalShortcutAction) -> Bool {
        if let binding {
            guard binding.isValid else { return false }
            // Keep action shortcuts unique by clearing any previous action using the same combination.
            for (other, existing) in bindings where other != action && existing == binding {
                bindings.removeValue(forKey: other)
            }
            bindings[action] = binding
        } else {
            bindings.removeValue(forKey: action)
        }
        persist()
        return true
    }

    func clearAll() {
        guard !bindings.isEmpty else { return }
        bindings.removeAll()
        unavailableActions.removeAll()
        persist()
    }

    func conflictingAction(for binding: GlobalShortcutBinding, excluding action: GlobalShortcutAction) -> GlobalShortcutAction? {
        bindings.first { $0.key != action && $0.value == binding }?.key
    }

    private func persist() {
        let raw = Dictionary(uniqueKeysWithValues: bindings.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    private static func load(from defaults: UserDefaults) -> [GlobalShortcutAction: GlobalShortcutBinding] {
        guard let data = defaults.data(forKey: defaultsKey),
              let raw = try? JSONDecoder().decode([String: GlobalShortcutBinding].self, from: data) else {
            return [:]
        }
        var result: [GlobalShortcutAction: GlobalShortcutBinding] = [:]
        for (key, binding) in raw {
            if let action = GlobalShortcutAction(rawValue: key), binding.isValid {
                result[action] = binding
            }
        }
        return result
    }
}

// MARK: - Carbon Global HotKey Registration

/// Registers customizable app-wide global keyboard shortcuts alongside `PresetHotKeys`.
@MainActor
final class GlobalActionHotKeys {
    static let signature: OSType = 0x4D574341 // MWCA

    private struct Registration {
        let binding: GlobalShortcutBinding
        let ref: EventHotKeyRef
    }

    private var registered: [GlobalShortcutAction: Registration] = [:]
    private var handler: EventHandlerRef?
    private weak var store: GlobalShortcutStore?
    private var dispatchAction: (@MainActor (GlobalShortcutAction) -> Void)?

    func start(store: GlobalShortcutStore, onTrigger: @escaping @MainActor (GlobalShortcutAction) -> Void) {
        self.store = store
        self.dispatchAction = onTrigger

        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let context,
                  GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &id
                  ) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            return MainActor.assumeIsolated {
                guard id.signature == GlobalActionHotKeys.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<GlobalActionHotKeys>.fromOpaque(context).takeUnretainedValue()
                if let action = GlobalShortcutAction.from(carbonHotKeyID: id.id),
                   manager.registered[action] != nil {
                    manager.dispatchAction?(action)
                }
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)

        observe()
    }

    private func observe() {
        guard let store else { return }
        let desired = withObservationTracking {
            store.bindings
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }

        // Unregister removed or changed bindings.
        for (action, existing) in registered {
            if desired[action] != existing.binding {
                UnregisterEventHotKey(existing.ref)
                registered.removeValue(forKey: action)
            }
        }

        // Register new or updated bindings.
        var unavailable: Set<GlobalShortcutAction> = []
        for (action, binding) in desired where binding.isValid {
            if let existing = registered[action], existing.binding == binding {
                continue
            }
            guard handler != nil else {
                unavailable.insert(action)
                continue
            }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: action.carbonHotKeyID)
            let status = RegisterEventHotKey(
                binding.keyCode,
                binding.carbonModifiers,
                id,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                registered[action] = Registration(binding: binding, ref: ref)
            } else {
                unavailable.insert(action)
            }
        }

        store.unavailableActions = unavailable
    }

    func stop() {
        for entry in registered.values {
            UnregisterEventHotKey(entry.ref)
        }
        registered.removeAll()
        if let handler {
            RemoveEventHandler(handler)
        }
        handler = nil
        store = nil
        dispatchAction = nil
    }
}
