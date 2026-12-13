import Darwin
import XCTest
@testable import MacWebcamController

final class AutomationIPCTests: XCTestCase {

    func testUnixDomainSocketRoundTripPermissionsAndMalformedRequestHandling() async throws {
        let shortID = String(UUID().uuidString.prefix(8))
        let socketPath = "/tmp/mwc-ipc-test-\(shortID).sock"
        defer { _ = unlink(socketPath) }

        let server = AutomationIPCServer(socketPath: socketPath) { request in
            switch request.command {
            case .status:
                return .success(
                    "OK",
                    payload: .status(AutomationAppStatus(
                        appVersion: "0.4.0",
                        ipcConnected: true,
                        selectedCameraID: "cam-1",
                        selectedCameraName: "Test Cam",
                        cameraCount: 1,
                        activePresetName: "Meeting",
                        activePresetModified: false,
                        urlSchemeEnabled: true
                    ))
                )
            case .applyPreset(let query, _):
                return .success("Applied \(query)")
            default:
                return .failure("Unhandled", code: "unhandled")
            }
        }

        try server.start()
        defer { server.stop() }
        XCTAssertTrue(server.isRunning)

        // Verify socket file permissions are strictly 0600 (user-private).
        let attrs = try FileManager.default.attributesOfItem(atPath: socketPath)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        let client = AutomationIPCClient(socketPath: socketPath, timeoutSeconds: 5)

        // Run blocking client calls off the main thread while async server handler runs.
        let statusResponse = try await Task.detached {
            try client.send(.status)
        }.value
        XCTAssertTrue(statusResponse.ok)
        if case .status(let info) = statusResponse.payload {
            XCTAssertEqual(info.selectedCameraName, "Test Cam")
            XCTAssertEqual(info.activePresetName, "Meeting")
        } else {
            XCTFail("Expected status payload")
        }

        let presetResponse = try await Task.detached {
            try client.send(.applyPreset(query: "Meeting", camera: nil))
        }.value
        XCTAssertTrue(presetResponse.ok)
        XCTAssertEqual(presetResponse.message, "Applied Meeting")

        // Unsupported protocol version returns clean failure without crashing server.
        let badVersion = try await Task.detached {
            try client.send(AutomationRequest(command: .status, version: 999))
        }.value
        XCTAssertFalse(badVersion.ok)
        XCTAssertEqual(badVersion.errorCode, "unsupported_protocol")

        // Server remains healthy after bad request.
        let followup = try await Task.detached {
            try client.send(.status)
        }.value
        XCTAssertTrue(followup.ok)

        server.stop()
        XCTAssertFalse(server.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }

    func testClientFailsCleanlyWhenSocketMissing() {
        let missingPath = "/tmp/mwc-missing-\(UUID().uuidString.prefix(8)).sock"
        let client = AutomationIPCClient(socketPath: missingPath, timeoutSeconds: 1)
        XCTAssertThrowsError(try client.send(.status)) { error in
            XCTAssertEqual(error as? AutomationIPCError, .socketUnavailable(missingPath))
        }
    }
}
