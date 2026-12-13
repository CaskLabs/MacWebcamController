import Foundation
import Observation

/// Parses and executes incoming `macwebcamcontroller://` URLs via `CameraAutomationService`.
@Observable
@MainActor
final class AutomationURLRouter {
    private let service: CameraAutomationService
    private(set) var lastHandledURL: URL?
    private(set) var lastResponse: AutomationResponse?

    init(service: CameraAutomationService) {
        self.service = service
    }

    @discardableResult
    func handle(_ url: URL) async -> AutomationResponse {
        lastHandledURL = url

        guard service.urlSchemeEnabled else {
            let response = AutomationResponse.failure(
                "URL scheme automation is disabled in Settings → Automation & Integrations.",
                code: "url_scheme_disabled"
            )
            lastResponse = response
            return response
        }

        do {
            let command = try AutomationURLScheme.parse(url)
            let response = await service.execute(command)
            lastResponse = response
            return response
        } catch {
            let response = AutomationResponse.failure(error.localizedDescription, code: "invalid_url")
            lastResponse = response
            return response
        }
    }
}
