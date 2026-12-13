import Carbon
import Observation

/// Register only explicitly assigned shortcuts for the currently selected camera.
@MainActor
final class PresetHotKeys {
    private static let codes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                                kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
    static let signature: OSType = 0x4D574350 // MWCP
    private var registered: [Int: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private weak var model: CameraViewModel?

    func start(_ model: CameraViewModel) {
        self.model = model
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let context,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            return MainActor.assumeIsolated {
                guard id.signature == PresetHotKeys.signature else { return OSStatus(eventNotHandledErr) }
                let keys = Unmanaged<PresetHotKeys>.fromOpaque(context).takeUnretainedValue()
                if keys.registered[Int(id.id)] != nil, let model = keys.model,
                   let preset = model.presets.first(where: { $0.shortcut == Int(id.id) }) {
                    model.applyPreset(preset)
                }
                return noErr
            }
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        observe()
    }

    private func observe() {
        guard let model else { return }
        let desired = withObservationTracking {
            Set(model.presets.filter { model.canApply($0) }.compactMap(\.shortcut))
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        for key in Set(registered.keys).subtracting(desired) {
            UnregisterEventHotKey(registered.removeValue(forKey: key))
        }
        for key in desired where registered[key] == nil && (1...9).contains(key) && handler != nil {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(key))
            if RegisterEventHotKey(UInt32(Self.codes[key - 1]), UInt32(cmdKey | optionKey | controlKey),
                                   id, GetApplicationEventTarget(), 0, &ref) == noErr {
                registered[key] = ref
            }
        }
        model.unavailableShortcuts = desired.subtracting(registered.keys)
    }

    func stop() {
        for ref in registered.values { UnregisterEventHotKey(ref) }
        registered.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        model = nil
    }
}
