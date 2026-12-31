import Foundation

/// Only retain display metadata for the lifetime of a visible Agent page.
struct MagpieSession: Decodable, Sendable {
    let agent: String
    let id: String
    let role: String?
    let title: String?
    let project: String?

    private enum CodingKeys: String, CodingKey { case agent, id, role, title, cwd }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        agent = try fields.decode(String.self, forKey: .agent)
        id = try fields.decode(String.self, forKey: .id)
        role = try fields.decodeIfPresent(String.self, forKey: .role)
        let raw = try fields.decodeIfPresent(String.self, forKey: .title) ?? ""
        let line = raw.prefix(256).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        title = line.isEmpty ? nil : line
        let cwd = try fields.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        let name = (cwd as NSString).lastPathComponent
        project = name.isEmpty || name == "/" ? nil : name
    }

    static func load(executable: URL) async throws -> [Self] {
        let data = try await AdapterProcessRunner.run(executable: executable,
            arguments: ["sessions", "--limit", "30", "--json"], timeout: 4, maximumOutputBytes: 2 * 1024 * 1024)
        try Task.checkCancellation()
        return try JSONDecoder().decode([Self].self, from: data)
    }
}

struct AgentActivity {
    enum Identity: Hashable {
        case session(String, String)
        case event(UUID)
    }

    struct History {
        let id: Identity
        let target: AgentSession
        let latest: MagpieUsage.Row
        let time: Date?
        var previous: MagpieUsage.Row?

        // The ledger is newest first. Only resolve the latest route per main session
        // and, when needed, the last sample with a reasoning level for that model.
        static func collect(_ usage: MagpieUsage) -> [History] {
            let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            var result = [History]()
            var positions = [Identity: Int]()
            for entry in usage.rows ?? [] {
                guard let agent = entry.agent, let thread = entry.verifiedSession else { continue }
                let target = AgentSession(provider: agent, id: thread, project: nil)
                guard let id = target.identity else { continue }
                if let index = positions[id] {
                    let latest = result[index].latest
                    if latest.effort == nil, latest.askedEffort == nil, result[index].previous == nil,
                       entry.model == latest.model, entry.effort != nil || entry.askedEffort != nil {
                        result[index].previous = entry
                    }
                    continue
                }
                guard result.count < historyLimit else { continue }
                let time = entry.t.flatMap { (try? format.parse($0)) ?? (try? Date($0, strategy: .iso8601)) }
                positions[id] = result.count
                result.append(History(id: id, target: target, latest: entry, time: time))
            }
            return result
        }
    }

    struct Model {
        let routeID: Int64?
        let name: String
        let effort: String?
        let served: String?
        let reusedEffort: Bool

        var label: String { [name, effort].compactMap { $0 }.joined(separator: " · ") }

        init?(_ entry: MagpieUsage.Row, routes: [Int64: MagpieRoute], previous: [Model]) {
            self.init(routeID: entry.routeId, model: entry.model, effort: entry.effort,
                      askedEffort: entry.askedEffort, served: entry.served, routes: routes, previous: previous)
        }

        init?(routeID: Int64?, model: String?, effort: String?, askedEffort: String? = nil,
              served: String? = nil, routes: [Int64: MagpieRoute], previous: [Model]) {
            let route = routeID.flatMap { routes[$0] }
            let sameRequest = routeID.flatMap { id in previous.first { $0.routeID == id } }
            let names = [route?.asked, sameRequest?.name, model, served]
            guard let name = names.compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
            self.routeID = routeID
            self.name = name
            self.served = route?.served ?? served ?? sameRequest?.served
            let levels = [effort, route?.effort, route?.askedEffort, askedEffort]
            let current = levels.compactMap { $0 }.first { !$0.isEmpty }
            // A late route lookup can change the display name. Only an actual
            // observation for this request can follow it across that change.
            let verified = current ?? (sameRequest?.reusedEffort == false ? sameRequest?.effort : nil)
            let prior = previous.first { $0.name == name && $0.effort != nil }
            self.effort = verified ?? prior?.effort
            reusedEffort = verified == nil && self.effort != nil
        }
    }

    struct Row: Identifiable {
        let id: Identity
        var target: AgentSession
        var details: [Model] = []
        var models: [String] {
            var seen = Set<String>()
            return details.map(\.label).filter { seen.insert($0).inserted }
        }
        var count = 0
        var wasActive = false
        var milliseconds: Int?
        var event: AgentHookEnvelope?
        var timestamp: Date?
        var lastRequest: Date?

        mutating func apply(_ history: History, routes: [Int64: MagpieRoute]) -> Model? {
            var prior = details
            if let older = history.previous, let model = Model(older, routes: routes, previous: []) {
                prior.append(model)
            }
            let entry = history.latest
            let model = Model(entry, routes: routes, previous: prior)
            // Magpie timestamps a completed request at its start, before the last live sample.
            let completed = entry.routeId.map { id in details.contains { $0.routeID == id } } ?? false
            guard completed || (history.time ?? .distantPast) >= (lastRequest ?? .distantPast) else { return model }
            if let model { details = [model] }
            milliseconds = entry.ms
            lastRequest = history.time
            if (history.time ?? .distantPast) > (timestamp ?? .distantPast) {
                timestamp = history.time
                event = nil
            }
            return model
        }

        var context: String {
            var pieces = [String]()
            if target.title != nil, let project = target.project { pieces.append(project) }
            if target.title != nil || target.project != nil { pieces.append(target.name) }
            if let event {
                pieces.append(event.title)
                if let tool = event.tool { pieces.append(tool) }
            }
            return pieces.joined(separator: " · ")
        }
    }

    private static let historyLimit = 40
    private(set) var alerts: [Row] = []
    private(set) var rows: [Row] = []
    private(set) var unassociated = 0

    @MainActor
    mutating func update(from manager: AgentManager, now: Date = .now) {
        alerts = manager.recent.compactMap { event in
            guard manager.highlighted.contains(event.id) else { return nil }
            return Row(id: .event(event.id), target: manager.enriched(event.target),
                       event: event, timestamp: event.sentAt)
        }

        // Start from known sessions, not the current order of in-flight HTTP requests.
        var current = [Identity: Row]()
        for var row in rows {
            row.count = 0
            row.target = manager.enriched(row.target)
            current[row.id] = row
        }
        let previous = Set(current.keys)
        var order = rows.map(\.id)
        let routes = manager.routes
        var historyModels = [Identity: Model]()
        for history in manager.history {
            let id = history.id
            if current[id] == nil { order.append(id) }
            var row = current[id] ?? Row(id: id, target: manager.enriched(history.target))
            historyModels[id] = row.apply(history, routes: routes)
            current[id] = row
        }

        var liveOrder: [Identity] = []
        var liveModels = [Identity: [Model]]()
        unassociated = 0
        for request in (manager.activity?.active ?? []).sorted(by: { $0.id < $1.id }) {
            let target = manager.target(for: request)
            guard let id = target.identity else {
                unassociated += 1
                continue
            }
            if current[id] == nil { order.append(id) }
            var row = current[id] ?? Row(id: id, target: target)
            if row.count == 0 {
                liveOrder.append(id)
                row.wasActive = true
                row.event = nil
                row.milliseconds = nil
                row.timestamp = now
                row.lastRequest = now
            }
            row.count += 1
            if let ms = request.ms { row.milliseconds = max(row.milliseconds ?? 0, ms) }
            var prior = row.details
            if let history = historyModels[id] { prior.append(history) }
            if let model = Model(routeID: request.route, model: request.model, effort: request.effort,
                                 routes: routes, previous: prior) {
                liveModels[id, default: []].append(model)
            }
            current[id] = row
        }
        for id in liveOrder { current[id]?.details = liveModels[id] ?? [] }

        // Ordinary hooks annotate a verified session. A project name or event UUID
        // cannot identify a session, even if it is the only one on screen.
        for event in manager.recent where !manager.highlighted.contains(event.id) {
            let target = manager.enriched(event.target)
            guard let id = target.identity else { continue }
            if current[id] == nil {
                guard event.kind == .permission || event.kind == .notification else { continue }
                order.append(id)
                current[id] = Row(id: id, target: target)
            }
            guard var row = current[id], row.count == 0, event.sentAt > (row.timestamp ?? .distantPast) else { continue }
            row.event = event
            row.timestamp = event.sentAt
            if row.target.project == nil, target.project != nil { row.target = target }
            current[id] = row
        }

        // Keep the same visible slots through tool calls and gaps between requests.
        // Limit the retained history, without dropping a live session.
        let candidates = order.compactMap { current[$0] }
        let latest = candidates.filter { $0.count == 0 }.sorted {
            ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast)
        }.prefix(Self.historyLimit)
        let live = liveOrder.compactMap { current[$0] }
        let retained = Set(live.map(\.id)).union(latest.map(\.id))
        let stable = candidates.filter { previous.contains($0.id) && retained.contains($0.id) }
        let additions = (live + latest).filter { !previous.contains($0.id) }
        rows = stable + additions
    }

    var preview: [Row] {
        Array(rows.prefix(5)) + rows.dropFirst(5).filter(\.wasActive)
    }
}

extension AgentSession {
    var identity: AgentActivity.Identity? {
        guard let id, !id.isEmpty, !provider.isEmpty, provider != "auto" else { return nil }
        return .session(provider, id)
    }
}
