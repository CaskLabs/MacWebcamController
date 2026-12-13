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
        (deviceTokens + [cameraID].compactMap { $0 })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    // Group 1 is the part to remove. Compile the fixed patterns once for all report cells.
    private static let patterns = [
        #"/Users/([^/\s"'\x60]+)"#,
        #"(?i)\b(?:serial(?:[\s_-]?number)?|s/n|sn)\s*[:=]\s*([^\s,;|)"'\x60]+)"#,
        #"(?i)\b([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\b"#,
        #"(\[REDACTED\])"#
    ].map { try! NSRegularExpression(pattern: $0) }

    /// Find all matches in the original text. A serial like "AB+CD EF" may overlap a
    /// key/value match, and even a single-letter identifier must not alter a replacement.
    static func sanitize(_ text: String, sensitiveTokens: [String] = []) -> String {
        guard !text.isEmpty else { return text }
        let source = text as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        var redactions = IndexSet()
        for pattern in patterns {
            for match in pattern.matches(in: text, range: fullRange) {
                let range = match.range(at: 1)
                redactions.insert(integersIn: range.lowerBound..<range.upperBound)
            }
        }

        for token in sensitiveTokens {
            let literal = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !literal.isEmpty else { continue }
            var remaining = fullRange
            while remaining.length > 0 {
                let match = source.range(of: literal, options: .caseInsensitive, range: remaining)
                guard match.location != NSNotFound, match.length > 0 else { break }
                redactions.insert(integersIn: match.lowerBound..<match.upperBound)
                remaining = NSRange(location: NSMaxRange(match), length: source.length - NSMaxRange(match))
            }
        }

        guard !redactions.isEmpty else { return text }
        let result = NSMutableString(string: text)
        for range in redactions.rangeView.reversed() {
            result.replaceCharacters(in: NSRange(range), with: redactedPlaceholder)
        }
        return result as String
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
        let deviceCell: (String) -> String = { DiagnosticReportSanitizer.markdownCell($0, sensitiveTokens: tokens) }
        let cell: (String) -> String = { DiagnosticReportSanitizer.markdownCell($0) }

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
        lines.append("| Manufacturer | \(deviceCell(snapshot.manufacturer ?? "Unknown")) |")
        lines.append("| Model / Name | \(deviceCell(snapshot.cameraName ?? "No Camera Selected")) |")
        if let modelID = snapshot.modelID, !modelID.isEmpty {
            lines.append("| Model ID | `\(deviceCell(modelID))` |")
        }
        lines.append("| USB Vendor ID | \(formatUSBID(snapshot.vendorID)) |")
        lines.append("| USB Product ID | \(formatUSBID(snapshot.productID)) |")
        lines.append("| USB Connection Status | \(cell(snapshot.usbConnectionStatus.displayName)) |")
        lines.append("| Status Details | \(deviceCell(snapshot.usbConnectionStatus.detailMessage)) |")
        if let deviceType = snapshot.deviceTypeName {
            lines.append("| Device Type | \(deviceCell(deviceType)) |")
        }
        if let transport = snapshot.transportTypeName {
            lines.append("| Transport | \(deviceCell(transport)) |")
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
                    .map { "IF \($0.vcInterfaceNumber): \($0.reason)" }
                    .joined(separator: "; ")
                lines.append("| Discovery Issues | \(deviceCell(issueSummary)) |")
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
                    infoText = "Error: \(infoError)"
                } else {
                    infoText = "—"
                }
                let notes: String
                if item.requestErrors.isEmpty {
                    notes = item.statusLabel
                } else {
                    let errorList = item.requestErrors
                        .map { "\($0.requestCode): \($0.message)" }
                        .joined(separator: "; ")
                    notes = "\(item.statusLabel) — \(errorList)"
                }
                lines.append("| \(cell(item.control.displayName)) | \(unitSelector) | \(item.descriptorStatus.displayName) | \(deviceCell(infoText)) | \(formatOptInt(item.currentValue)) | \(formatOptInt(item.minimum)) | \(formatOptInt(item.maximum)) | \(formatOptInt(item.defaultValue)) | \(formatOptInt(item.resolution)) | \(deviceCell(notes)) |")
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
                    infoText = "Error: \(err)"
                } else {
                    infoText = "—"
                }
                let currentText = auto.currentValueDescription ?? "—"
                let modesText = auto.supportedModeNames.isEmpty ? "—" : auto.supportedModeNames.joined(separator: ", ")
                let noteText = auto.currentError.map { "\(auto.statusLabel) — \($0)" } ?? auto.statusLabel
                lines.append("| \(cell(auto.control.displayName)) | \(unitSelector) | \(descriptorText) | \(deviceCell(infoText)) | \(cell(currentText)) | \(cell(modesText)) | \(deviceCell(noteText)) |")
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
                lines.append("| \(format.asciiResolutionString) | \(deviceCell(format.pixelFormatName)) | \(cell(format.frameRateRangeString)) |")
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
                lines.append("| \(formatUTC(failure.timestamp)) | \(failure.source.rawValue) | \(deviceCell(failure.controlName)) | `\(deviceCell(failure.requestCode))` | \(formatOptInt(failure.attemptedValue)) | \(deviceCell(failure.errorDescription)) |")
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
        let deviceCell: (String) -> String = { DiagnosticReportSanitizer.markdownCell($0, sensitiveTokens: tokens) }
        let cell: (String) -> String = { DiagnosticReportSanitizer.markdownCell($0) }

        let manufacturer = deviceCell(snapshot.manufacturer ?? "Unknown")
        let model = deviceCell(snapshot.cameraName ?? "Unknown")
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
