import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Widget Configuration Intent

struct PresetsWidgetConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Camera Presets"
    static let description = IntentDescription("Choose which presets appear in the MacWebcamController widget.")

    @Parameter(title: "Favorites Only", default: false)
    var favoritesOnly: Bool
}

// MARK: - Timeline Entry & Provider

struct PresetsWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetPresetSnapshot
    let favoritesOnly: Bool
}

struct PresetsWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PresetsWidgetEntry {
        PresetsWidgetEntry(date: Date(), snapshot: .placeholder, favoritesOnly: false)
    }

    func snapshot(
        for configuration: PresetsWidgetConfigurationIntent,
        in context: Context
    ) async -> PresetsWidgetEntry {
        let snapshot = WidgetSnapshotStore.load() ?? .placeholder
        return PresetsWidgetEntry(date: Date(), snapshot: snapshot, favoritesOnly: configuration.favoritesOnly)
    }

    func timeline(
        for configuration: PresetsWidgetConfigurationIntent,
        in context: Context
    ) async -> Timeline<PresetsWidgetEntry> {
        let snapshot = WidgetSnapshotStore.load() ?? WidgetPresetSnapshot(
            updatedAt: Date(),
            cameraID: nil,
            cameraName: nil,
            hasAnyAutoModeSupported: false,
            presets: []
        )
        let entry = PresetsWidgetEntry(date: Date(), snapshot: snapshot, favoritesOnly: configuration.favoritesOnly)
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }
}

// MARK: - Widget View

struct PresetsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PresetsWidgetEntry

    private var visiblePresets: [WidgetPresetItem] {
        let base = entry.favoritesOnly
            ? entry.snapshot.presets.filter(\.favorite)
            : entry.snapshot.presets
        let limit: Int
        switch family {
        case .systemSmall:  limit = 2
        case .systemMedium: limit = 4
        case .systemLarge:  limit = 6
        default:            limit = 4
        }
        return Array(base.prefix(limit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if visiblePresets.isEmpty {
                emptyState
            } else {
                presetsContent
            }
            if family != .systemSmall {
                Spacer(minLength: 0)
                quickActionsFooter
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "macwebcamcontroller://open/controls"))
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "camera.fill")
                .foregroundStyle(.tint)
            Text(entry.snapshot.cameraName ?? "MacWebcamController")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            if entry.favoritesOnly {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .foregroundStyle(.yellow)
            }
        }
    }

    @ViewBuilder
    private var presetsContent: some View {
        switch family {
        case .systemSmall:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(visiblePresets) { preset in
                    presetLink(preset, compact: true)
                }
            }
        case .systemMedium:
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(visiblePresets) { preset in
                    presetLink(preset, compact: false)
                }
            }
        default:
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(visiblePresets) { preset in
                    presetLink(preset, compact: false)
                }
            }
        }
    }

    private func presetLink(_ preset: WidgetPresetItem, compact: Bool) -> some View {
        let destination = URL(string: preset.applyURL) ?? URL(string: "macwebcamcontroller://open/controls")!
        let tintColor = color(for: preset.tint)
        return Link(destination: destination) {
            HStack(spacing: 6) {
                Image(systemName: preset.icon)
                    .font(compact ? .caption : .callout)
                    .foregroundStyle(tintColor)
                Text(preset.name)
                    .font(compact ? .caption.weight(.medium) : .callout.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if preset.isActive {
                    Image(systemName: preset.isModified ? "circle.dotted" : "checkmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tintColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, compact ? 6 : 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(preset.isActive ? tintColor.opacity(0.18) : Color.primary.opacity(0.06))
            )
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.favoritesOnly ? "No favorite presets" : "No presets saved")
                .font(.caption.weight(.medium))
            Text("Save presets in MacWebcamController to apply them with one click.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var quickActionsFooter: some View {
        HStack(spacing: 8) {
            if entry.snapshot.hasAnyAutoModeSupported,
               let autoLockURL = URL(string: "macwebcamcontroller://auto-lock") {
                Link(destination: autoLockURL) {
                    Label("Auto-Lock", systemImage: "lock.rotation")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
            }
            if let cycleURL = URL(string: "macwebcamcontroller://preset/cycle?favorites=true") {
                Link(destination: cycleURL) {
                    Label("Cycle", systemImage: "arrow.trianglehead.2.clockwise")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
            }
            Spacer(minLength: 0)
            if let resetURL = URL(string: "macwebcamcontroller://reset") {
                Link(destination: resetURL) {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
            }
        }
    }

    private func color(for tint: String) -> Color {
        switch tint {
        case "blue":   .blue
        case "purple": .purple
        case "pink":   .pink
        case "red":    .red
        case "orange": .orange
        case "green":  .green
        case "gray":   .gray
        default:       .accentColor
        }
    }
}

// MARK: - Widget & Bundle Entry Point

struct MacWebcamPresetsWidget: Widget {
    let kind: String = WidgetSnapshotStore.widgetKind

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: PresetsWidgetConfigurationIntent.self,
            provider: PresetsWidgetProvider()
        ) { entry in
            PresetsWidgetView(entry: entry)
        }
        .configurationDisplayName("Camera Presets")
        .description("Apply webcam presets, cycle favorites, or run Auto Adjust & Lock from your desktop or Notification Center.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct MacWebcamWidgetBundle: WidgetBundle {
    var body: some Widget {
        MacWebcamPresetsWidget()
    }
}
