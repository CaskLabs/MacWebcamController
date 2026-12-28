import AppKit
import SwiftUI
import XCTest
@testable import MacWebcamController

final class ControlSliderTests: XCTestCase {
    func testIntegerEntryAcceptsSignedValuesAndRevertsInvalidOrUnchangedText() {
        for input in ["50", "-10", "  42  ", "0"] {
            let value = Int(input.trimmingCharacters(in: .whitespaces))!
            XCTAssertEqual(ControlValueInput.evaluate(input, currentValue: 40), .commit(value))
        }
        for input in ["", "abc", "3.14", "40", "999999999999999999999999"] {
            XCTAssertEqual(ControlValueInput.evaluate(input, currentValue: 40), .revert)
        }
    }

    @MainActor
    func testFieldCommitsOnceOnReturnOrFocusLossAndCancelsOnEscape() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 140, height: 50),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let field = EditableValueTextField(frame: NSRect(x: 0, y: 0, width: 90, height: 24))
        field.delegate = field
        field.currentValue = 15
        field.stringValue = "15"
        var commits: [Int] = []
        field.onValueCommit = { commits.append($0) }
        window.contentView?.addSubview(field)

        func type(_ text: String) throws -> NSTextView {
            field.selectText(nil)
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            return editor
        }

        try type("45").doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(field.stringValue, "15")
        XCTAssertTrue(commits.isEmpty)
        try type("-12").doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(commits, [-12])
        _ = try type("70")
        window.makeFirstResponder(nil)
        XCTAssertEqual(commits, [-12, 70])
        _ = try type("invalid")
        window.makeFirstResponder(nil)
        XCTAssertEqual(field.stringValue, "15")
        XCTAssertEqual(commits, [-12, 70])
    }

    @MainActor
    func testHostedSliderEntrySnapsToGridAndAvoidsRedundantWrites() throws {
        let state = ControlState(currentValue: 8, minimum: 3, maximum: 24, resolution: 5, isSupported: true)
        let box = ControlStateBox(state)
        var writes: [Int] = []
        let host = NSHostingView(rootView: ControlSliderView(control: .brightness, box: box) { writes.append($0) }
            .appTextSize(AppTextSize()).frame(width: 300, height: 75))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 75),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func findField(in view: NSView) -> EditableValueTextField? {
            if let field = view as? EditableValueTextField { return field }
            for child in view.subviews {
                if let field = findField(in: child) { return field }
            }
            return nil
        }
        let field = try XCTUnwrap(findField(in: host))
        for input in ["9", "17", String(Int.max), "-10"] {
            field.selectText(nil)
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.insertText(input, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            window.makeFirstResponder(nil)
            host.layoutSubtreeIfNeeded()
        }
        XCTAssertEqual(writes, [18, 23, 3])
    }

    @MainActor
    func testAccessibilityActionsSendHardwareFacingActionOnValidGrid() {
        let slider = ResettableNSSlider()
        let target = SliderActionTarget()
        slider.minValue = 3
        slider.maxValue = 24
        slider.valueStep = 5
        slider.doubleValue = 8
        slider.target = target
        slider.action = #selector(SliderActionTarget.changed(_:))

        XCTAssertTrue(slider.accessibilityPerformIncrement())
        XCTAssertEqual(target.values, [13])
        XCTAssertTrue(slider.accessibilityPerformDecrement())
        XCTAssertEqual(target.values, [13, 8])
        slider.doubleValue = 23
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        XCTAssertEqual(slider.doubleValue, 23)
        slider.isEnabled = false
        XCTAssertFalse(slider.accessibilityPerformDecrement())
        XCTAssertEqual(target.values, [13, 8, 23])
    }

    @MainActor
    func testArrowKeySendsActionWithoutMouseTracking() throws {
        let slider = ResettableNSSlider()
        let target = SliderActionTarget()
        slider.minValue = 3
        slider.maxValue = 23
        slider.valueStep = 5
        slider.doubleValue = 8
        slider.target = target
        slider.action = #selector(SliderActionTarget.changed(_:))
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{F703}",
            charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: 124
        ))
        slider.keyDown(with: event)
        XCTAssertEqual(target.values, [13])
        XCTAssertFalse(slider.isTrackingMouse)
    }
}

@MainActor
private final class SliderActionTarget: NSObject {
    var values: [Double] = []
    @objc func changed(_ sender: NSSlider) { values.append(sender.doubleValue) }
}
