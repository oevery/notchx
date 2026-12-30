import Foundation

enum NoticeStyle: String, Codable, CaseIterable {
    case floating, native, integrated
    var title: String {
        switch self {
        case .floating: L10n.text("Floating capsule")
        case .native: L10n.text("Native card")
        case .integrated: L10n.text("Inside island")
        }
    }
}

enum NoticeDelivery: String, Codable, CaseIterable {
    case automatic, history, off
    var title: String {
        switch self {
        case .automatic: L10n.text("Banner and history")
        case .history: L10n.text("History only")
        case .off: L10n.text("Off")
        }
    }
}

struct NoticePreferences: Codable {
    static let key = "module.notifications.presentation"
    var style = NoticeStyle.floating
    var expand = true
    var delivery: [String: NoticeDelivery] = [:]

    func delivery(for kind: NoticeEvent.Kind) -> NoticeDelivery {
        delivery[kind.rawValue] ?? (kind == .completed ? .history : .automatic)
    }

    static func read(_ store: UserDefaults) -> Self {
        guard let data = store.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
}

enum NoticeCategory: CaseIterable {
    case agent, notch, automation
    var title: String {
        switch self {
        case .agent: L10n.text("Agent")
        case .notch: "NotchX"
        case .automation: L10n.text("Automation")
        }
    }
}

struct NoticeEvent: Identifiable {
    enum Kind: String, CaseIterable {
        case approval, input, completed, failed, automation, engine, calendar, battery, awake

        var category: NoticeCategory {
            switch self {
            case .approval, .input, .completed, .failed: .agent
            case .automation, .engine: .automation
            default: .notch
            }
        }

        var title: String {
            switch self {
            case .approval: L10n.text("Approval requested")
            case .input: L10n.text("Your reply is needed")
            case .completed: L10n.text("Turn finished")
            case .failed: L10n.text("Turn failed")
            case .automation: L10n.text("Automation action failed")
            case .engine: L10n.text("Automation unavailable")
            case .calendar: L10n.text("Calendar reminder")
            case .battery: L10n.text("Low battery")
            case .awake: L10n.text("Keep Awake ended")
            }
        }

        var icon: String {
            switch self {
            case .calendar: "calendar"
            case .battery: "battery.25percent"
            case .awake: "timer"
            case .automation, .engine: "bolt.trianglebadge.exclamationmark"
            default: "terminal"
            }
        }
    }

    enum Action: Hashable {
        case session(AgentSessionID)
        case approval(AgentApproval.ID, AgentSessionID, String)
        case input(AgentSessionID, String, String?)
        case reminder(CalendarEventSnapshot.ID)
        case module(ModuleType)
        case automation

        @MainActor func open(in state: AppState) -> Bool {
            switch self {
            case .module(let module):
                guard state.isModuleEnabled(module) else { return false }
                state.presentFullExpandedModule(module)
            case .automation:
                SettingsNavigation.shared.selectedPane = .automation
                AppDelegate.showSettingsWindow(fromIsland: state)
            case .reminder(let id):
                guard state.calendarEnabled, state.calendarManager.reminderEvent?.id == id,
                      state.calendarManager.focusReminder() else { return false }
                state.presentFullExpandedModule(.calendar)
            case .session(let id), .approval(_, let id, _), .input(let id, _, _):
                guard state.agentEnabled else { return false }
                let manager = AgentManager.shared
                guard manager.connection == .connected, manager.interaction.liveSessionIDs.contains(id) else { return false }
                if case .approval(let request, _, let turn) = self {
                    guard manager.activeSession(id, turn: turn) != nil, manager.interaction.approvals.contains(where: {
                        $0.id == request && $0.sessionID == id && $0.turnID == turn && $0.expiresAt > Date()
                    }) else { return false }
                    manager.showApproval(request)
                } else {
                    guard let group = manager.groups.first(where: { $0.id == id }) else { return false }
                    if case .input(_, let request, let turn) = self {
                        guard group.root.runID == turn, manager.activeInputID(for: group) == request else { return false }
                    }
                    manager.selectSession(id)
                }
                state.presentFullExpandedModule(.agent)
            }
            return true
        }
    }

    let id: String
    let kind: Kind
    let action: Action
    let timestamp: Date
    let detail: String
    var category: NoticeCategory { kind.category }
    var urgent: Bool { kind == .approval || kind == .input || kind == .failed || kind == .engine }
}

struct NoticePreview {
    let id: String
    let source: String
    let title: String
    let body: String
    let icon: String
    let timestamp: Date
    let urgent: Bool

    init(_ event: NoticeEvent, showDetails: Bool) {
        id = event.id
        source = event.category.title
        title = showDetails ? event.kind.title : source
        body = showDetails ? event.detail : L10n.text("Preview hidden")
        icon = showDetails ? event.kind.icon : "bell.fill"
        timestamp = event.timestamp
        urgent = showDetails && event.urgent
    }
}
