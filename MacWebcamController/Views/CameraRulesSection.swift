import SwiftUI
import UniformTypeIdentifiers

struct CameraRulesSection: View {
    @Environment(CameraViewModel.self) private var model
    @State private var editing: CameraRule?

    private var engine: CameraRuleEngine { model.ruleEngine }
    private var presets: [CameraPreset] { model.presets.filter { model.canApply($0) } }

    var body: some View {
        Section("App Rules & Schedules") {
            if let camera = model.selectedCamera, camera.uvcDevice != nil {
                HStack {
                    Label(camera.name, systemImage: "video")
                    Spacer()
                    if let match = engine.current, let preset = presets.first(where: { $0.id == match.rule.presetID }) {
                        Label(preset.name, systemImage: "bolt.fill")
                            .foregroundStyle(.secondary)
                            .help("Current rule target")
                    }
                }
                Text("The frontmost app takes priority. Otherwise, the latest schedule today applies. Manual changes last until the next trigger.")
                    .foregroundStyle(.secondary)
                ForEach(engine.settings.rules) { rule in
                    row(rule)
                }
                if let preset = presets.first {
                    HStack {
                        Button("Add App Rule…", systemImage: "app.badge.plus") {
                            editing = CameraRule(trigger: .application(bundleID: "", name: ""), presetID: preset.id)
                        }
                        Button("Add Schedule…", systemImage: "calendar.badge.plus") {
                            editing = CameraRule(trigger: .schedule(weekdays: Set(1...7), minute: 540), presetID: preset.id)
                        }
                    }
                } else {
                    Text("Save a compatible preset for this camera to add a rule.").foregroundStyle(.secondary)
                }
            } else {
                Text("Select a USB camera with adjustable controls to configure automation.")
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(item: $editing) { rule in
            CameraRuleEditor(rule: rule, presets: presets, existing: engine.settings.rules) { edited in
                change { config in
                    if let index = config.rules.firstIndex(where: { $0.id == edited.id }) {
                        config.rules[index] = edited
                    } else {
                        config.rules.append(edited)
                    }
                }
            }
        }

        if model.selectedCamera?.uvcDevice != nil {
            Section("Camera Watchdog") {
                Toggle("Restore changed camera settings", isOn: Binding(
                    get: { engine.settings.watchdog },
                    set: { enabled in change { $0.watchdog = enabled } }
                ))
                Text("Checks this camera every 15 seconds and after wake. Restores manual settings and auto modes changed by other apps.")
                    .foregroundStyle(.secondary)
                if engine.settings.watchdog {
                    HStack {
                        Text(engine.checking ? "Checking…" : engine.watchdogStatus ?? "Waiting for first check…")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Check Now") { Task { await engine.checkCamera() } }
                            .disabled(engine.checking || model.isLoading || model.isAutoLocking)
                    }
                }
            }
        }
    }

    private func change(_ update: (inout CameraRules) -> Void) {
        var config = engine.settings
        update(&config)
        engine.update(config)
    }

    private func row(_ rule: CameraRule) -> some View {
        let preset = presets.first { $0.id == rule.presetID }
        return HStack(spacing: 12) {
            Image(systemName: rule.trigger.symbol)
                .foregroundStyle(engine.current?.rule.id == rule.id ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.trigger.title)
                Text(preset?.name ?? "Preset unavailable")
                    .foregroundStyle(preset == nil ? Color.orange : Color.secondary)
                    .font(.callout)
            }
            Spacer()
            Toggle("Enable \(rule.trigger.title)", isOn: Binding(
                get: { rule.enabled },
                set: { enabled in
                    change { config in
                        if let index = config.rules.firstIndex(where: { $0.id == rule.id }) {
                            config.rules[index].enabled = enabled
                        }
                    }
                }
            )).labelsHidden().toggleStyle(.switch)
            Button("Edit…") { editing = rule }
            Button("Delete rule", systemImage: "trash", role: .destructive) {
                change { $0.rules.removeAll { $0.id == rule.id } }
            }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }
}

private extension CameraRule.Trigger {
    var symbol: String {
        switch self {
        case .application: "app"
        case .schedule: "clock"
        }
    }

    static var week: [Int] {
        let start = Calendar.current.firstWeekday
        return (0..<7).map { (start - 1 + $0) % 7 + 1 }
    }

    static func time(_ minute: Int) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0,
                              of: Date(timeIntervalSinceReferenceDate: 0)) ?? Date()
    }

    var title: String {
        switch self {
        case let .application(_, name): return name
        case let .schedule(days, minute):
            let labels = Calendar.current.shortStandaloneWeekdaySymbols
            let repeatDays = days.count == 7 ? "Every day" :
                Self.week.filter { days.contains($0) }.map { labels[$0 - 1] }.joined(separator: ", ")
            return "\(repeatDays) · \(Self.time(minute).formatted(date: .omitted, time: .shortened))"
        }
    }
}

private struct CameraRuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var rule: CameraRule
    let presets: [CameraPreset]
    let existing: [CameraRule]
    let save: (CameraRule) -> Void
    @State private var appError: String?

    private var conflict: Bool {
        existing.contains { $0.id != rule.id && $0.trigger.overlaps(rule.trigger) }
    }

    private var incomplete: Bool {
        switch rule.trigger {
        case let .application(id, _): id.isEmpty
        case let .schedule(days, _): days.isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Form {
                switch rule.trigger {
                case let .application(id, name):
                    LabeledContent("Frontmost app") {
                        Button(name.isEmpty ? "Choose App…" : "\(name)…", action: chooseApplication)
                            .help(id.isEmpty ? "Select an installed app" : id)
                    }
                    if let appError { Text(appError).foregroundStyle(.red) }
                case let .schedule(days, minute):
                    DatePicker("Start time", selection: Binding(
                        get: { CameraRule.Trigger.time(minute) },
                        set: { date in
                            let calendar = Calendar.current
                            let value = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
                            rule.trigger = .schedule(weekdays: days, minute: value)
                        }
                    ), displayedComponents: .hourAndMinute)
                    HStack {
                        ForEach(CameraRule.Trigger.week, id: \.self) { day in
                            Toggle(Calendar.current.shortStandaloneWeekdaySymbols[day - 1], isOn: Binding(
                                get: { days.contains(day) },
                                set: { enabled in
                                    var updated = days
                                    if enabled { updated.insert(day) } else { updated.remove(day) }
                                    rule.trigger = .schedule(weekdays: updated, minute: minute)
                                }
                            )).toggleStyle(.button).accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                        }
                    }
                }
                Picker("Apply preset", selection: $rule.presetID) {
                    if !presets.contains(where: { $0.id == rule.presetID }) {
                        Text("Preset unavailable").tag(rule.presetID)
                    }
                    ForEach(presets) { preset in Text(preset.name).tag(preset.id) }
                }
                if conflict { Text("Another rule already uses this app or start time.").foregroundStyle(.orange) }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(rule); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(incomplete || conflict || !presets.contains(where: { $0.id == rule.presetID }))
            }.padding([.horizontal, .bottom])
        }
        .frame(width: 520, height: 300)
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(filePath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else {
            appError = "Choose an application with a bundle identifier."
            return
        }
        appError = nil
        rule.trigger = .application(bundleID: id, name: url.deletingPathExtension().lastPathComponent)
    }
}
