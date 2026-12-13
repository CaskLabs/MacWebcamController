import AppKit
import Carbon
import SwiftUI

/// Interactive macOS global shortcut recorder button.
/// Click to record any valid modifier + key combination; press Escape to cancel or Delete to clear.
struct ShortcutRecorderButton: View {
    let binding: GlobalShortcutBinding?
    let isUnavailable: Bool
    let conflictWarning: String?
    let onChange: (GlobalShortcutBinding?) -> Void

    @State private var isRecording = false
    @State private var eventMonitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            if isUnavailable {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("This shortcut could not be registered because another app or preset is using it.")
            } else if let conflictWarning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(conflictWarning)
            }

            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(labelText)
                    .monospaced()
                    .frame(minWidth: 112)
            }
            .buttonStyle(.bordered)
            .tint(isRecording ? .accentColor : nil)
            .help(isRecording ? "Press a shortcut combination, Esc to cancel, or Delete to clear" : "Click to record a global keyboard shortcut")

            if binding != nil && !isRecording {
                Button {
                    onChange(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Clear shortcut")
                .accessibilityLabel("Clear shortcut")
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private var labelText: String {
        if isRecording {
            return "Type Shortcut…"
        }
        return binding?.displayString ?? "Record Shortcut"
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels recording without changing the stored shortcut.
            if event.keyCode == UInt16(kVK_Escape) &&
                event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                stopRecording()
                return nil
            }
            // Plain Backspace / Forward Delete clears the binding.
            if (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)) &&
                event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                onChange(nil)
                stopRecording()
                return nil
            }

            let candidate = GlobalShortcutBinding(
                keyCode: event.keyCode,
                modifierFlags: event.modifierFlags
            )
            if candidate.isValid {
                onChange(candidate)
                stopRecording()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        isRecording = false
    }
}
