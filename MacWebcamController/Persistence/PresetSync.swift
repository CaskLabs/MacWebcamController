import Foundation
import Observation

/// An opt-in file in a user-selected folder (e.g. iCloud Drive). Only the selected
/// camera syncs. Never replace a file if both sides changed since the last sync.
struct PresetLink: Codable, Equatable, Sendable {
    let url: URL
    var baseline: [CameraPreset]

    // A missing value preserves automatic sync for links from older versions.
    var automatic: Bool?
    var lastChecked: Date?

    func reconcile(_ local: [CameraPreset], presenter: NSFilePresenter? = nil) throws -> [CameraPreset] {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordinationError: NSError?
        var result: Result<[CameraPreset], Error> = .failure(PresetFile.Failure.invalid)
        // A read-only check must not announce another write to other presenters.
        if local == baseline {
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
                result = Result { try PresetFile.read(file) }
            }
        } else {
            coordinator.coordinate(writingItemAt: url, options: [], error: &coordinationError) { file in
                result = Result {
                    let remote = try PresetFile.read(file)
                    if remote == local { return remote }
                    guard remote == baseline else { throw PresetFile.Failure.conflict }
                    try PresetFile.encode(local).write(to: file, options: .atomic)
                    return local
                }
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }
}

// File coordination excludes this presenter from its own writes. The callback
// only schedules work on the main actor, never blocking the presenter queue.
private final class PresetFilePresenter: NSObject, NSFilePresenter, Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let changed: @Sendable () -> Void

    init(url: URL, changed: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.changed = changed
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
        super.init()
    }

    func presentedItemDidChange() { changed() }
}

@Observable @MainActor
final class PresetSync {
    private(set) var link: PresetLink?
    private(set) var error: String?
    @ObservationIgnored private weak var model: CameraViewModel?
    @ObservationIgnored private var cameraID: String?
    @ObservationIgnored private var presenter: PresetFilePresenter?
    private(set) var isSyncing = false
    var isAutomatic: Bool { link?.automatic ?? true }
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var pending = false

    func select(_ id: String?, model: CameraViewModel) {
        self.model = model
        cameraID = id
        start(id.flatMap { model.persistence.loadLink(cameraID: $0) })
    }

    func connect(to url: URL, contents: [CameraPreset], automatic: Bool = true) {
        guard let model, let cameraID else { return }
        let link = PresetLink(url: url, baseline: contents, automatic: automatic)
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
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
        isSyncing = false
        operation?.cancel()
        operation = nil
        pending = false
        self.link = link
        error = nil
        guard let link, isAutomatic else { return }
        let observedURL = link.url
        let observer = PresetFilePresenter(url: observedURL) { [weak self] in
            Task { @MainActor in
                guard let self, self.link?.url == observedURL else { return }
                self.refreshIfAutomatic()
            }
        }
        presenter = observer
        NSFileCoordinator.addFilePresenter(observer)
        refresh()
    }

    func setAutomatic(_ enabled: Bool) {
        guard var link, let cameraID, enabled != isAutomatic else { return }
        link.automatic = enabled
        model?.persistence.saveLink(link, cameraID: cameraID)
        start(link)
    }

    func refreshIfAutomatic() {
        if isAutomatic { refresh() }
    }

    func refresh() {
        guard var link, let cameraID, let model else { return }
        guard operation == nil else { pending = true; return }
        isSyncing = true
        let observer = presenter
        let local = model.presets.map(\.portable)
        operation = Task { [weak self, weak model] in
            let current = link
            let result = await Task.detached(priority: .utility) {
                Result { try current.reconcile(local, presenter: observer) }
            }.value
            guard !Task.isCancelled, let self, let model else { return }
            defer {
                operation = nil
                isSyncing = false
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
                link.baseline = synced
                link.lastChecked = Date()
                self.link = link
                model.persistence.saveLink(link, cameraID: cameraID)
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
