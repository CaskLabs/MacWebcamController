import Foundation

// MARK: - Diagnostic Report Sanitizer

/// Scrubs serial numbers, unique device identifiers, and local user paths so diagnostic
/// reports are safe to paste into public GitHub Issues or compatibility submissions.
enum DiagnosticReportSanitizer {
    static let redactedPlaceholder = "[REDACTED]"

    /// Collects sensitive tokens (device serial numbers and opaque AVFoundation device IDs)
    /// that should be scrubbed from all exported report fields.
    static func collectSensitiveIdentifiers(
        cameraID: String?,
        deviceTokens: [String]
    ) -> [String] {
        var tokens = deviceTokens
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 }

        if let rawID = cameraID?.trimmingCharacters(in: .whitespacesAndNewlines),
           rawID.count >= 8,
           rawID.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) {
            tokens.append(rawID)
        }

        return tokens
    }

    /// Sanitizes arbitrary free text by removing known sensitive identifiers,
    /// common serial-number key/value fragments, UUIDs, and macOS user home paths.
    static func sanitize(_ text: String, sensitiveTokens: [String] = []) -> String {
        guard !text.isEmpty else { return text }
        var result = text

        // 1. Redact explicit sensitive tokens (longest first to prevent partial-match leftovers).
        let cleanedTokens = sensitiveTokens
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 }
            .sorted { $0.count > $1.count }

        for token in cleanedTokens {
            result = replaceCaseInsensitive(in: result, target: token, with: redactedPlaceholder)
        }

        // 2. Redact macOS home directory paths (e.g. /Users/alice/... -> /Users/[REDACTED]/...).
        result = redactRegex(
            in: result,
            pattern: #"(/Users/)([^/\s"'`]+)"#,
            template: "$1\(redactedPlaceholder)"
        )

        // 3. Redact explicit serial-number key/value fragments if any appear in model or error strings.
        result = redactRegex(
            in: result,
            pattern: #"(?i)\b(serial(?:[\s_-]?number)?|s/n|sn)\s*[:=]\s*([A-Za-z0-9._-]{3,})"#,
            template: "$1: \(redactedPlaceholder)"
        )

        // 4. Redact standard UUIDs (e.g. Continuity/virtual AVFoundation unique IDs).
        result = redactRegex(
            in: result,
            pattern: #"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b"#,
            template: redactedPlaceholder
        )

        return result
    }

    /// Escapes Markdown table cell delimiters and collapses newlines after sanitizing.
    static func markdownCell(_ text: String, sensitiveTokens: [String] = []) -> String {
        let cleaned = sanitize(text, sensitiveTokens: sensitiveTokens)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "|", with: "\\|")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "—" : cleaned
    }

    private static func replaceCaseInsensitive(in text: String, target: String, with replacement: String) -> String {
        guard !target.isEmpty else { return text }
        var output = ""
        var searchStart = text.startIndex
        while let range = text.range(
            of: target,
            options: [.caseInsensitive],
            range: searchStart..<text.endIndex
        ) {
            output += text[searchStart..<range.lowerBound]
            output += replacement
            searchStart = range.upperBound
        }
        output += text[searchStart..<text.endIndex]
        return output
    }

    private static func redactRegex(in text: String, pattern: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: fullRange, withTemplate: template)
    }
}

// MARK: - GitHub Issue & Compatibility Report Generator

/// Generates sanitized GitHub-Issue-ready Markdown diagnostic reports and compatibility rows.
/// Never includes serial numbers, raw AVFoundation device IDs, or camera images.
enum DiagnosticReportGenerator {

    static func suggestedFilename(for snapshot: CameraDiagnosticsSnapshot) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let dateStamp = formatter.string(from: snapshot.generatedAt)

        if let rawName = snapshot.cameraName {
            let cleanName = DiagnosticReportSanitizer
                .sanitize(rawName, sensitiveTokens: snapshot.sensitiveIdentifiers)
                .replacingOccurrences(of: DiagnosticReportSanitizer.redactedPlaceholder, with: "")
            let slug = cleanName
                .lowercased()
                .map { ($0.isASCII && ($0.isLetter || $0.isNumber)) ? $0 : Character("-") }
                .reduce(into: "") { acc, char in
                    if char == "-" && acc.last == "-" { return }
                    acc.append(char)
                }
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if !slug.isEmpty {
                let bounded = String(slug.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                return "MacWebcamController-Diagnostics-\(bounded)-\(dateStamp).md"
            }
        }
        return "MacWebcamController-Diagnostics-\(dateStamp).md"
    }

    /// Renders a complete sanitized Markdown report suitable for pasting into a GitHub Issue.
    static func markdownReport(
        for snapshot: CameraDiagnosticsSnapshot,
        environment: SystemEnvironmentInfo = .current()
    ) -> String {
        let tokens = snapshot.sensitiveIdentifiers
        let sanitize: (String) -> String = { DiagnosticReportSanitizer.sanitize($0, sensitiveTokens: tokens) }
        let cell: (String) -> String = { DiagnosticReportSanitizer.markdownCell($0, sensitiveTokens: tokens) }

        var lines: [String] = []
        lines.append("# MacWebcamController Diagnostic Report")
        lines.append("")
        lines.append("> **Privacy notice:** This report is automatically sanitized for GitHub Issues. Serial numbers, raw device unique IDs, user paths, and camera images are excluded.")
        lines.append("")

        // MARK: Environment & Permissions
        lines.append("## Environment & Permissions")
        lines.append("")
        lines.append("| Field | Value |")
        lines.append("|---|---|")
        lines.append("| App Version | \(cell("\(environment.appVersion) (\(environment.appBuild))")) |")
        lines.append("| macOS | \(cell(environment.macOSVersion)) |")
        lines.append("| Architecture | \(cell(environment.architecture)) |")
        lines.append("| Generated (UTC) | \(formatUTC(snapshot.generatedAt)) |")
        lines.append("| Camera Permission | **\(snapshot.permissionStatus.displayName)** |")
        lines.append("| Compatibility Rating | **\(snapshot.compatibilityRating.rawValue)** |")
        lines.append("")

        // MARK: Camera & USB Overview
        lines.append("## Camera & USB Status")
        lines.append("")
        lines.append("| Field | Value |")
        lines.append("|---|---|")
        lines.append("| Manufacturer | \(cell(snapshot.manufacturer ?? "Unknown")) |")
        lines.append("| Model / Name | \(cell(snapshot.cameraName ?? "No Camera Selected")) |")
        if let modelID = snapshot.modelID, !modelID.isEmpty {
            lines.append("| Model ID | `\(cell(modelID))` |")
        }
        lines.append("| USB Vendor ID | \(formatUSBID(snapshot.vendorID)) |")
        lines.append("| USB Product ID | \(formatUSBID(snapshot.productID)) |")
        lines.append("| USB Connection Status | \(cell(snapshot.usbConnectionStatus.displayName)) |")
        lines.append("| Status Details | \(cell(snapshot.usbConnectionStatus.detailMessage)) |")
        if let deviceType = snapshot.deviceTypeName {
            lines.append("| Device Type | \(cell(deviceType)) |")
        }
        if let transport = snapshot.transportTypeName {
            lines.append("| Transport | \(cell(transport)) |")
        }
        if let uvc = snapshot.uvcMetadata {
            lines.append("| UVC Spec Version | \(uvc.uvcVersionString.map { "UVC \($0)" } ?? "Unknown") |")
            lines.append("| Firmware (bcdDevice) | \(uvc.firmwareVersionString ?? "Unknown") |")
            lines.append("| USB Speed | \(uvc.usbSpeed?.displayName ?? "Unknown") |")
            lines.append("| VC Interface | \(uvc.vcInterfaceNumber) |")
            lines.append("| Processing Unit (PU) ID | \(uvc.processingUnitID) (`bmControls: \(uvc.puBitmaskHex)`) |")
            lines.append("| Camera Terminal (CT) ID | \(uvc.cameraTerminalID) (`bmControls: \(uvc.ctBitmaskHex)`) |")
            lines.append("| Serial Number Reported | \(uvc.hasSerialNumber ? "Yes (omitted)" : "No") |")
        }
        if let av = snapshot.avDiagnostics {
            lines.append("| AVFoundation Connected | \(av.isConnected ? "Yes" : "No") |")
            lines.append("| Camera Suspended | \(av.isSuspended ? "Yes" : "No") |")
            lines.append("| In Use by Another App | \(av.isInUseByAnotherApplication ? "Yes" : "No") |")
        }
        if let discovery = snapshot.discoverySummary {
            lines.append("| IOKit Discovery | \(discovery.vcInterfaceCount) VC interface(s), \(discovery.openedDeviceCount) opened |")
            if !discovery.issues.isEmpty {
                let issueSummary = discovery.issues
                    .map { "IF \($0.vcInterfaceNumber): \(sanitize($0.reason))" }
                    .joined(separator: "; ")
                lines.append("| Discovery Issues | \(cell(issueSummary)) |")
            }
        }
        lines.append("")

        // MARK: UVC Controls
        lines.append("## UVC Controls")
        lines.append("")
        if let probe = snapshot.probeReport {
            if probe.includedUnadvertisedControls {
                lines.append("_Includes deep probe of unadvertised UVC selectors._")
                lines.append("")
            }
            lines.append("| Control | Unit / Selector | Descriptor | GET_INFO | Current | Min | Max | Default | Step | Status / Notes |")
            lines.append("|---|---|---|---|---:|---:|---:|---:|---:|---|")
            for item in probe.controls {
                let unitSelector = "\(item.control.unitType.shortName) `\(item.control.selectorHex)` (\(item.control.dataFormatDescription))"
                let infoText: String
                if let caps = item.infoCapabilities {
                    infoText = caps.summary
                } else if let infoError = item.infoError {
                    infoText = "Error: \(sanitize(infoError))"
                } else {
                    infoText = "—"
                }
                let notes: String
                if item.requestErrors.isEmpty {
                    notes = item.statusLabel
                } else {
                    let errorList = item.requestErrors
                        .map { "\($0.requestCode): \(sanitize($0.message))" }
                        .joined(separator: "; ")
                    notes = "\(item.statusLabel) — \(errorList)"
                }
                lines.append("| \(cell(item.control.displayName)) | \(unitSelector) | \(item.descriptorStatus.displayName) | \(cell(infoText)) | \(formatOptInt(item.currentValue)) | \(formatOptInt(item.minimum)) | \(formatOptInt(item.maximum)) | \(formatOptInt(item.defaultValue)) | \(formatOptInt(item.resolution)) | \(cell(notes)) |")
            }
            lines.append("")

            // MARK: Auto-Mode Controls
            lines.append("### Automatic Mode Controls")
            lines.append("")
            lines.append("| Auto Control | Unit / Selector | Descriptor | GET_INFO | Current State | Supported Modes | Status / Notes |")
            lines.append("|---|---|---|---|---|---|---|")
            for auto in probe.autoControls {
                let unitSelector = "\(auto.control.unitType.shortName) `\(auto.control.selectorHex)`"
                let descriptorText = auto.advertisedInDescriptor ? "Advertised" : "Not Advertised"
                let infoText: String
                if let caps = auto.infoCapabilities {
                    infoText = caps.summary
                } else if let err = auto.infoError {
                    infoText = "Error: \(sanitize(err))"
                } else {
                    infoText = "—"
                }
                let currentText = auto.currentValueDescription ?? "—"
                let modesText = auto.supportedModeNames.isEmpty ? "—" : auto.supportedModeNames.joined(separator: ", ")
                let noteText = auto.currentError.map { "\(auto.statusLabel) — \(sanitize($0))" } ?? auto.statusLabel
                lines.append("| \(cell(auto.control.displayName)) | \(unitSelector) | \(descriptorText) | \(cell(infoText)) | \(cell(currentText)) | \(cell(modesText)) | \(cell(noteText)) |")
            }
            lines.append("")
        } else {
            lines.append("_No UVC hardware probe data available (no active UVC device)._")
            lines.append("")
        }

        // MARK: Available Video Formats
        lines.append("## Available Video Formats")
        lines.append("")
        let formats = snapshot.videoFormats
        if formats.isEmpty {
            lines.append("_No video formats reported._")
        } else {
            lines.append("| Resolution | Pixel Format | Frame Rates |")
            lines.append("|---|---|---|")
            for format in formats {
                lines.append("| \(format.asciiResolutionString) | \(cell(format.pixelFormatName)) | \(cell(format.frameRateRangeString)) |")
            }
        }
        lines.append("")

        // MARK: Failed Control Requests
        lines.append("## Failed Control Requests")
        lines.append("")
        let failures = snapshot.allFailedRequests
        if failures.isEmpty {
            lines.append("_No failed control requests recorded._")
        } else {
            lines.append("| Timestamp (UTC) | Source | Control | Request | Value | Error |")
            lines.append("|---|---|---|---|---:|---|")
            for failure in failures {
                lines.append("| \(formatUTC(failure.timestamp)) | \(failure.source.rawValue) | \(cell(failure.controlName)) | `\(cell(failure.requestCode))` | \(formatOptInt(failure.attemptedValue)) | \(cell(failure.errorDescription)) |")
            }
        }
        lines.append("")

        // MARK: Compatibility List Entry
        lines.append("## Compatibility List Entry")
        lines.append("")
        lines.append("Ready-to-submit row for `docs/COMPATIBILITY.md`:")
        lines.append("")
        lines.append("```markdown")
        lines.append(compatibilityMarkdownRow(for: snapshot, environment: environment))
        lines.append("```")
        lines.append("")

        return lines.joined(separator: "\n")
    }

    /// Generates a single sanitized Markdown table row suitable for `docs/COMPATIBILITY.md`.
    static func compatibilityMarkdownRow(
        for snapshot: CameraDiagnosticsSnapshot,
        environment: SystemEnvironmentInfo = .current()
    ) -> String {
        let tokens = snapshot.sensitiveIdentifiers
        let cell: (String) -> String = { DiagnosticReportSanitizer.markdownCell($0, sensitiveTokens: tokens) }

        let manufacturer = cell(snapshot.manufacturer ?? "Unknown")
        let model = cell(snapshot.cameraName ?? "Unknown")
        let vidPid: String
        if let vid = snapshot.vendorIDHex, let pid = snapshot.productIDHex {
            vidPid = "`\(vid):\(pid)`"
        } else {
            vidPid = "—"
        }
        let uvcVersion = snapshot.uvcMetadata?.uvcVersionString.map { "UVC \($0)" } ?? "—"
        let usableControls = snapshot.usableControls.map(\.control.displayName)
        let controlsSummary = usableControls.isEmpty
            ? "None"
            : "\(usableControls.count)/\(snapshot.totalControlCount) (\(usableControls.joined(separator: ", ")))"
        let autoModes = snapshot.supportedAutoControls.map { shortAutoLabel($0.control) }
        let autoSummary = autoModes.isEmpty ? "None" : autoModes.joined(separator: ", ")
        let status = snapshot.compatibilityRating.markdownLabel
        let macOS = cell(environment.macOSVersion)

        return "| \(manufacturer) | \(model) | \(vidPid) | \(uvcVersion) | \(cell(controlsSummary)) | \(cell(autoSummary)) | \(status) | \(macOS) |"
    }

    // MARK: - Formatting Helpers

    private static func formatUSBID(_ id: UInt16) -> String {
        guard id != 0 else { return "Unavailable" }
        return String(format: "`0x%04X` (%d)", id, id)
    }

    private static func formatOptInt(_ value: Int?) -> String {
        value.map(String.init) ?? "—"
    }

    private static func formatUTC(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func shortAutoLabel(_ control: UVCAutoControl) -> String {
        switch control {
        case .autoExposure:     "AE"
        case .autoWhiteBalance: "AWB"
        case .autoFocus:        "AF"
        }
    }
}
