import SwiftUI
import ServiceManagement

// MARK: - Appearance Preference

enum AppearanceMode: String, CaseIterable {
    case system = "System"
    case light  = "Light"
    case dark   = "Dark"

    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light:  NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:   NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    let openDiagnostics: () -> Void
    var openAutomation: () -> Void = {}
    @Environment(AppTextSize.self) private var textSize
    @Environment(CameraViewModel.self) private var model
    @AppStorage("appearanceMode") private var appearanceRaw: String = AppearanceMode.system.rawValue
    @AppStorage("showPreviewInMenuBar") private var showPreviewInMenuBar = false
    @AppStorage(AutomationURLScheme.urlSchemeEnabledDefaultsKey) private var urlSchemeEnabled = true
    @State private var launchAtLogin: Bool = false

    private var appearance: AppearanceMode {
        AppearanceMode(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        Form {
            Section("Appearance") {
                HStack(spacing: 6) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Button(mode.rawValue) {
                            appearanceRaw = mode.rawValue
                            mode.apply()
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(appearance == mode ? Color.white : Color.primary)
                        .background(
                            appearance == mode ? Color.accentColor : Color.secondary.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                    }
                }
                HStack {
                    Text("Text Size")
                    Spacer()
                    Button("Decrease Text Size", systemImage: "minus", action: textSize.decrease)
                        .disabled(!textSize.canDecrease)
                        .help("Decrease text size (⌘−)")
                    Text("\(textSize.points) pt")
                        .monospacedDigit()
                        .accessibilityLabel("Text size, \(textSize.points) points")
                    Button("Increase Text Size", systemImage: "plus", action: textSize.increase)
                        .disabled(!textSize.canIncrease)
                        .help("Increase text size (⌘+)")
                    Button("Reset Text Size", systemImage: "arrow.counterclockwise", action: textSize.reset)
                        .disabled(textSize.points == AppTextSize.defaultPoints)
                        .help("Reset text size to \(AppTextSize.defaultPoints) pt (⌘0)")
                }
                .labelStyle(.iconOnly)
            }

            Section("General") {
                Toggle("Enable On-Demand Preview in Menu Bar", isOn: $showPreviewInMenuBar)

                Toggle("Launch at Login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        setLaunchAtLogin(enabled)
                    }
            }
            PresetSyncSettings().id(model.selectedCameraID)

            Section("Automation & Integrations") {
                Toggle("Enable URL Scheme (macwebcamcontroller://)", isOn: $urlSchemeEnabled)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Configure Apple Shortcuts, global keyboard shortcuts, the mwc CLI, Stream Deck & Raycast packs, and the macOS Presets Widget.")
                        .foregroundStyle(.secondary)
                    Button("Open Automation & Integrations…", systemImage: "bolt.horizontal.circle", action: openAutomation)
                        .help("Open Automation & Integrations (⇧⌘A)")
                }
            }

            Section("Diagnostics & Compatibility") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Inspect camera controls, video formats and USB status, or export a diagnostic report.")
                        .foregroundStyle(.secondary)
                    Button("Open Diagnostics…", systemImage: "stethoscope", action: openDiagnostics)
                        .help("Open Camera Diagnostics (⇧⌘D)")
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            appearance.apply()
        }
    }

    private func setLaunchAtLogin(_ enable: Bool) {
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            print("[Settings] Launch at login failed: \(error)")
            // Revert toggle if it failed
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}

private struct PresetSyncSettings: View {
    @Environment(CameraViewModel.self) private var model
    @State private var automatic = true
    @State private var fileError: String?

    private var sync: PresetSync { model.presetSync }

    private var mode: Binding<Bool> {
        Binding(
            get: { sync.link == nil ? automatic : sync.isAutomatic },
            set: { value in
                automatic = value
                if sync.link != nil { sync.setAutomatic(value) }
            }
        )
    }

    var body: some View {
        Section("Preset Sync") {
            if let camera = model.selectedCamera {
                LabeledContent("Camera", value: camera.name)
                Picker("Sync", selection: mode) {
                    Text("Automatic").tag(true)
                    Text("Manual").tag(false)
                }
                .pickerStyle(.segmented)
                .disabled(sync.isSyncing)
                Text(mode.wrappedValue
                     ? "Checks when presets or the shared file change, when you select this camera and when you return to the app."
                     : "After linking, presets sync only when you click Sync Now.")
                    .foregroundStyle(.secondary)
                if let link = sync.link {
                    LabeledContent("Shared file") {
                        Button(link.url.lastPathComponent) {
                            NSWorkspace.shared.activateFileViewerSelecting([link.url])
                        }
                        .buttonStyle(.link)
                        .lineLimit(1)
                        .help(link.url.path)
                    }
                    if sync.isSyncing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Syncing…")
                        }
                    } else if let checked = link.lastChecked {
                        LabeledContent("Last file check", value: checked.formatted(date: .abbreviated, time: .standard))
                    }
                    if let error = sync.error {
                        Text(error).foregroundStyle(.red)
                    }
                    HStack {
                        Button("Sync Now") { sync.refresh() }
                        Spacer()
                        Button("Disconnect") { sync.disconnect() }
                            .help("Keep both copies and stop syncing")
                    }
                    .disabled(sync.isSyncing)
                } else {
                    Text("Presets are local. Create a file in iCloud Drive and link it on your other Mac, or choose another shared folder.")
                        .foregroundStyle(.secondary)
                    PresetFileButtons(fileError: $fileError, sync: true, automatic: automatic)
                }
                if let fileError {
                    Text(fileError).foregroundStyle(.red)
                }
            } else {
                Text("Select a camera to set up preset sync.").foregroundStyle(.secondary)
            }
        }
        .onChange(of: sync.link?.url) { fileError = nil }
    }
}
