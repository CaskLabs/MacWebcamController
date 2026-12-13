import Carbon
import XCTest
@testable import MacWebcamController

final class GlobalShortcutsTests: XCTestCase {

    func testBindingValidationDisplayAndPresetConflictDetection() {
        let valid = GlobalShortcutBinding(
            keyCode: UInt32(kVK_ANSI_L),
            carbonModifiers: UInt32(cmdKey | optionKey | controlKey)
        )
        XCTAssertTrue(valid.isValid)
        XCTAssertEqual(valid.displayString, "⌃⌥⌘L")
        XCTAssertNil(valid.matchingPresetShortcutSlot)

        let fKeyOnly = GlobalShortcutBinding(keyCode: UInt32(kVK_F6), carbonModifiers: 0)
        XCTAssertTrue(fKeyOnly.isValid)
        XCTAssertEqual(fKeyOnly.displayString, "F6")

        let plainLetter = GlobalShortcutBinding(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: 0)
        XCTAssertFalse(plainLetter.isValid)

        let shiftOnlyLetter = GlobalShortcutBinding(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(shiftKey))
        XCTAssertFalse(shiftOnlyLetter.isValid)

        let presetOverlap = GlobalShortcutBinding(
            keyCode: UInt32(kVK_ANSI_3),
            carbonModifiers: UInt32(cmdKey | optionKey | controlKey)
        )
        XCTAssertEqual(presetOverlap.matchingPresetShortcutSlot, 3)
    }

    @MainActor
    func testShortcutStorePersistenceUniquenessAndCarbonDispatch() throws {
        let suite = "GlobalShortcuts.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = GlobalShortcutStore(defaults: defaults)
        let binding = GlobalShortcutBinding(
            keyCode: UInt32(kVK_ANSI_K),
            carbonModifiers: UInt32(cmdKey | optionKey | controlKey | shiftKey)
        )
        XCTAssertTrue(store.setBinding(binding, for: .autoLock))
        XCTAssertEqual(store.binding(for: .autoLock), binding)

        // Assigning the same combination to a different action reassigns cleanly without duplicates.
        XCTAssertTrue(store.setBinding(binding, for: .resetControls))
        XCTAssertNil(store.binding(for: .autoLock))
        XCTAssertEqual(store.binding(for: .resetControls), binding)

        // Reload from UserDefaults verifies persistence.
        let reloaded = GlobalShortcutStore(defaults: defaults)
        XCTAssertEqual(reloaded.binding(for: .resetControls), binding)

        // Register Carbon handler and dispatch synthetic event strictly inside this process.
        var triggered: [GlobalShortcutAction] = []
        let hotKeys = GlobalActionHotKeys()
        hotKeys.start(store: reloaded) { action in
            triggered.append(action)
        }
        defer { hotKeys.stop() }

        try XCTSkipIf(reloaded.unavailableActions.contains(.resetControls), "Global shortcut already claimed by system")

        var event: EventRef?
        XCTAssertEqual(
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event),
            noErr
        )
        let press = try XCTUnwrap(event)
        defer { ReleaseEvent(press) }
        var id = EventHotKeyID(
            signature: GlobalActionHotKeys.signature,
            id: GlobalShortcutAction.resetControls.carbonHotKeyID
        )
        XCTAssertEqual(
            SetEventParameter(
                press,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                MemoryLayout<EventHotKeyID>.size,
                &id
            ),
            noErr
        )
        XCTAssertEqual(SendEventToEventTarget(press, GetApplicationEventTarget()), noErr)
        XCTAssertEqual(triggered, [.resetControls])
    }
}
