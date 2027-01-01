import Foundation

struct CameraRule: Identifiable, Codable, Equatable, Sendable {
    enum Trigger: Codable, Equatable, Sendable {
        case application(bundleID: String, name: String)
        // Calendar weekdays use Sunday = 1, independent of the displayed week start.
        case schedule(weekdays: Set<Int>, minute: Int)

        func overlaps(_ other: Trigger) -> Bool {
            switch (self, other) {
            case let (.application(lhs, _), .application(rhs, _)):
                lhs == rhs
            case let (.schedule(days, time), .schedule(otherDays, otherTime)):
                time == otherTime && !days.isDisjoint(with: otherDays)
            default:
                false
            }
        }
    }

    var id = UUID()
    var trigger: Trigger
    var presetID: UUID
    var enabled = true
}

struct CameraRules: Codable, Equatable, Sendable {
    var rules: [CameraRule] = []
    var watchdog = false

    struct Match: Equatable {
        let rule: CameraRule
        let day: Date?
    }

    /// The latest start today resumes after leaving a matching app. Including the
    /// day lets the same schedule fire tomorrow without replaying it on each tick.
    func match(appID: String?, now: Date, calendar: Calendar, applicable: Set<UUID>) -> Match? {
        let weekday = calendar.component(.weekday, from: now)
        let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        var latest = -1
        var scheduled: CameraRule?
        for rule in rules where rule.enabled && applicable.contains(rule.presetID) {
            switch rule.trigger {
            case let .application(bundleID, _):
                if bundleID == appID { return Match(rule: rule, day: nil) }
            case let .schedule(days, start):
                if days.contains(weekday), start <= minute, start > latest {
                    latest = start
                    scheduled = rule
                }
            }
        }
        return scheduled.map { Match(rule: $0, day: calendar.startOfDay(for: now)) }
    }
}
