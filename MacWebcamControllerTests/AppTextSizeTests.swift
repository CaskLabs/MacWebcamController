import AppKit
import XCTest
@testable import MacWebcamController

@MainActor
final class AppTextSizeTests: XCTestCase {
    func testSizePersistsAndStaysWithinBounds() {
        let suite = "AppTextSizeTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let size = AppTextSize(defaults: defaults)
        XCTAssertEqual(size.points, AppTextSize.defaultPoints)
        for _ in AppTextSize.range { size.increase() }
        XCTAssertFalse(size.canIncrease)
        XCTAssertEqual(AppTextSize(defaults: defaults).points, AppTextSize.range.upperBound)
        for _ in AppTextSize.range { size.decrease() }
        XCTAssertFalse(size.canDecrease)
        XCTAssertEqual(AppTextSize(defaults: defaults).points, AppTextSize.range.lowerBound)
        size.reset()
        XCTAssertEqual(AppTextSize(defaults: defaults).points, AppTextSize.defaultPoints)
    }

    func testShortcutsHandleDifferentKeyboardsAndLeaveOtherCommandsAlone() throws {
        let suite = "AppTextSizeTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let size = AppTextSize(defaults: defaults)
        var diagnosticsCount = 0
        func press(_ character: String, _ flags: NSEvent.ModifierFlags = .command) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: character,
                charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0
            ))
            return AppShortcuts.handle(event, textSize: size) { diagnosticsCount += 1 }
        }
        XCTAssertTrue(try press("+"))
        XCTAssertTrue(try press("+", [.command, .shift]))
        XCTAssertTrue(try press("="))
        XCTAssertTrue(try press("-", [.command, .numericPad]))
        XCTAssertEqual(size.points, AppTextSize.defaultPoints + 2)
        XCTAssertTrue(try press("0"))
        XCTAssertFalse(try press("+", []))
        XCTAssertFalse(try press("-", [.command, .option]))
        XCTAssertFalse(try press("0", [.command, .control]))
        XCTAssertFalse(try press("r"))
        XCTAssertFalse(try press("d"))
        XCTAssertTrue(try press("D", [.command, .shift]))
        XCTAssertEqual(diagnosticsCount, 1)
        XCTAssertEqual(size.points, AppTextSize.defaultPoints)
    }
}
