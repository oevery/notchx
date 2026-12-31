import Combine
import Foundation

@MainActor
final class AgentManager: ObservableObject {
    static let shared = AgentManager(alerts: .shared, loadSessions: {
        guard let app = AgentAlertSettings.application, let executable = Bundle(url: app)?.executableURL else { return [] }
        return try await MagpieSession.load(executable: executable)
    })
    @Published private(set) var isEnabled = false
    @Published private(set) var listening = false
    @Published private(set) var activity: MagpieConcurrency?
    @Published private(set) var usage: MagpieUsage?
    @Published private(set) var checking = false
    @Published private(set) var loadingUsage = false
    @Published private(set) var recent: [AgentHookEnvelope] = []
    @Published private(set) var unseenAlerts = Set<UUID>()
    private(set) var highlighted = Set<UUID>()
    @Published private(set) var sessions: [MagpieSession] = []
    @Published private(set) var overview = AgentActivity()
    @Published private(set) var loadingSessions = false
    private(set) var history: [AgentActivity.History] = []
    private(set) var routes: [Int64: MagpieRoute] = [:]

    private let server: AgentHookServer
    private let gateway: MagpieClient?
    private let alerts: AgentAlertSettings?
    private let loadSessions: (@MainActor () async throws -> [MagpieSession])?
    private var sessionTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var usageTask: Task<Void, Never>?
    private var routeTask: Task<Void, Never>?
    private var liveRouteIDs = Set<Int64>()
    private var attentionExpiry: Task<Void, Never>?
    enum Section { case activity, usage }
    private var visiblePanels: [UUID: Section] = [:]
    private(set) var lifecycleGeneration = UUID()
    var onEvent: ((AgentHookEnvelope) -> Void)?

    init(server: AgentHookServer = AgentHookServer(), gateway: MagpieClient? = MagpieClient(),
         alerts: AgentAlertSettings? = nil,
         loadSessions: (@MainActor () async throws -> [MagpieSession])? = nil) {
        self.server = server
        self.gateway = gateway
        self.alerts = alerts
        self.loadSessions = loadSessions
    }

    var attentionCount: Int { unseenAlerts.count }
    var latestAlert: AgentHookEnvelope? { recent.first { unseenAlerts.contains($0.id) } }

    var provider: String {
        if let latestAlert { return latestAlert.source.rawValue }
        let agents = Set(activity?.active.compactMap(\.agent) ?? [])
        if agents.count == 1, let agent = agents.first { return agent }
        return "auto"
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        lifecycleGeneration = UUID()
        if enabled {
            refreshConnection()
        } else {
            server.stop()
            listening = false
            connectionTask?.cancel()
            connectionTask = nil
            closePanels()
            clearAlerts()
            checking = false
            activity = nil
            recent = []
            alerts?.resetDelivery()
        }
    }

    func refreshConnection() {
        guard isEnabled else { return }
        if !listening {
            let generation = lifecycleGeneration
            do {
                try server.start { [weak self] event in
                    Task { @MainActor in self?.receive(event, generation: generation) }
                }
                listening = true
            } catch {
                listening = false
            }
        }
        guard let gateway else { return }
        connectionTask?.cancel()
        checking = true
        connectionTask = Task { [weak self] in
            var connected = false
            var retry = 5
            while !Task.isCancelled {
                do {
                    if !connected { try await gateway.check() }
                    let snapshot = try await gateway.activity()
                    guard !Task.isCancelled, let self else { return }
                    self.checking = false
                    self.updateActivity(snapshot)
                    if !connected { self.startUsageUpdates() }
                    connected = true
                    retry = 5
                    try await Task.sleep(for: .seconds(snapshot.requests > 0 ? 2 : 5))
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.checking = false
                    self.stopUsageUpdates()
                    self.updateActivity(nil)
                    connected = false
                    try? await Task.sleep(for: .seconds(retry))
                    retry = min(retry * 2, 60)
                }
            }
        }
    }

    func updateActivity(_ snapshot: MagpieConcurrency?) {
        guard isEnabled, snapshot != activity else { return }
        activity = snapshot
        refreshOverview()
        if !visiblePanels.isEmpty { refreshRoutes() }
    }

    private func refreshOverview() {
        guard !visiblePanels.isEmpty else { return }
        overview.update(from: self)
    }

    func setPanel(_ section: Section?, owner: UUID) {
        guard let section, isEnabled else {
            if visiblePanels.removeValue(forKey: owner) != nil && visiblePanels.isEmpty { closePanels() }
            return
        }
        let first = visiblePanels.isEmpty
        visiblePanels[owner] = section
        if section == .activity && !unseenAlerts.isEmpty { unseenAlerts.removeAll() }
        guard first else { return }
        alerts?.refreshForPanel()
        startUsageUpdates()
        startSessionUpdates()
        refreshOverview()
        refreshRoutes()
    }

    private func closePanels() {
        visiblePanels.removeAll()
        stopUsageUpdates()
        sessionTask?.cancel()
        sessionTask = nil
        loadingSessions = false
        sessions = []
        overview = AgentActivity()
    }

    private func startSessionUpdates() {
        guard let loadSessions else { return }
        loadingSessions = true
        sessionTask = Task { [weak self] in
            while !Task.isCancelled {
                let records = try? await loadSessions()
                guard !Task.isCancelled, let self else { return }
                self.loadingSessions = false
                if let records { self.sessions = records }
                self.refreshOverview()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    private func stopUsageUpdates() {
        usageTask?.cancel()
        usageTask = nil
        routeTask?.cancel()
        routeTask = nil
        routes.removeAll()
        history.removeAll()
        liveRouteIDs.removeAll()
        usage = nil
        loadingUsage = false
    }

    private func refreshRoutes(historyChanged: Bool = false) {
        guard let gateway, let activity else { return }
        let live = Set(activity.active.compactMap(\.route))
        guard historyChanged || live != liveRouteIDs else { return }
        liveRouteIDs = live
        routeTask?.cancel()
        let recent = history.flatMap { [$0.latest.routeId, $0.previous?.routeId].compactMap { $0 } }
        let wanted = live.union(recent)
        routes = routes.filter { wanted.contains($0.key) }
        var scheduled = Set<Int64>()
        let missing = (live.sorted() + recent).filter { id in
            guard id > 0, scheduled.insert(id).inserted else { return false }
            guard let route = routes[id] else { return true }
            return !live.contains(id) && route.done == false
        }
        guard !missing.isEmpty else { return }
        routeTask = Task { [weak self] in
            for id in missing {
                guard !Task.isCancelled else { return }
                let route = try? await gateway.route(id: id)
                guard !Task.isCancelled, let self else { return }
                if let route {
                    self.routes[id] = route
                    self.refreshOverview()
                }
            }
        }
    }

    private func startUsageUpdates() {
        guard activity != nil, !visiblePanels.isEmpty, let gateway else { return }
        usageTask?.cancel()
        loadingUsage = true
        usageTask = Task { [weak self] in
            while !Task.isCancelled {
                let snapshot = try? await gateway.usage()
                guard !Task.isCancelled, let self else { return }
                self.loadingUsage = false
                self.usage = snapshot
                if let snapshot { self.history = AgentActivity.History.collect(snapshot) }
                self.refreshOverview()
                self.refreshRoutes(historyChanged: true)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func receive(_ event: AgentHookEnvelope, generation: UUID) {
        guard generation == lifecycleGeneration, isEnabled, event.isValid,
              !recent.contains(where: { event.repeats($0) }) else { return }
        recent.insert(event, at: 0)
        alerts?.observeEvent(event)
        if recent.count > 40 {
            let expired = recent.removeLast()
            highlighted.remove(expired.id)
            unseenAlerts.remove(expired.id)
        }
        if event.kind == .permission || event.kind == .notification {
            highlighted.insert(event.id)
            if !visiblePanels.values.contains(.activity) { unseenAlerts.insert(event.id) }
            attentionExpiry?.cancel()
            attentionExpiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                self?.clearAlerts()
                self?.refreshOverview()
            }
        }
        refreshOverview()
        onEvent?(event)
    }

    func open(_ row: AgentActivity.Row, using openSession: (AgentSession) -> Bool) -> Bool {
        guard openSession(row.target) else { return false }
        if case .event(let id) = row.id { markAlertViewed(id) }
        return true
    }

    func markAlertViewed(_ id: UUID) {
        guard highlighted.remove(id) != nil else { return }
        unseenAlerts.remove(id)
        if highlighted.isEmpty { attentionExpiry?.cancel() }
        refreshOverview()
    }

    private func clearAlerts() {
        attentionExpiry?.cancel()
        attentionExpiry = nil
        highlighted.removeAll()
        unseenAlerts.removeAll()
    }
}

extension AgentManager {
    var gatewayStatus: String {
        if checking { return L10n.text("Checking connection…") }
        return L10n.text(activity == nil ? "Magpie gateway unavailable" : "Connected to Magpie")
    }

    func enriched(_ target: AgentSession) -> AgentSession {
        var target = target
        target.client = usage?.client(for: target.provider)
            ?? alerts?.detected?.first { $0.id == target.provider }
            ?? target.client
        guard let id = target.id,
              let record = sessions.first(where: { $0.agent == target.provider && $0.id == id && $0.role == "main" })
        else { return target }
        return AgentSession(provider: target.provider, id: id, project: target.project ?? record.project,
                            title: record.title ?? target.title, client: target.client)
    }

    func target(for request: MagpieConcurrency.Request) -> AgentSession {
        let provider = request.agent ?? "auto"
        guard let session = request.session, !session.isEmpty else {
            return AgentSession(provider: provider, id: nil, project: nil)
        }
        if let event = recent.first(where: { $0.source.rawValue == provider && $0.sessionID == session }) {
            return enriched(event.target)
        }
        let row = usage?.rows?.first { $0.agent == provider && $0.session == session }
        let direct = sessions.first { $0.agent == provider && $0.id == session && $0.role == "main" }
        if let direct, let row {
            let conflictingID = row.nativeSession.map { $0 != direct.id } ?? false
            let conflictingRole = !["main", "unknown"].contains(row.sessionRole ?? "unknown")
            if conflictingID || conflictingRole {
                return AgentSession(provider: provider, id: nil, project: nil)
            }
        }
        let id = direct?.id ?? row?.verifiedSession
        return enriched(AgentSession(provider: provider, id: id, project: nil))
    }
}
