import Foundation

/// Wake only when the inactivity threshold could next be reached. All times in
/// this calculation are monotonic. The host's wall clock still owns time windows.
struct IdleLockSchedule {
    enum Step: Equatable {
        case stopped
        case sample(after: TimeInterval)
        case request(UUID)
    }

    private var activeRule: UUID?
    private var armedAt: TimeInterval = 0
    private var requestedAt: TimeInterval?

    mutating func next(rule: AutomationRule?, screen: AutomationSnapshot.Screen?, now: TimeInterval) -> Step {
        guard let rule, let minutes = rule.idleLockMinutes, let screen, !screen.locked else {
            self = IdleLockSchedule()
            return .stopped
        }
        if activeRule != rule.id {
            activeRule = rule.id
            armedAt = now
            requestedAt = nil
        }
        let threshold = TimeInterval(minutes * 60)
        guard let idle = screen.idleSeconds else { return .sample(after: 60) }
        let lastInput = now - idle
        // One request per idle period, even when the OS cannot confirm the lock.
        if let requestedAt, lastInput <= requestedAt { return .sample(after: threshold) }

        // Starting, reconnecting, waking or entering a new scene grants a full
        // interval. Any newer input moves the deadline forward.
        let remaining = max(armedAt, lastInput) + threshold - now
        if remaining > 0 { return .sample(after: max(1, remaining)) }
        requestedAt = now
        return .request(rule.id)
    }
}
