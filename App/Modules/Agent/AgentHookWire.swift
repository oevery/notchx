import Foundation

enum AgentHookWireError: Error { case invalidMessage, unavailable, timedOut, busy, unsafePath }

/// The helper consumes the client's input. Only these fields cross the local socket.
struct AgentHookEnvelope: Codable, Sendable, Identifiable, Equatable {
    enum Kind: String, Codable, Sendable {
        case prompt, permission, interrupted, notification
        case turnEnded = "turn-end"
    }

    enum Source: String, Codable, Sendable {
        case auto, codex, claude, cursor, gemini
    }

    static let maximumBytes = 8192
    static let maximumInputBytes = 1024 * 1024
    let id: UUID
    let sentAt: Date
    let kind: Kind
    let source: Source
    let sessionID: String?
    let turnID: String?
    let requestID: String?
    let project: String?
    let tool: String?

    var isValid: Bool {
        guard abs(sentAt.timeIntervalSinceNow) < 30,
              [sessionID, turnID, requestID, project, tool].allSatisfy({ value in
                  guard let value else { return true }
                  return !value.isEmpty && value.utf8.count <= 512 &&
                      value.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { return false }
        switch kind {
        case .permission: return source == .codex || source == .claude
        case .interrupted: return source == .codex
        case .notification: return source == .claude
        case .prompt, .turnEnded: return true
        }
    }

    static func decodeHook(_ data: Data, event: String, agent: String) throws -> Self {
        guard data.count <= maximumInputBytes, let kind = Kind(rawValue: event),
              var source = Source(rawValue: agent),
              let input = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentHookWireError.invalidMessage
        }
        func field(_ key: String) -> String? {
            guard let text = input[key] as? String, !text.isEmpty, text.utf8.count <= 512,
                  text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return text
        }
        let name = field("hook_event_name")
        var session = field("session_id")
        switch (kind, source) {
        case (.permission, .codex), (.permission, .claude):
            guard name == "PermissionRequest" else { throw AgentHookWireError.invalidMessage }
        case (.interrupted, .codex):
            guard name == "Interrupt" else { throw AgentHookWireError.invalidMessage }
        case (.notification, .claude):
            guard name == "Notification" else { throw AgentHookWireError.invalidMessage }
        case (.prompt, .auto), (.turnEnded, .auto):
            // Portable events don't carry a provider argument. Recognize Codex only
            // when its rollout filename independently names the same thread.
            if let session, UUID(uuidString: session) != nil, field("turn_id") != nil,
               let path = input["transcript_path"] as? String,
               (path as NSString).lastPathComponent.hasPrefix("rollout-"),
               path.hasSuffix("-" + session + ".jsonl") {
                source = .codex
            } else if name == "BeforeAgent" || name == "AfterAgent" {
                source = .gemini
            } else if name == "beforeSubmitPrompt" || name == "stop" {
                source = .cursor
                session = session ?? field("conversation_id")
            }
        default: throw AgentHookWireError.invalidMessage
        }

        let directory = (input["cwd"] as? String).map { ($0 as NSString).lastPathComponent }
        let project = directory?.components(separatedBy: .controlCharacters).first.flatMap {
            $0.isEmpty ? nil : String($0.prefix(96))
        }
        let result = Self(id: UUID(), sentAt: Date(), kind: kind, source: source,
                          sessionID: session, turnID: field("turn_id"),
                          requestID: field("tool_use_id") ?? field("request_id"),
                          project: project, tool: field("tool_name"))
        guard result.isValid else { throw AgentHookWireError.invalidMessage }
        return result
    }
}
