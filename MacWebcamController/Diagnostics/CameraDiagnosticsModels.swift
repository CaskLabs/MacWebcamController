import AVFoundation
import CoreMedia
import Foundation

// MARK: - Camera Permission Diagnostics

/// Sendable representation of macOS camera authorization status for diagnostics and reports.
enum CameraPermissionStatus: String, Sendable, Equatable, Codable {
    case authorized
    case denied
    case restricted
    case notDetermined
    case unknown

    init(avStatus: AVAuthorizationStatus) {
        switch avStatus {
        case .authorized:    self = .authorized
        case .denied:        self = .denied
        case .restricted:    self = .restricted
        case .notDetermined: self = .notDetermined
        @unknown default:    self = .unknown
        }
    }

    var isAuthorized: Bool { self == .authorized }

    var displayName: String {
        switch self {
        case .authorized:    "Authorized"
        case .denied:        "Denied"
        case .restricted:    "Restricted"
        case .notDetermined: "Not Determined"
        case .unknown:       "Unknown"
        }
    }

    var detailMessage: String {
        switch self {
        case .authorized:
            "Camera access is granted. Device discovery and video format inspection are available."
        case .denied:
            "Camera access was denied. Grant permission in System Settings → Privacy & Security → Camera."
        case .restricted:
            "Camera access is restricted by system policy or device management."
        case .notDetermined:
            "Camera permission has not been requested yet."
        case .unknown:
            "Camera permission status could not be determined."
        }
    }
}

// MARK: - USB Connection Status

/// Detailed USB / UVC attachment and matching status for a camera.
enum USBConnectionStatus: Sendable, Equatable {
    case connectedUVC
    case connectedUVCIncompleteDescriptor
    case connectedNonUSB(deviceType: String)
    case uvcMatchMissing
    case uvcMatchAmbiguous
    case uvcDeviceOpenFailed(String)
    case disconnected

    var isHealthyUVC: Bool { self == .connectedUVC }

    var displayName: String {
        switch self {
        case .connectedUVC:
            "Connected (UVC Ready)"
        case .connectedUVCIncompleteDescriptor:
            "Connected (Incomplete UVC Descriptor)"
        case .connectedNonUSB:
            "Connected (Non-USB / No UVC)"
        case .uvcMatchMissing:
            "USB Connected (No UVC Interface Matched)"
        case .uvcMatchAmbiguous:
            "USB Connected (Ambiguous UVC Match)"
        case .uvcDeviceOpenFailed:
            "USB Open Failed"
        case .disconnected:
            "Disconnected"
        }
    }

    var detailMessage: String {
        switch self {
        case .connectedUVC:
            "IOUSBHostDevice handle is open and UVC Video Control descriptors were parsed."
        case .connectedUVCIncompleteDescriptor:
            "IOUSBHostDevice opened, but no Processing Unit or Camera Terminal descriptor was found for this Video Control interface."
        case .connectedNonUSB(let deviceType):
            "\(deviceType) camera detected via AVFoundation. Built-in, Continuity, and virtual cameras normally do not expose direct USB UVC controls."
        case .uvcMatchMissing:
            "AVFoundation detected this camera, but no matching USB Video Control interface was found via IOKit."
        case .uvcMatchAmbiguous:
            "Multiple AVFoundation cameras matched the same USB Video Control interface. Hardware writes are blocked to prevent modifying the wrong device."
        case .uvcDeviceOpenFailed(let reason):
            "A USB Video Control interface was found, but opening IOUSBHostDevice failed: \(reason)"
        case .disconnected:
            "No camera is currently connected or selected."
        }
    }
}

// MARK: - Video Formats

/// Describes a video capture format reported by AVFoundation (static metadata, no frames captured).
struct CameraVideoFormat: Sendable, Equatable, Hashable, Identifiable, Codable {
    let width: Int
    let height: Int
    let pixelFormatCode: String
    let pixelFormatName: String
    let minFrameRate: Double
    let maxFrameRate: Double
    let isActive: Bool

    var id: String {
        let minKey = Int((minFrameRate * 100).rounded())
        let maxKey = Int((maxFrameRate * 100).rounded())
        return "\(width)x\(height)-\(pixelFormatCode)-\(minKey)-\(maxKey)"
    }

    var resolutionString: String { "\(width) × \(height)" }
    var asciiResolutionString: String { "\(width)x\(height)" }

    var frameRateRangeString: String {
        let minFormatted = Self.formatFPS(minFrameRate)
        let maxFormatted = Self.formatFPS(maxFrameRate)
        if abs(maxFrameRate - minFrameRate) < 0.05 {
            return "\(maxFormatted) fps"
        }
        return "\(minFormatted)–\(maxFormatted) fps"
    }

    static func formatFPS(_ fps: Double) -> String {
        guard fps.isFinite && fps > 0 else { return "0" }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.05 {
            return String(Int(rounded))
        }
        return String(format: "%.2f", fps)
    }

    /// Converts a CoreMedia `FourCharCode` (`OSType`) into a readable 4-character ASCII string.
    static func fourCharCodeString(_ code: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        if bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) {
            return String(decoding: bytes, as: UTF8.self)
        }
        return String(format: "0x%08X", code)
    }

    /// Maps common CoreMedia pixel format FourCC codes to readable codec names.
    static func friendlyPixelFormatName(for fourCC: String) -> String {
        switch fourCC {
        case "420v": "NV12 Video Range (420v)"
        case "420f": "NV12 Full Range (420f)"
        case "2vuy": "UYVY 4:2:2 (2vuy)"
        case "yuvs": "YUY2 4:2:2 (yuvs)"
        case "dmb1", "MJPG", "mjpg": "MJPEG (\(fourCC))"
        case "avc1": "H.264 (avc1)"
        case "hvc1", "hev1": "HEVC (\(fourCC))"
        case "BGRA": "32-bit BGRA (BGRA)"
        case "RGBA": "32-bit RGBA (RGBA)"
        case "y420": "Planar YUV 4:2:0 (y420)"
        case "v210": "10-bit 4:2:2 (v210)"
        default:     fourCC
        }
    }

    /// Deduplicates formats sharing the same resolution and pixel format by combining their FPS ranges,
    /// and sorts them by resolution (descending), max frame rate (descending), then pixel format.
    static func normalized(_ formats: [CameraVideoFormat]) -> [CameraVideoFormat] {
        struct FormatKey: Hashable {
            let width: Int
            let height: Int
            let pixelFormatCode: String
        }

        var merged: [FormatKey: CameraVideoFormat] = [:]
        merged.reserveCapacity(formats.count)

        for format in formats where format.width > 0 && format.height > 0 {
            let key = FormatKey(
                width: format.width,
                height: format.height,
                pixelFormatCode: format.pixelFormatCode
            )
            if let existing = merged[key] {
                let minFPS: Double
                if existing.minFrameRate > 0 && format.minFrameRate > 0 {
                    minFPS = min(existing.minFrameRate, format.minFrameRate)
                } else {
                    minFPS = max(existing.minFrameRate, format.minFrameRate)
                }
                let maxFPS = max(existing.maxFrameRate, format.maxFrameRate)
                merged[key] = CameraVideoFormat(
                    width: existing.width,
                    height: existing.height,
                    pixelFormatCode: existing.pixelFormatCode,
                    pixelFormatName: existing.pixelFormatName,
                    minFrameRate: minFPS,
                    maxFrameRate: maxFPS,
                    isActive: existing.isActive || format.isActive
                )
            } else {
                merged[key] = format
            }
        }

        return merged.values.sorted { lhs, rhs in
            let lhsPixels = lhs.width * lhs.height
            let rhsPixels = rhs.width * rhs.height
            if lhsPixels != rhsPixels { return lhsPixels > rhsPixels }
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if abs(lhs.maxFrameRate - rhs.maxFrameRate) >= 0.05 {
                return lhs.maxFrameRate > rhs.maxFrameRate
            }
            return lhs.pixelFormatCode < rhs.pixelFormatCode
        }
    }

    /// Extracts static video format metadata from an `AVCaptureDevice` without starting capture.
    static func extract(from device: AVCaptureDevice) -> [CameraVideoFormat] {
        let activeFormat = device.activeFormat
        var raw: [CameraVideoFormat] = []
        raw.reserveCapacity(device.formats.count)

        for format in device.formats {
            let description = format.formatDescription
            let dimensions = CMVideoFormatDescriptionGetDimensions(description)
            guard dimensions.width > 0 && dimensions.height > 0 else { continue }

            let subType = CMFormatDescriptionGetMediaSubType(description)
            let code = fourCharCodeString(subType)
            let name = friendlyPixelFormatName(for: code)
            let ranges = format.videoSupportedFrameRateRanges
            let minFPS = ranges.map(\.minFrameRate).min() ?? 0
            let maxFPS = ranges.map(\.maxFrameRate).max() ?? 0
            let isActive = (format == activeFormat)

            raw.append(CameraVideoFormat(
                width: Int(dimensions.width),
                height: Int(dimensions.height),
                pixelFormatCode: code,
                pixelFormatName: name,
                minFrameRate: minFPS,
                maxFrameRate: maxFPS,
                isActive: isActive
            ))
        }

        return normalized(raw)
    }
}

/// Live AVFoundation status and video format metadata for a camera.
struct CameraAVDiagnostics: Sendable, Equatable {
    let isConnected: Bool
    let isSuspended: Bool
    let isInUseByAnotherApplication: Bool
    let videoFormats: [CameraVideoFormat]
}

// MARK: - Failed Control Requests

/// Records a failed UVC control request from normal app operation or diagnostic probing.
struct FailedControlRequest: Sendable, Equatable, Identifiable {
    enum Source: String, Sendable, Equatable, Codable {
        case runtimeLoad = "Load"
        case runtimeRestore = "Restore"
        case runtimeWrite = "Write"
        case runtimeAutoMode = "Auto Mode"
        case diagnosticProbe = "Probe"
    }

    let id: UUID
    let timestamp: Date
    /// Internal camera identifier used only for filtering in-app; never exported in reports.
    let cameraID: String
    let controlName: String
    let controlKey: String?
    let requestCode: String
    let source: Source
    let attemptedValue: Int?
    let errorDescription: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        cameraID: String,
        controlName: String,
        controlKey: String? = nil,
        requestCode: String,
        source: Source,
        attemptedValue: Int? = nil,
        errorDescription: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.cameraID = cameraID
        self.controlName = controlName
        self.controlKey = controlKey
        self.requestCode = requestCode
        self.source = source
        self.attemptedValue = attemptedValue
        self.errorDescription = errorDescription
    }

    /// Extracts the most specific UVC request code (`GET_CUR`, `SET_CUR`, etc.) from an error.
    static func requestCode(from error: Error, defaultCode: String) -> String {
        if let uvcError = error as? UVCDeviceError {
            switch uvcError {
            case .requestFailed(let request, _, _):
                return request.protocolName
            case .rawRequestFailed(let name, _):
                let prefix = name.split(separator: " ").first.map(String.init)
                if let prefix, prefix.hasPrefix("GET_") || prefix.hasPrefix("SET_") {
                    return prefix
                }
            default:
                break
            }
        }
        return defaultCode
    }
}

/// Thread-safe bounded ring buffer for runtime failed UVC control requests.
final class ControlFailureLog: @unchecked Sendable {
    private let lock = NSLock()
    private let maxEntries: Int
    private var storage: [FailedControlRequest] = []

    init(maxEntries: Int = 100) {
        self.maxEntries = max(1, maxEntries)
    }

    @discardableResult
    func record(_ entry: FailedControlRequest) -> [FailedControlRequest] {
        lock.withLock {
            storage.insert(entry, at: 0)
            if storage.count > maxEntries {
                storage.removeLast(storage.count - maxEntries)
            }
            return storage
        }
    }

    func entries(for cameraID: String? = nil) -> [FailedControlRequest] {
        lock.withLock {
            guard let cameraID else { return storage }
            return storage.filter { $0.cameraID == cameraID }
        }
    }

    @discardableResult
    func clear(for cameraID: String? = nil) -> [FailedControlRequest] {
        lock.withLock {
            if let cameraID {
                storage.removeAll { $0.cameraID == cameraID }
            } else {
                storage.removeAll()
            }
            return storage
        }
    }
}

// MARK: - UVC Hardware Snapshot & Compatibility Summary

/// Sanitized hardware metadata extracted from a `CameraControlling` device (never stores raw serial numbers).
struct UVCHardwareMetadata: Sendable, Equatable {
    let vendorID: UInt16
    let productID: UInt16
    let manufacturerName: String?
    let productName: String
    let vcInterfaceNumber: UInt8
    let processingUnitID: UInt8
    let cameraTerminalID: UInt8
    let supportedPUControls: UInt32
    let supportedCTControls: UInt32
    let bcdUVC: UInt16
    let bcdDevice: UInt16
    let usbSpeed: USBSpeed?
    let hasSerialNumber: Bool
    let hasDescriptor: Bool

    init(
        vendorID: UInt16,
        productID: UInt16,
        manufacturerName: String?,
        productName: String,
        vcInterfaceNumber: UInt8,
        processingUnitID: UInt8,
        cameraTerminalID: UInt8,
        supportedPUControls: UInt32,
        supportedCTControls: UInt32,
        bcdUVC: UInt16,
        bcdDevice: UInt16,
        usbSpeed: USBSpeed?,
        hasSerialNumber: Bool,
        hasDescriptor: Bool
    ) {
        self.vendorID = vendorID
        self.productID = productID
        self.manufacturerName = manufacturerName
        self.productName = productName
        self.vcInterfaceNumber = vcInterfaceNumber
        self.processingUnitID = processingUnitID
        self.cameraTerminalID = cameraTerminalID
        self.supportedPUControls = supportedPUControls
        self.supportedCTControls = supportedCTControls
        self.bcdUVC = bcdUVC
        self.bcdDevice = bcdDevice
        self.usbSpeed = usbSpeed
        self.hasSerialNumber = hasSerialNumber
        self.hasDescriptor = hasDescriptor
    }

    init(from device: any CameraControlling) {
        self.vendorID = device.vendorID
        self.productID = device.productID
        self.manufacturerName = device.manufacturerName
        self.productName = device.productName
        self.vcInterfaceNumber = device.vcInterfaceNumber
        self.processingUnitID = device.processingUnitID
        self.cameraTerminalID = device.cameraTerminalID
        self.supportedPUControls = device.supportedPUControls
        self.supportedCTControls = device.supportedCTControls
        self.bcdUVC = device.bcdUVC
        self.bcdDevice = device.bcdDevice
        self.usbSpeed = device.usbSpeed
        self.hasSerialNumber = device.hasSerialNumber
        self.hasDescriptor = device.hasDescriptor
    }

    var uvcVersionString: String? {
        UVCBCDFormatter.format(bcdUVC, trimTrailingMinorZero: true)
    }

    var firmwareVersionString: String? {
        UVCBCDFormatter.format(bcdDevice, trimTrailingMinorZero: false)
    }

    var puBitmaskHex: String {
        String(format: "0x%08X", supportedPUControls)
    }

    var ctBitmaskHex: String {
        String(format: "0x%08X", supportedCTControls)
    }
}

/// High-level compatibility verdict derived from a diagnostics snapshot.
enum CompatibilityRating: String, Sendable, Equatable {
    case full = "Full UVC Support"
    case partial = "Partial UVC Support"
    case previewOnly = "Preview Only (No UVC Controls)"
    case permissionRequired = "Camera Permission Required"
    case unavailable = "No Camera Selected"

    var markdownLabel: String {
        switch self {
        case .full:               "Full"
        case .partial:            "Partial"
        case .previewOnly:        "Preview Only"
        case .permissionRequired: "Permission Required"
        case .unavailable:        "Unavailable"
        }
    }
}

/// Host application and macOS environment details included in diagnostic reports.
struct SystemEnvironmentInfo: Sendable, Equatable {
    let appVersion: String
    let appBuild: String
    let macOSVersion: String
    let architecture: String

    static func current() -> SystemEnvironmentInfo {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String) ?? "Unknown"
        let build = (info?["CFBundleVersion"] as? String) ?? "Unknown"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif
        return SystemEnvironmentInfo(
            appVersion: version,
            appBuild: build,
            macOSVersion: osVersion,
            architecture: arch
        )
    }
}

/// Complete point-in-time diagnostic snapshot for a single camera (or no-camera state).
struct CameraDiagnosticsSnapshot: Sendable, Equatable {
    let generatedAt: Date
    let permissionStatus: CameraPermissionStatus
    let cameraName: String?
    let manufacturer: String?
    let modelID: String?
    let vendorID: UInt16
    let productID: UInt16
    let deviceTypeName: String?
    let transportTypeName: String?
    let usbConnectionStatus: USBConnectionStatus
    let uvcMetadata: UVCHardwareMetadata?
    let probeReport: UVCControlProber.DeviceProbeReport?
    let avDiagnostics: CameraAVDiagnostics?
    let discoverySummary: UVCDiscoverySummary?
    let runtimeFailedRequests: [FailedControlRequest]
    /// Sensitive strings (such as serial numbers or raw AVFoundation unique IDs) kept ONLY
    /// so `DiagnosticReportSanitizer` can scrub them from any free-text field before export.
    let sensitiveIdentifiers: [String]

    var vendorIDHex: String? {
        vendorID != 0 ? String(format: "0x%04X", vendorID) : nil
    }

    var productIDHex: String? {
        productID != 0 ? String(format: "0x%04X", productID) : nil
    }

    var totalControlCount: Int { UVCControl.allCases.count }

    var usableControls: [UVCControlProber.ControlProbeResult] {
        (probeReport?.controls ?? []).filter(\.isUsable)
    }

    var supportedAutoControls: [UVCControlProber.AutoControlProbeResult] {
        (probeReport?.autoControls ?? []).filter(\.isSupported)
    }

    var allFailedRequests: [FailedControlRequest] {
        let probeFailures = probeReport?.probeFailures ?? []
        return (runtimeFailedRequests + probeFailures).sorted { $0.timestamp > $1.timestamp }
    }

    var videoFormats: [CameraVideoFormat] {
        avDiagnostics?.videoFormats ?? []
    }

    var compatibilityRating: CompatibilityRating {
        if !permissionStatus.isAuthorized && cameraName == nil {
            return .permissionRequired
        }
        guard cameraName != nil else {
            return .unavailable
        }
        guard usbConnectionStatus.isHealthyUVC, let report = probeReport else {
            return .previewOnly
        }
        let usableCount = report.controls.filter(\.isUsable).count
        let autoCount = report.autoControls.filter(\.isSupported).count
        if usableCount == 0 && autoCount == 0 {
            return .previewOnly
        }
        let advertisedControls = report.controls.filter { $0.descriptorStatus == .advertised }
        let failedAdvertised = advertisedControls.contains { !$0.isUsable }
        if !failedAdvertised && report.probeFailures.isEmpty && usableCount > 0 {
            return .full
        }
        return .partial
    }
}
