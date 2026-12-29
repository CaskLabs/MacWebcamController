import AppKit
import SwiftUI

/// Dedicated settings window / view for macOS Integration & Automation:
/// Global shortcuts, Apple Shortcuts (App Intents), URL scheme, `mwc` CLI,
/// Stream Deck & Raycast export packs, and the macOS Presets Widget.
struct AutomationSettingsView: View {
    @Environment(CameraViewModel.self) private var viewModel
    @Environment(GlobalShortcutStore.self) private var shortcutStore
    @AppStorage(AutomationURLScheme.urlSchemeEnabledDefaultsKey) private var urlSchemeEnabled = true

    let ipcRunning: Bool
    let ipcSocketPath: String
    let onRefreshWidget: () -> Void

    @State private var cliStatus: CLIInstallationStatus = CLIInstaller.status()
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false

    var body: some View {
        VStack(spacing: 0) {
            if let feedbackMessage {
                HStack(spacing: 8) {
                    Image(systemName: feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(feedbackIsError ? Color.red : Color.green)
                    Text(feedbackMessage)
                    Spacer()
                    Button {
                        self.feedbackMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .imageScale(.small)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background((feedbackIsError ? Color.red : Color.green).opacity(0.1))

                Divider()
            }

            Form {
                CameraRulesSection().id(viewModel.selectedCameraID)
                shortcutsSection
                globalHotKeysSection
                cliSection
                urlSchemeSection
                integrationsSection
                widgetSection
            }
            .formStyle(.grouped)
        }
        .frame(minWidth: 560, minHeight: 540)
        .onAppear {
            cliStatus = CLIInstaller.status()
        }
    }

    // MARK: - Apple Shortcuts

    private var shortcutsSection: some View {
        Section("Apple Shortcuts (App Intents)") {
            VStack(alignment: .leading, spacing: 8) {
                Text("MacWebcamController exposes native actions to macOS Shortcuts and Spotlight, including Apply Preset, Cycle Preset, Set/Adjust/Get Control, Auto Modes, Auto Adjust & Lock, Reset, Undo, Redo, and Camera Selection.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open Shortcuts App", systemImage: "square.stack.3d.up") {
                        if let url = URL(string: "shortcuts://") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Spacer()
                    Text("12 native actions available")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Global Keyboard Shortcuts

    private var globalHotKeysSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Assign system-wide keyboard shortcuts to trigger camera actions from any app. Per-camera preset shortcuts (⌃⌥⌘1–9) are configured directly in each preset's editor.")
                    .foregroundStyle(.secondary)
            }

            ForEach(GlobalShortcutAction.allCases) { action in
                let binding = shortcutStore.binding(for: action)
                let conflictWarning = presetConflictWarning(for: binding)
                HStack {
                    Label(action.title, systemImage: action.systemImage)
                    Spacer()
                    ShortcutRecorderButton(
                        binding: binding,
                        isUnavailable: shortcutStore.unavailableActions.contains(action),
                        conflictWarning: conflictWarning
                    ) { newBinding in
                        shortcutStore.setBinding(newBinding, for: action)
                    }
                }
            }

            if !shortcutStore.bindings.isEmpty {
                HStack {
                    Spacer()
                    Button("Clear All Global Action Shortcuts", role: .destructive) {
                        shortcutStore.clearAll()
                        showFeedback("Cleared all global action shortcuts.", isError: false)
                    }
                }
            }
        } header: {
            Text("Global Keyboard Shortcuts")
        }
    }

    // MARK: - Command-Line Tool (`mwc`)

    private var cliSection: some View {
        Section("Command-Line Tool (mwc)") {
            LabeledContent("Local IPC Bridge") {
                HStack(spacing: 6) {
                    Circle()
                        .fill(ipcRunning ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(ipcRunning ? "Active (local Unix socket)" : "Inactive (CLI uses direct USB mode)")
                }
            }
            .help(ipcSocketPath)

            LabeledContent("CLI Installation") {
                if cliStatus.isInstalledInUsrLocalBin {
                    Label("Installed at /usr/local/bin/mwc", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else if cliStatus.isInstalledInUserLocalBin {
                    Label("Installed at ~/.local/bin/mwc", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Text("Not linked on PATH")
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button("Install to ~/.local/bin/mwc") {
                    installCLI(to: CLIInstaller.userLocalBinPath)
                }
                .disabled(cliStatus.bundledBinaryURL == nil)

                Button("Install to /usr/local/bin/mwc") {
                    installCLI(to: CLIInstaller.usrLocalBinPath)
                }
                .disabled(cliStatus.bundledBinaryURL == nil)

                Spacer()

                Button("Copy Install Command", systemImage: "doc.on.doc") {
                    copyToPasteboard(cliStatus.preferredManualInstallCommand)
                    showFeedback("Copied symlink command for Terminal.", isError: false)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Quick Examples")
                    .fontWeight(.medium)
                CopyableCommandRow(command: "mwc cameras list", onCopy: copyCommand)
                CopyableCommandRow(command: "mwc controls list --json", onCopy: copyCommand)
                CopyableCommandRow(command: "mwc set brightness 75", onCopy: copyCommand)
                CopyableCommandRow(command: samplePresetCLICommand, onCopy: copyCommand)
                CopyableCommandRow(command: "mwc auto-lock", onCopy: copyCommand)
                CopyableCommandRow(command: "mwc reset", onCopy: copyCommand)
            }
        }
    }

    // MARK: - Custom URL Scheme

    private var urlSchemeSection: some View {
        Section("Custom URL Scheme (macwebcamcontroller://)") {
            Toggle("Enable URL Scheme Automation", isOn: $urlSchemeEnabled)
            Text("When enabled, external tools (Stream Deck, Raycast, BetterTouchTool, Apple Shortcuts, or `open -g`) can trigger presets and UVC adjustments in the background without stealing window focus.")
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                CopyableCommandRow(command: samplePresetURL, onCopy: copyURL)
                CopyableCommandRow(command: "macwebcamcontroller://preset/cycle?favorites=true", onCopy: copyURL)
                CopyableCommandRow(command: "macwebcamcontroller://control/set?control=brightness&value=+10", onCopy: copyURL)
                CopyableCommandRow(command: "macwebcamcontroller://auto-lock", onCopy: copyURL)
                CopyableCommandRow(command: "macwebcamcontroller://reset", onCopy: copyURL)
            }
        }
    }

    // MARK: - Stream Deck & Raycast

    private var integrationsSection: some View {
        Section("Stream Deck & Raycast Integrations") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Export ready-to-use script packs tailored to your current camera presets. Scripts automatically use the `mwc` CLI and fall back to the URL scheme.")
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button("Export Raycast Script Pack…", systemImage: "bolt.horizontal") {
                        exportPack(kind: .raycast)
                    }
                    Button("Export Stream Deck Helper Pack…", systemImage: "square.grid.3x2") {
                        exportPack(kind: .streamDeck)
                    }
                }

                if !viewModel.presets.isEmpty {
                    Divider()
                    Text("Preset Quick Links (\(viewModel.selectedCamera?.name ?? "Selected Camera"))")
                        .fontWeight(.medium)
                    ForEach(viewModel.presets) { preset in
                        HStack(spacing: 8) {
                            Image(systemName: preset.icon ?? "camera")
                                .foregroundStyle(.secondary)
                            Text(preset.name)
                                .lineLimit(1)
                            Spacer()
                            Button("Copy URL") {
                                copyURL(AutomationCommandFormatter.urlString(
                                    for: preset,
                                    cameraName: viewModel.selectedCamera?.name
                                ))
                            }
                            Button("Copy CLI") {
                                copyCommand(AutomationCommandFormatter.cliCommand(
                                    for: preset,
                                    cameraName: viewModel.selectedCamera?.name
                                ))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - macOS Widget

    private var widgetSection: some View {
        Section("macOS Presets Widget") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Add the \"Camera Presets\" widget to your macOS Desktop or Notification Center to switch presets, cycle favorites, or trigger Auto Adjust & Lock with one click.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Refresh Widget Now", systemImage: "arrow.clockwise") {
                        onRefreshWidget()
                        showFeedback("Updated widget preset snapshot.", isError: false)
                    }
                    Spacer()
                    Text("\(viewModel.presets.count) preset\(viewModel.presets.count == 1 ? "" : "s") synced")
                        .foregroundStyle(.secondary)
                }
                Text("Note: macOS requires a signed build (for example, signing with your personal Apple ID in Xcode) to register WidgetKit extensions with Notification Center.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Helpers

    private var samplePresetCLICommand: String {
        if let first = viewModel.presets.first {
            return AutomationCommandFormatter.cliCommand(for: first)
        }
        return "mwc preset apply \"Meeting\""
    }

    private var samplePresetURL: String {
        if let first = viewModel.presets.first {
            return AutomationCommandFormatter.urlString(for: first)
        }
        return "macwebcamcontroller://preset/apply?name=Meeting"
    }

    private func presetConflictWarning(for binding: GlobalShortcutBinding?) -> String? {
        guard let slot = binding?.matchingPresetShortcutSlot,
              let preset = viewModel.presets.first(where: { $0.shortcut == slot }) else {
            return nil
        }
        return "Conflicts with preset shortcut ⌃⌥⌘\(slot) (\"\(preset.name)\")."
    }

    private func installCLI(to destination: String) {
        do {
            let installedPath = try CLIInstaller.installSymlink(to: destination)
            cliStatus = CLIInstaller.status()
            showFeedback("Installed 'mwc' symlink at \(installedPath).", isError: false)
        } catch {
            cliStatus = CLIInstaller.status()
            if destination == CLIInstaller.usrLocalBinPath {
                copyToPasteboard(cliStatus.preferredManualInstallCommand)
                showFeedback(
                    "Administrator permission required for /usr/local/bin. Copied sudo command to clipboard — paste it in Terminal, or install to ~/.local/bin/mwc.",
                    isError: true
                )
            } else {
                showFeedback(error.localizedDescription, isError: true)
            }
        }
    }

    private enum PackKind {
        case raycast
        case streamDeck
    }

    private func exportPack(kind: PackKind) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = kind == .raycast
            ? "Choose a folder to export Raycast Script Commands. Then add that folder in Raycast → Settings → Extensions → Script Commands."
            : "Choose a folder to export Elgato Stream Deck launcher scripts and setup instructions."

        guard panel.runModal() == .OK, let baseURL = panel.url else { return }
        let folderName = kind == .raycast
            ? "MacWebcamController-Raycast-Scripts"
            : "MacWebcamController-StreamDeck-Pack"
        let targetDir = baseURL.appendingPathComponent(folderName, isDirectory: true)
        let files = kind == .raycast
            ? IntegrationPackExporter.generateRaycastPack(
                presets: viewModel.presets,
                cameraName: viewModel.selectedCamera?.name
            )
            : IntegrationPackExporter.generateStreamDeckPack(
                presets: viewModel.presets,
                cameraName: viewModel.selectedCamera?.name
            )
        do {
            try IntegrationPackExporter.write(files, to: targetDir)
            NSWorkspace.shared.activateFileViewerSelecting([targetDir])
            showFeedback("Exported \(files.count) files to \(folderName).", isError: false)
        } catch {
            showFeedback("Export failed: \(error.localizedDescription)", isError: true)
        }
    }

    private func copyCommand(_ text: String) {
        copyToPasteboard(text)
        showFeedback("Copied CLI command to clipboard.", isError: false)
    }

    private func copyURL(_ text: String) {
        copyToPasteboard(text)
        showFeedback("Copied automation URL to clipboard.", isError: false)
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func showFeedback(_ message: String, isError: Bool) {
        feedbackMessage = message
        feedbackIsError = isError
    }
}

private struct CopyableCommandRow: View {
    let command: String
    let onCopy: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .monospaced()
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            Button {
                onCopy(command)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy to clipboard")
            .accessibilityLabel("Copy \(command)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }
}
