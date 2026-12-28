import Foundation

// MARK: - CLI Installation Helper

struct CLIInstallationStatus: Equatable, Sendable {
    let bundledBinaryURL: URL?
    let usrLocalBinPath: String
    let userLocalBinPath: String
    let isInstalledInUsrLocalBin: Bool
    let isInstalledInUserLocalBin: Bool

    var isInstalledAnywhere: Bool {
        isInstalledInUsrLocalBin || isInstalledInUserLocalBin
    }

    var preferredManualInstallCommand: String {
        let source = bundledBinaryURL?.path ?? "/Applications/MacWebcamController.app/Contents/MacOS/mwc"
        return "sudo ln -sf \(AutomationCommandFormatter.shellQuoted(source)) \(usrLocalBinPath)"
    }
}

enum CLIInstaller {
    static let usrLocalBinPath = "/usr/local/bin/mwc"

    static var userLocalBinPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/mwc")
            .path
    }

    static func bundledCLIURL(bundle: Bundle = .main) -> URL? {
        if let executableDir = bundle.executableURL?.deletingLastPathComponent() {
            let candidate = executableDir.appendingPathComponent("mwc")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        let macOSCandidate = bundle.bundleURL.appendingPathComponent("Contents/MacOS/mwc")
        if FileManager.default.isExecutableFile(atPath: macOSCandidate.path) {
            return macOSCandidate
        }
        return nil
    }

    static func status(bundle: Bundle = .main) -> CLIInstallationStatus {
        let bundled = bundledCLIURL(bundle: bundle)
        return CLIInstallationStatus(
            bundledBinaryURL: bundled,
            usrLocalBinPath: usrLocalBinPath,
            userLocalBinPath: userLocalBinPath,
            isInstalledInUsrLocalBin: pointsToBundledOrExists(at: usrLocalBinPath, expectedTarget: bundled),
            isInstalledInUserLocalBin: pointsToBundledOrExists(at: userLocalBinPath, expectedTarget: bundled)
        )
    }

    private static func pointsToBundledOrExists(at linkPath: String, expectedTarget: URL?) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: linkPath) else { return false }
        guard let expectedTarget else { return true }
        let resolved = URL(fileURLWithPath: linkPath).resolvingSymlinksInPath().standardizedFileURL
        let expected = expectedTarget.resolvingSymlinksInPath().standardizedFileURL
        return resolved == expected
    }

    enum InstallError: Error, LocalizedError {
        case bundledBinaryMissing
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .bundledBinaryMissing:
                "The bundled 'mwc' binary was not found inside this app bundle."
            case .failed(let message):
                message
            }
        }
    }

    /// Creates a symlink at `destinationPath` pointing to the bundled `mwc` CLI binary.
    static func installSymlink(to destinationPath: String, bundle: Bundle = .main) throws -> String {
        guard let sourceURL = bundledCLIURL(bundle: bundle) else {
            throw InstallError.bundledBinaryMissing
        }
        let fm = FileManager.default
        let destURL = URL(fileURLWithPath: destinationPath)
        let dirURL = destURL.deletingLastPathComponent()

        do {
            if !fm.fileExists(atPath: dirURL.path) {
                try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            }
            if fm.fileExists(atPath: destinationPath) || (try? fm.attributesOfItem(atPath: destinationPath)) != nil {
                try fm.removeItem(atPath: destinationPath)
            }
            try fm.createSymbolicLink(atPath: destinationPath, withDestinationPath: sourceURL.path)
            return destinationPath
        } catch {
            throw InstallError.failed(
                "Could not link \(destinationPath): \(error.localizedDescription)"
            )
        }
    }
}

// MARK: - Raycast & Stream Deck Pack Exporter

struct ExportedScriptFile: Equatable, Sendable {
    let relativePath: String
    let contents: String
    let isExecutable: Bool
}

enum IntegrationPackExporter {
    static let cliResolverSnippet = """
    resolve_mwc() {
      if command -v mwc >/dev/null 2>&1; then
        command -v mwc
      elif [ -x "/usr/local/bin/mwc" ]; then
        echo "/usr/local/bin/mwc"
      elif [ -x "$HOME/.local/bin/mwc" ]; then
        echo "$HOME/.local/bin/mwc"
      elif [ -x "/Applications/MacWebcamController.app/Contents/MacOS/mwc" ]; then
        echo "/Applications/MacWebcamController.app/Contents/MacOS/mwc"
      fi
    }
    """

    static func slugify(_ input: String) -> String {
        let lower = input.lowercased()
        var slug = ""
        var lastWasDash = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                slug.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash && !slug.isEmpty {
                slug.append("-")
                lastWasDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? "preset" : slug
    }

    /// Generates ready-to-import Raycast Script Commands (`@raycast.schemaVersion 1`).
    static func generateRaycastPack(
        presets: [CameraPreset],
        cameraName: String? = nil
    ) -> [ExportedScriptFile] {
        var files: [ExportedScriptFile] = []

        files.append(ExportedScriptFile(
            relativePath: "mwc-apply-preset.sh",
            contents: """
            #!/bin/bash

            # Required parameters:
            # @raycast.schemaVersion 1
            # @raycast.title Apply Webcam Preset
            # @raycast.mode compact

            # Optional parameters:
            # @raycast.icon 📷
            # @raycast.packageName MacWebcamController
            # @raycast.argument1 { "type": "text", "placeholder": "Preset Name" }

            set -euo pipefail
            \(cliResolverSnippet)

            MWC="$(resolve_mwc || true)"
            if [ -n "$MWC" ]; then
              "$MWC" preset apply "$1"
            else
              ENCODED="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1")"
              open -g "macwebcamcontroller://preset/apply?name=${ENCODED}"
              echo "Triggered preset: $1"
            fi
            """,
            isExecutable: true
        ))

        files.append(ExportedScriptFile(
            relativePath: "mwc-cycle-favorite-preset.sh",
            contents: """
            #!/bin/bash

            # Required parameters:
            # @raycast.schemaVersion 1
            # @raycast.title Next Favorite Webcam Preset
            # @raycast.mode compact

            # Optional parameters:
            # @raycast.icon 🔄
            # @raycast.packageName MacWebcamController

            set -euo pipefail
            \(cliResolverSnippet)

            MWC="$(resolve_mwc || true)"
            if [ -n "$MWC" ]; then
              "$MWC" preset cycle --favorites
            else
              open -g "macwebcamcontroller://preset/cycle?favorites=true"
              echo "Cycled favorite preset"
            fi
            """,
            isExecutable: true
        ))

        files.append(ExportedScriptFile(
            relativePath: "mwc-auto-lock.sh",
            contents: """
            #!/bin/bash

            # Required parameters:
            # @raycast.schemaVersion 1
            # @raycast.title Auto Adjust & Lock Webcam
            # @raycast.mode compact

            # Optional parameters:
            # @raycast.icon 🔒
            # @raycast.packageName MacWebcamController

            set -euo pipefail
            \(cliResolverSnippet)

            MWC="$(resolve_mwc || true)"
            if [ -n "$MWC" ]; then
              "$MWC" auto-lock
            else
              open -g "macwebcamcontroller://auto-lock"
              echo "Triggered Auto Adjust & Lock"
            fi
            """,
            isExecutable: true
        ))

        files.append(ExportedScriptFile(
            relativePath: "mwc-reset-camera.sh",
            contents: """
            #!/bin/bash

            # Required parameters:
            # @raycast.schemaVersion 1
            # @raycast.title Reset Webcam Controls
            # @raycast.mode compact

            # Optional parameters:
            # @raycast.icon ↺
            # @raycast.packageName MacWebcamController

            set -euo pipefail
            \(cliResolverSnippet)

            MWC="$(resolve_mwc || true)"
            if [ -n "$MWC" ]; then
              "$MWC" reset
            else
              open -g "macwebcamcontroller://reset"
              echo "Reset webcam controls"
            fi
            """,
            isExecutable: true
        ))

        files.append(ExportedScriptFile(
            relativePath: "mwc-set-control.sh",
            contents: """
            #!/bin/bash

            # Required parameters:
            # @raycast.schemaVersion 1
            # @raycast.title Set Webcam Control
            # @raycast.mode compact

            # Optional parameters:
            # @raycast.icon 🎛️
            # @raycast.packageName MacWebcamController
            # @raycast.argument1 { "type": "text", "placeholder": "Control (e.g. brightness)" }
            # @raycast.argument2 { "type": "text", "placeholder": "Value (e.g. 75, +10, 50%)" }

            set -euo pipefail
            \(cliResolverSnippet)

            MWC="$(resolve_mwc || true)"
            if [ -n "$MWC" ]; then
              "$MWC" set "$1" "$2" --disable-auto
            else
              CTL="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1")"
              VAL="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$2")"
              open -g "macwebcamcontroller://control/set?control=${CTL}&value=${VAL}&disableAuto=true"
              echo "Set $1 to $2"
            fi
            """,
            isExecutable: true
        ))

        files.append(ExportedScriptFile(
            relativePath: "mwc-list-cameras.sh",
            contents: """
            #!/bin/bash

            # Required parameters:
            # @raycast.schemaVersion 1
            # @raycast.title List Connected Webcams
            # @raycast.mode fullOutput

            # Optional parameters:
            # @raycast.icon 📋
            # @raycast.packageName MacWebcamController

            set -euo pipefail
            \(cliResolverSnippet)

            MWC="$(resolve_mwc || true)"
            if [ -n "$MWC" ]; then
              "$MWC" cameras list
              echo ""
              "$MWC" controls list || true
            else
              echo "Install the 'mwc' CLI from MacWebcamController → Settings → Automation & Integrations."
              exit 1
            fi
            """,
            isExecutable: true
        ))

        // Dedicated one-click script for each saved preset (deduplicating slugs safely).
        var usedSlugs: Set<String> = []
        for preset in presets {
            var slug = slugify(preset.name)
            var suffix = 2
            while usedSlugs.contains(slug) {
                slug = "\(slugify(preset.name))-\(suffix)"
                suffix += 1
            }
            usedSlugs.insert(slug)

            let safeTitle = preset.name.replacingOccurrences(of: "\n", with: " ")
            let cliInvocation = AutomationCommandFormatter.cliCommand(for: preset, cameraName: cameraName)
            let urlInvocation = AutomationCommandFormatter.urlString(for: preset, cameraName: cameraName)
            let quotedURL = AutomationCommandFormatter.shellQuoted(urlInvocation)
            let cliArgs = cliInvocation.hasPrefix("mwc ") ? String(cliInvocation.dropFirst(4)) : cliInvocation

            files.append(ExportedScriptFile(
                relativePath: "mwc-preset-\(slug).sh",
                contents: """
                #!/bin/bash

                # Required parameters:
                # @raycast.schemaVersion 1
                # @raycast.title Webcam Preset: \(safeTitle)
                # @raycast.mode compact

                # Optional parameters:
                # @raycast.icon \(preset.favorite == true ? "⭐️" : "📷")
                # @raycast.packageName MacWebcamController

                set -euo pipefail
                \(cliResolverSnippet)

                MWC="$(resolve_mwc || true)"
                if [ -n "$MWC" ]; then
                  "$MWC" \(cliArgs)
                else
                  open -g \(quotedURL)
                  echo "Applied preset: \(safeTitle)"
                fi
                """,
                isExecutable: true
            ))
        }

        return files
    }

    /// Generates an Elgato Stream Deck helper pack with executable launcher scripts and a copy-pasteable URL/CLI setup guide.
    static func generateStreamDeckPack(
        presets: [CameraPreset],
        cameraName: String? = nil
    ) -> [ExportedScriptFile] {
        var files: [ExportedScriptFile] = []

        func makeLauncher(name: String, cliArgs: String, fallbackURL: String) -> ExportedScriptFile {
            ExportedScriptFile(
                relativePath: "scripts/\(name)",
                contents: """
                #!/bin/bash
                set -euo pipefail
                \(cliResolverSnippet)

                MWC="$(resolve_mwc || true)"
                if [ -n "$MWC" ]; then
                  "$MWC" \(cliArgs) >/dev/null
                else
                  open -g \(AutomationCommandFormatter.shellQuoted(fallbackURL))
                fi
                """,
                isExecutable: true
            )
        }

        files.append(makeLauncher(
            name: "cycle-favorite-preset.sh",
            cliArgs: "preset cycle --favorites",
            fallbackURL: "macwebcamcontroller://preset/cycle?favorites=true"
        ))
        files.append(makeLauncher(
            name: "auto-lock.sh",
            cliArgs: "auto-lock",
            fallbackURL: "macwebcamcontroller://auto-lock"
        ))
        files.append(makeLauncher(
            name: "reset-controls.sh",
            cliArgs: "reset",
            fallbackURL: "macwebcamcontroller://reset"
        ))
        files.append(makeLauncher(
            name: "undo-change.sh",
            cliArgs: "undo",
            fallbackURL: "macwebcamcontroller://undo"
        ))
        files.append(makeLauncher(
            name: "redo-change.sh",
            cliArgs: "redo",
            fallbackURL: "macwebcamcontroller://redo"
        ))
        files.append(makeLauncher(
            name: "brightness-up.sh",
            cliArgs: "set brightness +10",
            fallbackURL: "macwebcamcontroller://control/set?control=brightness&delta=10"
        ))
        files.append(makeLauncher(
            name: "brightness-down.sh",
            cliArgs: "set brightness -10",
            fallbackURL: "macwebcamcontroller://control/set?control=brightness&delta=-10"
        ))
        files.append(makeLauncher(
            name: "toggle-auto-exposure.sh",
            cliArgs: "auto exposure toggle",
            fallbackURL: "macwebcamcontroller://auto?mode=exposure&state=toggle"
        ))
        files.append(makeLauncher(
            name: "toggle-auto-white-balance.sh",
            cliArgs: "auto white-balance toggle",
            fallbackURL: "macwebcamcontroller://auto?mode=white-balance&state=toggle"
        ))
        files.append(makeLauncher(
            name: "toggle-auto-focus.sh",
            cliArgs: "auto focus toggle",
            fallbackURL: "macwebcamcontroller://auto?mode=focus&state=toggle"
        ))

        var presetLines: [String] = []
        var usedSlugs: Set<String> = []
        for preset in presets {
            var slug = slugify(preset.name)
            var suffix = 2
            while usedSlugs.contains(slug) {
                slug = "\(slugify(preset.name))-\(suffix)"
                suffix += 1
            }
            usedSlugs.insert(slug)

            let cliCommand = AutomationCommandFormatter.cliCommand(for: preset, cameraName: cameraName)
            let url = AutomationCommandFormatter.urlString(for: preset, cameraName: cameraName)
            let cliArgs = cliCommand.hasPrefix("mwc ") ? String(cliCommand.dropFirst(4)) : cliCommand

            files.append(makeLauncher(
                name: "preset-\(slug).sh",
                cliArgs: cliArgs,
                fallbackURL: url
            ))
            presetLines.append("| \(preset.name) | `\(url)` | `\(cliCommand)` | `scripts/preset-\(slug).sh` |")
        }

        let presetTable = presetLines.isEmpty
            ? "_Save presets in MacWebcamController and export again to generate dedicated preset buttons._"
            : """
              | Preset | Stream Deck Website / URL Action | CLI Command | Launcher Script |
              |---|---|---|---|
              \(presetLines.joined(separator: "\n"))
              """

        let guide = """
        # Elgato Stream Deck Setup for MacWebcamController

        You can control MacWebcamController from any Stream Deck (Mini, MK.2, XL, +, Pedal, Mobile) in three ways:

        ## Option 1: Built-in "System → Website" Action (Zero Plugins Needed)
        1. Drag **System → Website** onto a Stream Deck key.
        2. Paste any `macwebcamcontroller://` URL below into the **URL** field.
        3. MacWebcamController executes the action in the background without stealing focus from your meeting or streaming app.

        ## Option 2: Built-in "System → Open" or Shell Script Plugin
        Point any Stream Deck key to one of the executable scripts in `scripts/`, or invoke `mwc` directly:
        - `mwc preset apply "Meeting"`
        - `mwc preset cycle --favorites`
        - `mwc auto-lock`
        - `mwc reset`

        ## Option 3: Stream Deck+ Rotary Dials
        Bind clockwise / counter-clockwise turns to relative `mwc` adjustments:
        - **Brightness**: `mwc set brightness +5` / `mwc set brightness -5`
        - **White Balance**: `mwc set white-balance +100 --disable-auto` / `mwc set white-balance -100 --disable-auto`
        - **Exposure**: `mwc set exposure +10 --disable-auto` / `mwc set exposure -10 --disable-auto`
        - **Focus**: `mwc set focus +5 --disable-auto` / `mwc set focus -5 --disable-auto`

        ## Saved Presets\(cameraName.map { " (\($0))" } ?? "")
        \(presetTable)

        ## Core Quick Actions
        | Action | URL Scheme | CLI Command |
        |---|---|---|
        | Cycle Favorite Preset | `macwebcamcontroller://preset/cycle?favorites=true` | `mwc preset cycle --favorites` |
        | Auto Adjust & Lock | `macwebcamcontroller://auto-lock` | `mwc auto-lock` |
        | Reset All Controls | `macwebcamcontroller://reset` | `mwc reset` |
        | Undo Last Change | `macwebcamcontroller://undo` | `mwc undo` |
        | Redo Last Change | `macwebcamcontroller://redo` | `mwc redo` |
        | Toggle Auto Exposure | `macwebcamcontroller://auto?mode=exposure&state=toggle` | `mwc auto exposure toggle` |
        | Toggle Auto White Balance | `macwebcamcontroller://auto?mode=white-balance&state=toggle` | `mwc auto white-balance toggle` |
        | Toggle Auto Focus | `macwebcamcontroller://auto?mode=focus&state=toggle` | `mwc auto focus toggle` |
        | Brightness +10 | `macwebcamcontroller://control/set?control=brightness&delta=10` | `mwc set brightness +10` |
        | Brightness -10 | `macwebcamcontroller://control/set?control=brightness&delta=-10` | `mwc set brightness -10` |
        """

        files.append(ExportedScriptFile(
            relativePath: "STREAM_DECK_SETUP.md",
            contents: guide,
            isExecutable: false
        ))

        return files
    }

    /// Writes exported script pack files to `directoryURL` with executable permissions where appropriate.
    static func write(_ files: [ExportedScriptFile], to directoryURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        for file in files {
            let destination = directoryURL.appendingPathComponent(file.relativePath)
            let parent = destination.deletingLastPathComponent()
            if !fm.fileExists(atPath: parent.path) {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try file.contents.write(to: destination, atomically: true, encoding: .utf8)
            if file.isExecutable {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
            }
        }
    }
}
