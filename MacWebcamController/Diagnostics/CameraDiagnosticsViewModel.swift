import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// Coordinates live hardware probing, AVFoundation inspection, failure log tracking,
/// and sanitized diagnostic report exports for the Camera Diagnostics & Compatibility Center.
@Observable
@MainActor
final class CameraDiagnosticsViewModel {
    private let cameraViewModel: CameraViewModel
    private var activeProbeToken: DiagnosticsProbeToken?
    private var hardwareSnapshot: CameraDiagnosticsSnapshot?
    private(set) var inspectedCameraID: String?
    var includeUnadvertisedControls = false
    private(set) var statusMessage: String?
    private(set) var statusIsError = false

    @ObservationIgnored private var statusDismissTask: Task<Void, Never>?

    init(cameraViewModel: CameraViewModel) {
        self.cameraViewModel = cameraViewModel
    }

    var isProbing: Bool { activeProbeToken != nil }

    /// The hardware reading is fixed, but the per-camera log can change even during a probe.
    var snapshot: CameraDiagnosticsSnapshot? {
        guard var result = hardwareSnapshot else { return nil }
        if let inspectedCameraID {
            result.runtimeFailedRequests = cameraViewModel.failedRequests(for: inspectedCameraID)
        }
        return result
    }

    func clearRuntimeFailures() {
        guard let inspectedCameraID else { return }
        cameraViewModel.clearFailedControlRequests(for: inspectedCameraID)
    }

    // MARK: - Refresh & Probing

    func refresh(cameraManager: CameraManager, preferredCameraID: String? = nil) {
        cameraManager.checkPermissionState()

        let cameras = cameraManager.cameras
        let preferredIDs = [preferredCameraID, inspectedCameraID, cameraViewModel.selectedCameraID]
        let camera = preferredIDs.compactMap { $0 }.lazy.compactMap { id in
            cameras.first { $0.id == id }
        }.first ?? cameras.first

        runDiagnostics(
            camera: camera,
            permissionStatus: CameraPermissionStatus(avStatus: cameraManager.authorizationStatus),
            discoverySummary: cameraManager.lastDiscoverySummary,
            avDiagnostics: camera.flatMap { cameraManager.inspectLiveAVMetadata(for: $0.id) }
        )
    }

    func cancelProbe() {
        activeProbeToken?.cancel()
        activeProbeToken = nil
        hardwareSnapshot = nil
        dismissStatus()
    }

    func runDiagnostics(
        camera: CameraInfo?,
        permissionStatus: CameraPermissionStatus,
        discoverySummary: UVCDiscoverySummary?,
        avDiagnostics: CameraAVDiagnostics?
    ) {
        // Invalidate all report actions before changing the camera shown in the picker.
        cancelProbe()
        inspectedCameraID = camera?.id

        let effectiveAVDiagnostics: CameraAVDiagnostics?
        if let avDiagnostics {
            effectiveAVDiagnostics = avDiagnostics
        } else if let formats = camera?.videoFormats, !formats.isEmpty {
            effectiveAVDiagnostics = CameraAVDiagnostics(
                isConnected: true,
                isSuspended: false,
                isInUseByAnotherApplication: false,
                videoFormats: CameraVideoFormat.normalized(formats)
            )
        } else {
            effectiveAVDiagnostics = nil
        }

        let device = camera?.uvcDevice
        let metadata = device.map(UVCHardwareMetadata.init(from:))
        let summary = if let camera {
            discoverySummary?.forCamera(at: camera.locationID)
        } else {
            discoverySummary
        }
        let identifiers = DiagnosticReportSanitizer.collectSensitiveIdentifiers(
            cameraID: camera?.id,
            deviceTokens: device?.sensitiveIdentifiersForRedaction ?? []
        )

        @Sendable func capture(_ report: UVCControlProber.DeviceProbeReport?) -> CameraDiagnosticsSnapshot {
            CameraDiagnosticsSnapshot(
                generatedAt: Date(),
                permissionStatus: permissionStatus,
                cameraName: camera?.name,
                manufacturer: camera?.resolvedManufacturer,
                modelID: camera?.modelID.isEmpty == false ? camera?.modelID : nil,
                vendorID: camera?.resolvedVendorID ?? 0,
                productID: camera?.resolvedProductID ?? 0,
                deviceTypeName: camera?.deviceTypeName,
                transportTypeName: camera?.transportTypeName,
                usbConnectionStatus: camera?.usbConnectionStatus ?? .disconnected,
                uvcMetadata: metadata,
                probeReport: report,
                avDiagnostics: effectiveAVDiagnostics,
                discoverySummary: summary,
                runtimeFailedRequests: [],
                sensitiveIdentifiers: identifiers
            )
        }

        guard let camera, let device else {
            hardwareSnapshot = capture(nil)
            return
        }

        let token = DiagnosticsProbeToken()
        activeProbeToken = token
        let includeUnadvertised = includeUnadvertisedControls
        cameraViewModel.runOnIOQueue { [weak self] in
            guard let report = try? UVCControlProber.probeDevice(
                device,
                cameraID: camera.id,
                includeUnadvertised: includeUnadvertised,
                checkCancellation: token.checkCancellation
            ) else { return }

            Task { @MainActor [weak self] in
                guard let self, self.activeProbeToken === token else { return }
                self.hardwareSnapshot = capture(report)
                self.activeProbeToken = nil
            }
        }
    }

    // MARK: - Report Generation & Export

    func sanitizedMarkdownReport(environment: SystemEnvironmentInfo = .current()) -> String? {
        guard let snapshot else { return nil }
        return DiagnosticReportGenerator.markdownReport(for: snapshot, environment: environment)
    }

    func compatibilityRow(environment: SystemEnvironmentInfo = .current()) -> String? {
        guard let snapshot else { return nil }
        return DiagnosticReportGenerator.compatibilityMarkdownRow(for: snapshot, environment: environment)
    }

    func exportDiagnosticReport(environment: SystemEnvironmentInfo = .current()) {
        guard let snapshot else { return }
        let filename = DiagnosticReportGenerator.suggestedFilename(for: snapshot)

        let panel = NSSavePanel()
        panel.title = "Export Diagnostic Report"
        panel.message = "Save a sanitized Markdown report for GitHub Issues (serial numbers and camera images are excluded)."
        panel.nameFieldStringValue = filename
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        var contentTypes: [UTType] = []
        if let markdownType = UTType(filenameExtension: "md") {
            contentTypes.append(markdownType)
        }
        contentTypes.append(.plainText)
        panel.allowedContentTypes = contentTypes

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        // Hot-plug events can change the selected camera while the save panel is open.
        guard let current = self.snapshot, current.generatedAt == snapshot.generatedAt else {
            showStatus("The camera diagnostics changed. Please export the current report again.", isError: true)
            return
        }
        let markdown = DiagnosticReportGenerator.markdownReport(for: current, environment: environment)
        do {
            try markdown.write(to: destinationURL, atomically: true, encoding: .utf8)
            showStatus("Exported sanitized report to \(destinationURL.lastPathComponent).", isError: false)
        } catch {
            showStatus("Could not save diagnostic report: \(error.localizedDescription)", isError: true)
        }
    }

    func copyDiagnosticReport(environment: SystemEnvironmentInfo = .current()) {
        guard let markdown = sanitizedMarkdownReport(environment: environment) else { return }
        copyToPasteboard(markdown)
        showStatus("Copied sanitized GitHub Issue report to clipboard.", isError: false)
    }

    func copyCompatibilityRow(environment: SystemEnvironmentInfo = .current()) {
        guard let row = compatibilityRow(environment: environment) else { return }
        copyToPasteboard(row)
        showStatus("Copied compatibility table row to clipboard.", isError: false)
    }

    func dismissStatus() {
        statusDismissTask?.cancel()
        statusDismissTask = nil
        statusMessage = nil
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func showStatus(_ message: String, isError: Bool) {
        statusDismissTask?.cancel()
        statusMessage = message
        statusIsError = isError
        statusDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }
}

/// Thread-safe cancellation token matching `CameraLoadRequest` in `CameraViewModel`.
private final class DiagnosticsProbeToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}
