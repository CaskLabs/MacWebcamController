import AVFoundation
import Observation

/// Discovers cameras via AVFoundation and matches them to UVC IOKit devices.
@Observable
@MainActor
final class CameraManager {
    private(set) var cameras: [CameraInfo] = []
    private(set) var authorizationStatus: AVAuthorizationStatus = .notDetermined
    private(set) var lastDiscoverySummary: UVCDiscoverySummary?

    struct AVDeviceSnapshot: Sendable {
        let uniqueID: String
        let localizedName: String
        let modelID: String
        let manufacturer: String
        let deviceTypeName: String
        let transportType: Int32
    }

    private var discoverySession: AVCaptureDevice.DiscoverySession?
    private var refreshInProgress = false
    private var refreshPending = false
    private var hasCompletedInitialRefresh = false
    private var initialDiscoveryWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var pendingConnectTask: Task<Void, Never>?
    // Observers stored outside @Observable tracking so deinit can release them
    // without hitting actor-isolation restrictions.
    private let observerBox = NotificationObserverBox()

    init(autoStart: Bool = true) {
        if autoStart {
            startDiscovery()
        }
    }

    // MARK: - Discovery

    func startDiscovery() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        authorizationStatus = status

        switch status {
        case .authorized:
            setupDiscoverySession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    self.authorizationStatus = granted ? .authorized : .denied
                    if granted {
                        self.setupDiscoverySession()
                    }
                }
            }
        case .denied, .restricted:
            break
        @unknown default:
            break
        }
    }

    func checkPermissionState() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        authorizationStatus = status
        if status == .authorized && discoverySession == nil {
            setupDiscoverySession()
        }
    }

    /// Waits until the first camera discovery pass completes (or times out), so cold-start
    /// automation actions (URL scheme, Shortcuts, IPC) observe discovered cameras reliably.
    func waitForInitialDiscovery(timeout: Duration = .seconds(3)) async {
        checkPermissionState()
        if hasCompletedInitialRefresh || !cameras.isEmpty { return }
        if authorizationStatus == .denied || authorizationStatus == .restricted { return }
        if discoverySession == nil && authorizationStatus == .authorized {
            setupDiscoverySession()
        }
        guard discoverySession != nil else { return }

        let waiterID = UUID()
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.initialDiscoveryWaiters.removeValue(forKey: waiterID)?.resume()
        }
        defer { timeoutTask.cancel() }
        await withCheckedContinuation { continuation in
            if self.hasCompletedInitialRefresh || !self.cameras.isEmpty {
                continuation.resume()
            } else {
                self.initialDiscoveryWaiters[waiterID] = continuation
            }
        }
    }

    private func resumeInitialDiscoveryWaiters() {
        guard !initialDiscoveryWaiters.isEmpty else { return }
        let waiters = Array(initialDiscoveryWaiters.values)
        initialDiscoveryWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// Reads live AVFoundation availability flags and supported video formats for a camera
    /// without starting an `AVCaptureSession` or capturing camera images.
    func inspectLiveAVMetadata(for cameraID: String) -> CameraAVDiagnostics? {
        guard let device = AVCaptureDevice(uniqueID: cameraID) else {
            return nil
        }
        return CameraAVDiagnostics(
            isConnected: device.isConnected,
            isSuspended: device.isSuspended,
            isInUseByAnotherApplication: device.isInUseByAnotherApplication,
            videoFormats: CameraVideoFormat.extract(from: device)
        )
    }

    private func setupDiscoverySession() {
        guard discoverySession == nil else {
            refreshCameras()
            return
        }

        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [
                .external,
                .builtInWideAngleCamera,
                .continuityCamera
            ],
            mediaType: .video,
            position: .unspecified
        )
        discoverySession = session

        observerBox.connected = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleConnectedRefresh()
            }
        }

        observerBox.disconnected = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshCameras() }
        }

        refreshCameras()
    }

    /// Coalesces connect notifications and probes after a short delay, with a single follow-up
    /// if an external camera's IOKit UVC interface is still finishing enumeration.
    private func scheduleConnectedRefresh() {
        pendingConnectTask?.cancel()
        pendingConnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.refreshCameras { [weak self] cameras in
                guard let self, !Task.isCancelled else { return }
                let hasUnmatchedExternal = cameras.contains { $0.uvcDevice == nil && $0.locationID != 0 }
                guard hasUnmatchedExternal else { return }
                self.pendingConnectTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled, let self else { return }
                    self.refreshCameras()
                }
            }
        }
    }

    // MARK: - Disconnect Notification

    /// Called when the camera list changes; observers can watch `cameras` for changes.
    func refreshCameras(completion: (@MainActor ([CameraInfo]) -> Void)? = nil) {
        if refreshInProgress {
            refreshPending = true
            return
        }

        guard let session = discoverySession else { return }
        refreshInProgress = true
        let avDevices = session.devices

        // Capture Sendable snapshots and existing UVC handles before launching detached task
        let snapshots = avDevices.map { device in
            AVDeviceSnapshot(
                uniqueID: device.uniqueID,
                localizedName: device.localizedName,
                modelID: device.modelID,
                manufacturer: device.manufacturer,
                deviceTypeName: Self.deviceTypeDescription(device.deviceType),
                transportType: device.transportType
            )
        }
        let existingUVCDevices = cameras.compactMap { $0.uvcDevice as? UVCDevice }

        Task.detached(priority: .userInitiated) {
            let discovery = UVCDeviceDiscovery.discoverDevicesWithDiagnostics(reusing: existingUVCDevices)
            let uvcDevices = discovery.devices
            let discoverySummary = discovery.summary
            let candidates = uvcDevices.map {
                CameraMatchCandidate(name: $0.name, locationID: $0.locationID,
                                     vendorID: $0.vendorID, productID: $0.productID)
            }
            var infos = snapshots.map { snapshot in
                CameraManager.matchCameraFrom(
                    snapshot: snapshot,
                    uvcDevices: uvcDevices,
                    candidates: candidates,
                    discoverySummary: discoverySummary
                )
            }
            // Reject all collisions rather than arbitrarily assigning one physical
            // control interface to several AVFoundation cameras.
            let counts = infos.compactMap { $0.uvcDevice }.reduce(into: [ObjectIdentifier: Int]()) {
                $0[ObjectIdentifier($1), default: 0] += 1
            }
            infos = infos.map { info in
                guard let device = info.uvcDevice, counts[ObjectIdentifier(device)] != 1 else { return info }
                return info.withUVCDevice(nil, usbConnectionStatus: .uvcMatchAmbiguous)
            }
            let refreshedCameras = infos
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.lastDiscoverySummary = discoverySummary
                if self.cameras != refreshedCameras {
                    self.cameras = refreshedCameras
                }
                self.refreshInProgress = false
                self.hasCompletedInitialRefresh = true
                self.resumeInitialDiscoveryWaiters()
                completion?(refreshedCameras)

                if self.refreshPending {
                    self.refreshPending = false
                    self.refreshCameras()
                }
            }
        }
    }

    // MARK: - AVFoundation <-> IOKit Matching

    nonisolated static func matchCameraFrom(
        snapshot: AVDeviceSnapshot,
        uvcDevices: [UVCDevice],
        candidates: [CameraMatchCandidate],
        discoverySummary: UVCDiscoverySummary
    ) -> CameraInfo {
        let isVirtual = snapshot.transportType == 0x76697274 // 'virt'
        let locationID = isVirtual ? nil : extractLocationID(from: snapshot.uniqueID)
        let (vendorID, productID) = extractVendorProduct(from: snapshot.modelID)

        let failure = discoverySummary.openFailure(at: locationID)
        // A failed camera must not fall back to another port with the same model or name.
        let index = isVirtual ? nil : uniqueCandidateIndex(
            locationID: locationID, vendorID: vendorID, productID: productID,
            name: snapshot.localizedName, candidates: candidates, requireLocation: failure != nil
        )
        let uvcDevice = index.map { uvcDevices[$0] }

        let connectionStatus: USBConnectionStatus
        if let uvcDevice {
            if uvcDevice.processingUnitID != 0 || uvcDevice.cameraTerminalID != 0 {
                connectionStatus = .connectedUVC
            } else {
                connectionStatus = .connectedUVCIncompleteDescriptor
            }
        } else if isVirtual || (!isUSBTransport(snapshot.transportType) && locationID == nil && vendorID == 0) {
            connectionStatus = .connectedNonUSB(deviceType: snapshot.deviceTypeName)
        } else if let failure {
            connectionStatus = .uvcDeviceOpenFailed(failure.reason)
        } else {
            connectionStatus = .uvcMatchMissing
        }

        return CameraInfo(
            id: snapshot.uniqueID,
            name: snapshot.localizedName,
            modelID: snapshot.modelID,
            manufacturer: snapshot.manufacturer,
            deviceTypeName: snapshot.deviceTypeName,
            transportTypeName: transportTypeDescription(snapshot.transportType),
            locationID: locationID ?? 0,
            vendorID: vendorID,
            productID: productID,
            usbConnectionStatus: connectionStatus,
            uvcDevice: uvcDevice
        )
    }

    nonisolated static func deviceTypeDescription(_ type: AVCaptureDevice.DeviceType) -> String {
        switch type {
        case .external:               "External"
        case .builtInWideAngleCamera: "Built-In"
        case .continuityCamera:       "Continuity Camera"
        default:                      type.rawValue
        }
    }

    nonisolated static func isUSBTransport(_ transportType: Int32) -> Bool {
        UInt32(bitPattern: transportType) == 0x75736220 // 'usb '
    }

    nonisolated static func transportTypeDescription(_ transportType: Int32) -> String {
        let code = UInt32(bitPattern: transportType)
        switch code {
        case 0x75736220: return "USB"          // 'usb '
        case 0x626C746E: return "Built-In"     // 'bltn'
        case 0x76697274: return "Virtual"      // 'virt'
        case 0x70636920: return "PCI"          // 'pci '
        case 0x7468756E: return "Thunderbolt"  // 'thun'
        case 0x77696669: return "Wi-Fi"        // 'wifi'
        case 0x626C7468: return "Bluetooth"    // 'blth'
        case 0x61697270: return "AirPlay"      // 'airp'
        case 0:          return "Unknown"
        default:         return CameraVideoFormat.fourCharCodeString(code)
        }
    }

    /// An ambiguous match must never grant hardware write access.
    nonisolated static func uniqueCandidateIndex(
        locationID: UInt32?, vendorID: UInt16, productID: UInt16,
        name: String, candidates: [CameraMatchCandidate], requireLocation: Bool = false
    ) -> Int? {
        func resolve(_ indices: [Int]) -> Int? {
            if indices.count == 1 { return indices.first }
            var matchedIndex: Int?
            for idx in indices where nameSimilar(candidates[idx].name, name) {
                if matchedIndex != nil { return nil }
                matchedIndex = idx
            }
            return matchedIndex
        }
        if let locationID {
            var matches: [Int] = []
            for idx in candidates.indices where candidates[idx].locationID == locationID {
                matches.append(idx)
            }
            if !matches.isEmpty { return resolve(matches) }
        }
        if requireLocation { return nil }
        if vendorID != 0 && productID != 0 {
            var matches: [Int] = []
            for idx in candidates.indices
            where candidates[idx].vendorID == vendorID && candidates[idx].productID == productID {
                matches.append(idx)
            }
            if !matches.isEmpty { return resolve(matches) }
        }
        var matchedIndex: Int?
        for idx in candidates.indices where nameSimilar(candidates[idx].name, name) {
            if matchedIndex != nil { return nil }
            matchedIndex = idx
        }
        return matchedIndex
    }

    /// Returns true when the two names refer to the same physical camera.
    /// Handles cases where IOKit and AVFoundation names differ slightly
    /// (e.g. "Dell Webcam WB7022" vs "Dell Webcam WB7022 - RGB").
    nonisolated static func nameSimilar(_ a: String, _ b: String) -> Bool {
        let utf8A = a.utf8
        let utf8B = b.utf8
        if utf8A.allSatisfy({ $0 < 0x80 }) && utf8B.allSatisfy({ $0 < 0x80 }) {
            let trimmedA = trimASCIIWhitespace(utf8A)
            let trimmedB = trimASCIIWhitespace(utf8B)
            guard !trimmedA.isEmpty, !trimmedB.isEmpty else { return false }
            if trimmedA.count == trimmedB.count {
                return asciiEqualIgnoreCase(trimmedA, trimmedB)
            }
            return trimmedA.count > trimmedB.count
                ? asciiContainsIgnoreCase(haystack: trimmedA, needle: trimmedB)
                : asciiContainsIgnoreCase(haystack: trimmedB, needle: trimmedA)
        }
        let la = a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lb = b.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !la.isEmpty, !lb.isEmpty else { return false }
        return la == lb || la.contains(lb) || lb.contains(la)
    }

    nonisolated static func extractLocationID(from uniqueID: String) -> UInt32? {
        let utf8 = uniqueID.utf8
        // Standard UUIDs are always 36 ASCII characters; avoid UUID parsing for non-UUID IDs.
        if utf8.count == 36, UUID(uuidString: uniqueID) != nil {
            return nil
        }

        var idx = utf8.startIndex
        let end = utf8.endIndex
        // Skip optional leading "0x" / "0X"
        if idx < end, utf8[idx] == 0x30 {
            let next = utf8.index(after: idx)
            if next < end, (utf8[next] == 0x78 || utf8[next] == 0x58) {
                idx = utf8.index(after: next)
            }
        }

        var value: UInt32 = 0
        var digits = 0
        while idx < end && digits < 8 {
            guard let nibble = hexNibble(utf8[idx]) else { return nil }
            value = (value << 4) | UInt32(nibble)
            digits += 1
            idx = utf8.index(after: idx)
        }
        return digits > 0 && value != 0 ? value : nil
    }

    nonisolated static func extractVendorProduct(from modelID: String) -> (UInt16, UInt16) {
        let utf8 = modelID.utf8
        // Format: "UVC Camera VendorID_21325 ProductID_8457" (decimal)
        if let vidStart = findASCII(in: utf8, pattern: "VendorID_".utf8, caseInsensitive: false),
           let pidStart = findASCII(in: utf8, pattern: "ProductID_".utf8, caseInsensitive: false) {
            if let vid = parseDecimalUInt16(in: utf8, from: vidStart),
               let pid = parseDecimalUInt16(in: utf8, from: pidStart) {
                return (vid, pid)
            }
        }
        // Format: "VID_XXXX&PID_XXXX" (hex)
        if let vidStart = findASCII(in: utf8, pattern: "vid_".utf8, caseInsensitive: true),
           let pidStart = findASCII(in: utf8, pattern: "pid_".utf8, caseInsensitive: true) {
            if let vid = parseHexUInt16(in: utf8, from: vidStart, maxDigits: 4),
               let pid = parseHexUInt16(in: utf8, from: pidStart, maxDigits: 4) {
                return (vid, pid)
            }
        }
        // Plain hex: "0xVVVVPPPP..."
        var idx = utf8.startIndex
        let end = utf8.endIndex
        if idx < end, utf8[idx] == 0x30 {
            let next = utf8.index(after: idx)
            if next < end, (utf8[next] == 0x78 || utf8[next] == 0x58) {
                idx = utf8.index(after: next)
            }
        }
        if utf8.distance(from: idx, to: end) >= 8,
           let vid = parseHexUInt16(in: utf8, from: idx, maxDigits: 4) {
            let pidStart = utf8.index(idx, offsetBy: 4)
            if let pid = parseHexUInt16(in: utf8, from: pidStart, maxDigits: 4) {
                return (vid, pid)
            }
        }
        return (0, 0)
    }

    // MARK: - Zero-Allocation ASCII Parsing Helpers

    @inline(__always)
    nonisolated private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
    }

    @inline(__always)
    nonisolated private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }

    nonisolated private static func trimASCIIWhitespace(_ view: String.UTF8View) -> Substring.UTF8View {
        var start = view.startIndex
        var end = view.endIndex
        while start < end && view[start] <= 0x20 {
            start = view.index(after: start)
        }
        while end > start {
            let prev = view.index(before: end)
            if view[prev] <= 0x20 {
                end = prev
            } else {
                break
            }
        }
        return view[start..<end]
    }

    nonisolated private static func asciiEqualIgnoreCase(_ a: Substring.UTF8View, _ b: Substring.UTF8View) -> Bool {
        var ia = a.startIndex
        var ib = b.startIndex
        while ia < a.endIndex {
            if asciiLower(a[ia]) != asciiLower(b[ib]) { return false }
            ia = a.index(after: ia)
            ib = b.index(after: ib)
        }
        return true
    }

    nonisolated private static func asciiContainsIgnoreCase(
        haystack: Substring.UTF8View, needle: Substring.UTF8View
    ) -> Bool {
        let hCount = haystack.count
        let nCount = needle.count
        guard nCount > 0, nCount <= hCount else { return false }
        let firstLower = asciiLower(needle[needle.startIndex])
        var start = haystack.startIndex
        let limit = haystack.index(haystack.startIndex, offsetBy: hCount - nCount)
        while start <= limit {
            if asciiLower(haystack[start]) == firstLower {
                var hi = haystack.index(after: start)
                var ni = needle.index(after: needle.startIndex)
                var matched = true
                while ni < needle.endIndex {
                    if asciiLower(haystack[hi]) != asciiLower(needle[ni]) {
                        matched = false
                        break
                    }
                    hi = haystack.index(after: hi)
                    ni = needle.index(after: ni)
                }
                if matched { return true }
            }
            if start == limit { break }
            start = haystack.index(after: start)
        }
        return false
    }

    nonisolated private static func findASCII(
        in view: String.UTF8View, pattern: String.UTF8View, caseInsensitive: Bool
    ) -> String.UTF8View.Index? {
        let pCount = pattern.count
        let vCount = view.count
        guard pCount > 0, pCount <= vCount else { return nil }
        var start = view.startIndex
        let limit = view.index(view.startIndex, offsetBy: vCount - pCount)
        while start <= limit {
            var vi = start
            var pi = pattern.startIndex
            var matched = true
            while pi < pattern.endIndex {
                let vb = caseInsensitive ? asciiLower(view[vi]) : view[vi]
                if vb != pattern[pi] {
                    matched = false
                    break
                }
                vi = view.index(after: vi)
                pi = pattern.index(after: pi)
            }
            if matched { return vi }
            if start == limit { break }
            start = view.index(after: start)
        }
        return nil
    }

    nonisolated private static func parseDecimalUInt16(
        in view: String.UTF8View, from start: String.UTF8View.Index
    ) -> UInt16? {
        var idx = start
        var value: UInt32 = 0
        var digits = 0
        while idx < view.endIndex {
            let b = view[idx]
            guard b >= 0x30 && b <= 0x39 else { break }
            value = value * 10 + UInt32(b - 0x30)
            if value > UInt32(UInt16.max) { return nil }
            digits += 1
            idx = view.index(after: idx)
        }
        return digits > 0 ? UInt16(value) : nil
    }

    nonisolated private static func parseHexUInt16(
        in view: String.UTF8View, from start: String.UTF8View.Index, maxDigits: Int
    ) -> UInt16? {
        var idx = start
        var value: UInt16 = 0
        var digits = 0
        while idx < view.endIndex && digits < maxDigits {
            guard let nibble = hexNibble(view[idx]) else { break }
            value = (value << 4) | UInt16(nibble)
            digits += 1
            idx = view.index(after: idx)
        }
        return digits > 0 ? value : nil
    }
}

// MARK: - Observer Storage

/// Holds NotificationCenter observer tokens outside @Observable/@MainActor
/// so they can be released from the nonisolated deinit context.
private final class NotificationObserverBox: @unchecked Sendable {
    var connected: Any?
    var disconnected: Any?

    deinit {
        if let obs = connected    { NotificationCenter.default.removeObserver(obs) }
        if let obs = disconnected { NotificationCenter.default.removeObserver(obs) }
    }
}

struct CameraMatchCandidate: Sendable {
    let name: String
    let locationID: UInt32
    let vendorID: UInt16
    let productID: UInt16
}
