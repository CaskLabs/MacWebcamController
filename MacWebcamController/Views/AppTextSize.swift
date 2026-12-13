import AppKit
import SwiftUI

/// Shared by the independently hosted windows and the menu bar popover.
@MainActor
@Observable
final class AppTextSize {
    static let defaultPoints = 13
    static let range = 11...20
    private static let key = "appTextSize"
    private let defaults: UserDefaults
    private(set) var points: Int

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.integer(forKey: Self.key)
        points = Self.range.contains(stored) ? stored : Self.defaultPoints
    }

    var size: CGFloat { CGFloat(points) }
    var scale: CGFloat { size / CGFloat(Self.defaultPoints) }
    var canIncrease: Bool { points < Self.range.upperBound }
    var canDecrease: Bool { points > Self.range.lowerBound }

    func increase() { set(points + 1) }
    func decrease() { set(points - 1) }
    func reset() { set(Self.defaultPoints) }

    private func set(_ value: Int) {
        guard Self.range.contains(value), value != points else { return }
        points = value
        defaults.set(value, forKey: Self.key)
    }
}

/// macOS bordered buttons set their own font unless it is applied to the label.
struct AppButtonStyle: PrimitiveButtonStyle {
    @Environment(AppTextSize.self) private var textSize
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        let button = Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
                .font(.system(size: textSize.size))
                .frame(minHeight: textSize.size + 2)
        }
        if prominent {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

private struct AppTextStyle: ViewModifier {
    let textSize: AppTextSize

    func body(content: Content) -> some View {
        content
            .buttonStyle(AppButtonStyle())
            .environment(textSize)
            .font(.system(size: textSize.size))
    }
}

extension View {
    func appTextSize(_ textSize: AppTextSize) -> some View {
        modifier(AppTextStyle(textSize: textSize))
    }
}
