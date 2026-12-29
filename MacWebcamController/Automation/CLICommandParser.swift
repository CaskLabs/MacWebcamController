import Foundation

/// Parsed CLI invocation for the `mwc` command-line tool.
struct ParsedCLICommand: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case help(topic: String?)
        case version
        case execute(AutomationCommand)
    }

    let mode: Mode
    let jsonOutput: Bool
    let directHardware: Bool
    let socketPathOverride: String?
}

enum CLIParseError: Error, LocalizedError, Equatable {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        }
    }
}

/// Pure, dependency-free argument parser for `mwc` (shared with tests for deterministic coverage).
enum CLICommandParser {
    static let defaultAutoLockSettleMs = 1200

    static func parse(_ arguments: [String]) throws -> ParsedCLICommand {
        let args = arguments
        var jsonOutput = false
        var directHardware = false
        var camera: String?
        var socketOverride: String?
        var disableAuto = false
        var favoritesOnly = false
        var reverseCycle = false
        var autoLockModes: [String]?
        var settleMs = defaultAutoLockSettleMs
        var explicitAbsolute = false
        var positional: [String] = []
        var stopOptions = false

        var index = 0
        while index < args.count {
            let token = args[index]
            if stopOptions {
                positional.append(token)
                index += 1
                continue
            }

            switch token {
            case "--":
                stopOptions = true
            case "-h", "--help":
                let topic = positional.first
                return ParsedCLICommand(mode: .help(topic: topic), jsonOutput: jsonOutput,
                                        directHardware: directHardware, socketPathOverride: socketOverride)
            case "-V", "--version":
                return ParsedCLICommand(mode: .version, jsonOutput: jsonOutput,
                                        directHardware: directHardware, socketPathOverride: socketOverride)
            case "--json", "-j":
                jsonOutput = true
            case "--direct":
                directHardware = true
            case "--disable-auto", "--force":
                disableAuto = true
            case "--favorites", "--favorites-only":
                favoritesOnly = true
            case "--previous", "--prev", "--reverse":
                reverseCycle = true
            case "--absolute":
                explicitAbsolute = true
            case "--camera", "-c":
                guard index + 1 < args.count else {
                    throw CLIParseError.message("Missing value after \(token).")
                }
                index += 1
                camera = args[index]
            case "--socket":
                guard index + 1 < args.count else {
                    throw CLIParseError.message("Missing path after --socket.")
                }
                index += 1
                socketOverride = args[index]
            case "--mode", "--modes":
                guard index + 1 < args.count else {
                    throw CLIParseError.message("Missing mode after \(token).")
                }
                index += 1
                let raw = args[index]
                guard let resolved = UVCAutoControl.resolveList(raw) else {
                    throw CLIParseError.message("Unknown auto mode '\(raw)'. Expected exposure, white-balance, focus, or all.")
                }
                autoLockModes = resolved.map(\.cliName)
            case "--settle-ms", "--settle":
                guard index + 1 < args.count else {
                    throw CLIParseError.message("Missing milliseconds after \(token).")
                }
                index += 1
                guard let ms = Int(args[index]), (0...10_000).contains(ms) else {
                    throw CLIParseError.message("Invalid settle duration '\(args[index])'. Expected 0...10000 ms.")
                }
                settleMs = ms
            default:
                // Allow negative numbers like `-10` or `-10%` as positional values (e.g. `mwc set brightness -10`)
                if token.hasPrefix("-"), token.count > 1 {
                    let rest = token.dropFirst()
                    let isSignedNumber = Int(rest) != nil || (rest.hasSuffix("%") && Double(rest.dropLast()) != nil)
                    if isSignedNumber {
                        positional.append(token)
                    } else {
                        throw CLIParseError.message("Unknown option '\(token)'. Run 'mwc --help' for usage.")
                    }
                } else {
                    positional.append(token)
                }
            }
            index += 1
        }

        guard let verb = positional.first?.lowercased() else {
            return ParsedCLICommand(mode: .help(topic: nil), jsonOutput: jsonOutput,
                                    directHardware: directHardware, socketPathOverride: socketOverride)
        }

        let rest = Array(positional.dropFirst())
        let command: AutomationCommand

        switch verb {
        case "help":
            return ParsedCLICommand(mode: .help(topic: rest.first), jsonOutput: jsonOutput,
                                    directHardware: directHardware, socketPathOverride: socketOverride)

        case "version":
            return ParsedCLICommand(mode: .version, jsonOutput: jsonOutput,
                                    directHardware: directHardware, socketPathOverride: socketOverride)

        case "status":
            command = .status

        case "cameras", "camera":
            let sub = rest.first?.lowercased() ?? "list"
            switch sub {
            case "list", "ls":
                command = .listCameras
            case "select", "use":
                let query = rest.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else {
                    throw CLIParseError.message("Usage: mwc cameras select <name-or-id>")
                }
                command = .selectCamera(query: query)
            default:
                throw CLIParseError.message("Unknown cameras subcommand '\(sub)'. Expected 'list' or 'select'.")
            }

        case "controls", "control":
            let sub = rest.first?.lowercased() ?? "list"
            switch sub {
            case "list", "ls":
                command = .listControls(camera: camera)
            case "get":
                guard let control = rest.dropFirst().first else {
                    throw CLIParseError.message("Usage: mwc controls get <control>")
                }
                command = .getControl(control: control, camera: camera)
            case "set":
                guard rest.count >= 3 else {
                    throw CLIParseError.message("Usage: mwc controls set <control> <value|+delta|-delta|percent%>")
                }
                let control = rest[1]
                let valueRaw = rest[2]
                let preferAbsolute = explicitAbsolute || UVCControl.resolve(control)?.isSigned == true && valueRaw.hasPrefix("=")
                guard let spec = ControlValueSpec.parse(valueRaw, preferAbsoluteNegative: preferAbsolute) else {
                    throw CLIParseError.message("Invalid control value '\(valueRaw)'.")
                }
                command = .setControl(control: control, value: spec, disableAuto: disableAuto, camera: camera)
            case "reset":
                if let control = rest.dropFirst().first {
                    command = .resetControl(control: control, camera: camera)
                } else {
                    command = .resetAll(camera: camera)
                }
            default:
                throw CLIParseError.message("Unknown controls subcommand '\(sub)'. Expected 'list', 'get', 'set', or 'reset'.")
            }

        case "get":
            guard let control = rest.first else {
                throw CLIParseError.message("Usage: mwc get <control>")
            }
            command = .getControl(control: control, camera: camera)

        case "set":
            guard rest.count >= 2 else {
                throw CLIParseError.message("Usage: mwc set <control> <value|+delta|-delta|percent%>")
            }
            let control = rest[0]
            let valueRaw = rest[1]
            guard let spec = ControlValueSpec.parse(valueRaw, preferAbsoluteNegative: explicitAbsolute) else {
                throw CLIParseError.message("Invalid value '\(valueRaw)'. Use an integer (75), delta (+10/-10), percentage (50%), or explicit absolute (= -10).")
            }
            command = .setControl(control: control, value: spec, disableAuto: disableAuto, camera: camera)

        case "auto":
            guard rest.count >= 1 else {
                throw CLIParseError.message("Usage: mwc auto <exposure|white-balance|focus|all> [on|off|toggle|status]")
            }
            guard let modes = UVCAutoControl.resolveList(rest[0]) else {
                throw CLIParseError.message("Unknown auto mode '\(rest[0])'. Expected exposure, white-balance, focus, or all.")
            }
            let actionRaw = rest.count >= 2 ? rest[1] : "status"
            guard let action = AutoModeAction.parse(actionRaw) else {
                throw CLIParseError.message("Unknown auto action '\(actionRaw)'. Expected on, off, toggle, or status.")
            }
            command = .setAutoMode(modes: modes.map(\.cliName), action: action, camera: camera)

        case "auto-lock", "autolock":
            if autoLockModes == nil, let positionalMode = rest.first {
                guard let resolved = UVCAutoControl.resolveList(positionalMode) else {
                    throw CLIParseError.message("Unknown auto-lock mode '\(positionalMode)'.")
                }
                autoLockModes = resolved.map(\.cliName)
            }
            command = .autoLock(modes: autoLockModes, settleMilliseconds: settleMs, camera: camera)

        case "preset", "presets":
            let sub = rest.first?.lowercased() ?? "list"
            switch sub {
            case "list", "ls":
                command = .listPresets(camera: camera)
            case "apply", "use":
                let query = rest.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else {
                    throw CLIParseError.message("Usage: mwc preset apply <name-or-id>")
                }
                command = .applyPreset(query: query, camera: camera)
            case "save", "capture":
                let name = rest.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else {
                    throw CLIParseError.message("Usage: mwc preset save <name>")
                }
                command = .savePreset(name: name, camera: camera)
            case "cycle", "next":
                command = .cyclePreset(favoritesOnly: favoritesOnly, reverse: reverseCycle, camera: camera)
            case "prev", "previous":
                command = .cyclePreset(favoritesOnly: favoritesOnly, reverse: true, camera: camera)
            default:
                throw CLIParseError.message("Unknown preset subcommand '\(sub)'. Expected 'list', 'apply', 'save', or 'cycle'.")
            }

        case "reset":
            if let control = rest.first {
                command = .resetControl(control: control, camera: camera)
            } else {
                command = .resetAll(camera: camera)
            }

        case "redo":
            command = .redo(camera: camera)
        case "undo":
            command = .undo(camera: camera)

        case "open":
            let targetRaw = rest.first ?? "controls"
            guard let target = AppWindowTarget.parse(targetRaw) else {
                throw CLIParseError.message("Unknown window target '\(targetRaw)'. Expected controls, settings, diagnostics, popover, or automation.")
            }
            command = .openWindow(target: target)

        default:
            throw CLIParseError.message("Unknown command '\(verb)'. Run 'mwc --help' for usage.")
        }

        return ParsedCLICommand(
            mode: .execute(command),
            jsonOutput: jsonOutput,
            directHardware: directHardware,
            socketPathOverride: socketOverride
        )
    }

    static var usageText: String {
        """
        mwc — MacWebcamController Command-Line Interface

        USAGE:
          mwc <command> [arguments] [options]

        COMMANDS:
          cameras list                                List detected cameras
          cameras select <name-or-id>                 Select active camera
          controls list                               List supported UVC controls & auto modes
          get <control>                               Read current value and range of a control
          set <control> <value>                       Set control (75, +10, -10, 50%, =-15)
          auto <mode> [on|off|toggle|status]          Control auto exposure, white-balance, focus, or all
          auto-lock [--mode <modes>] [--settle-ms N]  Enable auto modes, settle, capture & lock manually
          preset list                                 List saved presets for the selected camera
          preset apply <name-or-id>                   Apply a saved preset
          preset save <name>                          Capture current settings as a preset
          preset cycle [--favorites] [--previous]     Cycle to the next/previous preset
          reset [<control>]                           Reset all supported controls (or one control) to defaults
          undo                                        Undo the last camera change (app required)
          redo                                        Reapply the last undone change (app required)
          open <controls|settings|diagnostics|popover|automation>
                                                      Open a MacWebcamController window
          status                                      Show app & camera status

        OPTIONS:
          -c, --camera <name-or-id>   Target a specific camera
          --disable-auto              Disable locking auto mode before setting a control
          --absolute                  Treat negative integers as absolute values (for signed controls)
          --favorites                 Restrict 'preset cycle' to starred favorites
          --previous                  Cycle backward in 'preset cycle'
          --mode <modes>              Comma-separated auto-lock modes (exposure,white-balance,focus,all)
          --settle-ms <ms>            Auto-lock stabilization time in milliseconds (default: 1200)
          -j, --json                  Emit structured JSON output
          --direct                    Talk directly to USB hardware without the running app
          -h, --help                  Show help
          -V, --version               Show version

        CONTROLS:
          brightness, contrast, saturation, sharpness, gamma, white-balance (wb),
          gain, backlight, anti-flicker, exposure, focus, zoom, pan, tilt

        EXAMPLES:
          mwc cameras list
          mwc controls list --json
          mwc set brightness 75
          mwc set brightness +10
          mwc set exposure 40% --disable-auto
          mwc preset apply "Meeting"
          mwc auto-lock
          mwc reset
        """
    }
}
