import Foundation
import IOKit
import IOKit.usb
import IOUSBHost

enum UVCValueCodec {
    // CT_PANTILT_ABSOLUTE is a single eight-byte payload. Read the other axis
    // from the device before every write, including restores and CLI commands.
    static func value(for control: UVCControl, in buffer: NSData) throws -> Int {
        guard buffer.length == control.dataLength else {
            throw UVCDeviceError.invalidResponseLength(expected: control.dataLength, actual: buffer.length)
        }
        let offset = control == .tiltAbsolute ? 4 : 0
        return decode(bytes: buffer.bytes.advanced(by: offset),
                      count: control.isPanTilt ? 4 : buffer.length, signed: control.isSigned)
    }

    static func set(_ value: Int, for control: UVCControl, in buffer: NSMutableData) throws {
        guard buffer.length == control.dataLength else {
            throw UVCDeviceError.invalidResponseLength(expected: control.dataLength, actual: buffer.length)
        }
        let offset = control == .tiltAbsolute ? 4 : 0
        encode(value, into: buffer.mutableBytes.advanced(by: offset), length: control.isPanTilt ? 4 : buffer.length)
    }

    static func decode(_ data: Data, signed: Bool) -> Int {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return 0 }
            return decode(bytes: base, count: rawBuffer.count, signed: signed)
        }
    }

    static func decode(bytes: UnsafeRawPointer, count: Int, signed: Bool) -> Int {
        let ptr = bytes.assumingMemoryBound(to: UInt8.self)
        switch count {
        case 1:
            return signed ? Int(Int8(bitPattern: ptr[0])) : Int(ptr[0])
        case 2:
            let value = UInt16(ptr[0]) | (UInt16(ptr[1]) << 8)
            return signed ? Int(Int16(bitPattern: value)) : Int(value)
        case 4:
            let value = UInt32(ptr[0]) | (UInt32(ptr[1]) << 8)
                | (UInt32(ptr[2]) << 16) | (UInt32(ptr[3]) << 24)
            return signed ? Int(Int32(bitPattern: value)) : Int(value)
        default:
            return 0
        }
    }

    static func encode(_ value: Int, length: Int) -> Data {
        var data = Data(count: length)
        data.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            encode(value, into: base, length: length)
        }
        return data
    }

    static func encode(_ value: Int, into bytes: UnsafeMutableRawPointer, length: Int) {
        let ptr = bytes.assumingMemoryBound(to: UInt8.self)
        switch length {
        case 1:
            ptr[0] = UInt8(truncatingIfNeeded: value)
        case 2:
            let encoded = UInt16(truncatingIfNeeded: value)
            ptr[0] = UInt8(encoded & 0xFF)
            ptr[1] = UInt8(encoded >> 8)
        case 4:
            let encoded = UInt32(truncatingIfNeeded: value)
            ptr[0] = UInt8(encoded & 0xFF)
            ptr[1] = UInt8((encoded >> 8) & 0xFF)
            ptr[2] = UInt8((encoded >> 16) & 0xFF)
            ptr[3] = UInt8((encoded >> 24) & 0xFF)
        default:
            break
        }
    }
}

// MARK: - UVC Device Errors

enum UVCDeviceError: Error, LocalizedError {
    case deviceNotFound
    case deviceNotOpened
    case controlNotSupported(UVCControl)
    case requestFailed(UVCRequest, UVCControl, Error)
    case rawRequestFailed(String, Error)
    case stall
    case invalidResponseLength(expected: Int, actual: Int)
    case invalidRange(UVCControl)
    case unexpectedValue(expected: Int, actual: Int)

    var errorDescription: String? {
        switch self {
        case .deviceNotFound:              "USB video device not found."
        case .deviceNotOpened:             "Could not open the USB host device."
        case .controlNotSupported(let c):  "\(c.displayName) is not supported by this camera."
        case .requestFailed(_, let c, let e): "UVC request for \(c.displayName) failed: \(e.localizedDescription)"
        case .rawRequestFailed(let name, let e): "\(name) failed: \(e.localizedDescription)"
        case .stall:                       "Camera rejected the control request (STALL)."
        case .invalidResponseLength(let expected, let actual):
            "Incomplete USB response: expected \(expected) bytes, received \(actual)."
        case .unexpectedValue(let expected, let actual):
            "Camera returned \(actual) after setting \(expected)."
        case .invalidRange(let control):
            "Invalid range reported for \(control.displayName)."
        }
    }
}

// MARK: - UVC Device

/// Hardware boundary used by the view model and deterministic test devices.
protocol CameraControlling: AnyObject, Sendable {
    var identity: String { get }
    var persistentIdentity: String? { get }
    var vendorID: UInt16 { get }
    var productID: UInt16 { get }
    var manufacturerName: String? { get }
    var productName: String { get }
    var vcInterfaceNumber: UInt8 { get }
    var bcdUVC: UInt16 { get }
    var bcdDevice: UInt16 { get }
    var usbSpeed: USBSpeed? { get }
    var hasSerialNumber: Bool { get }
    var hasDescriptor: Bool { get }
    var sensitiveIdentifiersForRedaction: [String] { get }
    var processingUnitID: UInt8 { get }
    var cameraTerminalID: UInt8 { get }
    var supportedPUControls: UInt32 { get }
    var supportedCTControls: UInt32 { get }
    var isAutoExposureSupported: Bool { get }
    var isWhiteBalanceAutoSupported: Bool { get }
    var isFocusAutoSupported: Bool { get }
    func isSupported(_ control: UVCControl) -> Bool
    func isAdvertisedInDescriptor(_ control: UVCControl) -> Bool
    func getRange(for control: UVCControl) throws -> UVCControlRange
    func getRange(for control: UVCControl, currentValue: Int?) throws -> UVCControlRange
    func getValue(for control: UVCControl, request: UVCRequest) throws -> Int
    func setValue(_ value: Int, for control: UVCControl) throws
    func getInfo(for control: UVCControl) throws -> UVCInfoCapabilities
    func getInfo(for autoControl: UVCAutoControl) throws -> UVCInfoCapabilities
    func getAutoExposureMode() throws -> Int
    func getAutoExposureSupportedModes() -> UInt8
    func getWhiteBalanceAuto() throws -> Bool
    func getFocusAuto() throws -> Bool
    func setAutoExposure(enabled: Bool) throws
    func setWhiteBalanceAuto(_ enabled: Bool) throws
    func setFocusAuto(_ enabled: Bool) throws
}

extension CameraControlling {
    var vendorID: UInt16 { 0 }
    var productID: UInt16 { 0 }
    var manufacturerName: String? { nil }
    var productName: String { "" }
    var vcInterfaceNumber: UInt8 { 0 }
    var bcdUVC: UInt16 { 0 }
    var bcdDevice: UInt16 { 0 }
    var usbSpeed: USBSpeed? { nil }
    var hasSerialNumber: Bool { persistentIdentity != nil }
    var hasDescriptor: Bool { processingUnitID != 0 || cameraTerminalID != 0 }
    var sensitiveIdentifiersForRedaction: [String] { [] }

    func isAdvertisedInDescriptor(_ control: UVCControl) -> Bool {
        let mask = control.unitType == .processingUnit ? supportedPUControls : supportedCTControls
        return mask & (UInt32(1) << control.descriptorBitPosition) != 0
    }

    func canAdjust(_ control: UVCControl) -> Bool {
        guard isSupported(control) else { return false }
        guard control.isFraming else { return true }
        guard cameraTerminalID != 0, let info = try? getInfo(for: control) else { return false }
        return info.contains([.supportsGet, .supportsSet]) && !info.contains(.disabled)
    }

    func getValue(for control: UVCControl) throws -> Int {
        try getValue(for: control, request: .getCurrent)
    }

    func getRange(for control: UVCControl, currentValue: Int?) throws -> UVCControlRange {
        try getRange(for: control)
    }

    func getInfo(for control: UVCControl) throws -> UVCInfoCapabilities {
        throw UVCDeviceError.controlNotSupported(control)
    }

    func getInfo(for autoControl: UVCAutoControl) throws -> UVCInfoCapabilities {
        throw UVCDeviceError.rawRequestFailed("GET_INFO \(autoControl.displayName)", UVCDeviceError.stall)
    }

    func getAutoExposureSupportedModes() -> UInt8 { 0 }
}

/// Communicates with a UVC camera over USB using IOUSBHostDevice.
/// Sends UVC class-specific control requests on ep0 (the device's default control endpoint),
/// without claiming any specific interface — matching the approach used by CameraController.
final class UVCDevice: CameraControlling, @unchecked Sendable {
    let name: String
    let manufacturerName: String?
    var productName: String { name }
    let locationID: UInt32
    let vendorID: UInt16
    let productID: UInt16
    let bcdDevice: UInt16
    let usbSpeed: USBSpeed?
    let serialNumber: String?
    /// Kernel IOKit registry entry ID of the parent USB device node for safe handle reuse across refreshes.
    let registryEntryID: UInt64

    var hasSerialNumber: Bool {
        guard let serialNumber else { return false }
        return !serialNumber.isEmpty
    }

    var sensitiveIdentifiersForRedaction: [String] {
        guard let serialNumber, !serialNumber.isEmpty else { return [] }
        return [serialNumber]
    }

    /// Port-independent identity only when the camera supplies a serial number.
    var persistentIdentity: String? {
        guard let serialNumber, !serialNumber.isEmpty else { return nil }
        return "\(vendorID):\(productID):\(serialNumber):\(vcInterfaceNumber)"
    }

    var identity: String {
        "\(serialNumber ?? ""):\(vendorID):\(productID):\(locationID):\(vcInterfaceNumber):\(processingUnitID):\(cameraTerminalID):\(supportedPUControls):\(supportedCTControls)"
    }

    private let hostDevice: IOUSBHostDevice
    let vcInterfaceNumber: UInt8

    private(set) var processingUnitID: UInt8 = 0
    private(set) var cameraTerminalID: UInt8 = 0
    private(set) var supportedPUControls: UInt32 = 0
    private(set) var supportedCTControls: UInt32 = 0
    private(set) var bcdUVC: UInt16 = 0
    private(set) var hasDescriptor: Bool = false

    private let cacheLock = NSLock()
    private var cachedAutoExposureSupportedModes: UInt8?

    init(hostDevice: IOUSBHostDevice, vcInterfaceNumber: UInt8, name: String,
         manufacturerName: String? = nil,
         locationID: UInt32, vendorID: UInt16, productID: UInt16,
         bcdDevice: UInt16 = 0, usbSpeed: USBSpeed? = nil,
         serialNumber: String? = nil, registryEntryID: UInt64 = 0) {
        self.hostDevice = hostDevice
        self.vcInterfaceNumber = vcInterfaceNumber
        self.name = name
        let trimmedManufacturer = manufacturerName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.manufacturerName = (trimmedManufacturer?.isEmpty == false) ? trimmedManufacturer : nil
        self.locationID = locationID
        self.vendorID = vendorID
        self.productID = productID
        self.bcdDevice = bcdDevice
        self.usbSpeed = usbSpeed
        let trimmedSerial = serialNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serialNumber = (trimmedSerial?.isEmpty == false) ? trimmedSerial : nil
        self.registryEntryID = registryEntryID
    }

    deinit {
        // Release the user client and its notification port deterministically
        // instead of waiting for IOUSBHostObject's automatic cleanup.
        hostDevice.destroy()
    }

    // MARK: - Configuration

    func configure(processingUnitID: UInt8, cameraTerminalID: UInt8,
                   supportedPUControls: UInt32, supportedCTControls: UInt32,
                   bcdUVC: UInt16 = 0, hasDescriptor: Bool = true) {
        self.processingUnitID = processingUnitID
        self.cameraTerminalID = cameraTerminalID
        self.supportedPUControls = supportedPUControls
        self.supportedCTControls = supportedCTControls
        self.bcdUVC = bcdUVC
        self.hasDescriptor = hasDescriptor
    }

    // MARK: - Unit ID

    private func unitID(for control: UVCControl) -> UInt8 {
        control.unitType == .processingUnit ? processingUnitID : cameraTerminalID
    }

    // MARK: - Supported Controls
    // Bit positions from UVC 1.5 spec Table 4-11 (PU) and Table 4-9 (CT).

    func isSupported(_ control: UVCControl) -> Bool {
        // If the camera didn't advertise any capabilities in bmControls
        // (both masks are zero), assume all controls may be supported and
        // let the actual USB request succeed or fail.
        if supportedPUControls == 0 && supportedCTControls == 0 { return true }
        return isAdvertisedInDescriptor(control)
    }

    // MARK: - Auto-Mode Support Checks

    /// Whether the camera supports Auto-Exposure Mode (CT bmControls D1).
    var isAutoExposureSupported: Bool { supportedCTControls & (1 << 1) != 0 }

    /// Whether the camera supports White Balance Temperature Auto (PU bmControls D12).
    var isWhiteBalanceAutoSupported: Bool { supportedPUControls & (1 << 12) != 0 }

    /// Whether the camera supports Focus Auto (CT bmControls D17).
    var isFocusAutoSupported: Bool { supportedCTControls & (1 << 17) != 0 }

    // MARK: - Core Control Request

    private static let controlRequestTimeout: TimeInterval = 1.0

    /// Sends a raw UVC class-specific control request on the device's default control endpoint.
    private func sendRaw(
        bmRequestType: UInt8, bRequest: UInt8,
        wValue: UInt16, wIndex: UInt16,
        data: NSMutableData
    ) throws {
        var req = IOUSBDeviceRequest()
        req.bmRequestType = bmRequestType
        req.bRequest = bRequest
        req.wValue = wValue
        req.wIndex = wIndex
        req.wLength = UInt16(data.length)

        var bytesTransferred: UInt = 0
        try hostDevice.__send(req, data: data, bytesTransferred: &bytesTransferred,
                              completionTimeout: Self.controlRequestTimeout)
        if bmRequestType & 0x80 != 0, bytesTransferred != UInt(data.length) {
            throw UVCDeviceError.invalidResponseLength(expected: data.length, actual: Int(bytesTransferred))
        }
    }

    private func sendRequestBuffer(_ request: UVCRequest, control: UVCControl, dataLength: Int? = nil) throws -> NSMutableData {
        let length = dataLength ?? control.dataLength
        let unitID = unitID(for: control)
        let wValue = UInt16(control.selector) << 8
        let wIndex = (UInt16(unitID) << 8) | UInt16(vcInterfaceNumber)

        let mutableData = NSMutableData(length: length) ?? NSMutableData()
        do {
            try sendRaw(bmRequestType: request.bmRequestType, bRequest: request.rawValue,
                        wValue: wValue, wIndex: wIndex, data: mutableData)
        } catch {
            throw UVCDeviceError.requestFailed(request, control, error)
        }
        return mutableData
    }

    // MARK: - Public Slider Controls

    func getValue(for control: UVCControl, request: UVCRequest = .getCurrent) throws -> Int {
        let buffer = try sendRequestBuffer(request, control: control)
        return try UVCValueCodec.value(for: control, in: buffer)
    }

    func setValue(_ value: Int, for control: UVCControl) throws {
        let length = control.dataLength
        let unitID = unitID(for: control)
        let wValue = UInt16(control.selector) << 8
        let wIndex = (UInt16(unitID) << 8) | UInt16(vcInterfaceNumber)

        let mutableData = control.isPanTilt
            ? try sendRequestBuffer(.getCurrent, control: control)
            : NSMutableData(length: length) ?? NSMutableData()
        try UVCValueCodec.set(value, for: control, in: mutableData)
        do {
            try sendRaw(bmRequestType: UVCRequest.setCurrent.bmRequestType,
                        bRequest: UVCRequest.setCurrent.rawValue,
                        wValue: wValue, wIndex: wIndex, data: mutableData)
        } catch {
            throw UVCDeviceError.requestFailed(.setCurrent, control, error)
        }
    }

    func getRange(for control: UVCControl) throws -> UVCControlRange {
        try getRange(for: control, currentValue: nil)
    }

    func getRange(for control: UVCControl, currentValue: Int?) throws -> UVCControlRange {
        try UVCControlRange.read(for: control, currentValue: currentValue) { request in
            try getValue(for: control, request: request)
        }
    }

    func getInfo(for control: UVCControl) throws -> UVCInfoCapabilities {
        let buffer = try sendRequestBuffer(.getInfo, control: control, dataLength: 1)
        return UVCInfoCapabilities(rawValue: buffer.bytes.load(as: UInt8.self))
    }

    func getInfo(for autoControl: UVCAutoControl) throws -> UVCInfoCapabilities {
        let unitID = autoControl.unitType == .processingUnit ? processingUnitID : cameraTerminalID
        guard unitID != 0 else {
            throw UVCDeviceError.rawRequestFailed("GET_INFO \(autoControl.displayName)", UVCDeviceError.deviceNotFound)
        }
        let wValue = UInt16(autoControl.selector) << 8
        let wIndex = (UInt16(unitID) << 8) | UInt16(vcInterfaceNumber)
        let data = NSMutableData(length: 1) ?? NSMutableData()
        do {
            try sendRaw(bmRequestType: UVCRequest.getInfo.bmRequestType,
                        bRequest: UVCRequest.getInfo.rawValue,
                        wValue: wValue, wIndex: wIndex, data: data)
        } catch {
            throw UVCDeviceError.rawRequestFailed("GET_INFO \(autoControl.displayName)", error)
        }
        return UVCInfoCapabilities(rawValue: data.bytes.load(as: UInt8.self))
    }

    // MARK: - Auto Exposure Mode (CT selector 0x02)
    // UVC values: 1 = Manual, 2 = Auto, 4 = Shutter Priority, 8 = Aperture Priority

    func getAutoExposureMode() throws -> Int {
        let wValue = UInt16(0x02) << 8  // CT_AE_MODE_CONTROL selector
        let wIndex = (UInt16(cameraTerminalID) << 8) | UInt16(vcInterfaceNumber)
        let data = NSMutableData(length: 1) ?? NSMutableData()
        do {
            try sendRaw(bmRequestType: UVCRequest.getCurrent.bmRequestType,
                        bRequest: UVCRequest.getCurrent.rawValue,
                        wValue: wValue, wIndex: wIndex, data: data)
        } catch {
            throw UVCDeviceError.rawRequestFailed("GET_CUR Auto Exposure Mode", error)
        }
        return Int(data.bytes.load(as: UInt8.self))
    }

    func setAutoExposureMode(_ mode: Int) throws {
        let wValue = UInt16(0x02) << 8
        let wIndex = (UInt16(cameraTerminalID) << 8) | UInt16(vcInterfaceNumber)
        var byte = UInt8(mode & 0xFF)
        let data = NSMutableData(bytes: &byte, length: 1)
        do {
            try sendRaw(bmRequestType: UVCRequest.setCurrent.bmRequestType,
                        bRequest: UVCRequest.setCurrent.rawValue,
                        wValue: wValue, wIndex: wIndex, data: data)
        } catch {
            throw UVCDeviceError.rawRequestFailed("SET_CUR Auto Exposure Mode", error)
        }
    }

    /// Queries the bitmask of supported Auto-Exposure modes via GET_RES on CT selector 0x02.
    /// Result is cached per device since supported modes are static hardware capabilities.
    /// Bit 0: Manual (1), Bit 1: Auto (2), Bit 2: Shutter Priority (4), Bit 3: Aperture Priority (8).
    func getAutoExposureSupportedModes() -> UInt8 {
        if let cached = cacheLock.withLock({ cachedAutoExposureSupportedModes }) {
            return cached
        }
        let wValue = UInt16(0x02) << 8
        let wIndex = (UInt16(cameraTerminalID) << 8) | UInt16(vcInterfaceNumber)
        let data = NSMutableData(length: 1) ?? NSMutableData()
        let result: UInt8
        do {
            try sendRaw(bmRequestType: UVCRequest.getResolution.bmRequestType,
                        bRequest: UVCRequest.getResolution.rawValue,
                        wValue: wValue, wIndex: wIndex, data: data)
            result = data.bytes.load(as: UInt8.self)
        } catch {
            result = 0
        }
        cacheLock.withLock { cachedAutoExposureSupportedModes = result }
        return result
    }

    /// Sets Auto Exposure on or off using the best supported mode.
    /// When enabling: prefers Full Auto (2), then Aperture Priority (8), then Shutter Priority (4).
    /// When disabling: sets Manual mode (1).
    func setAutoExposure(enabled: Bool) throws {
        if !enabled {
            try setAutoExposureMode(1)
            return
        }

        let supportedModes = getAutoExposureSupportedModes()
        if supportedModes != 0 {
            if (supportedModes & 2) != 0 {
                try setAutoExposureMode(2)
                return
            } else if (supportedModes & 8) != 0 {
                try setAutoExposureMode(8)
                return
            } else if (supportedModes & 4) != 0 {
                try setAutoExposureMode(4)
                return
            }
        }

        // Fallback if GET_RES returned 0 or wasn't supported: try Auto (2), then Aperture Priority (8)
        do {
            try setAutoExposureMode(2)
        } catch {
            try setAutoExposureMode(8)
        }
    }

    // MARK: - Focus Auto (CT selector 0x08)

    func getFocusAuto() throws -> Bool {
        let wValue = UInt16(0x08) << 8  // CT_FOCUS_AUTO_CONTROL
        let wIndex = (UInt16(cameraTerminalID) << 8) | UInt16(vcInterfaceNumber)
        let data = NSMutableData(length: 1) ?? NSMutableData()
        do {
            try sendRaw(bmRequestType: UVCRequest.getCurrent.bmRequestType,
                        bRequest: UVCRequest.getCurrent.rawValue,
                        wValue: wValue, wIndex: wIndex, data: data)
        } catch {
            throw UVCDeviceError.rawRequestFailed("GET_CUR Focus Auto", error)
        }
        return data.bytes.load(as: UInt8.self) != 0
    }

    func setFocusAuto(_ enabled: Bool) throws {
        let wValue = UInt16(0x08) << 8
        let wIndex = (UInt16(cameraTerminalID) << 8) | UInt16(vcInterfaceNumber)
        var byte: UInt8 = enabled ? 1 : 0
        let data = NSMutableData(bytes: &byte, length: 1)
        do {
            try sendRaw(bmRequestType: UVCRequest.setCurrent.bmRequestType,
                        bRequest: UVCRequest.setCurrent.rawValue,
                        wValue: wValue, wIndex: wIndex, data: data)
        } catch {
            throw UVCDeviceError.rawRequestFailed("SET_CUR Focus Auto", error)
        }
    }

    // MARK: - White Balance Temperature Auto (PU selector 0x0B)

    func getWhiteBalanceAuto() throws -> Bool {
        let wValue = UInt16(0x0B) << 8  // PU_WHITE_BALANCE_TEMPERATURE_AUTO_CONTROL
        let wIndex = (UInt16(processingUnitID) << 8) | UInt16(vcInterfaceNumber)
        let data = NSMutableData(length: 1) ?? NSMutableData()
        do {
            try sendRaw(bmRequestType: UVCRequest.getCurrent.bmRequestType,
                        bRequest: UVCRequest.getCurrent.rawValue,
                        wValue: wValue, wIndex: wIndex, data: data)
        } catch {
            throw UVCDeviceError.rawRequestFailed("GET_CUR WB Auto", error)
        }
        return data.bytes.load(as: UInt8.self) != 0
    }

    func setWhiteBalanceAuto(_ enabled: Bool) throws {
        let wValue = UInt16(0x0B) << 8
        let wIndex = (UInt16(processingUnitID) << 8) | UInt16(vcInterfaceNumber)
        var byte: UInt8 = enabled ? 1 : 0
        let data = NSMutableData(bytes: &byte, length: 1)
        do {
            try sendRaw(bmRequestType: UVCRequest.setCurrent.bmRequestType,
                        bRequest: UVCRequest.setCurrent.rawValue,
                        wValue: wValue, wIndex: wIndex, data: data)
        } catch {
            throw UVCDeviceError.rawRequestFailed("SET_CUR WB Auto", error)
        }
    }
}
