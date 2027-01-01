import Foundation

/// Unit type for a UVC control — either Processing Unit or Camera Terminal.
enum UVCUnitType: String, Sendable, Equatable, Codable {
    case processingUnit = "Processing Unit"
    case cameraTerminal = "Camera Terminal"

    var shortName: String {
        switch self {
        case .processingUnit: "PU"
        case .cameraTerminal: "CT"
        }
    }
}

/// Automatic mode UVC controls exposed alongside manual sliders.
enum UVCAutoControl: String, CaseIterable, Identifiable, Sendable {
    case autoExposure
    case autoWhiteBalance
    case autoFocus

    var id: String { rawValue }

    var selector: UInt8 {
        switch self {
        case .autoExposure:     0x02  // CT_AE_MODE_CONTROL
        case .autoWhiteBalance: 0x0B  // PU_WHITE_BALANCE_TEMPERATURE_AUTO_CONTROL
        case .autoFocus:        0x08  // CT_FOCUS_AUTO_CONTROL
        }
    }

    var selectorHex: String {
        String(format: "0x%02X", selector)
    }

    var unitType: UVCUnitType {
        switch self {
        case .autoExposure, .autoFocus: .cameraTerminal
        case .autoWhiteBalance:         .processingUnit
        }
    }

    /// Bit index in the corresponding `bmControls` descriptor bitmask.
    var descriptorBitPosition: Int {
        switch self {
        case .autoExposure:     1   // CT D1
        case .autoWhiteBalance: 12  // PU D12
        case .autoFocus:        17  // CT D17
        }
    }

    var displayName: String {
        switch self {
        case .autoExposure:     "Auto Exposure Mode"
        case .autoWhiteBalance: "Auto White Balance"
        case .autoFocus:        "Auto Focus"
        }
    }
}

/// All supported UVC controls with their selector codes and metadata.
enum UVCControl: String, CaseIterable, Identifiable, Sendable {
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
    case zoomAbsolute
    case panAbsolute
    case tiltAbsolute

    var isPanTilt: Bool { self == .panAbsolute || self == .tiltAbsolute }
    var isFraming: Bool { self == .zoomAbsolute || isPanTilt }

    var id: String { rawValue }

    /// UVC selector code (CS) for this control.
    var selector: UInt8 {
        switch self {
        case .brightness: 0x02
        case .contrast: 0x03
        case .saturation: 0x07
        case .sharpness: 0x08
        case .gamma: 0x09
        case .whiteBalanceTemperature: 0x0A
        case .gain: 0x04
        case .backlightCompensation: 0x01
        case .powerlineFrequency: 0x05
        case .exposureAbsolute: 0x04
        case .focusAbsolute: 0x06
        case .zoomAbsolute: 0x0B
        case .panAbsolute, .tiltAbsolute: 0x0D
        }
    }

    /// Which UVC unit this control belongs to.
    var unitType: UVCUnitType {
        switch self {
        case .exposureAbsolute, .focusAbsolute, .zoomAbsolute, .panAbsolute, .tiltAbsolute:
            .cameraTerminal
        default:
            .processingUnit
        }
    }

    /// Size of the control data in bytes.
    var dataLength: Int {
        switch self {
        case .powerlineFrequency: 1
        case .exposureAbsolute: 4
        case .panAbsolute, .tiltAbsolute: 8
        default: 2
        }
    }

    /// Whether the control value is a signed integer.
    var isSigned: Bool {
        switch self {
        case .brightness, .panAbsolute, .tiltAbsolute: true
        default: false
        }
    }

    /// Hex-formatted UVC selector code (e.g. `0x02`).
    var selectorHex: String {
        String(format: "0x%02X", selector)
    }

    /// Bit position in the PU or CT `bmControls` bitmask (UVC 1.5 Table 4-11 & Table 4-9).
    var descriptorBitPosition: Int {
        switch self {
        case .brightness:              0   // PU D0
        case .contrast:                1   // PU D1
        case .saturation:              3   // PU D3
        case .sharpness:               4   // PU D4
        case .gamma:                   5   // PU D5
        case .whiteBalanceTemperature: 6   // PU D6
        case .backlightCompensation:   8   // PU D8
        case .gain:                    9   // PU D9
        case .powerlineFrequency:      10  // PU D10
        case .exposureAbsolute:        3   // CT D3
        case .focusAbsolute:           5   // CT D5
        case .zoomAbsolute:            9
        case .panAbsolute, .tiltAbsolute: 11
        }
    }

    /// Human-readable representation of data length and signedness (e.g. `"2B signed"`).
    var dataFormatDescription: String {
        if isPanTilt { return "2 × 4B signed" }
        return "\(dataLength)B \(isSigned ? "signed" : "unsigned")"
    }

    /// Human-readable display name.
    var displayName: String {
        switch self {
        case .brightness: "Brightness"
        case .contrast: "Contrast"
        case .saturation: "Saturation"
        case .sharpness: "Sharpness"
        case .gamma: "Gamma"
        case .whiteBalanceTemperature: "White Balance"
        case .gain: "Gain"
        case .backlightCompensation: "Backlight Compensation"
        case .powerlineFrequency: "Anti-Flicker"
        case .exposureAbsolute: "Exposure"
        case .focusAbsolute: "Focus"
        case .zoomAbsolute: "Zoom"
        case .panAbsolute: "Pan"
        case .tiltAbsolute: "Tilt"
        }
    }

    /// Whether this manual control is managed by one of the active automatic modes.
    func isManagedAutomatically(
        autoExposure: Bool,
        autoWhiteBalance: Bool,
        autoFocus: Bool
    ) -> Bool {
        switch self {
        case .exposureAbsolute, .gain, .backlightCompensation:
            autoExposure
        case .whiteBalanceTemperature:
            autoWhiteBalance
        case .focusAbsolute:
            autoFocus
        default:
            false
        }
    }
}
