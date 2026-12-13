import XCTest
@testable import MacWebcamController

final class CameraMatchingTests: XCTestCase {
    func testExtractsLocationIDFromUniqueIDPrefix() {
        XCTAssertEqual(CameraManager.extractLocationID(from: "0x1234ABCD-camera"), 0x1234ABCD)
        XCTAssertEqual(CameraManager.extractLocationID(from: "1234ABCD-camera"), 0x1234ABCD)
        XCTAssertNil(CameraManager.extractLocationID(from: "camera-uuid"))
        XCTAssertNil(CameraManager.extractLocationID(from: "00000000-camera"))
    }

    func testExtractsDecimalVendorAndProductIDs() {
        let ids = CameraManager.extractVendorProduct(
            from: "UVC Camera VendorID_1133 ProductID_2141"
        )
        XCTAssertEqual(ids.0, 1133)
        XCTAssertEqual(ids.1, 2141)
    }

    func testExtractsHexVendorAndProductIDs() {
        let ids = CameraManager.extractVendorProduct(from: "USB VID_046D&PID_085D")
        XCTAssertEqual(ids.0, 0x046D)
        XCTAssertEqual(ids.1, 0x085D)
    }

    func testNameSimilarityIsCaseInsensitiveAndAllowsSuffixes() {
        XCTAssertTrue(CameraManager.nameSimilar("Dell Webcam WB7022", "dell webcam wb7022"))
        XCTAssertTrue(CameraManager.nameSimilar("Dell Webcam WB7022 - RGB", "Dell Webcam WB7022"))
        XCTAssertFalse(CameraManager.nameSimilar("FaceTime Camera", "Dell Webcam WB7022"))
    }
    func testIdenticalModelsAreAmbiguousWithoutLocation() {
        let cameras = [
            CameraMatchCandidate(name: "Webcam", locationID: 1, vendorID: 10, productID: 20),
            CameraMatchCandidate(name: "Webcam", locationID: 2, vendorID: 10, productID: 20)
        ]
        XCTAssertNil(CameraManager.uniqueCandidateIndex(locationID: nil, vendorID: 10,
                                                        productID: 20, name: "Webcam", candidates: cameras))
        XCTAssertEqual(CameraManager.uniqueCandidateIndex(locationID: 2, vendorID: 10,
                                                          productID: 20, name: "Webcam", candidates: cameras), 1)
    }

    func testAmbiguousFunctionsAtSameLocationAreNotAssignedArbitrarily() {
        let cameras = [
            CameraMatchCandidate(name: "Webcam", locationID: 1, vendorID: 10, productID: 20),
            CameraMatchCandidate(name: "Webcam", locationID: 1, vendorID: 10, productID: 20)
        ]
        XCTAssertNil(CameraManager.uniqueCandidateIndex(locationID: 1, vendorID: 10,
                                                        productID: 20, name: "Webcam", candidates: cameras))
    }

    func testUUIDPrefixIsNotInterpretedAsUSBLocation() {
        XCTAssertNil(CameraManager.extractLocationID(from: "12345678-1234-1234-1234-123456789abc"))
        XCTAssertFalse(CameraManager.nameSimilar("", "Webcam"))
    }

    func testOpenFailuresMatchOnlyTheCorrectUSBPort() {
        let first = UVCDiscoveryIssue(vcInterfaceNumber: 0, reason: "Port one failed", openFailureLocationID: 1)
        let second = UVCDiscoveryIssue(vcInterfaceNumber: 0, reason: "Port two failed", openFailureLocationID: 2)
        let unknown = UVCDiscoveryIssue(vcInterfaceNumber: 0, reason: "Unknown port", openFailureLocationID: 0)
        let scan = UVCDiscoveryIssue(vcInterfaceNumber: 0, reason: "Scan failure")
        let summary = UVCDiscoverySummary(vcInterfaceCount: 3, openedDeviceCount: 0, issues: [unknown, scan, first, second])

        func match(_ id: String, transport: Int32 = 0x75736220) -> CameraInfo {
            let avDevice = CameraManager.AVDeviceSnapshot(
                uniqueID: id, localizedName: "Webcam", modelID: "VID_046D&PID_085D",
                manufacturer: "", deviceTypeName: "External", transportType: transport
            )
            return CameraManager.matchCameraFrom(snapshot: avDevice, uvcDevices: [], candidates: [],
                                                 discoverySummary: summary)
        }

        XCTAssertEqual(match("0x00000002").usbConnectionStatus, .uvcDeviceOpenFailed(second.reason))
        XCTAssertEqual(match("0x00000003").usbConnectionStatus, .uvcMatchMissing)
        XCTAssertEqual(match("unknown").usbConnectionStatus, .uvcMatchMissing)
        XCTAssertEqual(match("0x00000001", transport: 0x76697274).usbConnectionStatus,
                       .connectedNonUSB(deviceType: "External"))
        XCTAssertEqual(summary.forCamera(at: 2).issues, [scan, second])
        XCTAssertEqual(summary.forCamera(at: 0).issues, [scan])
    }

    func testKnownOpenFailureCannotFallBackToIdenticalCameraOnAnotherPort() {
        let candidates = [CameraMatchCandidate(name: "Webcam", locationID: 2, vendorID: 10, productID: 20)]
        XCTAssertNil(CameraManager.uniqueCandidateIndex(locationID: 1, vendorID: 10, productID: 20,
                                                        name: "Webcam", candidates: candidates, requireLocation: true))
        XCTAssertEqual(CameraManager.uniqueCandidateIndex(locationID: 2, vendorID: 10, productID: 20,
                                                          name: "Webcam", candidates: candidates, requireLocation: true), 0)
    }

}
