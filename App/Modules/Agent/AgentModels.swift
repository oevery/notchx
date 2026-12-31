import AppKit

extension MagpiePlugin.Client {
    var applicationID: String? {
        switch self {
        case .codex: "com.openai.codex"
        case .claude: "com.anthropic.claudefordesktop"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .gemini: "com.google.GeminiMacOS"
        default: nil
        }
    }
}

struct AgentSession: Hashable, Sendable {
    let provider: String
    let id: String?
    let project: String?
    var title: String?
    var client: MagpiePlugin.Client?

    var name: String { (client ?? MagpiePlugin.Client(provider)).name }

    var shortID: String? { id.map { String($0.suffix(8)) } }

    var label: String { [name, project, shortID].compactMap { $0 }.joined(separator: " · ") }

    var url: URL? {
        guard provider == "codex", let id, let uuid = UUID(uuidString: id) else { return nil }
        return URL(string: "codex://threads/" + uuid.uuidString.lowercased())
    }
}

@MainActor
struct AgentNavigator {
    var handler: (URL) -> String? = { url in
        NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }
    var open: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    func openSession(_ session: AgentSession, in state: AppState) -> Bool {
        guard state.agentEnabled, let url = session.url, let expected = MagpiePlugin.Client.codex.applicationID,
              handler(url) == expected else { return false }
        return state.performExternalAction(for: .agent) { open(url) }
    }
}

extension AgentHookEnvelope {
    var target: AgentSession {
        AgentSession(provider: source.rawValue, id: sessionID, project: project)
    }

    var notice: NoticeEvent.Kind? {
        switch kind {
        case .prompt: nil
        case .permission: .approval
        case .notification: .input
        case .turnEnded: .completed
        case .interrupted: .interrupted
        }
    }

    var title: String { notice?.title ?? L10n.text("Prompt submitted") }

    var notificationDetail: String {
        [project, target.shortID, tool].compactMap { $0 }.joined(separator: " · ")
    }

    var detail: String {
        [target.name, notificationDetail].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    func repeats(_ other: Self) -> Bool {
        if id == other.id { return true }
        guard source == other.source, kind == other.kind,
              sessionID != nil, sessionID == other.sessionID, turnID == other.turnID else { return false }
        // Codex may issue several permission requests in one turn without a tool ID.
        // A turn ID alone cannot deduplicate those requests.
        if let requestID { return requestID == other.requestID }
        return turnID != nil && (kind == .prompt || kind == .turnEnded || kind == .interrupted)
    }
}
