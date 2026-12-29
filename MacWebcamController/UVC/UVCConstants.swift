import Foundation

// MARK: - USB Video Class Constants (UVC 1.5 Spec)

/// USB interface class for Video.
let CC_VIDEO: UInt8 = 0x0E

/// USB interface subclass for Video Control.
let SC_VIDEOCONTROL: UInt8 = 0x01

/// USB interface subclass for Video Streaming.
let SC_VIDEOSTREAMING: UInt8 = 0x02

/// Class-specific descriptor type.
let CS_INTERFACE: UInt8 = 0x24

// MARK: - VC Interface Descriptor Subtypes

/// Video Control header descriptor subtype.
let VC_HEADER: UInt8 = 0x01

/// Input terminal descriptor subtype.
let VC_INPUT_TERMINAL: UInt8 = 0x02

/// Output terminal descriptor subtype.
let VC_OUTPUT_TERMINAL: UInt8 = 0x03

/// Processing unit descriptor subtype.
let VC_PROCESSING_UNIT: UInt8 = 0x05

/// Extension unit descriptor subtype.
let VC_EXTENSION_UNIT: UInt8 = 0x06

// MARK: - Terminal Types

/// Camera terminal type (ITT_CAMERA).
let ITT_CAMERA: UInt16 = 0x0201

// MARK: - UVC Request Codes

enum UVCRequest: UInt8, Sendable {
    case setCurrent = 0x01
    case getCurrent = 0x81
    case getMinimum = 0x82
    case getMaximum = 0x83
    case getResolution = 0x84
    case getLength = 0x85
    case getInfo = 0x86
    case getDefault = 0x87

    /// bmRequestType for this request direction.
    var bmRequestType: UInt8 {
        switch self {
        case .setCurrent:
            0x21  // Host-to-device, Class, Interface
        default:
            0xA1  // Device-to-host, Class, Interface
        }
    }

    /// Standard UVC specification request code name (e.g. `GET_CUR`, `SET_CUR`).
    var protocolName: String {
        switch self {
        case .setCurrent:    "SET_CUR"
        case .getCurrent:    "GET_CUR"
        case .getMinimum:    "GET_MIN"
        case .getMaximum:    "GET_MAX"
        case .getResolution: "GET_RES"
        case .getLength:     "GET_LEN"
        case .getInfo:       "GET_INFO"
        case .getDefault:    "GET_DEF"
        }
    }
}

// MARK: - GET_INFO Bitmask

/// Bitmask values returned by GET_INFO requests.
struct UVCInfoCapabilities: OptionSet, Sendable, Hashable, Codable {
    let rawValue: UInt8

    static let supportsGet         = UVCInfoCapabilities(rawValue: 1 << 0)
    static let supportsSet         = UVCInfoCapabilities(rawValue: 1 << 1)
    static let disabled            = UVCInfoCapabilities(rawValue: 1 << 2)
    static let autoUpdateControl   = UVCInfoCapabilities(rawValue: 1 << 3)
    static let asynchronousControl = UVCInfoCapabilities(rawValue: 1 << 4)

    var capabilityLabels: [String] {
        var labels: [String] = []
        if contains(.supportsGet) { labels.append("GET") }
        if contains(.supportsSet) { labels.append("SET") }
        if contains(.disabled) { labels.append("Disabled") }
        if contains(.autoUpdateControl) { labels.append("Auto-Update") }
        if contains(.asynchronousControl) { labels.append("Async") }
        return labels
    }

    var summary: String {
        let labels = capabilityLabels
        return labels.isEmpty ? "None (0x\(String(format: "%02X", rawValue)))" : labels.joined(separator: ", ")
    }
}

// MARK: - Auto-Exposure Mode Helpers

enum UVCAutoExposureMode {
    static func modeName(for rawMode: Int) -> String {
        switch rawMode {
        case 1: "Manual"
        case 2: "Auto"
        case 4: "Shutter Priority"
        case 8: "Aperture Priority"
        default: "Mode \(rawMode)"
        }
    }

    static func supportedModeNames(for bitmask: UInt8) -> [String] {
        var names: [String] = []
        if bitmask & (1 << 0) != 0 { names.append("Manual (1)") }
        if bitmask & (1 << 1) != 0 { names.append("Auto (2)") }
        if bitmask & (1 << 2) != 0 { names.append("Shutter Priority (4)") }
        if bitmask & (1 << 3) != 0 { names.append("Aperture Priority (8)") }
        return names
    }
}

// MARK: - USB Speed & BCD Formatting

/// USB bus speed values matching IOKit `kUSBDeviceSpeed*` constants.
enum USBSpeed: Int, Sendable, Equatable, Codable {
    case low = 0
    case full = 1
    case high = 2
    case superSpeed = 3
    case superSpeedPlus = 4
    case superSpeedPlus20 = 5

    var displayName: String {
        switch self {
        case .low:              "USB 1.0 Low-Speed (1.5 Mbps)"
        case .full:             "USB 1.1 Full-Speed (12 Mbps)"
        case .high:             "USB 2.0 High-Speed (480 Mbps)"
        case .superSpeed:       "USB 3.0 SuperSpeed (5 Gbps)"
        case .superSpeedPlus:   "USB 3.1 SuperSpeed+ (10 Gbps)"
        case .superSpeedPlus20: "USB 3.2 SuperSpeed+ (20 Gbps)"
        }
    }
}

enum UVCBCDFormatter {
    /// Formats a 16-bit binary-coded decimal version (such as `bcdUVC` or `bcdDevice`).
    /// For example, `0x0150` -> `"1.5"` (when trimming trailing minor zero) or `"1.50"`.
    static func format(_ bcd: UInt16, trimTrailingMinorZero: Bool = false) -> String? {
        guard bcd != 0 else { return nil }
        let majorHigh = (bcd >> 12) & 0xF
        let majorLow  = (bcd >> 8) & 0xF
        let minorHigh = (bcd >> 4) & 0xF
        let minorLow  = bcd & 0xF
        let major = majorHigh * 10 + majorLow
        if trimTrailingMinorZero && minorLow == 0 {
            return "\(major).\(minorHigh)"
        }
        return "\(major).\(minorHigh)\(minorLow)"
    }
}

// MARK: - Control Range

/// Describes the min/max/resolution/default range for a UVC control.
struct UVCControlRange: Sendable, Equatable, Codable {
    let minimum: Int
    let maximum: Int
    let resolution: Int
    let defaultValue: Int

    static func read(
        for control: UVCControl,
        currentValue: Int? = nil,
        value: (UVCRequest) throws -> Int
    ) throws -> UVCControlRange {
        let minimum = try value(.getMinimum)
        let maximum = try value(.getMaximum)
        guard maximum > minimum else { throw UVCDeviceError.invalidRange(control) }
        // Optional metadata must not hide an otherwise usable control.
        let resolution = max(1, (try? value(.getResolution)) ?? 1)
        if control.isFraming {
            guard resolution <= maximum - minimum,
                  currentValue.map({ (minimum...maximum).contains($0) }) ?? true
            else { throw UVCDeviceError.invalidRange(control) }
        }
        let defaultValue = (try? value(.getDefault)) ?? currentValue ?? (try? value(.getCurrent)) ?? minimum
        let range = UVCControlRange(minimum: minimum, maximum: maximum,
                                    resolution: resolution, defaultValue: defaultValue)
        return UVCControlRange(minimum: minimum, maximum: maximum,
                               resolution: resolution, defaultValue: range.normalized(defaultValue))
    }

    /// UVC values are at most 32 bits, so the bounded offset fits in Int on macOS.
    func normalized(_ value: Int) -> Int {
        guard maximum >= minimum else { return minimum }
        let step = max(1, resolution)
        let bounded = max(minimum, min(maximum, value))
        let offset = bounded - minimum
        let lower = offset / step
        let steps = offset % step >= (step + 1) / 2 ? lower + 1 : lower
        let highestStep = (maximum - minimum) / step
        return minimum + min(steps, highestStep) * step
    }
}
