import XCTest
import Observation
@testable import MacWebcamController

final class CameraDiagnosticsTests: XCTestCase, @unchecked Sendable {

    // MARK: - Sanitizer

    func testSanitizerRemovesSerialNumbersUUIDsAndUserHomePaths() {
        let input = """
        Camera SN-88421A99 failed at /Users/jane.doe/Library/Logs/uvc.log \
        for device 12345678-1234-1234-1234-123456789ABC (SerialNumber=XYZ998877)
        """
        let sanitized = DiagnosticReportSanitizer.sanitize(
            input,
            sensitiveTokens: ["SN-88421A99"]
        )

        XCTAssertFalse(sanitized.contains("SN-88421A99"))
        XCTAssertFalse(sanitized.contains("jane.doe"))
        XCTAssertFalse(sanitized.contains("12345678-1234-1234-1234-123456789ABC"))
        XCTAssertFalse(sanitized.contains("XYZ998877"))
        XCTAssertTrue(sanitized.contains("/Users/[REDACTED]/Library/Logs/uvc.log"))
        XCTAssertTrue(sanitized.contains("[REDACTED]"))
    }

    func testCollectSensitiveIdentifiersKeepsShortAndAlphabeticIDs() {
        let shortTokens = DiagnosticReportSanitizer.collectSensitiveIdentifiers(
            cameraID: "camera",
            deviceTokens: ["ABC123456", " A ", "XY", "  "]
        )
        XCTAssertEqual(shortTokens, ["ABC123456", "A", "XY", "camera"])

        let opaqueTokens = DiagnosticReportSanitizer.collectSensitiveIdentifiers(
            cameraID: "0x14200000046d085e",
            deviceTokens: ["ABC123456"]
        )
        XCTAssertEqual(opaqueTokens, ["ABC123456", "0x14200000046d085e"])
    }

    func testRedactionHandlesOneCharacterAndLiteralTokensWithoutRewritingPlaceholders() {
        let cleaned = DiagnosticReportSanitizer.sanitize(
            "Z / q. / ExampleAZ / [REDACTED] / SN: X",
            sensitiveTokens: ["Z", "Q.", "ExampleAZ", "A"]
        )
        XCTAssertEqual(cleaned, "[REDACTED] / [REDACTED] / [REDACTED] / [REDACTED] / SN: [REDACTED]")
    }

    func testRedactionUnionsOverlappingSerialMatchesAndKeepsUnicodeIntact() {
        let cleaned = DiagnosticReportSanitizer.sanitize(
            "📷 SerialNumber=AB+CD EF (AB+CD EF)", sensitiveTokens: ["ab+cd ef", "CD"]
        )
        XCTAssertEqual(cleaned, "📷 SerialNumber=[REDACTED] ([REDACTED])")
    }

    // MARK: - Video Formats

    func testFourCharCodeAndVideoFormatNormalization() {
        XCTAssertEqual(CameraVideoFormat.fourCharCodeString(0x34323076), "420v")
        XCTAssertEqual(CameraVideoFormat.fourCharCodeString(0x79757673), "yuvs")
        XCTAssertEqual(CameraVideoFormat.fourCharCodeString(0x00000001), "0x00000001")
        XCTAssertEqual(CameraVideoFormat.friendlyPixelFormatName(for: "420v"), "NV12 Video Range (420v)")
        XCTAssertEqual(CameraVideoFormat.friendlyPixelFormatName(for: "dmb1"), "MJPEG (dmb1)")

        let raw = [
            CameraVideoFormat(width: 1280, height: 720, pixelFormatCode: "420v",
                              pixelFormatName: "NV12 Video Range (420v)",
                              minFrameRate: 30, maxFrameRate: 30, isActive: false),
            CameraVideoFormat(width: 1920, height: 1080, pixelFormatCode: "420v",
                              pixelFormatName: "NV12 Video Range (420v)",
                              minFrameRate: 5, maxFrameRate: 30, isActive: false),
            CameraVideoFormat(width: 1920, height: 1080, pixelFormatCode: "420v",
                              pixelFormatName: "NV12 Video Range (420v)",
                              minFrameRate: 60, maxFrameRate: 60, isActive: true)
        ]

        let normalized = CameraVideoFormat.normalized(raw)
        XCTAssertEqual(normalized.count, 2)
        XCTAssertEqual(normalized[0].width, 1920)
        XCTAssertEqual(normalized[0].height, 1080)
        XCTAssertEqual(normalized[0].minFrameRate, 5)
        XCTAssertEqual(normalized[0].maxFrameRate, 60)
        XCTAssertEqual(normalized[0].frameRateRangeString, "5–60 fps")
        XCTAssertTrue(normalized[0].isActive)
        XCTAssertEqual(normalized[1].frameRateRangeString, "30 fps")
    }

    // MARK: - Failure Log

    func testControlFailureLogEnforcesCapacityAndPerCameraFiltering() {
        let log = ControlFailureLog(maxEntries: 2)
        log.record(FailedControlRequest(cameraID: "cam-a", controlName: "Brightness",
                                        requestCode: "SET_CUR", source: .runtimeWrite, errorDescription: "err1"))
        log.record(FailedControlRequest(cameraID: "cam-b", controlName: "Contrast",
                                        requestCode: "SET_CUR", source: .runtimeWrite, errorDescription: "err2"))
        log.record(FailedControlRequest(cameraID: "cam-a", controlName: "Gain",
                                        requestCode: "SET_CUR", source: .runtimeWrite, errorDescription: "err3"))

        XCTAssertEqual(log.entries().count, 2)
        XCTAssertEqual(log.entries().first?.controlName, "Gain")
        XCTAssertEqual(log.entries(for: "cam-a").map(\.controlName), ["Gain"])
        XCTAssertEqual(log.entries(for: "cam-b").map(\.controlName), ["Contrast"])

        log.clear(for: "cam-a")
        XCTAssertTrue(log.entries(for: "cam-a").isEmpty)
        XCTAssertEqual(log.entries(for: "cam-b").count, 1)
    }

    // MARK: - Sanitized Markdown Report Generation

    func testMarkdownReportIncludesAllDiagnosticSectionsAndExcludesSecretsAndImages() {
        let secretSerial = "SER-99281726-SECRET"
        let rawDeviceID = "0x14200000046D085E"
        let fixedDate = Date(timeIntervalSince1970: 1_765_653_362)

        let probeControl = UVCControlProber.ControlProbeResult(
            control: .brightness,
            unitPresent: true,
            descriptorStatus: .advertised,
            wasProbed: true,
            infoCapabilities: [.supportsGet, .supportsSet],
            infoError: nil,
            currentValue: 128,
            currentError: nil,
            minimum: 0,
            minimumError: nil,
            maximum: 255,
            maximumError: nil,
            defaultValue: 128,
            defaultError: nil,
            resolution: 1,
            resolutionError: nil,
            isAutoSupported: false,
            isAutoEnabled: false
        )

        let autoControl = UVCControlProber.AutoControlProbeResult(
            control: .autoExposure,
            unitPresent: true,
            advertisedInDescriptor: true,
            wasProbed: true,
            infoCapabilities: [.supportsGet, .supportsSet],
            infoError: nil,
            isSupported: true,
            isEnabled: true,
            rawCurrentValue: 8,
            currentValueDescription: "Aperture Priority (8)",
            supportedModesBitmask: 0x09,
            supportedModeNames: ["Manual (1)", "Aperture Priority (8)"],
            currentError: nil
        )

        let snapshot = CameraDiagnosticsSnapshot(
            generatedAt: fixedDate,
            permissionStatus: .authorized,
            cameraName: "Logitech Brio 4K (\(secretSerial))",
            manufacturer: "Logitech",
            modelID: "UVC Camera VendorID_1133 ProductID_2142 SerialNumber=\(secretSerial)",
            vendorID: 0x046D,
            productID: 0x085E,
            deviceTypeName: "External",
            transportTypeName: "USB",
            usbConnectionStatus: .connectedUVC,
            uvcMetadata: UVCHardwareMetadata(
                vendorID: 0x046D,
                productID: 0x085E,
                manufacturerName: "Logitech",
                productName: "Logitech Brio 4K",
                vcInterfaceNumber: 0,
                processingUnitID: 2,
                cameraTerminalID: 1,
                supportedPUControls: 0x0001_177F,
                supportedCTControls: 0x0002_002A,
                bcdUVC: 0x0150,
                bcdDevice: 0x0317,
                usbSpeed: .superSpeed,
                hasSerialNumber: true,
                hasDescriptor: true
            ),
            probeReport: UVCControlProber.DeviceProbeReport(
                probedAt: fixedDate,
                includedUnadvertisedControls: false,
                controls: [probeControl],
                autoControls: [autoControl],
                probeFailures: []
            ),
            avDiagnostics: CameraAVDiagnostics(
                isConnected: true,
                isSuspended: false,
                isInUseByAnotherApplication: false,
                videoFormats: [
                    CameraVideoFormat(width: 3840, height: 2160, pixelFormatCode: "420v",
                                      pixelFormatName: "NV12 Video Range (420v)",
                                      minFrameRate: 5, maxFrameRate: 30, isActive: true)
                ]
            ),
            discoverySummary: UVCDiscoverySummary(vcInterfaceCount: 1, openedDeviceCount: 1, issues: []),
            runtimeFailedRequests: [
                FailedControlRequest(
                    timestamp: fixedDate,
                    cameraID: rawDeviceID,
                    controlName: "Focus",
                    controlKey: "focusAbsolute",
                    requestCode: "SET_CUR",
                    source: .runtimeWrite,
                    attemptedValue: 40,
                    errorDescription: "STALL on \(rawDeviceID) at /Users/alice/cam.log"
                )
            ],
            sensitiveIdentifiers: DiagnosticReportSanitizer.collectSensitiveIdentifiers(
                cameraID: rawDeviceID,
                deviceTokens: [secretSerial]
            )
        )

        let env = SystemEnvironmentInfo(
            appVersion: "0.4.0",
            appBuild: "4",
            macOSVersion: "Version 26.0",
            architecture: "arm64"
        )

        let report = DiagnosticReportGenerator.markdownReport(for: snapshot, environment: env)
        let filename = DiagnosticReportGenerator.suggestedFilename(for: snapshot)
        let row = DiagnosticReportGenerator.compatibilityMarkdownRow(for: snapshot, environment: env)

        // All requested diagnostic domains are present.
        XCTAssertTrue(report.contains("Logitech"))
        XCTAssertTrue(report.contains("`0x046D` (1133)"))
        XCTAssertTrue(report.contains("`0x085E` (2142)"))
        XCTAssertTrue(report.contains("UVC 1.5"))
        XCTAssertTrue(report.contains("USB 3.0 SuperSpeed (5 Gbps)"))
        XCTAssertTrue(report.contains("Connected (UVC Ready)"))
        XCTAssertTrue(report.contains("Authorized"))
        XCTAssertTrue(report.contains("| Brightness |"))
        XCTAssertTrue(report.contains("| 128 | 0 | 255 | 128 | 1 |"))
        XCTAssertTrue(report.contains("Aperture Priority (8)"))
        XCTAssertTrue(report.contains("3840x2160"))
        XCTAssertTrue(report.contains("NV12 Video Range (420v)"))
        XCTAssertTrue(report.contains("| Focus | `SET_CUR` | 40 |"))
        XCTAssertTrue(report.contains("Yes (omitted)"))

        // Strict privacy guarantees: no serial numbers, no raw uniqueID, no username, no image embeds.
        XCTAssertFalse(report.contains(secretSerial))
        XCTAssertFalse(report.contains(rawDeviceID))
        XCTAssertFalse(report.contains("alice"))
        XCTAssertFalse(report.contains("!["))
        XCTAssertFalse(report.contains("data:image"))
        XCTAssertFalse(filename.contains(secretSerial))
        XCTAssertFalse(row.contains(secretSerial))
        XCTAssertTrue(row.contains("`0x046D:0x085E`"))
        XCTAssertTrue(row.contains("UVC 1.5"))
    }

    @MainActor
    func testAllExportsRedactAlphabeticIDAndShortSerial() async throws {
        let device = DiagnosticsMockDevice(serial: "ZQ", brightnessCurrent: 42)
        let camera = CameraInfo(
            id: "ExampleAVIdentifier", name: "Webcam zq (ExampleAVIdentifier)",
            modelID: "EXAMPLEAVIDENTIFIER S/N=ZQ", locationID: 1, vendorID: 1, productID: 1, uvcDevice: device
        )
        let vm = CameraDiagnosticsViewModel(cameraViewModel: CameraViewModel())
        vm.runDiagnostics(camera: camera, permissionStatus: .authorized, discoverySummary: nil, avDiagnostics: nil)
        await waitForProbe(vm)

        let snapshot = try XCTUnwrap(vm.snapshot)
        let outputs = [
            try XCTUnwrap(vm.sanitizedMarkdownReport()),
            try XCTUnwrap(vm.compatibilityRow()),
            DiagnosticReportGenerator.suggestedFilename(for: snapshot)
        ]
        for output in outputs {
            XCTAssertTrue(output.lowercased().contains("webcam"))
            XCTAssertFalse(output.lowercased().contains("exampleavidentifier"))
            XCTAssertFalse(output.lowercased().contains("zq"))
        }
        XCTAssertTrue(outputs[0].contains("| 42 |"))
    }

    @MainActor
    func testSwitchRemovesOldExportsAndStopsInFlightRangeRead() async throws {
        let queue = DispatchQueue(label: "CameraDiagnosticsTests.switch")
        let vm = CameraDiagnosticsViewModel(cameraViewModel: CameraViewModel(ioQueue: queue))
        let started = expectation(description: "GET_MIN in progress")
        let resume = DispatchSemaphore(value: 0)
        let device = DiagnosticsMockDevice(serial: "Test", brightnessCurrent: 50) { request in
            switch request {
            case .getCurrent: break
            case .getMinimum:
                started.fulfill()
                XCTAssertEqual(resume.wait(timeout: .now() + 5), .success)
            default: XCTFail("Unexpected transfer after cancellation: \(request)")
            }
        }
        let first = CameraInfo(id: "first", name: "Alpha", modelID: "", locationID: 1,
                               vendorID: 1, productID: 1, uvcDevice: nil)
        let second = CameraInfo(id: "second", name: "Beta", modelID: "", locationID: 2,
                                vendorID: 2, productID: 2, uvcDevice: device)
        vm.runDiagnostics(camera: first, permissionStatus: .authorized, discoverySummary: nil, avDiagnostics: nil)
        XCTAssertTrue(try XCTUnwrap(vm.compatibilityRow()).contains("Alpha"))
        vm.runDiagnostics(camera: second, permissionStatus: .authorized, discoverySummary: nil, avDiagnostics: nil)
        await fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(vm.inspectedCameraID, second.id)
        XCTAssertTrue(vm.isProbing)
        XCTAssertNil(vm.snapshot)
        XCTAssertNil(vm.sanitizedMarkdownReport())
        XCTAssertNil(vm.compatibilityRow())

        vm.runDiagnostics(camera: first, permissionStatus: .authorized, discoverySummary: nil, avDiagnostics: nil)
        resume.signal()
        await drain(queue)
        XCTAssertFalse(vm.isProbing)
        XCTAssertEqual(vm.snapshot?.cameraName, first.name)
    }

    @MainActor
    private func waitForProbe(_ vm: CameraDiagnosticsViewModel) async {
        guard vm.isProbing else { return }
        let done = expectation(description: "Diagnostics probe completed")
        withObservationTracking {
            _ = vm.isProbing
        } onChange: {
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 3)
    }

    // MARK: - ViewModel Async Probing & Cancellation

    @MainActor
    func testDiagnosticsViewModelProbesAsynchronouslyAndCancelsStaleSwitch() async {
        let queue = DispatchQueue(label: "CameraDiagnosticsTests.\(UUID())")
        let vm = CameraDiagnosticsViewModel(cameraViewModel: CameraViewModel(ioQueue: queue))

        let slowDevice = DiagnosticsMockDevice(serial: "SN-SLOW-12345", brightnessCurrent: 55)
        let slowCamera = CameraInfo(
            id: "0x11112222",
            name: "Slow Camera",
            modelID: "UVC Camera VendorID_1133 ProductID_2142",
            manufacturer: "Logitech",
            deviceTypeName: "External",
            transportTypeName: "USB",
            locationID: 0x11112222,
            vendorID: 0x046D,
            productID: 0x085E,
            uvcDevice: slowDevice
        )
        let previewOnlyCamera = CameraInfo(
            id: "built-in-cam",
            name: "FaceTime HD Camera",
            modelID: "Apple Camera",
            manufacturer: "Apple Inc.",
            deviceTypeName: "Built-In",
            transportTypeName: "Built-In",
            locationID: 0,
            vendorID: 0,
            productID: 0,
            usbConnectionStatus: .connectedNonUSB(deviceType: "Built-In"),
            uvcDevice: nil
        )

        queue.suspend()
        vm.runDiagnostics(
            camera: slowCamera,
            permissionStatus: .authorized,
            discoverySummary: nil,
            avDiagnostics: nil
        )
        XCTAssertTrue(vm.isProbing)

        // Switching to a preview-only camera immediately cancels the pending probe.
        vm.runDiagnostics(
            camera: previewOnlyCamera,
            permissionStatus: .authorized,
            discoverySummary: nil,
            avDiagnostics: nil
        )
        XCTAssertFalse(vm.isProbing)
        XCTAssertEqual(vm.snapshot?.cameraName, "FaceTime HD Camera")
        XCTAssertEqual(vm.snapshot?.compatibilityRating, .previewOnly)

        queue.resume()
        await drain(queue)

        // Stale probe must not overwrite the current snapshot.
        XCTAssertEqual(vm.snapshot?.cameraName, "FaceTime HD Camera")
        XCTAssertNil(vm.snapshot?.probeReport)

        // Now run a normal probe to completion.
        vm.runDiagnostics(
            camera: slowCamera,
            permissionStatus: .authorized,
            discoverySummary: UVCDiscoverySummary(vcInterfaceCount: 1, openedDeviceCount: 1, issues: []),
            avDiagnostics: nil
        )
        await waitForProbe(vm)
        XCTAssertFalse(vm.isProbing)
        XCTAssertEqual(vm.snapshot?.cameraName, "Slow Camera")
        XCTAssertEqual(vm.snapshot?.compatibilityRating, .full)
        let brightness = vm.snapshot?.probeReport?.controls.first { $0.control == .brightness }
        XCTAssertEqual(brightness?.currentValue, 55)
        let exported = vm.sanitizedMarkdownReport() ?? ""
        XCTAssertFalse(exported.contains("SN-SLOW-12345"))
    }

    private func drain(_ queue: DispatchQueue) async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }
}

private final class DiagnosticsMockDevice: CameraControlling, @unchecked Sendable {
    let identity = "diag-mock"
    let persistentIdentity: String? = "1133:2142:SN-SLOW-12345:0"
    let vendorID: UInt16 = 0x046D
    let productID: UInt16 = 0x085E
    let manufacturerName: String? = "Logitech"
    let productName = "Slow Camera"
    let vcInterfaceNumber: UInt8 = 0
    let bcdUVC: UInt16 = 0x0150
    let bcdDevice: UInt16 = 0x0100
    let usbSpeed: USBSpeed? = .high
    let hasSerialNumber = true
    let processingUnitID: UInt8 = 2
    let cameraTerminalID: UInt8 = 1
    let supportedPUControls: UInt32 = 1 << 0 // brightness
    let supportedCTControls: UInt32 = 0
    let isAutoExposureSupported = false
    let isWhiteBalanceAutoSupported = false
    let isFocusAutoSupported = false

    let sensitiveIdentifiersForRedaction: [String]
    private let brightnessCurrent: Int

    private let onRead: @Sendable (UVCRequest) -> Void

    init(serial: String, brightnessCurrent: Int, onRead: @escaping @Sendable (UVCRequest) -> Void = { _ in }) {
        self.onRead = onRead
        self.sensitiveIdentifiersForRedaction = [serial]
        self.brightnessCurrent = brightnessCurrent
    }

    func isSupported(_ control: UVCControl) -> Bool { control == .brightness }
    func getInfo(for control: UVCControl) throws -> UVCInfoCapabilities {
        guard control == .brightness else { throw UVCDeviceError.stall }
        return [.supportsGet, .supportsSet]
    }
    func getRange(for control: UVCControl) throws -> UVCControlRange {
        UVCControlRange(minimum: 0, maximum: 100, resolution: 1, defaultValue: 50)
    }
    func getValue(for control: UVCControl, request: UVCRequest) throws -> Int {
        guard control == .brightness else { throw UVCDeviceError.stall }
        onRead(request)
        switch request {
        case .getCurrent:    return brightnessCurrent
        case .getMinimum:    return 0
        case .getMaximum:    return 100
        case .getDefault:    return 50
        case .getResolution: return 1
        default:             throw UVCDeviceError.stall
        }
    }
    func setValue(_ value: Int, for control: UVCControl) throws {}
    func getAutoExposureMode() throws -> Int { throw UVCDeviceError.stall }
    func getWhiteBalanceAuto() throws -> Bool { throw UVCDeviceError.stall }
    func getFocusAuto() throws -> Bool { throw UVCDeviceError.stall }
    func setAutoExposure(enabled: Bool) throws {}
    func setWhiteBalanceAuto(_ enabled: Bool) throws {}
    func setFocusAuto(_ enabled: Bool) throws {}
}
