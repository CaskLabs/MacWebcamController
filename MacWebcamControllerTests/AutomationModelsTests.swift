import XCTest
@testable import MacWebcamController

final class AutomationModelsTests: XCTestCase {

    // MARK: - Control & Auto Mode Aliases

    func testResolvesControlAliasesAndCanonicalSlugs() {
        XCTAssertEqual(UVCControl.resolve("brightness"), .brightness)
        XCTAssertEqual(UVCControl.resolve("BRIGHT"), .brightness)
        XCTAssertEqual(UVCControl.resolve("wb"), .whiteBalanceTemperature)
        XCTAssertEqual(UVCControl.resolve("white-balance"), .whiteBalanceTemperature)
        XCTAssertEqual(UVCControl.resolve("whiteBalanceTemperature"), .whiteBalanceTemperature)
        XCTAssertEqual(UVCControl.resolve("exp"), .exposureAbsolute)
        XCTAssertEqual(UVCControl.resolve("exposure"), .exposureAbsolute)
        XCTAssertEqual(UVCControl.resolve("focus"), .focusAbsolute)
        XCTAssertEqual(UVCControl.resolve("blc"), .backlightCompensation)
        XCTAssertEqual(UVCControl.resolve("anti-flicker"), .powerlineFrequency)
        XCTAssertEqual(UVCControl.resolve("iso"), .gain)
        XCTAssertNil(UVCControl.resolve("unknown-control"))
        XCTAssertNil(UVCControl.resolve("   "))

        // Every control's own cliName and rawValue must round-trip cleanly.
        for control in UVCControl.allCases {
            XCTAssertEqual(UVCControl.resolve(control.rawValue), control)
            XCTAssertEqual(UVCControl.resolve(control.cliName), control)
            XCTAssertEqual(UVCControl.resolve(control.displayName), control)
        }
    }

    func testResolvesAutoModeAliasesAndLists() {
        XCTAssertEqual(UVCAutoControl.resolve("ae"), .autoExposure)
        XCTAssertEqual(UVCAutoControl.resolve("exposure"), .autoExposure)
        XCTAssertEqual(UVCAutoControl.resolve("awb"), .autoWhiteBalance)
        XCTAssertEqual(UVCAutoControl.resolve("white-balance"), .autoWhiteBalance)
        XCTAssertEqual(UVCAutoControl.resolve("af"), .autoFocus)
        XCTAssertEqual(UVCAutoControl.resolve("focus"), .autoFocus)
        XCTAssertEqual(UVCAutoControl.resolveList("all"), Array(UVCAutoControl.allCases))
        XCTAssertEqual(UVCAutoControl.resolveList("exposure, focus"), [.autoExposure, .autoFocus])
        XCTAssertNil(UVCAutoControl.resolveList("exposure,invalid"))
    }

    // MARK: - Control Value Specs

    func testControlValueSpecParsingAndResolution() {
        let signedRange = UVCControlRange(minimum: -64, maximum: 64, resolution: 2, defaultValue: 0)
        let unsignedRange = UVCControlRange(minimum: 0, maximum: 100, resolution: 5, defaultValue: 50)

        XCTAssertEqual(ControlValueSpec.parse("75"), .absolute(75))
        XCTAssertEqual(ControlValueSpec.parse("+10"), .delta(10))
        XCTAssertEqual(ControlValueSpec.parse("-10"), .delta(-10))
        XCTAssertEqual(ControlValueSpec.parse("=-12"), .absolute(-12))
        XCTAssertEqual(ControlValueSpec.parse("-12", preferAbsoluteNegative: true), .absolute(-12))
        XCTAssertEqual(ControlValueSpec.parse("50%"), .percentage(50))
        XCTAssertNil(ControlValueSpec.parse("abc"))
        XCTAssertNil(ControlValueSpec.parse(""))

        XCTAssertEqual(ControlValueSpec.absolute(73).resolve(current: 50, range: unsignedRange), 75)
        XCTAssertEqual(ControlValueSpec.delta(10).resolve(current: 50, range: unsignedRange), 60)
        XCTAssertEqual(ControlValueSpec.delta(-80).resolve(current: 50, range: unsignedRange), 0)
        XCTAssertEqual(ControlValueSpec.percentage(50).resolve(current: 0, range: signedRange), 0)
        XCTAssertEqual(ControlValueSpec.percentage(0).resolve(current: 0, range: signedRange), -64)
        XCTAssertEqual(ControlValueSpec.percentage(100).resolve(current: 0, range: signedRange), 64)
    }

    // MARK: - URL Scheme Round-Trip & Parsing

    func testURLSchemeParsesAllRoutesAndRoundTrips() throws {
        let commands: [AutomationCommand] = [
            .status,
            .listCameras,
            .selectCamera(query: "Logitech Brio"),
            .listControls(camera: "Cam A"),
            .getControl(control: "brightness", camera: nil),
            .setControl(control: "brightness", value: .absolute(75), disableAuto: false, camera: nil),
            .setControl(control: "brightness", value: .absolute(-12), disableAuto: false, camera: nil),
            .setControl(control: "exposure", value: .delta(10), disableAuto: true, camera: "Studio"),
            .setControl(control: "focus", value: .percentage(50), disableAuto: true, camera: nil),
            .resetControl(control: "contrast", camera: nil),
            .resetAll(camera: "Cam B"),
            .setAutoMode(modes: ["exposure", "focus"], action: .toggle, camera: nil),
            .autoLock(modes: nil, settleMilliseconds: 1200, camera: nil),
            .autoLock(modes: ["white-balance"], settleMilliseconds: 800, camera: "Desk"),
            .listPresets(camera: nil),
            .applyPreset(query: "Meeting Room", camera: "Desk"),
            .savePreset(name: "Evening", camera: nil),
            .cyclePreset(favoritesOnly: true, reverse: true, camera: nil),
            .undo(camera: nil),
            .redo(camera: "Desk"),
            .openWindow(target: .diagnostics),
            .openWindow(target: .automation)
        ]

        for command in commands {
            let url = try XCTUnwrap(AutomationURLScheme.url(for: command), "Failed to build URL for \(command)")
            let parsed = try AutomationURLScheme.parse(url)
            XCTAssertEqual(parsed, command, "Round-trip mismatch for URL \(url.absoluteString)")
        }
    }

    func testURLSchemeParsesDeltaAndInvalidRoutes() throws {
        let deltaURL = try XCTUnwrap(URL(string: "macwebcamcontroller://control/set?control=brightness&delta=-15"))
        XCTAssertEqual(
            try AutomationURLScheme.parse(deltaURL),
            .setControl(control: "brightness", value: .delta(-15), disableAuto: false, camera: nil)
        )

        let badScheme = try XCTUnwrap(URL(string: "https://example.com/preset/apply?name=Meeting"))
        XCTAssertThrowsError(try AutomationURLScheme.parse(badScheme))

        let missingName = try XCTUnwrap(URL(string: "macwebcamcontroller://preset/apply"))
        XCTAssertThrowsError(try AutomationURLScheme.parse(missingName))

        let badSettle = try XCTUnwrap(URL(string: "macwebcamcontroller://auto-lock?settleMs=999999"))
        XCTAssertThrowsError(try AutomationURLScheme.parse(badSettle))

        let unknownRoute = try XCTUnwrap(URL(string: "macwebcamcontroller://launch/missiles"))
        XCTAssertThrowsError(try AutomationURLScheme.parse(unknownRoute))
    }

    // MARK: - CLI Argument Parser

    func testCLICommandParserHandlesDocumentedCommandsAndFlags() throws {
        let c1 = try CLICommandParser.parse(["cameras", "list", "--json"])
        XCTAssertEqual(c1.mode, .execute(.listCameras))
        XCTAssertTrue(c1.jsonOutput)

        let c2 = try CLICommandParser.parse(["controls", "list", "-c", "Logitech Brio"])
        XCTAssertEqual(c2.mode, .execute(.listControls(camera: "Logitech Brio")))

        let c3 = try CLICommandParser.parse(["set", "brightness", "75"])
        XCTAssertEqual(c3.mode, .execute(.setControl(control: "brightness", value: .absolute(75), disableAuto: false, camera: nil)))

        let c4 = try CLICommandParser.parse(["set", "brightness", "-10"])
        XCTAssertEqual(c4.mode, .execute(.setControl(control: "brightness", value: .delta(-10), disableAuto: false, camera: nil)))

        let c5 = try CLICommandParser.parse(["set", "brightness", "-10", "--absolute"])
        XCTAssertEqual(c5.mode, .execute(.setControl(control: "brightness", value: .absolute(-10), disableAuto: false, camera: nil)))

        let c6 = try CLICommandParser.parse(["set", "exposure", "40%", "--disable-auto"])
        XCTAssertEqual(c6.mode, .execute(.setControl(control: "exposure", value: .percentage(40), disableAuto: true, camera: nil)))

        let c7 = try CLICommandParser.parse(["preset", "apply", "Meeting", "Evening"])
        XCTAssertEqual(c7.mode, .execute(.applyPreset(query: "Meeting Evening", camera: nil)))

        let c8 = try CLICommandParser.parse(["preset", "cycle", "--favorites", "--previous"])
        XCTAssertEqual(c8.mode, .execute(.cyclePreset(favoritesOnly: true, reverse: true, camera: nil)))

        let c9 = try CLICommandParser.parse(["auto-lock", "--mode", "exposure,focus", "--settle-ms", "500", "--direct"])
        XCTAssertEqual(c9.mode, .execute(.autoLock(modes: ["exposure", "focus"], settleMilliseconds: 500, camera: nil)))
        XCTAssertTrue(c9.directHardware)

        let c10 = try CLICommandParser.parse(["reset"])
        XCTAssertEqual(c10.mode, .execute(.resetAll(camera: nil)))

        let c11 = try CLICommandParser.parse(["reset", "white-balance"])
        XCTAssertEqual(c11.mode, .execute(.resetControl(control: "white-balance", camera: nil)))

        XCTAssertEqual(try CLICommandParser.parse(["redo", "--camera", "Desk"]).mode, .execute(.redo(camera: "Desk")))

        let c12 = try CLICommandParser.parse(["--version"])
        XCTAssertEqual(c12.mode, .version)

        let c13 = try CLICommandParser.parse([])
        XCTAssertEqual(c13.mode, .help(topic: nil))

        XCTAssertThrowsError(try CLICommandParser.parse(["--unknown-flag"]))
        XCTAssertThrowsError(try CLICommandParser.parse(["set", "brightness"]))
        XCTAssertThrowsError(try CLICommandParser.parse(["preset", "apply"]))
    }

    func testShellQuotingPreservesSpecialCharactersSafely() {
        XCTAssertEqual(AutomationCommandFormatter.shellQuoted("Meeting"), "Meeting")
        XCTAssertEqual(AutomationCommandFormatter.shellQuoted("Evening Call"), "'Evening Call'")
        XCTAssertEqual(AutomationCommandFormatter.shellQuoted("Bob's Desk"), "'Bob'\"'\"'s Desk'")
    }
}
