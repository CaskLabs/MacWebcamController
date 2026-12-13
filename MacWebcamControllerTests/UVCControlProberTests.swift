import XCTest
@testable import MacWebcamController

final class UVCControlProberTests: XCTestCase {
    func testProbesAdvertisedControlsAndAutoModesWithRangesAndLiveValues() throws {
        let device = ProberMockDevice(
            puBitmask: (1 << 0) | (1 << 6) | (1 << 12), // brightness, wb temp, wb auto
            ctBitmask: (1 << 1) | (1 << 3) | (1 << 17), // ae mode, exposure abs, focus auto
            values: [
                .brightness: (cur: 12, min: -64, max: 64, def: 0, res: 1),
                .whiteBalanceTemperature: (cur: 4600, min: 2800, max: 6500, def: 4600, res: 10),
                .exposureAbsolute: (cur: 156, min: 3, max: 2047, def: 156, res: 1)
            ],
            infoCapabilities: [
                .brightness: [.supportsGet, .supportsSet],
                .whiteBalanceTemperature: [.supportsGet, .supportsSet, .autoUpdateControl],
                .exposureAbsolute: [.supportsGet, .supportsSet]
            ],
            autoExposureMode: 8,
            autoExposureSupportedModes: 0x09, // Manual (1) + Aperture Priority (8)
            wbAuto: true,
            focusAuto: false
        )

        let report = UVCControlProber.probeDevice(device, cameraID: "cam-1", includeUnadvertised: false)

        XCTAssertTrue(report.probeFailures.isEmpty)
        XCTAssertFalse(report.includedUnadvertisedControls)

        let brightness = try XCTUnwrap(report.controls.first { $0.control == .brightness })
        XCTAssertEqual(brightness.descriptorStatus, .advertised)
        XCTAssertEqual(brightness.wasProbed, true)
        XCTAssertEqual(brightness.currentValue, 12)
        XCTAssertEqual(brightness.minimum, -64)
        XCTAssertEqual(brightness.maximum, 64)
        XCTAssertEqual(brightness.defaultValue, 0)
        XCTAssertEqual(brightness.resolution, 1)
        XCTAssertEqual(brightness.isUsable, true)
        XCTAssertEqual(brightness.isWritable, true)
        XCTAssertEqual(brightness.statusLabel, "Supported")

        let contrast = try XCTUnwrap(report.controls.first { $0.control == .contrast })
        XCTAssertEqual(contrast.descriptorStatus, .notAdvertised)
        XCTAssertEqual(contrast.wasProbed, false)
        XCTAssertEqual(contrast.isUsable, false)

        let exposure = try XCTUnwrap(report.controls.first { $0.control == .exposureAbsolute })
        XCTAssertEqual(exposure.isAutoSupported, true)
        XCTAssertEqual(exposure.isAutoEnabled, true)

        let ae = try XCTUnwrap(report.autoControls.first { $0.control == .autoExposure })
        XCTAssertEqual(ae.isSupported, true)
        XCTAssertEqual(ae.isEnabled, true)
        XCTAssertEqual(ae.currentValueDescription, "Aperture Priority (8)")
        XCTAssertEqual(ae.supportedModeNames, ["Manual (1)", "Aperture Priority (8)"])

        let wbAuto = try XCTUnwrap(report.autoControls.first { $0.control == .autoWhiteBalance })
        XCTAssertEqual(wbAuto.isSupported, true)
        XCTAssertEqual(wbAuto.isEnabled, true)

        let focusAuto = try XCTUnwrap(report.autoControls.first { $0.control == .autoFocus })
        XCTAssertEqual(focusAuto.isSupported, true)
        XCTAssertEqual(focusAuto.isEnabled, false)
    }

    func testRecordsFailuresWhenAdvertisedControlStallsOrReportsInvalidRange() throws {
        let device = ProberMockDevice(
            puBitmask: (1 << 0) | (1 << 1), // brightness + contrast
            ctBitmask: 0,
            values: [
                .brightness: (cur: 10, min: 50, max: 50, def: 10, res: 1) // invalid degenerate range
            ],
            failingRequests: [
                .contrast: [.getInfo, .getCurrent, .getMinimum, .getMaximum, .getDefault, .getResolution]
            ],
            infoCapabilities: [
                .brightness: [.supportsGet, .supportsSet]
            ]
        )

        let report = UVCControlProber.probeDevice(device, cameraID: "cam-2", includeUnadvertised: false)

        let brightness = try XCTUnwrap(report.controls.first { $0.control == .brightness })
        XCTAssertFalse(brightness.isUsable)
        XCTAssertTrue(brightness.requestErrors.contains { $0.requestCode == "RANGE" })

        let contrast = try XCTUnwrap(report.controls.first { $0.control == .contrast })
        XCTAssertEqual(contrast.statusLabel, "Advertised (Failed)")
        XCTAssertFalse(contrast.isUsable)
        XCTAssertTrue(report.probeFailures.contains { $0.controlKey == UVCControl.contrast.rawValue && $0.requestCode == "GET_CUR" })
        XCTAssertTrue(report.probeFailures.contains { $0.controlKey == UVCControl.brightness.rawValue && $0.requestCode == "RANGE" })
    }

    func testDeepProbeDiscoversUnadvertisedControlWithoutSpammingAbsentControls() throws {
        let device = ProberMockDevice(
            puBitmask: (1 << 0), // only brightness advertised
            ctBitmask: 0,
            values: [
                .brightness: (cur: 0, min: -10, max: 10, def: 0, res: 1),
                .sharpness: (cur: 3, min: 0, max: 7, def: 2, res: 1) // hidden from bmControls!
            ],
            infoCapabilities: [
                .brightness: [.supportsGet, .supportsSet],
                .sharpness: [.supportsGet, .supportsSet]
            ]
        )

        let shallow = UVCControlProber.probeDevice(device, includeUnadvertised: false)
        let shallowSharpness = try XCTUnwrap(shallow.controls.first { $0.control == .sharpness })
        XCTAssertFalse(shallowSharpness.wasProbed)
        XCTAssertFalse(shallowSharpness.isUsable)

        let deep = UVCControlProber.probeDevice(device, includeUnadvertised: true)
        let deepSharpness = try XCTUnwrap(deep.controls.first { $0.control == .sharpness })
        XCTAssertTrue(deepSharpness.wasProbed)
        XCTAssertTrue(deepSharpness.isUsable)
        XCTAssertTrue(deepSharpness.isUnadvertisedDiscovery)
        XCTAssertEqual(deepSharpness.statusLabel, "Unadvertised (Active)")
        XCTAssertEqual(deepSharpness.currentValue, 3)

        // Truly unsupported unadvertised controls should not pollute probeFailures.
        XCTAssertTrue(deep.probeFailures.isEmpty)
    }

    func testCompactProbeAllPopulatesAutoModeStateAndAppliesToControlState() throws {
        let device = ProberMockDevice(
            puBitmask: (1 << 6) | (1 << 12), // whiteBalanceTemperature + wb auto
            ctBitmask: 0,
            values: [
                .whiteBalanceTemperature: (cur: 5000, min: 2800, max: 6500, def: 4600, res: 10)
            ],
            infoCapabilities: [
                .whiteBalanceTemperature: [.supportsGet, .supportsSet]
            ],
            wbAuto: true
        )

        let results = UVCControlProber.probeAll(device: device)
        let wb = try XCTUnwrap(results[.whiteBalanceTemperature])
        XCTAssertTrue(wb.isReadable)
        XCTAssertTrue(wb.isWritable)
        XCTAssertTrue(wb.isAutoSupported)
        XCTAssertTrue(wb.isAutoEnabled)

        var state = ControlState()
        state.applyProbeResult(wb)
        XCTAssertTrue(state.isSupported)
        XCTAssertTrue(state.isAutoSupported)
        XCTAssertTrue(state.isAutoEnabled)

        let missing = try XCTUnwrap(results[.gamma])
        var missingState = ControlState()
        missingState.applyProbeResult(missing)
        XCTAssertFalse(missingState.isSupported)
        XCTAssertNotNil(missingState.error)
    }
}

private final class ProberMockDevice: CameraControlling, @unchecked Sendable {
    typealias ControlValues = (cur: Int, min: Int, max: Int, def: Int, res: Int)

    let identity = "prober-mock"
    let persistentIdentity: String? = nil
    let vendorID: UInt16 = 0x046D
    let productID: UInt16 = 0x085E
    let manufacturerName: String? = "Logitech"
    let productName = "Mock Webcam"
    let vcInterfaceNumber: UInt8 = 0
    let bcdUVC: UInt16 = 0x0150
    let bcdDevice: UInt16 = 0x0317
    let usbSpeed: USBSpeed? = .superSpeed
    let processingUnitID: UInt8
    let cameraTerminalID: UInt8
    let supportedPUControls: UInt32
    let supportedCTControls: UInt32

    private let values: [UVCControl: ControlValues]
    private let failingRequests: [UVCControl: Set<UVCRequest>]
    private let infoCapabilities: [UVCControl: UVCInfoCapabilities]
    private let autoExposureMode: Int?
    private let autoExposureSupportedModes: UInt8
    private let wbAuto: Bool?
    private let focusAuto: Bool?

    init(
        processingUnitID: UInt8 = 2,
        cameraTerminalID: UInt8 = 1,
        puBitmask: UInt32,
        ctBitmask: UInt32,
        values: [UVCControl: ControlValues] = [:],
        failingRequests: [UVCControl: Set<UVCRequest>] = [:],
        infoCapabilities: [UVCControl: UVCInfoCapabilities] = [:],
        autoExposureMode: Int? = nil,
        autoExposureSupportedModes: UInt8 = 0,
        wbAuto: Bool? = nil,
        focusAuto: Bool? = nil
    ) {
        self.processingUnitID = processingUnitID
        self.cameraTerminalID = cameraTerminalID
        self.supportedPUControls = puBitmask
        self.supportedCTControls = ctBitmask
        self.values = values
        self.failingRequests = failingRequests
        self.infoCapabilities = infoCapabilities
        self.autoExposureMode = autoExposureMode
        self.autoExposureSupportedModes = autoExposureSupportedModes
        self.wbAuto = wbAuto
        self.focusAuto = focusAuto
    }

    var isAutoExposureSupported: Bool { supportedCTControls & (1 << 1) != 0 }
    var isWhiteBalanceAutoSupported: Bool { supportedPUControls & (1 << 12) != 0 }
    var isFocusAutoSupported: Bool { supportedCTControls & (1 << 17) != 0 }

    func isSupported(_ control: UVCControl) -> Bool {
        if supportedPUControls == 0 && supportedCTControls == 0 { return true }
        return isAdvertisedInDescriptor(control)
    }

    func getInfo(for control: UVCControl) throws -> UVCInfoCapabilities {
        if failingRequests[control]?.contains(.getInfo) == true {
            throw UVCDeviceError.stall
        }
        guard let caps = infoCapabilities[control] else {
            throw UVCDeviceError.stall
        }
        return caps
    }

    func getInfo(for autoControl: UVCAutoControl) throws -> UVCInfoCapabilities {
        switch autoControl {
        case .autoExposure where autoExposureMode != nil:
            return [.supportsGet, .supportsSet]
        case .autoWhiteBalance where wbAuto != nil:
            return [.supportsGet, .supportsSet]
        case .autoFocus where focusAuto != nil:
            return [.supportsGet, .supportsSet]
        default:
            throw UVCDeviceError.stall
        }
    }

    func getValue(for control: UVCControl, request: UVCRequest) throws -> Int {
        if failingRequests[control]?.contains(request) == true {
            throw UVCDeviceError.requestFailed(request, control, UVCDeviceError.stall)
        }
        guard let entry = values[control] else {
            throw UVCDeviceError.requestFailed(request, control, UVCDeviceError.stall)
        }
        switch request {
        case .getCurrent:    return entry.cur
        case .getMinimum:    return entry.min
        case .getMaximum:    return entry.max
        case .getDefault:    return entry.def
        case .getResolution: return entry.res
        default:             throw UVCDeviceError.stall
        }
    }

    func getRange(for control: UVCControl) throws -> UVCControlRange {
        try UVCControlRange.read(for: control) { try getValue(for: control, request: $0) }
    }

    func setValue(_ value: Int, for control: UVCControl) throws {}

    func getAutoExposureMode() throws -> Int {
        guard let autoExposureMode else { throw UVCDeviceError.stall }
        return autoExposureMode
    }

    func getAutoExposureSupportedModes() -> UInt8 {
        autoExposureSupportedModes
    }

    func getWhiteBalanceAuto() throws -> Bool {
        guard let wbAuto else { throw UVCDeviceError.stall }
        return wbAuto
    }

    func getFocusAuto() throws -> Bool {
        guard let focusAuto else { throw UVCDeviceError.stall }
        return focusAuto
    }

    func setAutoExposure(enabled: Bool) throws {}
    func setWhiteBalanceAuto(_ enabled: Bool) throws {}
    func setFocusAuto(_ enabled: Bool) throws {}
}
