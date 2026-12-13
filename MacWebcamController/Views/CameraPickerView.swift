import AppKit
import SwiftUI

struct CameraPickerView: View {
    @Environment(CameraManager.self) private var cameraManager
    @Environment(CameraViewModel.self) private var viewModel

    var body: some View {
        if cameraManager.cameras.isEmpty {
            HStack {
                Image(systemName: "camera.slash")
                    .foregroundStyle(.secondary)
                Text("No external cameras found")
                    .foregroundStyle(.secondary)
            }
        } else {
            CameraPopUpButton(
                cameras: cameraManager.cameras,
                selectedCameraID: viewModel.selectedCameraID,
                onSelect: { camera in
                    viewModel.selectCamera(camera)
                }
            )
            .frame(maxWidth: 280)
            .help("Choose a camera")
        }
    }
}

/// Native macOS pop-up button so camera selection is unmistakably interactive
/// (bezel + double-chevron indicator) and opens a floating menu with no layout shift.
private struct CameraPopUpButton: NSViewRepresentable {
    @Environment(AppTextSize.self) private var textSize
    let cameras: [CameraInfo]
    let selectedCameraID: String?
    let onSelect: (CameraInfo) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectionChanged(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let cell = button.cell as? NSPopUpButtonCell {
            cell.lineBreakMode = .byTruncatingTail
            cell.truncatesLastVisibleLine = true
        }
        button.setAccessibilityLabel("Camera")
        sync(button, coordinator: context.coordinator)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        sync(button, coordinator: context.coordinator)
    }

    private func sync(_ button: NSPopUpButton, coordinator: Coordinator) {
        let controlSize: NSControl.ControlSize = textSize.points > 15 ? .large : .regular
        if button.controlSize != controlSize { button.controlSize = controlSize }
        let font = NSFont.systemFont(ofSize: textSize.size)
        if button.font != font { button.font = font }
        if button.menu?.font != font { button.menu?.font = font }

        let signature = cameras.map { ($0.id, $0.name, $0.uvcDevice != nil) }
        let needsPlaceholder = selectedCameraID == nil
        let menuChanged = coordinator.needsMenuRebuild(signature: signature, hasPlaceholder: needsPlaceholder)

        if menuChanged {
            button.removeAllItems()
            if needsPlaceholder {
                let placeholder = NSMenuItem(title: "Select a camera…", action: nil, keyEquivalent: "")
                placeholder.isEnabled = false
                button.menu?.addItem(placeholder)
            }
            for camera in cameras {
                let item = NSMenuItem(title: camera.name, action: nil, keyEquivalent: "")
                item.representedObject = camera.id
                let symbolName = camera.uvcDevice != nil ? "camera.fill" : "camera"
                let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
                image?.isTemplate = true
                item.image = image
                button.menu?.addItem(item)
            }
        }

        if let selectedCameraID,
           let index = cameras.firstIndex(where: { $0.id == selectedCameraID }) {
            let menuIndex = needsPlaceholder ? index + 1 : index
            if button.indexOfSelectedItem != menuIndex {
                button.selectItem(at: menuIndex)
            }
        } else if needsPlaceholder, button.indexOfSelectedItem != 0 {
            button.selectItem(at: 0)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: CameraPopUpButton
        private var lastSignature: [(String, String, Bool)] = []
        private var lastHasPlaceholder: Bool?

        init(parent: CameraPopUpButton) {
            self.parent = parent
        }

        func needsMenuRebuild(signature: [(String, String, Bool)], hasPlaceholder: Bool) -> Bool {
            let sameCount = lastSignature.count == signature.count
            let sameItems = sameCount && zip(lastSignature, signature).allSatisfy { lhs, rhs in
                lhs.0 == rhs.0 && lhs.1 == rhs.1 && lhs.2 == rhs.2
            }
            if sameItems && lastHasPlaceholder == hasPlaceholder {
                return false
            }
            lastSignature = signature
            lastHasPlaceholder = hasPlaceholder
            return true
        }

        @objc func selectionChanged(_ sender: NSPopUpButton) {
            guard let cameraID = sender.selectedItem?.representedObject as? String,
                  cameraID != parent.selectedCameraID,
                  let camera = parent.cameras.first(where: { $0.id == cameraID }) else {
                return
            }
            parent.onSelect(camera)
        }
    }
}
