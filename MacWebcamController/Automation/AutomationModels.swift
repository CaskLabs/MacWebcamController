import Foundation

// MARK: - Control & Auto Mode Aliases

extension UVCControl {
    /// Canonical CLI / URL slug for this control (e.g. `white-balance`, `exposure`, `focus`).
    var cliName: String {
        switch self {
        case .brightness:              "brightness"
        case .contrast:                "contrast"
        case .saturation:              "saturation"
        case .sharpness:               "sharpness"
        case .gamma:                   "gamma"
        case .whiteBalanceTemperature: "white-balance"
        case .gain:                    "gain"
        case .backlightCompensation:   "backlight"
        case .powerlineFrequency:      "anti-flicker"
        case .exposureAbsolute:        "exposure"
        case .focusAbsolute:           "focus"
        case .zoomAbsolute:            "zoom"
        case .panAbsolute:             "pan"
        case .tiltAbsolute:            "tilt"
        }
    }

    /// Resolves a user-supplied name (rawValue, slug, display name, or common alias) to a UVCControl.
    static func resolve(_ query: String) -> UVCControl? {
        let normalized = Self.normalizeIdentifier(query)
        guard !normalized.isEmpty else { return nil }

        switch normalized {
        case "brightness", "bright":
            return .brightness
        case "contrast":
            return .contrast
        case "saturation", "sat":
            return .saturation
        case "sharpness", "sharp":
            return .sharpness
        case "gamma":
            return .gamma
        case "whitebalance", "whitebalancetemperature", "wb", "wbtemp", "temperature", "temp":
            return .whiteBalanceTemperature
        case "gain", "iso":
            return .gain
        case "backlight", "backlightcompensation", "blc":
            return .backlightCompensation
        case "powerline", "powerlinefrequency", "antiflicker", "flicker":
            return .powerlineFrequency
        case "exposure", "exposureabsolute", "exp":
            return .exposureAbsolute
        case "focus", "focusabsolute":
            return .focusAbsolute
        case "zoom", "zoomabsolute": return .zoomAbsolute
        case "pan", "panabsolute": return .panAbsolute
        case "tilt", "tiltabsolute": return .tiltAbsolute
        default:
            return nil
        }
    }

    static func normalizeIdentifier(_ input: String) -> String {
        input
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }
}

extension UVCAutoControl {
    /// Canonical CLI / URL slug for this auto mode.
    var cliName: String {
        switch self {
        case .autoExposure:     "exposure"
        case .autoWhiteBalance: "white-balance"
        case .autoFocus:        "focus"
        }
    }

    /// Manual controls affected when this automatic mode is active.
    var managedControls: [UVCControl] {
        switch self {
        case .autoExposure:     [.exposureAbsolute, .gain, .backlightCompensation]
        case .autoWhiteBalance: [.whiteBalanceTemperature]
        case .autoFocus:        [.focusAbsolute]
        }
    }

    static func resolve(_ query: String) -> UVCAutoControl? {
        let normalized = UVCControl.normalizeIdentifier(query)
        switch normalized {
        case "exposure", "autoexposure", "ae", "exp":
            return .autoExposure
        case "whitebalance", "autowhitebalance", "whitebalancetemperatureauto", "wb", "awb":
            return .autoWhiteBalance
        case "focus", "autofocus", "af":
            return .autoFocus
        default:
            return nil
        }
    }

    /// Resolves a single auto mode name or `"all"`, or a comma-separated list of modes.
    static func resolveList(_ query: String) -> [UVCAutoControl]? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalizedWhole = UVCControl.normalizeIdentifier(trimmed)
        if normalizedWhole == "all" {
            return Array(Self.allCases)
        }
        let parts = trimmed.split(separator: ",").map(String.init)
        var resolved: [UVCAutoControl] = []
        for part in parts {
            let norm = UVCControl.normalizeIdentifier(part)
            if norm == "all" {
                return Array(Self.allCases)
            }
            guard let mode = resolve(part) else { return nil }
            if !resolved.contains(mode) {
                resolved.append(mode)
            }
        }
        return resolved.isEmpty ? nil : resolved
    }
}

// MARK: - Control Value Specification

/// Represents how a control value should be modified: absolute integer, relative delta, or percentage of range.
enum ControlValueSpec: Codable, Equatable, Sendable {
    case absolute(Int)
    case delta(Int)
    case percentage(Double)

    /// Parses strings like `"75"`, `"-10"`, `"+15"`, `"50%"`, `"+10%"` (only absolute `%` supported as percentage;
    /// explicit leading `+` or `-` without `%` parses as relative delta when `allowSignedAsDelta` is true).
    ///
    /// Note: For signed controls (like brightness, which can be negative), pass `= -10` or `-- -10`
    /// via `parse(_:preferAbsoluteNegative:)`.
    static func parse(_ raw: String, preferAbsoluteNegative: Bool = false) -> ControlValueSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Explicit absolute prefix `=` (e.g. `=-20` for negative absolute brightness)
        if trimmed.hasPrefix("=") {
            let remainder = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            guard let value = Int(remainder) else { return nil }
            return .absolute(value)
        }

        if trimmed.hasSuffix("%") {
            let numberPart = String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces)
            guard let pct = Double(numberPart), pct.isFinite else { return nil }
            return .percentage(max(0, min(100, pct)))
        }

        if trimmed.hasPrefix("+") {
            guard let delta = Int(trimmed.dropFirst()) else { return nil }
            return .delta(delta)
        }

        if trimmed.hasPrefix("-"), !preferAbsoluteNegative {
            guard let magnitude = Int(trimmed.dropFirst()) else { return nil }
            return .delta(-magnitude)
        }

        guard let value = Int(trimmed) else { return nil }
        return .absolute(value)
    }

    /// Computes the target integer value given a control's current value and range.
    func resolve(current: Int, range: UVCControlRange) -> Int {
        switch self {
        case .absolute(let value):
            return range.normalized(value)
        case .delta(let delta):
            return range.normalized(current + delta)
        case .percentage(let pct):
            let clamped = max(0, min(100, pct))
            let span = Double(range.maximum - range.minimum)
            let raw = Double(range.minimum) + (span * clamped / 100.0)
            return range.normalized(Int(raw.rounded()))
        }
    }

    var queryValue: String {
        switch self {
        case .absolute(let value):
            return value < 0 ? "=\(value)" : "\(value)"
        case .delta(let delta):
            return delta >= 0 ? "+\(delta)" : "\(delta)"
        case .percentage(let pct):
            if pct.rounded() == pct {
                return "\(Int(pct))%"
            }
            return String(format: "%.1f%%", pct)
        }
    }
}

// MARK: - Auto Mode Action & Window Targets

enum AutoModeAction: String, Codable, CaseIterable, Sendable {
    case on
    case off
    case toggle
    case status

    static func parse(_ raw: String) -> AutoModeAction? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "on", "enable", "enabled", "true", "1":
            return .on
        case "off", "disable", "disabled", "false", "0":
            return .off
        case "toggle", "flip":
            return .toggle
        case "status", "get":
            return .status
        default:
            return nil
        }
    }
}

enum AppWindowTarget: String, Codable, CaseIterable, Sendable {
    case controls
    case settings
    case diagnostics
    case popover
    case automation

    static func parse(_ raw: String) -> AppWindowTarget? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "controls", "main", "window", "full":
            return .controls
        case "settings", "preferences", "prefs":
            return .settings
        case "diagnostics", "diag", "compatibility":
            return .diagnostics
        case "popover", "menubar", "menu":
            return .popover
        case "automation", "integrations", "shortcuts":
            return .automation
        default:
            return nil
        }
    }
}

// MARK: - Automation Commands & Requests

/// Every automation action supported uniformly across URL scheme, CLI, IPC, App Intents, and global shortcuts.
enum AutomationCommand: Codable, Equatable, Sendable {
    case status
    case listCameras
    case selectCamera(query: String)
    case listControls(camera: String?)
    case getControl(control: String, camera: String?)
    case setControl(control: String, value: ControlValueSpec, disableAuto: Bool, camera: String?)
    case resetControl(control: String, camera: String?)
    case resetAll(camera: String?)
    case setAutoMode(modes: [String], action: AutoModeAction, camera: String?)
    case autoLock(modes: [String]?, settleMilliseconds: Int, camera: String?)
    case listPresets(camera: String?)
    case applyPreset(query: String, camera: String?)
    case savePreset(name: String, camera: String?)
    case cyclePreset(favoritesOnly: Bool, reverse: Bool, camera: String?)
    case undo(camera: String?)
    case redo(camera: String?)
    case openWindow(target: AppWindowTarget)
}

struct AutomationRequest: Codable, Equatable, Sendable {
    static let currentProtocolVersion = 1

    let version: Int
    let command: AutomationCommand

    init(command: AutomationCommand, version: Int = Self.currentProtocolVersion) {
        self.version = version
        self.command = command
    }
}

// MARK: - Structured Response Payloads

struct AutomationCameraSummary: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let manufacturer: String?
    let vendorID: UInt16
    let productID: UInt16
    let isUVCReady: Bool
    let isSelected: Bool
    let presetCount: Int
}

struct AutomationControlSummary: Codable, Equatable, Sendable, Identifiable {
    var id: String { key }
    let key: String
    let slug: String
    let displayName: String
    let currentValue: Int
    let minimum: Int
    let maximum: Int
    let defaultValue: Int
    let resolution: Int
    let managedByAuto: Bool
    let error: String?
}

struct AutomationAutoModeSummary: Codable, Equatable, Sendable, Identifiable {
    var id: String { key }
    let key: String
    let slug: String
    let displayName: String
    let isSupported: Bool
    let isEnabled: Bool
}

struct AutomationPresetSummary: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let name: String
    let icon: String
    let tint: String
    let favorite: Bool
    let isDefault: Bool
    let shortcut: Int?
    let isActive: Bool
    let isModified: Bool
    let canApply: Bool
    let groups: [String]
}

struct AutomationControlsSnapshot: Codable, Equatable, Sendable {
    let cameraID: String
    let cameraName: String
    let controls: [AutomationControlSummary]
    let autoModes: [AutomationAutoModeSummary]
}

struct AutomationAutoLockEntry: Codable, Equatable, Sendable {
    let mode: String
    let lockedValues: [String: Int]
}

struct AutomationAutoLockSummary: Codable, Equatable, Sendable {
    let cameraID: String
    let cameraName: String
    let settleMilliseconds: Int
    let lockedModes: [AutomationAutoLockEntry]
    let skippedModes: [String]
    let errors: [String]
}

struct AutomationAppStatus: Codable, Equatable, Sendable {
    let appVersion: String
    let ipcConnected: Bool
    let selectedCameraID: String?
    let selectedCameraName: String?
    let cameraCount: Int
    let activePresetName: String?
    let activePresetModified: Bool
    let urlSchemeEnabled: Bool
}

enum AutomationPayload: Equatable, Sendable {
    case none
    case status(AutomationAppStatus)
    case cameras([AutomationCameraSummary])
    case camera(AutomationCameraSummary)
    case controls(AutomationControlsSnapshot)
    case control(AutomationControlSummary)
    case autoModes([AutomationAutoModeSummary])
    case autoLock(AutomationAutoLockSummary)
    case presets([AutomationPresetSummary])
    case preset(AutomationPresetSummary)
}

extension AutomationPayload: Codable {
    private enum CodingKeys: String, CodingKey {
        case none, status, cameras, camera, controls, control, autoModes, autoLock, presets, preset
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:                try container.encode(true, forKey: .none)
        case .status(let v):       try container.encode(v, forKey: .status)
        case .cameras(let v):      try container.encode(v, forKey: .cameras)
        case .camera(let v):       try container.encode(v, forKey: .camera)
        case .controls(let v):     try container.encode(v, forKey: .controls)
        case .control(let v):      try container.encode(v, forKey: .control)
        case .autoModes(let v):    try container.encode(v, forKey: .autoModes)
        case .autoLock(let v):     try container.encode(v, forKey: .autoLock)
        case .presets(let v):      try container.encode(v, forKey: .presets)
        case .preset(let v):       try container.encode(v, forKey: .preset)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try container.decodeIfPresent(AutomationAppStatus.self, forKey: .status) {
            self = .status(v)
        } else if let v = try container.decodeIfPresent([AutomationCameraSummary].self, forKey: .cameras) {
            self = .cameras(v)
        } else if let v = try container.decodeIfPresent(AutomationCameraSummary.self, forKey: .camera) {
            self = .camera(v)
        } else if let v = try container.decodeIfPresent(AutomationControlsSnapshot.self, forKey: .controls) {
            self = .controls(v)
        } else if let v = try container.decodeIfPresent(AutomationControlSummary.self, forKey: .control) {
            self = .control(v)
        } else if let v = try container.decodeIfPresent([AutomationAutoModeSummary].self, forKey: .autoModes) {
            self = .autoModes(v)
        } else if let v = try container.decodeIfPresent(AutomationAutoLockSummary.self, forKey: .autoLock) {
            self = .autoLock(v)
        } else if let v = try container.decodeIfPresent([AutomationPresetSummary].self, forKey: .presets) {
            self = .presets(v)
        } else if let v = try container.decodeIfPresent(AutomationPresetSummary.self, forKey: .preset) {
            self = .preset(v)
        } else {
            self = .none
        }
    }
}

struct AutomationResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let message: String
    let errorCode: String?
    let payload: AutomationPayload

    static func success(_ message: String, payload: AutomationPayload = .none) -> AutomationResponse {
        AutomationResponse(ok: true, message: message, errorCode: nil, payload: payload)
    }

    static func failure(_ message: String, code: String = "error") -> AutomationResponse {
        AutomationResponse(ok: false, message: message, errorCode: code, payload: .none)
    }
}

/// Lightweight error wrapper so internal helpers can return `Result<Value, AutomationResponseError>`.
struct AutomationResponseError: Error, Sendable {
    let response: AutomationResponse
}

// MARK: - Custom URL Scheme Builder & Parser

enum AutomationURLScheme {
    static let scheme = "macwebcamcontroller"
    static let urlSchemeEnabledDefaultsKey = "automationURLSchemeEnabled"

    /// Builds a canonical `macwebcamcontroller://` URL for an automation command.
    static func url(for command: AutomationCommand) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        var queryItems: [URLQueryItem] = []

        func appendCamera(_ camera: String?) {
            if let camera, !camera.isEmpty {
                queryItems.append(URLQueryItem(name: "camera", value: camera))
            }
        }

        switch command {
        case .status:
            components.host = "status"
        case .listCameras:
            components.host = "cameras"
            components.path = "/list"
        case .selectCamera(let query):
            components.host = "camera"
            components.path = "/select"
            queryItems.append(URLQueryItem(name: "name", value: query))
        case .listControls(let camera):
            components.host = "controls"
            components.path = "/list"
            appendCamera(camera)
        case .getControl(let control, let camera):
            components.host = "control"
            components.path = "/get"
            queryItems.append(URLQueryItem(name: "control", value: control))
            appendCamera(camera)
        case .setControl(let control, let value, let disableAuto, let camera):
            components.host = "control"
            components.path = "/set"
            queryItems.append(URLQueryItem(name: "control", value: control))
            queryItems.append(URLQueryItem(name: "value", value: value.queryValue))
            if disableAuto {
                queryItems.append(URLQueryItem(name: "disableAuto", value: "true"))
            }
            appendCamera(camera)
        case .resetControl(let control, let camera):
            components.host = "control"
            components.path = "/reset"
            queryItems.append(URLQueryItem(name: "control", value: control))
            appendCamera(camera)
        case .resetAll(let camera):
            components.host = "reset"
            appendCamera(camera)
        case .setAutoMode(let modes, let action, let camera):
            components.host = "auto"
            queryItems.append(URLQueryItem(name: "mode", value: modes.joined(separator: ",")))
            queryItems.append(URLQueryItem(name: "state", value: action.rawValue))
            appendCamera(camera)
        case .autoLock(let modes, let settleMilliseconds, let camera):
            components.host = "auto-lock"
            if let modes, !modes.isEmpty {
                queryItems.append(URLQueryItem(name: "mode", value: modes.joined(separator: ",")))
            }
            if settleMilliseconds != 1200 {
                queryItems.append(URLQueryItem(name: "settleMs", value: "\(settleMilliseconds)"))
            }
            appendCamera(camera)
        case .listPresets(let camera):
            components.host = "preset"
            components.path = "/list"
            appendCamera(camera)
        case .applyPreset(let query, let camera):
            components.host = "preset"
            components.path = "/apply"
            if UUID(uuidString: query) != nil {
                queryItems.append(URLQueryItem(name: "id", value: query))
            } else {
                queryItems.append(URLQueryItem(name: "name", value: query))
            }
            appendCamera(camera)
        case .savePreset(let name, let camera):
            components.host = "preset"
            components.path = "/save"
            queryItems.append(URLQueryItem(name: "name", value: name))
            appendCamera(camera)
        case .cyclePreset(let favoritesOnly, let reverse, let camera):
            components.host = "preset"
            components.path = "/cycle"
            if favoritesOnly {
                queryItems.append(URLQueryItem(name: "favorites", value: "true"))
            }
            if reverse {
                queryItems.append(URLQueryItem(name: "direction", value: "previous"))
            }
            appendCamera(camera)
        case .redo(let camera):
            components.host = "redo"
            appendCamera(camera)
        case .undo(let camera):
            components.host = "undo"
            appendCamera(camera)
        case .openWindow(let target):
            components.host = "open"
            components.path = "/\(target.rawValue)"
        }

        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        return components.url
    }

    enum ParseError: Error, LocalizedError, Equatable {
        case unsupportedScheme(String)
        case unknownRoute(String)
        case missingParameter(String)
        case invalidParameter(name: String, value: String)

        var errorDescription: String? {
            switch self {
            case .unsupportedScheme(let scheme):
                "Unsupported URL scheme: '\(scheme)'. Expected '\(AutomationURLScheme.scheme)'."
            case .unknownRoute(let route):
                "Unknown automation URL route: '\(route)'."
            case .missingParameter(let name):
                "Missing required URL parameter '\(name)'."
            case .invalidParameter(let name, let value):
                "Invalid value '\(value)' for URL parameter '\(name)'."
            }
        }
    }

    /// Parses an incoming `macwebcamcontroller://` URL into an `AutomationCommand`.
    static func parse(_ url: URL) throws -> AutomationCommand {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw ParseError.unknownRoute(url.absoluteString)
        }
        let schemeValue = (components.scheme ?? "").lowercased()
        guard schemeValue == scheme else {
            throw ParseError.unsupportedScheme(schemeValue)
        }

        let host = (components.host ?? "").lowercased()
        let pathParts = components.path
            .split(separator: "/")
            .map { $0.lowercased() }
        let action = pathParts.first ?? ""
        let params: [String: String] = (components.queryItems ?? []).reduce(into: [:]) { dict, item in
            if let value = item.value {
                dict[item.name.lowercased()] = value
            }
        }

        func param(_ names: String...) -> String? {
            for name in names {
                if let value = params[name.lowercased()], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return value
                }
            }
            return nil
        }

        func boolParam(_ names: String...) -> Bool {
            for name in names {
                if let raw = params[name.lowercased()]?.lowercased() {
                    return raw == "1" || raw == "true" || raw == "yes" || raw == "on"
                }
            }
            return false
        }

        let camera = param("camera", "cameraid", "device")

        switch (host, action) {
        case ("status", ""), ("status", "get"):
            return .status

        case ("camera", "list"), ("cameras", ""), ("cameras", "list"):
            return .listCameras

        case ("camera", "select"), ("cameras", "select"), ("select", ""):
            guard let query = param("id", "name", "camera") ?? (pathParts.count > 1 ? pathParts[1] : nil) else {
                throw ParseError.missingParameter("name or id")
            }
            return .selectCamera(query: query)

        case ("controls", ""), ("controls", "list"), ("control", "list"):
            return .listControls(camera: camera)

        case ("control", "get"), ("get", ""):
            guard let control = param("control", "name") else {
                throw ParseError.missingParameter("control")
            }
            return .getControl(control: control, camera: camera)

        case ("control", "set"), ("set", ""):
            guard let control = param("control", "name") else {
                throw ParseError.missingParameter("control")
            }
            if let deltaRaw = param("delta") {
                guard let delta = Int(deltaRaw) else {
                    throw ParseError.invalidParameter(name: "delta", value: deltaRaw)
                }
                return .setControl(
                    control: control,
                    value: .delta(delta),
                    disableAuto: boolParam("disableauto", "force"),
                    camera: camera
                )
            }
            guard let valueRaw = param("value") else {
                throw ParseError.missingParameter("value")
            }
            let preferAbsoluteNegative = boolParam("absolute")
            guard let spec = ControlValueSpec.parse(valueRaw, preferAbsoluteNegative: preferAbsoluteNegative) else {
                throw ParseError.invalidParameter(name: "value", value: valueRaw)
            }
            return .setControl(
                control: control,
                value: spec,
                disableAuto: boolParam("disableauto", "force"),
                camera: camera
            )

        case ("control", "reset"):
            if let control = param("control", "name") {
                return .resetControl(control: control, camera: camera)
            }
            return .resetAll(camera: camera)

        case ("reset", ""):
            if let control = param("control", "name") {
                return .resetControl(control: control, camera: camera)
            }
            return .resetAll(camera: camera)

        case ("auto", ""), ("auto", "set"):
            let modeRaw = param("mode", "control") ?? "all"
            guard let resolvedModes = UVCAutoControl.resolveList(modeRaw) else {
                throw ParseError.invalidParameter(name: "mode", value: modeRaw)
            }
            let stateRaw = param("state", "action", "value") ?? "toggle"
            guard let modeAction = AutoModeAction.parse(stateRaw) else {
                throw ParseError.invalidParameter(name: "state", value: stateRaw)
            }
            return .setAutoMode(modes: resolvedModes.map(\.cliName), action: modeAction, camera: camera)

        case ("auto-lock", ""), ("autolock", ""):
            let modes: [String]?
            if let modeRaw = param("mode", "modes") {
                guard let resolved = UVCAutoControl.resolveList(modeRaw) else {
                    throw ParseError.invalidParameter(name: "mode", value: modeRaw)
                }
                modes = resolved.map(\.cliName)
            } else {
                modes = nil
            }
            var settleMs = 1200
            if let settleRaw = param("settlems", "settle") {
                guard let parsed = Int(settleRaw), (0...10_000).contains(parsed) else {
                    throw ParseError.invalidParameter(name: "settleMs", value: settleRaw)
                }
                settleMs = parsed
            }
            return .autoLock(modes: modes, settleMilliseconds: settleMs, camera: camera)

        case ("preset", "list"), ("presets", ""), ("presets", "list"):
            return .listPresets(camera: camera)

        case ("preset", "apply"), ("presets", "apply"), ("preset", ""):
            guard let query = param("id", "name") else {
                throw ParseError.missingParameter("name or id")
            }
            return .applyPreset(query: query, camera: camera)

        case ("preset", "save"), ("presets", "save"):
            guard let name = param("name") else {
                throw ParseError.missingParameter("name")
            }
            return .savePreset(name: name, camera: camera)

        case ("preset", "cycle"), ("presets", "cycle"):
            let direction = param("direction")?.lowercased() ?? "next"
            let reverse = direction == "prev" || direction == "previous" || direction == "back"
            return .cyclePreset(favoritesOnly: boolParam("favorites", "favoritesonly"), reverse: reverse, camera: camera)

        case ("redo", ""):
            return .redo(camera: camera)
        case ("undo", ""):
            return .undo(camera: camera)

        case ("open", let targetRaw):
            let resolvedRaw = targetRaw.isEmpty ? (param("target", "window") ?? "controls") : targetRaw
            guard let target = AppWindowTarget.parse(resolvedRaw) else {
                throw ParseError.invalidParameter(name: "target", value: resolvedRaw)
            }
            return .openWindow(target: target)

        default:
            let route = action.isEmpty ? host : "\(host)/\(action)"
            throw ParseError.unknownRoute(route)
        }
    }
}

// MARK: - CLI Command Rendering Helpers

enum AutomationCommandFormatter {
    static func shellQuoted(_ value: String) -> String {
        if value.isEmpty { return "''" }
        let safeCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:@"))
        if value.unicodeScalars.allSatisfy({ safeCharacters.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    static func cliCommand(for preset: CameraPreset, cameraName: String? = nil) -> String {
        var parts = ["mwc", "preset", "apply", shellQuoted(preset.name)]
        if let cameraName, !cameraName.isEmpty {
            parts.append(contentsOf: ["--camera", shellQuoted(cameraName)])
        }
        return parts.joined(separator: " ")
    }

    static func urlString(for preset: CameraPreset, cameraName: String? = nil) -> String {
        AutomationURLScheme.url(for: .applyPreset(query: preset.name, camera: cameraName))?.absoluteString
            ?? "\(AutomationURLScheme.scheme)://preset/apply"
    }
}
