import AppKit
import SwiftUI

struct DiagnosticsView: View {
    @Environment(CameraManager.self) private var cameraManager
    @Environment(CameraViewModel.self) private var cameraViewModel
    @Environment(CameraDiagnosticsViewModel.self) private var diagnosticsVM

    @State private var controlFilter: DiagnosticsViewControlFilter = .all
    @State private var showReportPreview = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()

            if let statusMessage = diagnosticsVM.statusMessage {
                statusBanner(message: statusMessage, isError: diagnosticsVM.statusIsError)
                Divider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let snapshot = diagnosticsVM.snapshot {
                        CompatibilitySummaryCard(
                            snapshot: snapshot,
                            isProbing: diagnosticsVM.isProbing,
                            onRequestPermission: { cameraManager.startDiscovery() },
                            onOpenSystemSettings: openCameraPrivacySettings
                        )

                        HardwareIdentityCard(snapshot: snapshot)

                        UVCCapabilitiesCard(
                            snapshot: snapshot,
                            isProbing: diagnosticsVM.isProbing,
                            filter: $controlFilter
                        )

                        VideoFormatsCard(snapshot: snapshot)

                        FailedRequestsCard(
                            snapshot: snapshot,
                            canClearRuntimeLog: !snapshot.runtimeFailedRequests.isEmpty,
                            onClearRuntimeLog: {
                                cameraViewModel.clearFailedControlRequests(for: diagnosticsVM.inspectedCameraID)
                                diagnosticsVM.syncRuntimeFailures(from: cameraViewModel)
                            }
                        )

                        CompatibilityExportCard(
                            snapshot: snapshot,
                            showReportPreview: $showReportPreview,
                            onCopyRow: { diagnosticsVM.copyCompatibilityRow() },
                            onCopyReport: { diagnosticsVM.copyDiagnosticReport() },
                            onExportReport: { diagnosticsVM.exportDiagnosticReport() }
                        )
                    } else if diagnosticsVM.isProbing {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Probing camera hardware…")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        ContentUnavailableView(
                            "No Diagnostics Loaded",
                            systemImage: "stethoscope",
                            description: Text("Select a camera or click Refresh to inspect UVC capabilities and formats.")
                        )
                        .frame(maxWidth: .infinity, minHeight: 240)
                    }
                }
                .padding(16)
            }
            .scrollContentBackground(.hidden)
        }
        .frame(minWidth: 720, minHeight: 520)
        .onAppear {
            if diagnosticsVM.snapshot == nil && !diagnosticsVM.isProbing {
                diagnosticsVM.refresh(
                    cameraManager: cameraManager,
                    cameraViewModel: cameraViewModel
                )
            }
        }
        .onChange(of: cameraManager.cameras) { _, _ in
            diagnosticsVM.refresh(
                cameraManager: cameraManager,
                cameraViewModel: cameraViewModel
            )
        }
        .onChange(of: cameraManager.authorizationStatus) { _, _ in
            diagnosticsVM.refresh(
                cameraManager: cameraManager,
                cameraViewModel: cameraViewModel
            )
        }
        .onChange(of: cameraViewModel.failedControlRequests) { _, _ in
            diagnosticsVM.syncRuntimeFailures(from: cameraViewModel)
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 10) {
            if cameraManager.cameras.isEmpty {
                Label("No cameras detected", systemImage: "camera.slash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Camera", selection: Binding<String>(
                    get: { diagnosticsVM.inspectedCameraID ?? cameraManager.cameras.first?.id ?? "" },
                    set: { newID in
                        diagnosticsVM.refresh(
                            cameraManager: cameraManager,
                            cameraViewModel: cameraViewModel,
                            preferredCameraID: newID
                        )
                    }
                )) {
                    ForEach(cameraManager.cameras) { camera in
                        Label(
                            camera.name,
                            systemImage: camera.uvcDevice != nil ? "camera.fill" : "camera"
                        )
                        .tag(camera.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 240)
                .help("Select a camera to inspect")
            }

            Button {
                diagnosticsVM.refresh(
                    cameraManager: cameraManager,
                    cameraViewModel: cameraViewModel
                )
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(diagnosticsVM.isProbing)
            .keyboardShortcut("r", modifiers: .command)
            .help("Re-probe hardware values, video formats, and permissions")

            Toggle("Deep Probe", isOn: Binding(
                get: { diagnosticsVM.includeUnadvertisedControls },
                set: { newValue in
                    diagnosticsVM.includeUnadvertisedControls = newValue
                    diagnosticsVM.refresh(
                        cameraManager: cameraManager,
                        cameraViewModel: cameraViewModel
                    )
                }
            ))
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .help("Also send GET_INFO / GET_CUR to UVC control selectors not advertised in bmControls")

            Spacer()

            Button {
                diagnosticsVM.copyDiagnosticReport()
            } label: {
                Label("Copy Report", systemImage: "doc.on.doc")
            }
            .disabled(diagnosticsVM.snapshot == nil)
            .help("Copy sanitized Markdown report for GitHub Issues")

            Button {
                diagnosticsVM.exportDiagnosticReport()
            } label: {
                Label("Export Diagnostic Report", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .disabled(diagnosticsVM.snapshot == nil)
            .help("Save a sanitized diagnostic report without serial numbers or camera images")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func statusBanner(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.green)
            Text(message)
                .font(.caption)
            Spacer()
            Button {
                diagnosticsVM.dismissStatus()
            } label: {
                Image(systemName: "xmark")
                    .imageScale(.small)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background((isError ? Color.red : Color.green).opacity(0.1))
    }

    private func openCameraPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Section Card Container

private struct DiagnosticsCard<Trailing: View, Content: View>: View {
    let title: String
    let systemImage: String
    let trailing: Trailing
    let content: Content

    init(
        title: String,
        systemImage: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label(title, systemImage: systemImage)
                    .font(.headline)
                Spacer()
                trailing
            }

            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

private extension DiagnosticsCard where Trailing == EmptyView {
    init(title: String, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, systemImage: systemImage, trailing: { EmptyView() }, content: content)
    }
}

// MARK: - Compatibility & Permission Summary Card

private struct CompatibilitySummaryCard: View {
    let snapshot: CameraDiagnosticsSnapshot
    let isProbing: Bool
    let onRequestPermission: () -> Void
    let onOpenSystemSettings: () -> Void

    var body: some View {
        DiagnosticsCard(
            title: "Diagnostics & Compatibility Overview",
            systemImage: "checkmark.shield",
            trailing: {
                HStack(spacing: 8) {
                    if isProbing {
                        ProgressView()
                            .controlSize(.small)
                    }
                    StatusPill(
                        text: snapshot.compatibilityRating.rawValue,
                        tint: ratingTint(snapshot.compatibilityRating)
                    )
                }
            }
        ) {
            HStack(spacing: 10) {
                SummaryTile(
                    label: "Camera Permission",
                    value: snapshot.permissionStatus.displayName,
                    tint: permissionTint(snapshot.permissionStatus)
                )
                SummaryTile(
                    label: "USB Connection",
                    value: snapshot.usbConnectionStatus.displayName,
                    tint: connectionTint(snapshot.usbConnectionStatus)
                )
                SummaryTile(
                    label: "UVC Controls",
                    value: "\(snapshot.usableControls.count)/\(snapshot.totalControlCount) · \(snapshot.supportedAutoControls.count)/3 auto",
                    tint: snapshot.usableControls.isEmpty ? .secondary : .blue
                )
                SummaryTile(
                    label: "Failed Requests",
                    value: "\(snapshot.allFailedRequests.count)",
                    tint: snapshot.allFailedRequests.isEmpty ? .green : .orange
                )
            }

            if !snapshot.permissionStatus.isAuthorized {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.orange)
                    Text(snapshot.permissionStatus.detailMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if snapshot.permissionStatus == .notDetermined {
                        Button("Request Camera Access", action: onRequestPermission)
                            .controlSize(.small)
                    } else if snapshot.permissionStatus == .denied || snapshot.permissionStatus == .restricted {
                        Button("Open System Settings", action: onOpenSystemSettings)
                            .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func ratingTint(_ rating: CompatibilityRating) -> Color {
        switch rating {
        case .full:               .green
        case .partial:            .orange
        case .previewOnly:        .secondary
        case .permissionRequired: .red
        case .unavailable:        .secondary
        }
    }

    private func permissionTint(_ status: CameraPermissionStatus) -> Color {
        switch status {
        case .authorized:    .green
        case .notDetermined: .orange
        case .denied, .restricted: .red
        case .unknown:       .secondary
        }
    }

    private func connectionTint(_ status: USBConnectionStatus) -> Color {
        switch status {
        case .connectedUVC:                     .green
        case .connectedUVCIncompleteDescriptor: .orange
        case .connectedNonUSB:                  .secondary
        case .uvcMatchMissing, .uvcMatchAmbiguous, .uvcDeviceOpenFailed: .orange
        case .disconnected:                     .secondary
        }
    }
}

private struct SummaryTile: View {
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Circle()
                    .fill(tint)
                    .frame(width: 7, height: 7)
                Text(value)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct StatusPill: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

// MARK: - Hardware Identity & USB Status Card

private struct HardwareIdentityCard: View {
    let snapshot: CameraDiagnosticsSnapshot

    var body: some View {
        DiagnosticsCard(title: "Camera Hardware & USB Status", systemImage: "cable.connector") {
            let tokens = snapshot.sensitiveIdentifiers
            let cleanModelID = snapshot.modelID.map {
                DiagnosticReportSanitizer.sanitize($0, sensitiveTokens: tokens)
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                InfoGridRow(label: "Manufacturer", value: snapshot.manufacturer ?? "Unknown")
                InfoGridRow(label: "Model / Name", value: snapshot.cameraName ?? "No Camera Selected")
                if let cleanModelID, !cleanModelID.isEmpty {
                    InfoGridRow(label: "Model ID", value: cleanModelID, monospaced: true)
                }
                InfoGridRow(label: "USB Vendor ID", value: formatUSBID(snapshot.vendorID), monospaced: true)
                InfoGridRow(label: "USB Product ID", value: formatUSBID(snapshot.productID), monospaced: true)
                InfoGridRow(label: "USB Status", value: snapshot.usbConnectionStatus.displayName)
                InfoGridRow(label: "Status Details", value: snapshot.usbConnectionStatus.detailMessage)
                if let deviceType = snapshot.deviceTypeName, let transport = snapshot.transportTypeName {
                    InfoGridRow(label: "Device / Transport", value: "\(deviceType) · \(transport)")
                }

                if let uvc = snapshot.uvcMetadata {
                    InfoGridRow(
                        label: "UVC / Firmware",
                        value: "\(uvc.uvcVersionString.map { "UVC \($0)" } ?? "UVC Unknown") · bcdDevice \(uvc.firmwareVersionString ?? "Unknown")",
                        monospaced: true
                    )
                    InfoGridRow(label: "USB Speed", value: uvc.usbSpeed?.displayName ?? "Unknown")
                    InfoGridRow(
                        label: "UVC Units & Masks",
                        value: "VC IF \(uvc.vcInterfaceNumber) · PU \(uvc.processingUnitID) (\(uvc.puBitmaskHex)) · CT \(uvc.cameraTerminalID) (\(uvc.ctBitmaskHex))",
                        monospaced: true
                    )
                    InfoGridRow(
                        label: "Serial Number",
                        value: uvc.hasSerialNumber
                            ? "Reported by hardware (hidden for privacy & omitted from reports)"
                            : "Not reported by hardware"
                    )
                }

                if let av = snapshot.avDiagnostics {
                    let avState = [
                        av.isConnected ? "Connected" : "Disconnected",
                        av.isSuspended ? "Suspended" : "Active",
                        av.isInUseByAnotherApplication ? "In Use by Another App" : "Available"
                    ].joined(separator: " · ")
                    InfoGridRow(label: "AVFoundation State", value: avState)
                }

                if let discovery = snapshot.discoverySummary {
                    InfoGridRow(
                        label: "IOKit Discovery",
                        value: "\(discovery.vcInterfaceCount) VC interface(s) found · \(discovery.openedDeviceCount) opened"
                    )
                }
            }
            .textSelection(.enabled)

            if let issues = snapshot.discoverySummary?.issues, !issues.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("IOKit Discovery Issues")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    ForEach(issues) { issue in
                        Text("IF \(issue.vcInterfaceNumber): \(DiagnosticReportSanitizer.sanitize(issue.reason, sensitiveTokens: tokens))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func formatUSBID(_ id: UInt16) -> String {
        guard id != 0 else { return "Unavailable" }
        return String(format: "0x%04X (%d)", id, id)
    }
}

private struct InfoGridRow: View {
    let label: String
    let value: String
    var monospaced: Bool = false

    var body: some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 140, alignment: .leading)
            Group {
                if monospaced {
                    Text(value).font(.caption.monospaced())
                } else {
                    Text(value).font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - UVC Capabilities & Values Card

private struct UVCCapabilitiesCard: View {
    let snapshot: CameraDiagnosticsSnapshot
    let isProbing: Bool
    @Binding var filter: DiagnosticsViewControlFilter

    var body: some View {
        DiagnosticsCard(
            title: "UVC Features & Hardware Control Values",
            systemImage: "slider.horizontal.3",
            trailing: {
                Picker("Filter", selection: $filter) {
                    ForEach(DiagnosticsViewControlFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 210)
            }
        ) {
            if let probe = snapshot.probeReport {
                if probe.includedUnadvertisedControls {
                    Text("Deep probe enabled: unadvertised UVC selectors were also queried.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Auto-mode table
                VStack(alignment: .leading, spacing: 6) {
                    Text("Automatic Mode Controls")
                        .font(.subheadline.weight(.semibold))

                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Text("Auto Control").frame(maxWidth: .infinity, alignment: .leading)
                            Text("Descriptor").frame(width: 90, alignment: .leading)
                            Text("GET_INFO").frame(width: 110, alignment: .leading)
                            Text("Current").frame(width: 120, alignment: .leading)
                            Text("Status").frame(width: 135, alignment: .trailing)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)

                        Divider()

                        ForEach(Array(probe.autoControls.enumerated()), id: \.element.id) { index, auto in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(auto.control.displayName)
                                            .font(.caption.weight(.medium))
                                        Text("\(auto.control.unitType.shortName) \(auto.control.selectorHex)")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Text(auto.advertisedInDescriptor ? "Advertised" : "Not Advertised")
                                        .font(.caption2)
                                        .foregroundStyle(auto.advertisedInDescriptor ? Color.primary : Color.secondary)
                                        .frame(width: 90, alignment: .leading)

                                    Text(auto.infoCapabilities?.summary ?? (auto.infoError != nil ? "Failed" : "—"))
                                        .font(.caption2)
                                        .foregroundStyle(auto.infoError != nil ? Color.orange : Color.secondary)
                                        .lineLimit(1)
                                        .frame(width: 110, alignment: .leading)

                                    Text(auto.currentValueDescription ?? "—")
                                        .font(.caption.monospacedDigit())
                                        .frame(width: 120, alignment: .leading)

                                    StatusPill(
                                        text: auto.statusLabel,
                                        tint: auto.isSupported ? .green : (auto.advertisedInDescriptor ? .orange : .secondary)
                                    )
                                    .frame(width: 135, alignment: .trailing)
                                }

                                if !auto.supportedModeNames.isEmpty {
                                    Text("Supported modes: \(auto.supportedModeNames.joined(separator: ", "))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if let error = auto.currentError {
                                    Text("GET_CUR error: \(error)")
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                        }
                    }
                    .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 6))
                }

                // Manual UVC controls table
                VStack(alignment: .leading, spacing: 6) {
                    Text("Manual UVC Controls (Hardware Values & Ranges)")
                        .font(.subheadline.weight(.semibold))

                    let filtered = filteredControls(from: probe.controls)
                    if filtered.isEmpty {
                        Text("No controls match the selected filter.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        VStack(spacing: 0) {
                            HStack(spacing: 6) {
                                Text("Control").frame(maxWidth: .infinity, alignment: .leading)
                                Text("Descriptor").frame(width: 82, alignment: .leading)
                                Text("GET_INFO").frame(width: 88, alignment: .leading)
                                Text("Current").frame(width: 56, alignment: .trailing)
                                Text("Min").frame(width: 52, alignment: .trailing)
                                Text("Max").frame(width: 52, alignment: .trailing)
                                Text("Default").frame(width: 52, alignment: .trailing)
                                Text("Step").frame(width: 42, alignment: .trailing)
                                Text("Status").frame(width: 135, alignment: .trailing)
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)

                            Divider()

                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, item in
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(item.control.displayName)
                                                .font(.caption.weight(.medium))
                                            Text("\(item.control.unitType.shortName) \(item.control.selectorHex) · \(item.control.dataFormatDescription)")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)

                                        Text(shortDescriptorLabel(item.descriptorStatus))
                                            .font(.caption2)
                                            .foregroundStyle(item.descriptorStatus == .advertised ? Color.primary : Color.secondary)
                                            .frame(width: 82, alignment: .leading)

                                        Text(item.infoCapabilities?.summary ?? (item.infoError != nil ? "Failed" : "—"))
                                            .font(.caption2)
                                            .foregroundStyle(item.infoError != nil ? Color.orange : Color.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .frame(width: 88, alignment: .leading)

                                        Text(formatInt(item.currentValue))
                                            .font(.caption.monospacedDigit())
                                            .frame(width: 56, alignment: .trailing)

                                        Text(formatInt(item.minimum))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 52, alignment: .trailing)

                                        Text(formatInt(item.maximum))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 52, alignment: .trailing)

                                        Text(formatInt(item.defaultValue))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 52, alignment: .trailing)

                                        Text(formatInt(item.resolution))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 42, alignment: .trailing)

                                        StatusPill(
                                            text: item.statusLabel,
                                            tint: controlStatusTint(item)
                                        )
                                        .frame(width: 135, alignment: .trailing)
                                    }

                                    if !item.requestErrors.isEmpty {
                                        let summary = item.requestErrors
                                            .map { "\($0.requestCode): \($0.message)" }
                                            .joined(separator: " · ")
                                        Text(summary)
                                            .font(.caption2)
                                            .foregroundStyle(.red)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                            }
                        }
                        .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 6))
                        .textSelection(.enabled)
                    }
                }
            } else if isProbing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Probing UVC controls…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("No active USB UVC device is attached to this camera, so hardware controls cannot be probed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func filteredControls(
        from controls: [UVCControlProber.ControlProbeResult]
    ) -> [UVCControlProber.ControlProbeResult] {
        switch filter {
        case .all:
            return controls
        case .supported:
            return controls.filter { $0.isUsable || $0.currentValue != nil }
        case .issues:
            return controls.filter { !$0.requestErrors.isEmpty || ($0.descriptorStatus == .advertised && !$0.isUsable) }
        }
    }

    private func shortDescriptorLabel(_ status: UVCControlProber.DescriptorSupportStatus) -> String {
        switch status {
        case .advertised:          "Advertised"
        case .notAdvertised:       "Not in Mask"
        case .descriptorMaskEmpty: "Empty Mask"
        }
    }

    private func controlStatusTint(_ item: UVCControlProber.ControlProbeResult) -> Color {
        if item.isUnadvertisedDiscovery { return .blue }
        if item.isUsable {
            return item.requestErrors.isEmpty ? .green : .orange
        }
        if !item.requestErrors.isEmpty || item.descriptorStatus == .advertised {
            return .red
        }
        return .secondary
    }

    private func formatInt(_ value: Int?) -> String {
        value.map(String.init) ?? "—"
    }
}

private enum DiagnosticsViewControlFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case supported = "Supported"
    case issues = "Issues"

    var id: String { rawValue }
}

// MARK: - Video Formats Card

private struct VideoFormatsCard: View {
    let snapshot: CameraDiagnosticsSnapshot

    var body: some View {
        DiagnosticsCard(
            title: "Available Video Formats",
            systemImage: "film",
            trailing: {
                Text("\(snapshot.videoFormats.count) format\(snapshot.videoFormats.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        ) {
            if snapshot.videoFormats.isEmpty {
                Text(snapshot.permissionStatus.isAuthorized
                     ? "No video formats reported by AVFoundation for this camera."
                     : "Grant camera permission to inspect available video formats.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Resolution").frame(width: 120, alignment: .leading)
                        Text("Pixel Format / Codec").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Frame Rates").frame(width: 110, alignment: .trailing)
                        Text("Active").frame(width: 60, alignment: .trailing)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)

                    Divider()

                    ForEach(Array(snapshot.videoFormats.enumerated()), id: \.element.id) { index, format in
                        HStack(spacing: 8) {
                            Text(format.resolutionString)
                                .font(.caption.monospacedDigit())
                                .frame(width: 120, alignment: .leading)
                            Text(format.pixelFormatName)
                                .font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(format.frameRateRangeString)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 110, alignment: .trailing)
                            Group {
                                if format.isActive {
                                    StatusPill(text: "Active", tint: .blue)
                                } else {
                                    Text("—")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .frame(width: 60, alignment: .trailing)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                    }
                }
                .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 6))
                .textSelection(.enabled)
            }
        }
    }
}

// MARK: - Failed Control Requests Card

private struct FailedRequestsCard: View {
    let snapshot: CameraDiagnosticsSnapshot
    let canClearRuntimeLog: Bool
    let onClearRuntimeLog: () -> Void

    var body: some View {
        DiagnosticsCard(
            title: "Failed Control Requests",
            systemImage: "exclamationmark.triangle",
            trailing: {
                HStack(spacing: 8) {
                    Text("\(snapshot.allFailedRequests.count) recorded")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if canClearRuntimeLog {
                        Button("Clear Runtime Log", action: onClearRuntimeLog)
                            .controlSize(.small)
                    }
                }
            }
        ) {
            let failures = snapshot.allFailedRequests
            if failures.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("No failed UVC control requests recorded for this camera.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(failures.enumerated()), id: \.element.id) { index, failure in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                StatusPill(
                                    text: failure.source.rawValue,
                                    tint: failure.source == .diagnosticProbe ? .orange : .red
                                )
                                Text(failure.controlName)
                                    .font(.caption.weight(.semibold))
                                Text(failure.requestCode)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                if let value = failure.attemptedValue {
                                    Text("value=\(value)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(failure.timestamp, format: .dateTime.hour().minute().second())
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(DiagnosticReportSanitizer.sanitize(
                                failure.errorDescription,
                                sensitiveTokens: snapshot.sensitiveIdentifiers
                            ))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                    }
                }
                .background(Color.primary.opacity(0.02), in: RoundedRectangle(cornerRadius: 6))
                .textSelection(.enabled)
            }
        }
    }
}

// MARK: - Compatibility Contribution & Sanitized Report Preview Card

private struct CompatibilityExportCard: View {
    let snapshot: CameraDiagnosticsSnapshot
    @Binding var showReportPreview: Bool
    let onCopyRow: () -> Void
    let onCopyReport: () -> Void
    let onExportReport: () -> Void

    var body: some View {
        DiagnosticsCard(
            title: "Compatibility Center & Issue Reporting",
            systemImage: "doc.text.magnifyingglass",
            trailing: {
                HStack(spacing: 8) {
                    Button("Copy Table Row", action: onCopyRow)
                        .controlSize(.small)
                    Button("Copy Full Report", action: onCopyReport)
                        .controlSize(.small)
                    Button("Export Diagnostic Report", action: onExportReport)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
        ) {
            Text("Share sanitized diagnostic reports in GitHub Issues or contribute your webcam's compatibility entry to docs/COMPATIBILITY.md. Serial numbers, raw device unique IDs, user paths, and camera images are always excluded.")
                .font(.caption)
                .foregroundStyle(.secondary)

            let row = DiagnosticReportGenerator.compatibilityMarkdownRow(for: snapshot)
            VStack(alignment: .leading, spacing: 4) {
                Text("Compatibility Table Row")
                    .font(.caption.weight(.semibold))
                ScrollView(.horizontal) {
                    Text(row)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .padding(8)
                }
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            }

            DisclosureGroup("Preview Sanitized GitHub Issue Report", isExpanded: $showReportPreview) {
                let reportText = DiagnosticReportGenerator.markdownReport(for: snapshot)
                ScrollView {
                    Text(reportText)
                        .font(.caption2.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxHeight: 260)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                .padding(.top, 6)
            }
            .font(.caption.weight(.medium))
        }
    }
}
