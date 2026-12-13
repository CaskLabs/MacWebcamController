import SwiftUI

struct MainWindowView: View {
    @Environment(CameraManager.self) private var cameraManager
    @Environment(CameraViewModel.self) private var viewModel
    var openDiagnostics: () -> Void = {}

    private let defaultPreviewHeight: CGFloat = 240
    private let minimumSettingsWidth: CGFloat = 900

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                // Header
                HStack {
                    if viewModel.showingSettings {
                        Text("Settings")
                            .font(.headline)
                    } else {
                        CameraPickerView()
                        if viewModel.hasSupportedControls {
                            Button("Reset All") {
                                viewModel.resetToDefaults()
                            }
                            .keyboardShortcut("r", modifiers: .command)
                        }
                    }
                    Spacer()
                    Button {
                        openDiagnostics()
                    } label: {
                        Image(systemName: "stethoscope")
                    }
                    .help("Camera Diagnostics & Compatibility")
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    Button {
                        withAnimation { viewModel.showingSettings.toggle() }
                    } label: {
                        Image(systemName: viewModel.showingSettings ? "camera" : "gear")
                    }
                    .help(viewModel.showingSettings ? "Camera Controls" : "Settings")
                    .keyboardShortcut(",", modifiers: .command)
                }
                .padding()
                .background(.bar)

                Divider()

                if let error = viewModel.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(8)
                        .frame(maxWidth: .infinity)
                }

                if viewModel.showingSettings {
                    SettingsView(openDiagnostics: openDiagnostics)
                        .frame(width: settingsWidth(for: geometry.size.width))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if cameraManager.authorizationStatus == .denied || cameraManager.authorizationStatus == .restricted {
                    ContentUnavailableView {
                        Label("Camera Access Denied", systemImage: "camera.badge.ellipsis")
                    } description: {
                        Text("MacWebcamController needs camera access to preview video and detect connected cameras. Please grant Camera permission in System Settings.")
                    } actions: {
                        Button("Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.isLoading {
                    ProgressView("Loading camera controls…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.selectedCamera != nil {
                    VSplitView {
                        CameraPreviewView(cameraID: viewModel.selectedCamera?.id)
                            .frame(
                                minWidth: 0,
                                maxWidth: .infinity,
                                minHeight: defaultPreviewHeight,
                                idealHeight: geometry.size.height / 2,
                                maxHeight: geometry.size.height / 2
                            )
                            .background(.black)
                            .layoutPriority(1)

                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                if !viewModel.hasSupportedControls &&
                                    !viewModel.autoExposureSupported &&
                                    !viewModel.whiteBalanceAutoSupported &&
                                    !viewModel.focusAutoSupported {
                                    Text("Image controls are unavailable for this camera.")
                                        .foregroundStyle(.secondary)
                                    HStack(spacing: 8) {
                                        if viewModel.selectedCamera?.uvcDevice != nil {
                                            Button("Retry Loading Controls") {
                                                viewModel.reloadControls()
                                            }
                                        }
                                        Button("Open Camera Diagnostics") {
                                            openDiagnostics()
                                        }
                                    }
                                }
                                ControlSection(title: "Image", controls: [
                                    .brightness, .contrast, .saturation, .sharpness, .gamma
                                ])
                                ExposureSection()
                                FocusSection()
                                WhiteBalanceSection()
                                AntiFlickerSection()
                                PresetsSection()
                            }
                            .padding()
                            .frame(width: settingsWidth(for: geometry.size.width))
                            .frame(maxWidth: .infinity)
                        }
                        .scrollContentBackground(.hidden)
                    }
                } else {
                    ContentUnavailableView(
                        "No Camera Selected",
                        systemImage: "camera",
                        description: Text("Connect a USB UVC camera and select it from the menu above.")
                    )
                }
            }
        }
        .frame(minWidth: 400, minHeight: 500)
        .navigationTitle("Camera Controls")
    }

    private func settingsWidth(for availableWidth: CGFloat) -> CGFloat {
        min(availableWidth, minimumSettingsWidth)
    }
}

// MARK: - Collapsible Section

private struct CollapsibleSection<Trailing: View, Content: View>: View {
    let title: String
    @State private var isExpanded: Bool = true
    let trailing: Trailing
    let content: Content

    init(
        title: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack {
                    Text(title)
                        .font(.headline)
                    Spacer()
                    trailing
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    content
                }
                .padding(.top, 10)
            }
        }
        .padding()
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension CollapsibleSection where Trailing == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

// MARK: - Control Section

private struct ControlSection: View {
    let title: String
    let controls: [UVCControl]

    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        let visible = controls.filter { viewModel.supportedControls.contains($0) }
        if !visible.isEmpty {
            CollapsibleSection(title: title) {
                ForEach(visible) { control in
                    ControlSliderView(control: control, box: viewModel.controlBox(for: control)) { value in
                        viewModel.setValue(value, for: control)
                    }
                }
            }
        }
    }
}

// MARK: - Exposure Section (with Auto toggle)

private struct ExposureSection: View {
    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        let supported = viewModel.supportedControls
        let hasExposure = supported.contains(.exposureAbsolute)
        let hasGain = supported.contains(.gain)
        let hasBacklight = supported.contains(.backlightCompensation)
        let hasAuto = viewModel.autoExposureSupported

        if hasExposure || hasGain || hasBacklight || hasAuto {
            CollapsibleSection(title: "Exposure & Gain") {
                if hasAuto {
                    Toggle("Auto Exposure", isOn: Binding(
                        get: { viewModel.autoExposureEnabled },
                        set: { viewModel.setAutoExposure($0) }
                    ))
                }

                if hasExposure {
                    ControlSliderView(control: .exposureAbsolute, box: viewModel.controlBox(for: .exposureAbsolute)) { value in
                        viewModel.setValue(value, for: .exposureAbsolute)
                    }
                    .disabled(viewModel.autoExposureEnabled)
                    .opacity(viewModel.autoExposureEnabled ? 0.4 : 1.0)
                }

                if hasGain {
                    ControlSliderView(control: .gain, box: viewModel.controlBox(for: .gain)) { value in
                        viewModel.setValue(value, for: .gain)
                    }
                    .disabled(viewModel.autoExposureEnabled)
                    .opacity(viewModel.autoExposureEnabled ? 0.4 : 1.0)
                }

                if hasBacklight {
                    ControlSliderView(control: .backlightCompensation, box: viewModel.controlBox(for: .backlightCompensation)) { value in
                        viewModel.setValue(value, for: .backlightCompensation)
                    }
                    .disabled(viewModel.autoExposureEnabled)
                    .opacity(viewModel.autoExposureEnabled ? 0.4 : 1.0)
                }
            }
        }
    }
}

// MARK: - White Balance Section (with Auto toggle)

private struct WhiteBalanceSection: View {
    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        let hasWB = viewModel.supportedControls.contains(.whiteBalanceTemperature)
        let hasAuto = viewModel.whiteBalanceAutoSupported

        if hasWB || hasAuto {
            CollapsibleSection(title: "White Balance") {
                if hasAuto {
                    Toggle("Auto White Balance", isOn: Binding(
                        get: { viewModel.whiteBalanceAutoEnabled },
                        set: { viewModel.setWhiteBalanceAuto($0) }
                    ))
                }

                if hasWB {
                    ControlSliderView(control: .whiteBalanceTemperature, box: viewModel.controlBox(for: .whiteBalanceTemperature)) { value in
                        viewModel.setValue(value, for: .whiteBalanceTemperature)
                    }
                    .disabled(viewModel.whiteBalanceAutoEnabled)
                    .opacity(viewModel.whiteBalanceAutoEnabled ? 0.4 : 1.0)
                }
            }
        }
    }
}

// MARK: - Focus Section (with Auto toggle)

private struct FocusSection: View {
    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        let hasFocus = viewModel.supportedControls.contains(.focusAbsolute)
        let hasAuto = viewModel.focusAutoSupported

        if hasFocus || hasAuto {
            CollapsibleSection(title: "Focus") {
                if hasAuto {
                    Toggle("Auto Focus", isOn: Binding(
                        get: { viewModel.focusAutoEnabled },
                        set: { viewModel.setFocusAuto($0) }
                    ))
                }

                if hasFocus {
                    ControlSliderView(control: .focusAbsolute, box: viewModel.controlBox(for: .focusAbsolute)) { value in
                        viewModel.setValue(value, for: .focusAbsolute)
                    }
                    .disabled(viewModel.focusAutoEnabled)
                    .opacity(viewModel.focusAutoEnabled ? 0.4 : 1.0)
                }
            }
        }
    }
}

// MARK: - Anti-Flicker (Powerline Frequency) Section

private struct AntiFlickerSection: View {
    @Environment(CameraViewModel.self) private var viewModel

    private let options: [(label: String, value: Int)] = [
        ("Disabled", 0), ("50 Hz", 1), ("60 Hz", 2)
    ]

    var body: some View {
        if viewModel.supportedControls.contains(.powerlineFrequency) {
            let state = viewModel.controlBox(for: .powerlineFrequency).state
            CollapsibleSection(title: "Anti-Flicker") {
                HStack(spacing: 6) {
                    ForEach(options, id: \.value) { option in
                        Button(option.label) {
                            viewModel.setValue(option.value, for: .powerlineFrequency)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(state.currentValue == option.value ? Color.white : Color.primary)
                        .background(
                            state.currentValue == option.value ? Color.accentColor : Color.secondary.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Presets Section

private struct PresetsSection: View {
    @Environment(CameraViewModel.self) private var viewModel
    @State private var newPresetName: String = ""
    @State private var showingNameField: Bool = false

    var body: some View {
        CollapsibleSection(
            title: "Presets",
            trailing: {
                Button {
                    showingNameField.toggle()
                    newPresetName = ""
                } label: {
                    Image(systemName: "plus")
                        .imageScale(.small)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            },
            content: {
                if showingNameField {
                    HStack {
                        TextField("Preset name", text: $newPresetName)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { savePreset() }

                        Button("Save") { savePreset() }
                            .disabled(newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)

                        Button("Cancel") {
                            showingNameField = false
                            newPresetName = ""
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }

                if viewModel.presets.isEmpty && !showingNameField {
                    Text("No saved presets.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    PresetList(
                        presets: viewModel.presets,
                        onApply: { viewModel.applyPreset($0) },
                        onUpdate: { viewModel.updatePreset($0) },
                        onDelete: { viewModel.deletePreset($0) }
                    )
                }
            }
        )
    }

    private func savePreset() {
        let name = newPresetName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        viewModel.savePreset(name: name)
        showingNameField = false
        newPresetName = ""
    }
}

// MARK: - Preset Row

private struct PresetRow: View {
    let name: String
    let onApply: () -> Void
    let onUpdate: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack {
            Text(name)
                .lineLimit(1)
            Spacer()
            Button("Apply", action: onApply)
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
            Button("Update", action: onUpdate)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            Button("Delete", action: onDelete)
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Preset List

private struct PresetList: View {
    let presets: [CameraPreset]
    let onApply: (CameraPreset) -> Void
    let onUpdate: (CameraPreset) -> Void
    let onDelete: (CameraPreset) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(presets, id: \CameraPreset.id) { preset in
                PresetRow(
                    name: preset.name,
                    onApply: { onApply(preset) },
                    onUpdate: { onUpdate(preset) },
                    onDelete: { onDelete(preset) }
                )
            }
        }
    }
}
