import Foundation

/// Magpie owns the Library and all edits to agent configuration.
struct MagpiePlugin {
    static let name = "notchx-alerts"
    static let hookCount = 6

    // Generated from Magpie's global hookAgents. The CLI still owns detection and selection.
    struct HookCatalog: Decodable {
        struct Entry: Decodable {
            let name: String
            let icon: String
        }

        let clients: [String: Entry]

        static let bundled: HookCatalog? = {
            guard let url = Bundle.main.url(forResource: "hooks", withExtension: "json", subdirectory: "AgentIcons"),
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(HookCatalog.self, from: data)
        }()
    }

    struct Client: Hashable, Identifiable, Decodable, Sendable {
        let rawValue: String
        let inventoryName: String?
        let icon: String?
        var id: String { rawValue }

        private enum CodingKeys: String, CodingKey {
            case rawValue = "id", inventoryName = "name", icon
        }

        init(_ id: String, name: String? = nil, icon: String? = nil) {
            rawValue = id
            inventoryName = name
            self.icon = icon
        }

        var hookEntry: HookCatalog.Entry? { HookCatalog.bundled?.clients[id] }

        static let codex = Client("codex")
        static let claude = Client("claude")
        static let cursor = Client("cursor")
        static let gemini = Client("gemini")

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }

        var name: String {
            switch id {
            case "codex": "ChatGPT"
            case "cursor": "Cursor"
            case "omp": inventoryName ?? "OMP"
            case "auto", "": L10n.text("Agent")
            default: inventoryName ?? hookEntry?.name ?? id
            }
        }

        var settingsName: String {
            self == .codex ? L10n.text("ChatGPT (Codex)") : name
        }

        static func validID(_ id: String) -> Bool {
            !id.isEmpty && id != "none" && id != "auto" && id.utf8.count <= 128 &&
                (id.first?.isLetter == true || id.first?.isNumber == true) &&
                id.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        }
    }

    struct Status: Equatable {
        enum State { case missing, ready, incomplete, disabled, differentSource }
        let state: State
        var selected: Set<String> = []
        var receiving: Set<String> = []

        var canSelect: Bool { state == .missing || state == .ready }
        var installed: Bool { state == .ready || state == .disabled || state == .incomplete }

        func receives(_ client: Client) -> Bool {
            state == .ready && selected.contains(client.id) && receiving.contains(client.id)
        }
    }

    enum Action: Equatable {
        case select(Client, Bool)
        case enable, repair, remove
    }

    enum Failure: Error { case changed, unconfirmed }

    private struct Library: Decodable {
        struct Plugin: Decodable {
            struct Target: Decodable {
                let agent: String
                let any: Bool
            }

            let name: String
            let source: String?
            let on: Bool?
            let hooks: [String]?
            let agents: [String]?
            let takes: [Target]?
        }

        let plugins: [Plugin]
    }

    let folder: URL
    let run: ([String]) async throws -> Data

    struct Inventory {
        var clients: [Client] = []
        var incomplete = false
    }

    // Magpie lists display names but stores IDs. Only accept an ID from the named client's usage.
    private func resolveClient(_ name: String) async throws -> Client {
        let help = try await run([name, "--help"])
        let lines = String(decoding: help, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == name else { throw Failure.unconfirmed }
        for line in lines.dropFirst() {
            let fields = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard fields.count >= 2, fields[0] == "magpie" else { continue }
            let id = String(fields[1])
            guard Client.validID(id) else { throw Failure.unconfirmed }
            return Client(id, name: name)
        }
        throw Failure.unconfirmed
    }

    func detectedClients(previous: [Client] = []) async throws -> Inventory {
        let data = try await run(["ls"])
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        var inventory = Inventory()
        var seen = Set<String>()
        for line in lines {
            let row = String(line.drop(while: \.isWhitespace))
            guard !row.isEmpty else { continue }
            guard let separator = row.range(of: #"\t| {2,}"#, options: .regularExpression) else {
                inventory.incomplete = true
                continue
            }
            let name = String(row[..<separator.lowerBound])
            let values = row[separator.upperBound...].drop(while: \.isWhitespace)
            if name.hasSuffix(" hidden") || values.hasPrefix("CLI not found") { continue }
            guard name.utf8.count <= 180, !name.hasPrefix("-") else {
                inventory.incomplete = true
                continue
            }
            try Task.checkCancellation()
            let client: Client
            if let cached = previous.first(where: { $0.inventoryName == name }) {
                client = cached
            } else if let resolved = try? await resolveClient(name) {
                client = resolved
            } else {
                inventory.incomplete = true
                continue
            }
            if seen.insert(client.id).inserted { inventory.clients.append(client) }
        }
        try Task.checkCancellation()
        return inventory
    }

    func status() async throws -> Status {
        let data = try await run(["library", "plugin", "list", "--json"])
        let library = try JSONDecoder().decode(Library.self, from: data)
        let matches = library.plugins.filter { $0.name == Self.name }
        guard let plugin = matches.first else { return Status(state: .missing) }
        guard matches.count == 1, let source = plugin.source, source.hasPrefix("/"),
              URL(fileURLWithPath: source).resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path
        else { return Status(state: .differentSource) }

        guard let enabled = plugin.on, let agents = plugin.agents else { throw Failure.unconfirmed }
        let complete = Set(plugin.hooks ?? []).count >= Self.hookCount
        let state: Status.State = if !complete { .incomplete } else if enabled { .ready } else { .disabled }
        return Status(state: state, selected: Set(agents),
                      receiving: Set(plugin.takes?.filter(\.any).map(\.agent) ?? []))
    }

    func apply(_ action: Action, from displayed: Status) async throws -> Status {
        let current = try await status()
        if case .select(let client, let enabled) = action {
            return try await select(client, enabled: enabled, current: current)
        }

        // Destructive operations must still refer to the exact registration the user saw.
        guard current.installed, current == displayed else { throw Failure.changed }
        let id = Self.name
        switch action {
        case .repair where current.state == .incomplete:
            // Updating a damaged plugin inherits its old targets unless cleared first.
            _ = try await run(["library", "plugin", "agents", id, "none"])
            let cleared = try await status()
            guard cleared.state == .incomplete, cleared.selected.isEmpty else {
                throw Failure.changed
            }
            _ = try await run(["library", "plugin", "update", id])
        case .enable where current.state == .disabled:
            _ = try await run(["library", "plugin", "on", id])
        case .remove:
            _ = try await run(["library", "plugin", "rm", id])
        default:
            throw Failure.changed
        }
        let result = try await status()
        switch action {
        case .repair where result.selected.isEmpty &&
            (result.state == .ready || result.state == .disabled): return result
        case .enable where result.state == .ready && result.selected == current.selected: return result
        case .remove where result.state == .missing: return result
        default: throw Failure.unconfirmed
        }
    }

    private func select(_ client: Client, enabled: Bool, current: Status) async throws -> Status {
        guard current.canSelect, Client.validID(client.id) else { throw Failure.changed }
        let agent = client.rawValue
        guard current.selected.contains(agent) != enabled else { return current }

        // The CLI replaces the whole list. Merge just this switch, including targets
        // that can only be managed in Magpie or currently receive no hooks.
        var selected = current.selected
        if enabled { selected.insert(agent) } else { selected.remove(agent) }
        if current.state == .missing {
            _ = try await run(["library", "plugin", "import", folder.path, "agents=" + agent])
        } else {
            let value = selected.isEmpty ? "none" : selected.sorted().joined(separator: ",")
            _ = try await run(["library", "plugin", "agents", Self.name, value])
        }
        let result = try await status()
        guard result.state == .ready, result.selected == selected else {
            throw Failure.unconfirmed
        }
        return result
    }
}

extension MagpiePlugin {
    init(folder: URL, executable: URL) {
        self.init(folder: folder) { arguments in
            try await AdapterProcessRunner.run(executable: executable, arguments: arguments,
                                               timeout: arguments == ["ls"] || arguments.last == "--help" ? 3 : 20,
                                               maximumOutputBytes: 2 * 1024 * 1024)
        }
    }
}
