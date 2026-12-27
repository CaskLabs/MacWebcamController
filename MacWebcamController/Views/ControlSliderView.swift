import AppKit
import SwiftUI

struct ControlSliderView<Accessory: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(AppTextSize.self) private var textSize

    let control: UVCControl
    let box: ControlStateBox
    var onValueChanged: (Int) -> Void
    var isSliderDisabled: Bool
    var accessory: Accessory

    // Local state tracks the slider position immediately — no waiting for ViewModel round-trip.
    @State private var localValue: Double = 0
    @State private var isDragging = false
    @State private var lastSentValue: Int?
    @State private var lastSentTime: ContinuousClock.Instant?
    @State private var pendingValue: Int?
    @State private var throttleTask: Task<Void, Never>?

    private var state: ControlState { box.state }

    init(
        control: UVCControl,
        box: ControlStateBox,
        onValueChanged: @escaping (Int) -> Void,
        isSliderDisabled: Bool = false,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.control = control
        self.box = box
        self.onValueChanged = onValueChanged
        self.isSliderDisabled = isSliderDisabled
        self.accessory = accessory()
    }

    var body: some View {
        let currentState = state
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(control.displayName)
                Spacer()
                if currentState.isSupported && currentState.maximum > currentState.minimum {
                    EditableValueField(
                        value: Int(localValue.rounded()),
                        fontSize: textSize.size,
                        isEditable: !isSliderDisabled,
                        accessibilityLabel: "\(control.displayName) value",
                        onCommit: commitTextValue
                    )
                    .frame(width: max(66, textSize.size * 5))
                    .help("Enter a value from \(currentState.minimum) to \(currentState.maximum) in steps of \(currentState.resolution)")
                } else {
                    Text("\(Int(localValue.rounded()))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 40, alignment: .trailing)
                }
            }

            HStack(spacing: 8) {
                Group {
                    if currentState.isSupported && currentState.maximum > currentState.minimum {
                        DoubleClickSlider(
                            value: $localValue,
                            in: Double(currentState.minimum)...Double(currentState.maximum),
                            resolution: Double(max(1, currentState.resolution)),
                            accessibilityLabel: control.displayName,
                            onEditingChanged: { editing in
                                isDragging = editing
                                if !editing {
                                    // Dragging ended — flush immediately if value differs from last sent
                                    throttleTask?.cancel()
                                    throttleTask = nil
                                    pendingValue = nil
                                    let snapped = snapToValidValue(localValue)
                                    localValue = Double(snapped)
                                    if snapped != lastSentValue {
                                        lastSentValue = snapped
                                        lastSentTime = ContinuousClock.now
                                        onValueChanged(snapped)
                                    }
                                }
                            },
                            onDoubleClick: {
                                resetToDefault()
                            }
                        )
                        .onChange(of: localValue) { _, newVal in
                            guard isDragging else { return }
                            scheduleUpdate(snapToValidValue(newVal))
                        }
                        .help("Double-click to reset to the default value")
                    } else {
                        Slider(value: .constant(0))
                            .disabled(true)
                    }
                }
                .disabled(isSliderDisabled)
                .opacity(isSliderDisabled ? 0.4 : 1.0)

                accessory
            }

            if let error = currentState.error {
                Text(error)
                    .foregroundStyle(.red)
            }
        }
        .opacity(currentState.isSupported ? 1.0 : 0.4)
        .onAppear {
            localValue = Double(currentState.currentValue)
            lastSentValue = currentState.currentValue
        }
        .onDisappear {
            throttleTask?.cancel()
            throttleTask = nil
            pendingValue = nil
            isDragging = false
        }
        .onChange(of: currentState.currentValue) { _, newValue in
            // Sync from ViewModel only when not dragging (preset applied, initial load, etc.)
            guard !isDragging else { return }
            localValue = Double(newValue)
            lastSentValue = newValue
        }
    }

    /// Snaps a slider value to the device's resolution grid, which starts at
    /// the control's minimum rather than at zero, and keeps it in range.
    private func snapToValidValue(_ value: Double) -> Int {
        state.range.normalized(Int(value.rounded()))
    }

    private func resetToDefault() {
        guard isEnabled && !isSliderDisabled else { return }

        throttleTask?.cancel()
        throttleTask = nil
        pendingValue = nil
        let defaultValue = snapToValidValue(Double(state.defaultValue))
        localValue = Double(defaultValue)
        lastSentValue = defaultValue
        lastSentTime = ContinuousClock.now
        onValueChanged(defaultValue)
    }

    /// Commits a value typed into the numeric text field. Snaps to the hardware
    /// grid and skips the write when the snapped value matches the last sent value.
    private func commitTextValue(_ value: Int) {
        guard isEnabled && !isSliderDisabled else { return }

        throttleTask?.cancel()
        throttleTask = nil
        pendingValue = nil
        let snapped = state.range.normalized(value)
        localValue = Double(snapped)
        if snapped != lastSentValue {
            lastSentValue = snapped
            lastSentTime = ContinuousClock.now
            onValueChanged(snapped)
        }
    }

    /// Leading + trailing 16ms throttle so continuous drags update the camera smoothly
    /// at up to ~60Hz with zero initial delay and no redundant task churn.
    @MainActor
    private func scheduleUpdate(_ value: Int) {
        guard value != lastSentValue else {
            pendingValue = nil
            return
        }
        let now = ContinuousClock.now
        let minInterval = Duration.milliseconds(16)
        if let lastTime = lastSentTime, now - lastTime < minInterval {
            pendingValue = value
            if throttleTask == nil {
                let remaining = minInterval - (now - lastTime)
                throttleTask = Task { @MainActor in
                    try? await Task.sleep(for: remaining)
                    throttleTask = nil
                    guard !Task.isCancelled, let pending = pendingValue else { return }
                    pendingValue = nil
                    if pending != lastSentValue {
                        lastSentValue = pending
                        lastSentTime = ContinuousClock.now
                        onValueChanged(pending)
                    }
                }
            }
        } else {
            throttleTask?.cancel()
            throttleTask = nil
            pendingValue = nil
            lastSentValue = value
            lastSentTime = now
            onValueChanged(value)
        }
    }
}

extension ControlSliderView where Accessory == EmptyView {
    init(control: UVCControl, box: ControlStateBox, onValueChanged: @escaping (Int) -> Void) {
        self.init(control: control, box: box, onValueChanged: onValueChanged, isSliderDisabled: false) {
            EmptyView()
        }
    }
}

/// `SwiftUI.Slider` consumes its mouse events on macOS, so an attached
/// `TapGesture(count: 2)` is not reliably recognized. This wrapper handles the
/// click count directly in `NSSlider.mouseDown(with:)` instead.
private struct DoubleClickSlider: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var value: Double

    let range: ClosedRange<Double>
    let resolution: Double
    let accessibilityLabel: String
    let onEditingChanged: (Bool) -> Void
    let onDoubleClick: () -> Void

    init(
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        resolution: Double,
        accessibilityLabel: String,
        onEditingChanged: @escaping (Bool) -> Void,
        onDoubleClick: @escaping () -> Void
    ) {
        _value = value
        self.range = range
        self.resolution = resolution
        self.accessibilityLabel = accessibilityLabel
        self.onEditingChanged = onEditingChanged
        self.onDoubleClick = onDoubleClick
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> ResettableNSSlider {
        let slider = ResettableNSSlider()
        slider.isContinuous = true
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.valueChanged(_:))
        slider.onEditingChanged = context.coordinator.editingChanged
        slider.onDoubleClick = context.coordinator.doubleClicked
        configure(slider)
        return slider
    }

    func updateNSView(_ slider: ResettableNSSlider, context: Context) {
        context.coordinator.parent = self
        configure(slider)
    }

    private func configure(_ slider: ResettableNSSlider) {
        if slider.minValue != range.lowerBound { slider.minValue = range.lowerBound }
        if slider.maxValue != range.upperBound { slider.maxValue = range.upperBound }
        if slider.isEnabled != isEnabled { slider.isEnabled = isEnabled }
        if slider.valueStep != resolution { slider.valueStep = resolution }
        if slider.accessibilityLabel() != accessibilityLabel {
            slider.setAccessibilityLabel(accessibilityLabel)
        }

        if !slider.isTrackingMouse && slider.doubleValue != value {
            slider.doubleValue = value
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: DoubleClickSlider

        init(parent: DoubleClickSlider) {
            self.parent = parent
        }

        @objc func valueChanged(_ sender: ResettableNSSlider) {
            parent.value = sender.doubleValue
            if !sender.isTrackingMouse {
                // Keyboard and accessibility actions do not pass through mouseDown.
                parent.onEditingChanged(false)
            }
        }

        func editingChanged(_ editing: Bool) {
            parent.onEditingChanged(editing)
        }

        func doubleClicked() {
            parent.onDoubleClick()
        }
    }
}

@MainActor
final class ResettableNSSlider: NSSlider {
    var onEditingChanged: ((Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    private(set) var isTrackingMouse = false
    var valueStep: Double = 1

    override func keyDown(with event: NSEvent) {
        guard isEnabled else { return }
        switch event.keyCode {
        case 123, 125:
            changeByStep(-1)
        case 124, 126:
            changeByStep(1)
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool {
        guard isEnabled else { return false }
        changeByStep(1)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard isEnabled else { return false }
        changeByStep(-1)
        return true
    }

    private func changeByStep(_ direction: Double) {
        let step = max(1, valueStep)
        let position = ((doubleValue - minValue) / step).rounded()
        let lastValue = minValue + floor((maxValue - minValue) / step) * step
        doubleValue = min(lastValue, max(minValue, minValue + (position + direction) * step))
        if let action { sendAction(action, to: target) }
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }

        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }

        isTrackingMouse = true
        onEditingChanged?(true)
        super.mouseDown(with: event)
        isTrackingMouse = false
        onEditingChanged?(false)
    }
}

// MARK: - Editable numeric value field

enum ControlValueInput {
    enum Decision: Equatable {
        case commit(Int)
        case revert
    }

    static func evaluate(_ text: String, currentValue: Int) -> Decision {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Int(trimmed), parsed != currentValue else {
            return .revert
        }
        return .commit(parsed)
    }
}

/// Native editing keeps the field editor's own undo and clipboard actions.
@MainActor
final class EditableValueTextField: NSTextField, NSTextFieldDelegate {
    var onValueCommit: ((Int) -> Void)?
    var currentValue = 0

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            abortEditing()
            stringValue = String(currentValue)
            window?.makeFirstResponder(nil)
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        let decision = ControlValueInput.evaluate(stringValue, currentValue: currentValue)
        // Also restore the display when input snaps back to the same hardware step.
        stringValue = String(currentValue)
        if isEnabled, case .commit(let parsed) = decision { onValueCommit?(parsed) }
    }
}

/// SwiftUI wrapper for `EditableValueTextField`.
private struct EditableValueField: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled

    let value: Int
    let fontSize: CGFloat
    let isEditable: Bool
    let accessibilityLabel: String
    let onCommit: (Int) -> Void

    func makeNSView(context: Context) -> EditableValueTextField {
        let field = EditableValueTextField()
        field.delegate = field
        field.alignment = .right
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = true
        configure(field)
        return field
    }

    func updateNSView(_ field: EditableValueTextField, context: Context) {
        configure(field)
    }

    static func dismantleNSView(_ field: EditableValueTextField, coordinator: ()) {
        field.onValueCommit = nil
        field.abortEditing()
    }

    private func configure(_ field: EditableValueTextField) {
        let enabled = isEnabled && isEditable
        field.onValueCommit = onCommit
        if !enabled || field.currentValue != value {
            // An incoming preset, automatic mode or camera change wins over a stale draft.
            if field.currentEditor() != nil { field.abortEditing() }
        }
        field.isEnabled = enabled
        field.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        field.currentValue = value
        field.setAccessibilityLabel(accessibilityLabel)
        // Avoid clobbering text the user is actively typing.
        if field.currentEditor() == nil {
            field.stringValue = String(value)
        }
    }
}
