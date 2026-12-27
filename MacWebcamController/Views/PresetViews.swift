import AppKit
import SwiftUI
import UniformTypeIdentifiers

private extension PresetTint {
    var color: Color {
        switch self {
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .green: .green
        case .gray: .gray
        }
    }
}

struct CameraHistoryButtons: View {
    @Environment(CameraViewModel.self) private var model

    var body: some View {
        HStack(spacing: 4) {
            Button("Undo", systemImage: "arrow.uturn.backward") { model.undoCameraChange() }
                .help("Undo camera change (⌘Z)")
                .disabled(!model.canUndo)
            Button("Redo", systemImage: "arrow.uturn.forward") { model.redoCameraChange() }
                .help("Redo camera change (⇧⌘Z)")
                .disabled(!model.canRedo)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }
}

private struct PresetLabel: View {
    @Environment(CameraViewModel.self) private var model
    let preset: CameraPreset

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: preset.icon ?? "camera").foregroundStyle(preset.tint?.color ?? .accentColor)
            Text(preset.name).lineLimit(1)
            if model.activePresetID == preset.id {
                if model.activePresetModified {
                    Text("Modified").foregroundStyle(.secondary)
                } else {
                    Image(systemName: "checkmark").accessibilityLabel("Active")
                }
            }
        }
    }
}

struct QuickPresets: View {
    @Environment(CameraViewModel.self) private var model

    var body: some View {
        Menu {
            ForEach(model.presets) { preset in
                Button { model.applyPreset(preset) } label: { PresetLabel(preset: preset) }
                    .disabled(!model.canApply(preset))
            }
        } label: {
            if let active = model.activePreset {
                PresetLabel(preset: active)
            } else {
                Label("Apply Preset", systemImage: "slider.horizontal.3")
            }
        }
        let favorites = model.presets.filter { $0.favorite == true }
        if !favorites.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(favorites) { preset in
                        Button { model.applyPreset(preset) } label: { PresetLabel(preset: preset) }
                            .disabled(!model.canApply(preset))
                    }
                }
                .padding(.vertical, 3)
            }
        }
    }
}

struct PresetsSection: View {
    @Environment(CameraViewModel.self) private var model
    @Environment(AppTextSize.self) private var textSize
    @State private var draft: CameraPreset?
    @State private var deleting: CameraPreset?
    @State private var fileError: String?
    @State private var expanded = true

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { expanded.toggle() } label: {
                    Label("Presets", systemImage: expanded ? "chevron.down" : "chevron.right").fontWeight(.semibold)
                }
                .buttonStyle(.plain)
                Spacer()
                Menu {
                    PresetFileButtons(fileError: $fileError)
                } label: { Image(systemName: "ellipsis.circle") }
                .fixedSize()
                .accessibilityLabel("Import or export presets")
                Button("New Preset", systemImage: "plus") {
                    draft = CameraPreset(name: "", values: [:])
                }
                .labelStyle(.iconOnly)
                .disabled(model.availableGroups.isEmpty)
            }
            if model.presetSync.error != nil {
                Button("Preset sync needs attention. Open Settings…") { model.showingSettings = true }
                    .buttonStyle(.link)
            }
            if expanded {
                if model.presets.isEmpty {
                    Text("Save current settings with +").foregroundStyle(.secondary)
                }
                ForEach(model.presets) { preset in
                    row(preset)
                }
            }
        }
        .padding()
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .sheet(item: $draft) { PresetEditor(draft: $0).appTextSize(textSize) }
        .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { preset in
            Button("Delete", role: .destructive) { model.storePresets(model.presets.filter { $0.id != preset.id }) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Preset File", isPresented: Binding(
            get: { fileError != nil }, set: { if !$0 { fileError = nil } }
        )) { Button("OK") {} } message: { Text(fileError ?? "") }
    }

    private func row(_ preset: CameraPreset) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .draggable(preset.id.uuidString)
                .help("Drag to reorder")
            Button { model.applyPreset(preset) } label: { PresetLabel(preset: preset) }
                .buttonStyle(.plain)
                .help("Apply \(preset.name)")
                .disabled(!model.canApply(preset))
            Spacer(minLength: 0)
            if preset.isDefault == true {
                Image(systemName: "power").help("Apply on camera selection")
            }
            if let key = preset.shortcut {
                if model.unavailableShortcuts.contains(key) {
                    Image(systemName: "exclamationmark.triangle").help("Shortcut unavailable")
                }
                Text("⌃⌥⌘\(key)")
            }
            Button {
                var copy = preset
                copy.favorite = preset.favorite != true
                model.savePreset(copy, capture: false)
            } label: {
                Image(systemName: preset.favorite == true ? "star.fill" : "star")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Favorite \(preset.name)")
            .help("Show in menu bar favorites")
            Menu {
                Button("Apply") { model.applyPreset(preset) }.disabled(!model.canApply(preset))
                Button("Edit…") { draft = preset }
                Button("Update from Camera") { model.savePreset(preset, capture: true) }
                    .disabled(model.availableGroups.allSatisfy { !preset.scope.contains($0) })
                Button("Duplicate") { model.savePreset(preset.duplicate(), capture: false) }
                Divider()
                Button("Copy Automation URL") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(
                        AutomationCommandFormatter.urlString(for: preset, cameraName: model.selectedCamera?.name),
                        forType: .string
                    )
                }
                Button("Copy CLI Command") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(
                        AutomationCommandFormatter.cliCommand(for: preset, cameraName: model.selectedCamera?.name),
                        forType: .string
                    )
                }
                Divider()
                Button("Move Up") { move(preset.id, by: -1) }.disabled(model.presets.first?.id == preset.id)
                Button("Move Down") { move(preset.id, by: 1) }.disabled(model.presets.last?.id == preset.id)
                Button("Delete…", role: .destructive) { deleting = preset }
            } label: { Image(systemName: "ellipsis") }
            .fixedSize()
            .accessibilityLabel("Actions for \(preset.name)")
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            guard let item = items.first, let id = UUID(uuidString: item),
                  let source = model.presets.firstIndex(where: { $0.id == id }),
                  let target = model.presets.firstIndex(where: { $0.id == preset.id }) else { return false }
            move(id, by: target - source)
            return true
        }
    }

    private func move(_ id: UUID, by offset: Int) {
        var items = model.presets
        guard let index = items.firstIndex(where: { $0.id == id }), items.indices.contains(index + offset) else { return }
        let preset = items.remove(at: index)
        items.insert(preset, at: index + offset)
        model.storePresets(items)
    }

}

struct PresetFileButtons: View {
    @Environment(CameraViewModel.self) private var model
    @Binding var fileError: String?
    var sync = false
    var automatic = true

    var body: some View {
        if sync {
            Button("Create Shared File…") { saveFile() }
            Button("Merge & Link Existing File…") { openFile() }
        } else {
            Button("Import JSON…") { openFile() }
            Button("Export JSON…") { saveFile() }.disabled(model.presets.isEmpty)
        }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = sync ? "Choose a shared preset file in iCloud Drive. Both libraries will be merged and kept in sync." : "Import presets into the current camera."
        let cameraID = model.selectedCameraID
        guard panel.runModal() == .OK, let url = panel.url, cameraID == model.selectedCameraID else { return }
        do {
            let items = try PresetFile.read(url)
            if sync { model.presetSync.connect(to: url, contents: items, automatic: automatic) }
            else { model.importPresets(items) }
        } catch { fileError = error.localizedDescription }
    }

    private func saveFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Camera Presets.json"
        if sync { panel.message = "Save in iCloud Drive and link this file on your other Mac to sync presets." }
        let cameraID = model.selectedCameraID
        guard panel.runModal() == .OK, let url = panel.url, cameraID == model.selectedCameraID else { return }
        do {
            guard url.standardizedFileURL != model.presetSync.link?.url.standardizedFileURL else {
                fileError = "Choose a separate backup file or use Sync Now in Settings."
                return
            }
            let items = model.presets.map(\.portable)
            try PresetFile.encode(items).write(to: url, options: .atomic)
            if sync { model.presetSync.connect(to: url, contents: items, automatic: automatic) }
        } catch { fileError = error.localizedDescription }
    }
}

struct PresetEditor: View {
    @Environment(CameraViewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: CameraPreset

    private var original: CameraPreset? { model.presets.first { $0.id == draft.id } }
    private var capture: Bool { original == nil || original?.groups != draft.groups }

    var body: some View {
        VStack {
            Text(original == nil ? "New Preset" : "Edit Preset").fontWeight(.semibold)
            Form {
                Section {
                    TextField("Name", text: $draft.name)
                    Picker("Icon", selection: Binding(
                        get: { draft.icon ?? "camera" }, set: { draft.icon = $0 }
                    )) {
                        ForEach(CameraPreset.icons, id: \.self) { icon in
                            Image(systemName: icon).tag(icon)
                        }
                    }
                    .pickerStyle(.palette)
                    Picker("Color", selection: Binding(
                        get: { draft.tint ?? .blue }, set: { draft.tint = $0 }
                    )) {
                        ForEach(PresetTint.allCases, id: \.self) { tint in
                            Image(systemName: "circle.fill").foregroundStyle(tint.color)
                                .accessibilityLabel(tint.rawValue).tag(tint)
                        }
                    }
                    .pickerStyle(.palette)
                    Toggle("Favorite", isOn: Binding(get: { draft.favorite == true }, set: { draft.favorite = $0 }))
                    Toggle("Apply when camera is selected", isOn: Binding(
                        get: { draft.isDefault == true }, set: { draft.isDefault = $0 }
                    ))
                    Picker("Global Shortcut", selection: $draft.shortcut) {
                        Text("None").tag(Int?.none)
                        ForEach(1...9, id: \.self) { key in
                            Text("⌃⌥⌘\(key)").tag(Optional(key))
                                .disabled(model.presets.contains { $0.id != draft.id && $0.shortcut == key })
                        }
                    }
                }
                Section("Capture") {
                    Toggle("All supported controls", isOn: Binding(
                        get: { draft.groups == nil },
                        set: { draft.groups = $0 ? nil : Set(model.availableGroups) }
                    ))
                    if draft.groups != nil {
                        ForEach(model.availableGroups, id: \.self) { group in
                            Toggle(group.title, isOn: Binding(
                                get: { draft.groups?.contains(group) == true },
                                set: { enabled in
                                    if enabled { draft.groups?.insert(group) }
                                    else { draft.groups?.remove(group) }
                                }
                            ))
                        }
                    }
                    if capture {
                        Text("Save captures the current values and auto modes for the selected controls.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.savePreset(draft, capture: capture)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (capture && draft.scope.isDisjoint(with: model.availableGroups)))
            }
        }
        .padding()
        .frame(width: 440, height: 520)
    }
}
