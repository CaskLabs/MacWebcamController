import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// Coordinates live hardware probing, AVFoundation inspection, failure log tracking,
/// and sanitized diagnostic report exports for the Camera Diagnostics & Compatibility Center.
@Observable
@MainActor
final class CameraDiagnosticsViewModel {
    var inspectedCameraID: String?
    var includeUnadvertisedControls: Bool = false
    private(set) var isProbing: Bool = false
    private(set) var snapshot: CameraDiagnosticsSnapshot?
    private(set) var statusMessage: String?
    private(set) var statusIsError: Bool = false

    @ObservationIgnored private var activeProbeToken: DiagnosticsProbeToken?
    @ObservationIgnored private var statusDismissTask: Task<Void, Never>?

    // MARK: - Refresh & Probing

    /// Refreshes permission state, live AVFoundation video formats, runtime failure logs,
    /// and executes a live UVC hardware probe on the shared serial UVC I/O queue.
    func refresh(
        cameraManager: CameraManager,
        cameraViewModel: CameraViewModel,
        preferredCameraID: String? = nil
    ) {
        cameraManager.checkPermissionState()

        let cameras = cameraManager.cameras
        let resolvedCamera: CameraInfo?
        if let preferredCameraID,
           let matched = cameras.first(where: { $0.id == preferredCameraID }) {
            resolvedCamera = matched
        } else if let currentID = inspectedCameraID,
                  let matched = cameras.first(where: { $0.id == currentID }) {
            resolvedCamera = matched
        } else if let selected = cameraViewModel.selectedCamera {
            resolvedCamera = cameras.first(where: { $0.id == selected.id }) ?? selected
        } else {
            resolvedCamera = cameras.first
        }

        let avDiagnostics = resolvedCamera.flatMap { cameraManager.inspectLiveAVMetadata(for: $0.id) }
        let runtimeFailures = resolvedCamera.map { cameraViewModel.failedRequests(for: $0.id) } ?? []

        runDiagnostics(
            camera: resolvedCamera,
            permissionStatus: CameraPermissionStatus(avStatus: cameraManager.authorizationStatus),
            discoverySummary: cameraManager.lastDiscoverySummary,
            avDiagnostics: avDiagnostics,
            runtimeFailedRequests: runtimeFailures,
            runOnIOQueue: { work in
                cameraViewModel.runOnIOQueue(work)
            }
        )
    }

    /// Runs a deterministic diagnostics capture and optional asynchronous UVC hardware probe.
    /// Designed so unit tests can drive it directly without real AVFoundation or IOKit hardware.
    func runDiagnostics(
        camera: CameraInfo?,
        permissionStatus: CameraPermissionStatus,
        discoverySummary: UVCDiscoverySummary?,
        avDiagnostics: CameraAVDiagnostics?,
        runtimeFailedRequests: [FailedControlRequest],
        runOnIOQueue: (@escaping @Sendable () -> Void) -> Void
    ) {
        activeProbeToken?.cancel()
        let token = DiagnosticsProbeToken()
        activeProbeToken = token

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

        let sensitiveIdentifiers = DiagnosticReportSanitizer.collectSensitiveIdentifiers(
            cameraID: camera?.id,
            deviceTokens: camera?.uvcDevice?.sensitiveIdentifiersForRedaction ?? []
        )

        guard let camera else {
            isProbing = false
            snapshot = CameraDiagnosticsSnapshot(
                generatedAt: Date(),
                permissionStatus: permissionStatus,
                cameraName: nil,
                manufacturer: nil,
                modelID: nil,
                vendorID: 0,
                productID: 0,
                deviceTypeName: nil,
                transportTypeName: nil,
                usbConnectionStatus: .disconnected,
                uvcMetadata: nil,
                probeReport: nil,
                avDiagnostics: nil,
                discoverySummary: discoverySummary,
                runtimeFailedRequests: runtimeFailedRequests,
                sensitiveIdentifiers: sensitiveIdentifiers
            )
            return
        }

        guard let device = camera.uvcDevice else {
            isProbing = false
            snapshot = CameraDiagnosticsSnapshot(
                generatedAt: Date(),
                permissionStatus: permissionStatus,
                cameraName: camera.name,
                manufacturer: camera.resolvedManufacturer,
                modelID: camera.modelID.isEmpty ? nil : camera.modelID,
                vendorID: camera.resolvedVendorID,
                productID: camera.resolvedProductID,
                deviceTypeName: camera.deviceTypeName,
                transportTypeName: camera.transportTypeName,
                usbConnectionStatus: camera.usbConnectionStatus,
                uvcMetadata: nil,
                probeReport: nil,
                avDiagnostics: effectiveAVDiagnostics,
                discoverySummary: discoverySummary,
                runtimeFailedRequests: runtimeFailedRequests,
                sensitiveIdentifiers: sensitiveIdentifiers
            )
            return
        }

        let uvcMetadata = UVCHardwareMetadata(from: device)
        let includeUnadvertised = includeUnadvertisedControls
        let cameraID = camera.id
        let cameraName = camera.name
        let manufacturer = camera.resolvedManufacturer
        let modelID = camera.modelID.isEmpty ? nil : camera.modelID
        let vendorID = camera.resolvedVendorID
        let productID = camera.resolvedProductID
        let deviceTypeName = camera.deviceTypeName
        let transportTypeName = camera.transportTypeName
        let usbConnectionStatus = camera.usbConnectionStatus

        isProbing = true
        runOnIOQueue { [weak self] in
            guard !token.isCancelled else { return }
            let probeReport = UVCControlProber.probeDevice(
                device,
                cameraID: cameraID,
                includeUnadvertised: includeUnadvertised
            )
            guard !token.isCancelled else { return }

            let builtSnapshot = CameraDiagnosticsSnapshot(
                generatedAt: Date(),
                permissionStatus: permissionStatus,
                cameraName: cameraName,
                manufacturer: manufacturer,
                modelID: modelID,
                vendorID: vendorID,
                productID: productID,
                deviceTypeName: deviceTypeName,
                transportTypeName: transportTypeName,
                usbConnectionStatus: usbConnectionStatus,
                uvcMetadata: uvcMetadata,
                probeReport: probeReport,
                avDiagnostics: effectiveAVDiagnostics,
                discoverySummary: discoverySummary,
                runtimeFailedRequests: runtimeFailedRequests,
                sensitiveIdentifiers: sensitiveIdentifiers
            )

            Task { @MainActor [weak self] in
                guard let self, !token.isCancelled, self.activeProbeToken === token else { return }
                self.snapshot = builtSnapshot
                self.isProbing = false
            }
        }
    }

    /// Updates runtime failed control requests in the displayed snapshot without re-probing USB.
    func syncRuntimeFailures(from cameraViewModel: CameraViewModel) {
        guard let current = snapshot else { return }
        let updatedFailures = inspectedCameraID.map { cameraViewModel.failedRequests(for: $0) } ?? []
        guard updatedFailures != current.runtimeFailedRequests else { return }
        snapshot = CameraDiagnosticsSnapshot(
            generatedAt: current.generatedAt,
            permissionStatus: current.permissionStatus,
            cameraName: current.cameraName,
            manufacturer: current.manufacturer,
            modelID: current.modelID,
            vendorID: current.vendorID,
            productID: current.productID,
            deviceTypeName: current.deviceTypeName,
            transportTypeName: current.transportTypeName,
            usbConnectionStatus: current.usbConnectionStatus,
            uvcMetadata: current.uvcMetadata,
            probeReport: current.probeReport,
            avDiagnostics: current.avDiagnostics,
            discoverySummary: current.discoverySummary,
            runtimeFailedRequests: updatedFailures,
            sensitiveIdentifiers: current.sensitiveIdentifiers
        )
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
        let markdown = DiagnosticReportGenerator.markdownReport(for: snapshot, environment: environment)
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

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}
