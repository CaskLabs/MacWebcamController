import Foundation
import Observation

/// An opt-in file in a user-selected folder (e.g. iCloud Drive). Only the selected
/// camera syncs. Never replace a file if both sides changed since the last sync.
struct PresetLink: Codable, Equatable, Sendable {
    let url: URL
    var baseline: [CameraPreset]

    func reconcile(_ local: [CameraPreset]) throws -> [CameraPreset] {
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        var result: Result<[CameraPreset], Error> = .failure(PresetFile.Failure.invalid)
        coordinator.coordinate(writingItemAt: url, options: [], error: &coordinationError) { file in
            result = Result {
                let remote = try PresetFile.read(file)
                if remote == local || local == baseline { return remote }
                guard remote == baseline else { throw PresetFile.Failure.conflict }
                try PresetFile.encode(local).write(to: file, options: .atomic)
                return local
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }
}

@Observable @MainActor
final class PresetSync {
    private(set) var link: PresetLink?
    private(set) var error: String?
    @ObservationIgnored private weak var model: CameraViewModel?
    @ObservationIgnored private var cameraID: String?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var pending = false

    func select(_ id: String?, model: CameraViewModel) {
        self.model = model
        cameraID = id
        start(id.flatMap { model.persistence.loadLink(cameraID: $0) })
    }

    func connect(to url: URL, contents: [CameraPreset]) {
        guard let model, let cameraID else { return }
        let link = PresetLink(url: url, baseline: contents)
        model.persistence.saveLink(link, cameraID: cameraID)
        start(nil)
        model.importPresets(contents)
        start(link)
    }

    func disconnect() {
        if let cameraID { model?.persistence.saveLink(nil, cameraID: cameraID) }
        start(nil)
    }

    private func start(_ link: PresetLink?) {
        timer?.cancel()
        operation?.cancel()
        operation = nil
        pending = false
        self.link = link
        error = nil
        guard link != nil else { return }
        refresh()
        timer = Task { [weak self] in
            while self != nil, !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                self?.refresh()
            }
        }
    }

    func refresh() {
        guard var link, let cameraID, let model else { return }
        guard operation == nil else { pending = true; return }
        let local = model.presets.map(\.portable)
        operation = Task { [weak self, weak model] in
            let current = link
            let result = await Task.detached(priority: .utility) {
                Result { try current.reconcile(local) }
            }.value
            guard !Task.isCancelled, let self, let model else { return }
            defer {
                operation = nil
                if pending { pending = false; refresh() }
            }
            do {
                let synced = try result.get()
                // If a concurrent edit arrived during a pull, recheck both sides.
                if synced != local {
                    guard local == model.presets.map(\.portable) else { pending = true; return }
                    let merged = synced.map { item in
                        var updated = item
                        let original = model.presets.first { $0.id == item.id }
                        updated.shortcut = original?.shortcut
                        updated.isDefault = original?.isDefault
                        return updated
                    }
                    model.storePresets(merged, fromSync: true)
                }
                if link.baseline != synced {
                    link.baseline = synced
                    self.link = link
                    model.persistence.saveLink(link, cameraID: cameraID)
                }
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
