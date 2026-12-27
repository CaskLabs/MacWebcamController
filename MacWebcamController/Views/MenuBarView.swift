import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(CameraManager.self) private var cameraManager
    @Environment(CameraViewModel.self) private var viewModel
    var openFullControls: () -> Void
    @Environment(AppTextSize.self) private var textSize
    var openSettings: () -> Void
    @AppStorage("showPreviewInMenuBar") private var showPreviewInMenuBar = false
    @State private var isMenuPreviewActive = false
    @AppStorage(QuickControls.key) private var layout = QuickControls()
    @State private var contentHeight: CGFloat = 300

    private var quickControls: [UVCControl] {
        layout.visible(on: viewModel.supportedControls)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if cameraManager.authorizationStatus == .denied || cameraManager.authorizationStatus == .restricted {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text("Camera access denied.")
                    Spacer()
                    Button("Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color.accentColor)
                }
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }

            HStack {
                CameraPickerView()
                Spacer()
                if !viewModel.availableGroups.isEmpty { CameraHistoryButtons() }
                if viewModel.hasAnyAutoModeSupported {
                    CompactButton(help: "Auto Adjust & Lock (stabilize auto modes and lock values)") {
                        Task { await viewModel.performAutoLock() }
                    } label: {
                        if viewModel.isAutoLocking {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "lock.rotation")
                        }
                    }
                    .disabled(viewModel.isAutoLocking || viewModel.isLoading)
                }
                if viewModel.hasSupportedControls {
                    CompactButton(help: "Reset all controls to defaults") {
                        viewModel.resetToDefaults()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                }
            }

            ScrollView {
                cameraContent
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, max(240, (NSScreen.main?.visibleFrame.height ?? 800) - 200)))

            if !quickControls.isEmpty {
                Divider()
            }

            HStack(spacing: 6) {
                CompactButton(help: "Open full controls window") {
                    openFullControls()
                } label: {
                    Text("Open Full Controls")
                }

                Spacer()

                CompactButton(help: "Settings", horizontalPadding: 12) {
                    openSettings()
                } label: {
                    Image(systemName: "gear")
                }

                CompactButton(help: "Quit") {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Text("Quit")
                }
            }
        }
        .padding(14)
        .frame(width: max(340, 280 * textSize.scale))
        .onDisappear {
            isMenuPreviewActive = false
        }
        .onChange(of: showPreviewInMenuBar) { _, enabled in
            if !enabled {
                isMenuPreviewActive = false
            }
        }
    }

    private var cameraContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showPreviewInMenuBar, let cameraID = viewModel.selectedCamera?.id {
                if isMenuPreviewActive {
                    ZStack(alignment: .topTrailing) {
                        CameraPreviewView(
                            cameraID: cameraID,
                            releaseImmediatelyWhenRemoved: true
                        )
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .frame(height: 176)
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                        Button {
                            isMenuPreviewActive = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .padding(7)
                    }
                } else {
                    Button {
                        isMenuPreviewActive = true
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: "video")
                                .font(.title2)
                            Text("Show Preview")
                            Text("The camera remains available to other apps until requested.")
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 146)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
            }

            if viewModel.isLoading {
                HStack {
                    ProgressView()
                        .scaleEffect(0.6)
                    Text("Loading controls…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
            } else if viewModel.selectedCamera != nil {
                if !viewModel.presets.isEmpty { QuickPresets() }
                if !viewModel.hasSupportedControls && viewModel.availableGroups.isEmpty {
                    Text("Image controls are unavailable for this camera.")
                        .foregroundStyle(.secondary)
                }
                if !quickControls.isEmpty {
                    Divider()
                    ForEach(quickControls) { control in
                        if control == .powerlineFrequency {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(control.displayName)
                                AntiFlickerPicker().labelsHidden()
                            }
                        } else {
                            ControlSliderView(
                                control: control,
                                box: viewModel.controlBox(for: control),
                                onValueChanged: { value in viewModel.setValue(value, for: control) },
                                isSliderDisabled: isAutoEnabled(for: control)
                            ) {
                                autoToggle(for: control)
                            }
                        }
                    }
                }
            } else {
                Text("Select a camera above to adjust settings.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            }

            if let error = viewModel.errorMessage {
                Text(error)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 3)
    }

    private func isAutoEnabled(for control: UVCControl) -> Bool {
        control.isManagedAutomatically(autoExposure: viewModel.autoExposureEnabled,
                                       autoWhiteBalance: viewModel.whiteBalanceAutoEnabled,
                                       autoFocus: viewModel.focusAutoEnabled)
    }

    private var exposureToggle: some View {
        Toggle("Auto", isOn: Binding(
            get: { viewModel.autoExposureEnabled },
            set: { viewModel.setAutoExposure($0) }
        ))
        .toggleStyle(.switch)
        .accessibilityLabel("Auto Exposure")
        .help("Auto Exposure controls exposure, gain and backlight compensation")
    }

    @ViewBuilder
    private func autoToggle(for control: UVCControl) -> some View {
        switch control {
        case .exposureAbsolute, .gain, .backlightCompensation:
            let managed = UVCAutoControl.autoExposure.managedControls
            if viewModel.autoExposureSupported && quickControls.first(where: managed.contains) == control {
                exposureToggle
            }
        case .whiteBalanceTemperature where viewModel.whiteBalanceAutoSupported:
            Toggle("Auto", isOn: Binding(
                get: { viewModel.whiteBalanceAutoEnabled },
                set: { viewModel.setWhiteBalanceAuto($0) }
            ))
            .toggleStyle(.switch)
        case .focusAbsolute where viewModel.focusAutoSupported:
            Toggle("Auto", isOn: Binding(
                get: { viewModel.focusAutoEnabled },
                set: { viewModel.setFocusAuto($0) }
            ))
            .toggleStyle(.switch)
        default:
            EmptyView()
        }
    }
}

/// A small borderless button with a rounded-rectangle background box.
private struct CompactButton<Label: View>: View {
    let help: String
    var horizontalPadding: CGFloat = 9
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isHovered ? Color.primary.opacity(0.12) : Color.primary.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { isHovered = $0 }
    }
}
