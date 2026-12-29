import Foundation

struct AutomationOutput: Equatable {
    let uid: String
    let volume: Float?
    let writable: Bool
}

enum AutomationResult: String, Codable {
    case pending, applied, restored, overridden, unavailable, uncertain, failed

    var title: String {
        switch self {
        case .pending: return L10n.text("Waiting for audio output")
        case .applied: return L10n.text("Volume applied")
        case .restored: return L10n.text("Volume restored")
        case .overridden: return L10n.text("Manual adjustment")
        case .unavailable: return L10n.text("Output unavailable")
        case .uncertain: return L10n.text("Change unconfirmed")
        case .failed: return L10n.text("Volume change failed.")
        }
    }
}

struct AutomationReceipt: Codable, Equatable {
    let ruleID: UUID
    let date: Date
    var result: AutomationResult
}

/// The first conclusive state is a baseline. Unknown facts preserve the last
/// decision, including whether a later match would be a genuine transition.
struct AutomationPolicy {
    enum Decision: Equatable {
        case none
        case apply(AutomationRule)
        case leave(AutomationRule)
    }

    private(set) var winner: AutomationRule?
    private(set) var matched: Set<UUID> = []
    private(set) var unknown: Set<UUID> = []
    private var needsBaseline = true
    private var manual: AutomationRule?

    mutating func accept(_ snapshot: AutomationSnapshot, rules: [AutomationRule],
                         baseline: Bool) -> Decision {
        if baseline { self = AutomationPolicy() }
        unknown = Set(snapshot.unknown)
        matched = Set(snapshot.matched)
        if let manual, !matched.contains(manual.id), !unknown.contains(manual.id) {
            self.manual = nil
        }
        let next = rules.first { matched.contains($0.id) || unknown.contains($0.id) }
        if let next, unknown.contains(next.id) { return .none }
        let previous = winner
        winner = next
        defer { needsBaseline = false }
        guard !needsBaseline, next?.id != previous?.id else { return .none }
        if let next {
            return manual?.outputUID == next.outputUID ? .none : .apply(next)
        }
        if let previous { return .leave(previous) }
        return .none
    }

    mutating func setManualOverride(_ rule: AutomationRule?) {
        manual = rule
    }

    func permits(_ id: UUID, rules: [AutomationRule]) -> Bool {
        let first = rules.first { matched.contains($0.id) || unknown.contains($0.id) }
        return first?.id == id && matched.contains(id)
    }

    enum Preview: Equatable {
        case matched, unmatched, unknown, lowerPriority(String), takesPriority(String)

        var title: String {
            switch self {
            case .matched: return L10n.text("Matched")
            case .unmatched: return L10n.text("Not matched")
            case .unknown: return L10n.text("Waiting for device or permission")
            case .lowerPriority(let name): return L10n.format("Blocked by higher priority rule: %@", name)
            case .takesPriority(let name): return L10n.format("Takes priority over: %@", name)
            }
        }
    }

    func preview(_ draft: AutomationRule, match: AutomationSnapshot.Match, rules: [AutomationRule]) -> Preview {
        switch match {
        case .unknown: return .unknown
        case .unmatched: return .unmatched
        case .matched: break
        }
        let position = rules.firstIndex { $0.id == draft.id } ?? rules.endIndex
        if let higher = rules[..<position].first(where: { unknown.contains($0.id) || matched.contains($0.id) }) {
            return .lowerPriority(higher.name)
        }
        if let lower = rules.dropFirst(position + 1).first(where: { matched.contains($0.id) }) {
            return .takesPriority(lower.name)
        }
        return .matched
    }
}
