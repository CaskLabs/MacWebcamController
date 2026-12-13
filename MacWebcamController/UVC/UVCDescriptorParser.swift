import Foundation
import IOKit
import IOKit.usb

/// Result of parsing UVC class-specific descriptors from a USB device.
struct UVCDescriptorInfo: Sendable, Equatable {
    var processingUnitID: UInt8 = 0
    var cameraTerminalID: UInt8 = 0
    var vcInterfaceNumber: UInt8 = 0
    /// UVC specification version from the VC_HEADER descriptor (BCD, e.g. `0x0150` for UVC 1.5).
    var bcdUVC: UInt16 = 0
    /// Bitmask of supported processing unit controls from bmControls field.
    var puControlsBitmask: UInt32 = 0
    /// Bitmask of supported camera terminal controls from bmControls field.
    var ctControlsBitmask: UInt32 = 0
    /// Whether raw configuration descriptor bytes were available for parsing.
    var hasConfigurationDescriptor: Bool = false

    /// Human-readable UVC version string (e.g. `"1.1"`, `"1.5"`), or nil if unavailable.
    var uvcVersionString: String? {
        UVCBCDFormatter.format(bcdUVC, trimTrailingMinorZero: true)
    }
}

/// Parses UVC class-specific Video Control descriptors from the USB
/// configuration descriptor to discover unit IDs and supported controls.
enum UVCDescriptorParser {

    /// Parses the configuration descriptor data to extract UVC unit IDs
    /// and supported control bitmasks.
    ///
    /// - Parameter targetVCInterface: The VC interface number to parse. When a device
    ///   exposes multiple video functions (e.g. IR + RGB), each function has its own
    ///   VC interface with distinct PU/CT unit IDs. Passing the correct interface number
    ///   ensures we extract unit IDs only from that function's section of the descriptor,
    ///   avoiding cross-contamination between functions.
    static func parse(configurationDescriptor data: Data, targetVCInterface: UInt8? = nil) -> UVCDescriptorInfo {
        var info = UVCDescriptorInfo()
        info.hasConfigurationDescriptor = !data.isEmpty

        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let count = rawBuffer.count
            var offset = 0
            var inVCInterface = false  // Only parse CS descriptors inside the target VC interface
            var enteredTargetVC = false

            while offset + 2 <= count {
                let bLength = Int(base[offset])
                let bDescriptorType = base[offset + 1]

                // Avoid infinite loop on zero-length descriptors
                guard bLength >= 2 else { break }
                guard offset + bLength <= count else { break }

                // Track standard interface descriptors to know which interface we're in
                if bDescriptorType == 0x04 && bLength >= 9 {
                    let bInterfaceClass    = base[offset + 5]
                    let bInterfaceSubClass = base[offset + 6]
                    let bInterfaceNumber   = base[offset + 2]
                    if bInterfaceClass == CC_VIDEO && bInterfaceSubClass == SC_VIDEOCONTROL {
                        // Enter VC interface section only if it matches the target.
                        // When no target is specified fall back to the first VC interface found.
                        let isTarget = targetVCInterface.map { $0 == bInterfaceNumber } ?? !enteredTargetVC
                        if isTarget {
                            info.vcInterfaceNumber = bInterfaceNumber
                            inVCInterface = true
                            enteredTargetVC = true
                        } else if enteredTargetVC {
                            break
                        } else {
                            inVCInterface = false
                        }
                    } else if enteredTargetVC {
                        // Target VC interface section has ended; remaining Video Streaming
                        // descriptors do not contain VC units.
                        break
                    } else {
                        inVCInterface = false
                    }
                } else if inVCInterface && bDescriptorType == CS_INTERFACE && bLength >= 3 {
                    let bDescriptorSubtype = base[offset + 2]
                    parseClassSpecificDescriptor(
                        subtype: bDescriptorSubtype,
                        bytes: base,
                        offset: offset,
                        length: bLength,
                        info: &info
                    )
                }

                offset += bLength
            }
        }

        #if DEBUG
        if info.processingUnitID == 0 {
            // PU not found — dump first 120 bytes for diagnosis
            let hexDump = data.prefix(120).map { String(format: "%02X", $0) }.joined(separator: " ")
            FileHandle.standardError.write(Data("[UVC Descriptor] PU not found (target interface=\(targetVCInterface.map { String($0) } ?? "any")). Descriptor hex: \(hexDump)\n".utf8))
        }
        #endif

        return info
    }

    private static func parseClassSpecificDescriptor(
        subtype: UInt8, bytes: UnsafePointer<UInt8>, offset: Int, length: Int,
        info: inout UVCDescriptorInfo
    ) {
        switch subtype {
        case VC_HEADER:
            parseHeader(bytes: bytes, offset: offset, length: length, info: &info)
        case VC_INPUT_TERMINAL:
            parseInputTerminal(bytes: bytes, offset: offset, length: length, info: &info)
        case VC_PROCESSING_UNIT:
            parseProcessingUnit(bytes: bytes, offset: offset, length: length, info: &info)
        default:
            break
        }
    }

    /// Parses a VC_HEADER descriptor (UVC 1.5, Table 4-4).
    ///   [0] bLength
    ///   [1] bDescriptorType (0x24)
    ///   [2] bDescriptorSubtype (0x01)
    ///   [3-4] bcdUVC (little-endian BCD)
    private static func parseHeader(
        bytes: UnsafePointer<UInt8>, offset: Int, length: Int, info: inout UVCDescriptorInfo
    ) {
        guard length >= 5 else { return }
        info.bcdUVC = UInt16(bytes[offset + 3]) | (UInt16(bytes[offset + 4]) << 8)
    }

    /// Parses a VC_INPUT_TERMINAL descriptor.
    /// Layout (UVC 1.5, Table 4-6):
    ///   [0] bLength
    ///   [1] bDescriptorType (0x24)
    ///   [2] bDescriptorSubtype (0x02)
    ///   [3] bTerminalID
    ///   [4-5] wTerminalType (little-endian)
    ///   [6] bAssocTerminal
    ///   [7] iTerminal
    ///   For Camera Terminal (wTerminalType == 0x0201):
    ///     [8-9] wObjectiveFocalLengthMin
    ///     [10-11] wObjectiveFocalLengthMax
    ///     [12-13] wOcularFocalLength
    ///     [14] bControlSize (number of bytes in bmControls)
    ///     [15..] bmControls
    private static func parseInputTerminal(
        bytes: UnsafePointer<UInt8>, offset: Int, length: Int, info: inout UVCDescriptorInfo
    ) {
        guard length >= 8 else { return }

        let terminalType = UInt16(bytes[offset + 4]) | (UInt16(bytes[offset + 5]) << 8)

        // Only interested in Camera Terminal (ITT_CAMERA = 0x0201)
        guard terminalType == ITT_CAMERA else { return }

        info.cameraTerminalID = bytes[offset + 3]

        // Parse bmControls if present
        guard length >= 15 else { return }
        let controlSize = Int(bytes[offset + 14])
        guard length >= 15 + controlSize else { return }

        var bitmask: UInt32 = 0
        for i in 0..<min(controlSize, 4) {
            bitmask |= UInt32(bytes[offset + 15 + i]) << (i * 8)
        }
        info.ctControlsBitmask = bitmask
    }

    /// Parses a VC_PROCESSING_UNIT descriptor.
    /// Layout (UVC 1.5, Table 4-8):
    ///   [0] bLength
    ///   [1] bDescriptorType (0x24)
    ///   [2] bDescriptorSubtype (0x05)
    ///   [3] bUnitID
    ///   [4] bSourceID
    ///   [5-6] wMaxMultiplier
    ///   [7] bControlSize (number of bytes in bmControls)
    ///   [8..] bmControls
    private static func parseProcessingUnit(
        bytes: UnsafePointer<UInt8>, offset: Int, length: Int, info: inout UVCDescriptorInfo
    ) {
        guard length >= 8 else { return }

        info.processingUnitID = bytes[offset + 3]

        let controlSize = Int(bytes[offset + 7])
        guard length >= 8 + controlSize else { return }

        var bitmask: UInt32 = 0
        for i in 0..<min(controlSize, 4) {
            bitmask |= UInt32(bytes[offset + 8 + i]) << (i * 8)
        }
        info.puControlsBitmask = bitmask
    }
}
