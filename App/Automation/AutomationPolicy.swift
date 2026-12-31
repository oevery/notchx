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

    private(set) var volumeWinner: AutomationRule?
    private(set) var lockWinner: AutomationRule?
    private(set) var matched: Set<UUID> = []
    private(set) var unknown: Set<UUID> = []
    private var needsBaseline = true
    private var manual: AutomationRule?
    private(set) var waitingForEntry = false

    func isManual(_ rule: AutomationRule) -> Bool {
        manual?.outputUID == rule.outputUID
    }

    mutating func accept(_ snapshot: AutomationSnapshot, rules: [AutomationRule],
                         baseline: Bool) -> Decision {
        if baseline { self = AutomationPolicy() }
        unknown = Set(snapshot.unknown)
        matched = Set(snapshot.matched)
        if let manual, !matched.contains(manual.id), !unknown.contains(manual.id) {
            self.manual = nil
        }
        let lock = firstCandidate(in: rules, for: \.locksScreen)
        lockWinner = lock.flatMap { matched.contains($0.id) ? $0 : nil }
        let next = firstCandidate(in: rules, for: \.adjustsVolume)
        if let next, unknown.contains(next.id) { return .none }
        let previous = volumeWinner
        volumeWinner = next
        if needsBaseline || next?.id != previous?.id {
            waitingForEntry = needsBaseline && next != nil
        }
        defer { needsBaseline = false }
        guard !needsBaseline, next?.id != previous?.id else { return .none }
        if let next {
            return manual?.outputUID == next.outputUID ? .none : .apply(next)
        }
        if let previous { return .leave(previous) }
        return .none
    }

    mutating func setManualOverride(_ rule: AutomationRule?) {
        waitingForEntry = false
        manual = rule
    }

    func firstCandidate(in rules: some Collection<AutomationRule>, for action: KeyPath<AutomationRule, Bool>) -> AutomationRule? {
        rules.first { $0[keyPath: action] && (matched.contains($0.id) || unknown.contains($0.id)) }
    }

    func permitsVolume(_ id: UUID, rules: [AutomationRule]) -> Bool {
        firstCandidate(in: rules, for: \.adjustsVolume)?.id == id && matched.contains(id)
    }

    enum Priority: Equatable {
        case first
        case waiting(AutomationRule)
        case lower(AutomationRule)
        case ahead(AutomationRule)

        var related: AutomationRule? {
            switch self {
            case .first: nil
            case .waiting(let rule), .lower(let rule), .ahead(let rule): rule
            }
        }

        var title: String {
            switch self {
            case .first: L10n.text("First priority")
            case .waiting(let rule): L10n.format("Waiting for %@ to resolve", rule.name)
            case .lower(let rule): L10n.format("Handled by %@", rule.name)
            case .ahead(let rule): L10n.format("Takes priority over: %@", rule.name)
            }
        }
    }

    func priority(of rule: AutomationRule, for action: KeyPath<AutomationRule, Bool>,
                  in rules: [AutomationRule], preview: Bool = false) -> Priority {
        let position = rules.firstIndex { $0.id == rule.id } ?? rules.endIndex
        if let higher = firstCandidate(in: rules[..<position], for: action) {
            return unknown.contains(higher.id) ? .waiting(higher) : .lower(higher)
        }
        if preview, let lower = firstCandidate(in: rules.dropFirst(position + 1), for: action),
           matched.contains(lower.id) {
            return .ahead(lower)
        }
        return .first
    }

    struct Preview {
        let match: AutomationSnapshot.Match
        let details: [String: AutomationSnapshot.Match]
        let volume: Priority?
        let lock: Priority?
    }

    static func preview(_ draft: AutomationRule, snapshot: AutomationSnapshot, rules: [AutomationRule]) -> Preview? {
        guard let match = snapshot.preview, let details = snapshot.details else { return nil }
        var sample = AutomationPolicy()
        sample.matched = Set(snapshot.matched)
        sample.unknown = Set(snapshot.unknown)
        let peers = rules.filter { $0.enabled && $0.id != draft.id }
        for (rule, result) in zip(peers, snapshot.comparison ?? []) {
            if result == .matched { sample.matched.insert(rule.id) }
            if result == .unknown { sample.unknown.insert(rule.id) }
        }
        let order = rules.filter { $0.enabled || $0.id == draft.id }
        func outcome(_ action: KeyPath<AutomationRule, Bool>) -> Priority? {
            guard draft[keyPath: action], match == .matched else { return nil }
            return sample.priority(of: draft, for: action, in: order, preview: true)
        }
        return Preview(match: match, details: details, volume: outcome(\.adjustsVolume), lock: outcome(\.locksScreen))
    }
}
