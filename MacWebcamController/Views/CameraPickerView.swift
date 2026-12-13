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
                    .font(.subheadline)
            }
        } else {
            Menu {
                Picker("Camera", selection: Binding(
                    get: { viewModel.selectedCameraID },
                    set: { newID in
                        guard newID != viewModel.selectedCameraID else { return }
                        let camera = cameraManager.cameras.first { $0.id == newID }
                        viewModel.selectCamera(camera)
                    }
                )) {
                    ForEach(cameraManager.cameras) { camera in
                        Label(
                            camera.name,
                            systemImage: camera.uvcDevice != nil ? "camera.fill" : "camera"
                        )
                        .tag(Optional(camera.id))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.selectedCamera?.uvcDevice != nil ? "camera.fill" : "camera")
                    Text(viewModel.selectedCamera?.name ?? "Select a camera…")
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        }
    }
}
