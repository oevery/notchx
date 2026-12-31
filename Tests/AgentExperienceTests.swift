import XCTest
@testable import NotchX

final class MagpieFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let reply: String
        switch url.path {
        case "/api/hello":
            reply = #"{"name":"magpie"}"#
        case "/v1/magpie/concurrency":
            reply = """
            {"requests":4,"waiting":0,"active":[
              {"id":6,"agent":"codex","session":"alias","model":"group/auto-gpt-6-3-astra","route":601,"ms":114184},
              {"id":7,"agent":"codex","session":"alias","model":"other","effort":"high","ms":50},
              {"id":8,"agent":"codex","session":"other","model":"auto","ms":13},
              {"id":9,"agent":"codex","session":"other","model":"auto","ms":15}
            ]}
            """
        case "/v1/magpie/route":
            switch url.query {
            case "id=601":
                reply = #"{"route":{"id":601,"asked":"group/auto-gpt-6-3-astra","asked_effort":"high","effort":"high","served":"first","done":false}}"#
            case "id=602":
                reply = #"{"route":{"id":602,"asked":"group/auto-gpt-6-3-astra","effort":"high","served":"second","done":false}}"#
            case "id=501":
                reply = #"{"route":{"id":501,"asked":"group/auto-gpt-6-3-astra","effort":"medium","served":"gpt-6.3-astra","done":true}}"#
            default:
                reply = #"{"route":{"id":999,"asked":"group/wrong","effort":"low","done":true}}"#
            }
        case "/v1/magpie/usage/requests":
            XCTAssertEqual(url.query, "period=today&limit=200")
            reply = """
            {"calls":2,"input":1024,"output":64,"cache_read":2000,"cache_write":12,"cache_hit_rate":0.5,
             "agents":[{"id":"codex","name":"Codex","icon":"codex-color"},
                       {"id":"future-cli","name":"New Agent","icon":"commandcode"}],
             "series":[{"label":"08","calls":1,"input":320,"output":24,"cache_read":600,"cache_write":4},
                       {"label":"09","calls":0,"input":0,"output":0},
                       {"label":"10","calls":0,"input":0,"output":0},
                       {"label":"11","calls":0,"input":0,"output":0},
                       {"label":"12","calls":1,"input":704,"output":40,"cache_read":1400,"cache_write":8}],
             "by":{"model":[{"id":"group/auto","calls":2,"input":1024,"output":64,"cache_read":2000,"cache_write":12}]},
             "rows":[
              {"agent":"codex","session":"alias","native_session":"ed5ac045-635e-4937-826b-bfa482d135c7","session_role":"main",
               "t":"2026-12-31T12:00:00.650+08:00","route_id":501,"model":"gpt-6.3-astra","effort":"medium","served":"gpt-6.3-astra"},
              {"agent":"codex","session":"ed5ac045-635e-4937-826b-bfa482d135c7","session_role":"unknown"},
              {"agent":"codex","session":"other","native_session":"f737d84c-4883-462f-ae20-43412635c192","session_role":"unknown"}
            ]}
            """
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                              headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class AgentExperienceTests: XCTestCase {
    func testBrandFallbacksAndAgentNamesPreserveMagpieIdentity() throws {
        let clients: [MagpiePlugin.Client] = [.codex, .claude, .cursor, .gemini]
        XCTAssertEqual(clients.map(\.rawValue), ["codex", "claude", "cursor", "gemini"])
        XCTAssertEqual(clients.map(\.name), ["ChatGPT", "Claude Code", "Cursor", "Gemini CLI"])
        XCTAssertEqual(MagpiePlugin.Client.codex.settingsName, L10n.text("ChatGPT (Codex)"))
        let catalog = try XCTUnwrap(MagpiePlugin.HookCatalog.bundled)
        XCTAssertTrue(clients.allSatisfy { $0.hookEntry != nil })
        for id in catalog.clients.keys {
            let client = MagpiePlugin.Client(id)
            let icon = try XCTUnwrap(AgentBrandAssets.bundledIcon(for: client))
            XCTAssertTrue(icon.isValid)
        }
        XCTAssertTrue(try XCTUnwrap(AgentBrandAssets.bundledIcon(for: .codex)).isTemplate)
        XCTAssertFalse(try XCTUnwrap(AgentBrandAssets.bundledIcon(for: .claude)).isTemplate)
        XCTAssertEqual(MagpiePlugin.Client("dsh").name, "DeepSeek Harness")
        XCTAssertNil(AgentBrandAssets.image(for: .init("auto")))
        XCTAssertNil(AgentBrandAssets.bundledIcon(for: .init("unknown", icon: "../codex")))
    }

    func testMagpieRequiresOriginalSessionAndSharesUsageUntilLastPanelLeaves() async throws {
        let path = AgentTestFixture.socket()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagpieFixture.self]
        let manager = AgentManager(server: AgentHookServer(path: path), gateway: MagpieClient(configuration: config)) {
            let data = Data("""
            [{"agent":"claude","id":"ed5ac045-635e-4937-826b-bfa482d135c7","title":"Wrong agent","role":"main"},
             {"agent":"codex","id":"ed5ac045-635e-4937-826b-bfa482d135c7","title":"Improve settings","role":"main","cwd":"/private/work/NotchX"}]
            """.utf8)
            return try JSONDecoder().decode([MagpieSession].self, from: data)
        }
        defer {
            manager.setEnabled(false)
            AgentTestFixture.removeSocketDirectory(path)
        }
        manager.setEnabled(true)
        try await NativeUI.waitFor("model request") { manager.activity?.requests == 4 }
        let request = try XCTUnwrap(manager.activity?.active.first)
        XCTAssertNil(manager.usage)
        XCTAssertNil(manager.target(for: request).url)
        let first = UUID(), second = UUID()
        manager.setPanel(.activity, owner: first)
        manager.setPanel(.activity, owner: second)
        try await NativeUI.waitFor("native identity and matching routes") {
            manager.overview.rows.first?.target.title == "Improve settings" &&
                manager.overview.rows.first?.models == ["group/auto-gpt-6-3-astra · high", "other · high"]
        }
        manager.setPanel(nil, owner: first)
        XCTAssertEqual(manager.target(for: request).url?.absoluteString, "codex://threads/ed5ac045-635e-4937-826b-bfa482d135c7")
        XCTAssertNil(manager.usage?.rows?.last?.verifiedSession)
        let snapshot = manager.overview
        XCTAssertEqual(snapshot.rows.count, 1)
        XCTAssertEqual(snapshot.unassociated, 2, "Requests with no verified session belong in the summary only")
        let group = try XCTUnwrap(snapshot.rows.first)
        XCTAssertEqual(group.count, 2)
        XCTAssertFalse(try XCTUnwrap(group.details.first).reusedEffort)
        XCTAssertEqual(group.milliseconds, 114184)
        XCTAssertEqual(group.target.title, "Improve settings")
        XCTAssertEqual(group.target.name, "ChatGPT")
        let extra = try XCTUnwrap(manager.usage?.client(for: "future-cli"))
        XCTAssertEqual(extra.name, "New Agent")
        XCTAssertTrue(try XCTUnwrap(AgentBrandAssets.bundledIcon(for: extra)).isTemplate)
        XCTAssertEqual(group.target.project, "NotchX")
        let direct = MagpieConcurrency.Request(id: 10, agent: "codex", session: group.target.id,
                                              model: nil, effort: nil, ms: 20)
        XCTAssertEqual(manager.target(for: direct).url, group.target.url)
        XCTAssertEqual(manager.usage?.totalTokens, 3100)
        XCTAssertEqual(manager.usage?.series?.map(\.totalTokens), [948, 0, 0, 0, 2152])
        XCTAssertEqual(manager.usage?.by?.model?.first?.totalTokens, 3100)
        manager.setPanel(nil, owner: second)
        XCTAssertNil(manager.usage)
        XCTAssertTrue(manager.routes.isEmpty)
        XCTAssertTrue(manager.history.isEmpty)
        XCTAssertTrue(manager.overview.rows.isEmpty)
        XCTAssertTrue(manager.sessions.isEmpty)
        XCTAssertTrue(manager.recent.isEmpty)
        manager.setEnabled(false)
        XCTAssertNil(manager.activity)
    }

    func testHistoryAndLiveRequestsShareModelDetailsWithoutCreatingPromptRows() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagpieFixture.self]
        let gateway = MagpieClient(configuration: config)
        let path = AgentTestFixture.socket()
        let manager = AgentManager(server: AgentHookServer(path: path), gateway: gateway)
        defer {
            manager.setEnabled(false)
            AgentTestFixture.removeSocketDirectory(path)
        }
        manager.setEnabled(true)
        try await NativeUI.waitFor("initial request") { manager.activity != nil }
        let idle = MagpieConcurrency(requests: 0, waiting: 0, active: [])
        manager.updateActivity(idle)
        manager.setPanel(.activity, owner: UUID())
        let group = "group/auto-gpt-6-3-astra"
        try await NativeUI.waitFor("history resolves the requested group") {
            manager.overview.rows.first?.models == [group + " · medium"]
        }
        let row = try XCTUnwrap(manager.overview.rows.first)
        XCTAssertEqual(row.details.first?.served, "gpt-6.3-astra")
        let id = try XCTUnwrap(row.target.id)
        let input = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "UserPromptSubmit", "cwd": "/work/notchx", "session_id": id
        ])
        let unverified = try AgentHookEnvelope.decodeHook(input, event: "prompt", agent: "auto")
        manager.receive(unverified, generation: manager.lifecycleGeneration)
        XCTAssertEqual(manager.overview.rows.map(\.id), [row.id])

        func send(_ model: String, _ effort: String?) {
            let request = MagpieConcurrency.Request(id: 12, agent: "codex", session: "alias",
                                                    model: model, effort: effort, ms: 450)
            manager.updateActivity(.init(requests: 1, waiting: 0, active: [request]))
        }
        send(group, nil)
        XCTAssertEqual(manager.overview.rows.first?.models, [group + " · medium"])
        XCTAssertEqual(manager.overview.rows.first?.details.first?.reusedEffort, true)
        send(group, "high")
        manager.updateActivity(idle)
        let stop = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "Stop", "session_id": id, "turn_id": "turn",
            "transcript_path": "/work/rollout-test-\(id).jsonl"
        ])
        manager.receive(try AgentHookEnvelope.decodeHook(stop, event: "turn-end", agent: "auto"),
                        generation: manager.lifecycleGeneration)
        XCTAssertEqual(manager.overview.rows.map(\.id), [row.id])
        XCTAssertEqual(manager.overview.rows.first?.event?.kind, .turnEnded)
        XCTAssertEqual(manager.overview.rows.first?.models, [group + " · high"])
        send("group/other", nil)
        XCTAssertEqual(manager.overview.rows.first?.models, ["group/other"])
        XCTAssertEqual(manager.overview.rows.first?.details.first?.reusedEffort, false)
        XCTAssertEqual(manager.overview.rows.first?.target.url, row.target.url)
        let parallel = [601, 602].map { id in
            MagpieConcurrency.Request(id: Int64(id), agent: "codex", session: "alias", model: group,
                                      effort: "high", ms: 450, route: Int64(id))
        }
        manager.updateActivity(.init(requests: 2, waiting: 0, active: parallel))
        try await NativeUI.waitFor("both routes retain their served models") {
            manager.overview.rows.first?.details.compactMap(\.served) == ["first", "second"]
        }
        XCTAssertEqual(manager.overview.rows.first?.models, [group + " · high"])
        do {
            _ = try await gateway.route(id: 888)
            XCTFail("An unrelated route must not provide model metadata")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
        }
    }

    func testSessionRowsKeepTheirSlotsAcrossRequestGapsAndReordering() throws {
        let path = AgentTestFixture.socket()
        let manager = AgentManager(server: AgentHookServer(path: path), gateway: nil)
        defer {
            manager.setEnabled(false)
            AgentTestFixture.removeSocketDirectory(path)
        }
        manager.setEnabled(true)
        let owner = UUID()
        let a = try AgentTestFixture.permission()
        let b = try AgentTestFixture.permission()
        for event in [a, b] { manager.receive(event, generation: manager.lifecycleGeneration) }
        func request(_ id: Int64, _ session: String?) -> MagpieConcurrency.Request {
            .init(id: id, agent: "codex", session: session, model: "auto", effort: nil, ms: 120)
        }
        func update(_ requests: [MagpieConcurrency.Request]) {
            manager.updateActivity(.init(requests: requests.count, waiting: 0, active: requests))
        }
        update([request(1, a.sessionID), request(2, b.sessionID)])
        manager.setPanel(.activity, owner: owner)
        let original = manager.overview.rows.map(\.id)
        XCTAssertEqual(original.count, 2)
        update([request(2, b.sessionID), request(3, nil)])
        XCTAssertEqual(manager.overview.rows.map(\.id), original)
        XCTAssertEqual(manager.overview.rows.map(\.count), [0, 1])
        XCTAssertEqual(manager.overview.unassociated, 1)
        update([request(2, b.sessionID), request(4, a.sessionID)])
        XCTAssertEqual(manager.overview.rows.map(\.id), original)
        XCTAssertEqual(manager.overview.rows.map(\.target.url), [a.target.url, b.target.url])
        update([])
        XCTAssertEqual(manager.overview.rows.map(\.id), original)
        XCTAssertEqual(manager.overview.rows.map(\.count), [0, 0])
        XCTAssertEqual(manager.overview.unassociated, 0)

        let late = try AgentTestFixture.permission()
        update([request(5, late.sessionID)])
        XCTAssertEqual(manager.overview.unassociated, 1)
        XCTAssertEqual(manager.overview.preview.map(\.id), original)
        manager.receive(late, generation: manager.lifecycleGeneration)
        XCTAssertEqual(manager.overview.unassociated, 0)
        XCTAssertEqual(manager.overview.preview.map(\.target.url), [a.target.url, b.target.url, late.target.url])
        XCTAssertEqual(manager.overview.alerts.map(\.target.url), [late.target.url, b.target.url, a.target.url])
    }

    private func makeAlerts(navigator: AgentNavigator) throws
        -> (AppState, AgentManager, NotificationManager, String, ModulePresentationBridge) {
        let domain = "app.notchx.tests.agent." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: domain))
        let state = AppState(preferenceStore: store)
        state.agentEnabled = true
        state.notificationsEnabled = true
        let path = AgentTestFixture.socket()
        let manager = AgentManager(server: AgentHookServer(path: path), gateway: nil)
        let feed = NotificationManager(state: state, navigator: navigator)
        let bridge = ModulePresentationBridge(state: state, agent: { manager }, calendarAccessDidChange: {})
        addTeardownBlock { @MainActor in
            bridge.stop()
            manager.setEnabled(false)
            feed.setEnabled(false)
            AgentTestFixture.removeSocketDirectory(path)
            store.removePersistentDomain(forName: domain)
        }
        feed.setEnabled(true)
        bridge.reconcile()
        manager.setEnabled(true)
        return (state, manager, feed, path, bridge)
    }

    func testBundledPermissionHookPresentsBannerAndOpensExactThreadOffline() async throws {
        var opened: [URL] = []
        let navigator = AgentNavigator(handler: { _ in "com.openai.codex" }, open: { opened.append($0); return true })
        let (state, manager, feed, path, _) = try makeAlerts(navigator: navigator)
        let session = UUID().uuidString.lowercased()
        try await AgentTestFixture.invokeBridge(AgentTestFixture.payload(session), path: path)
        try await NativeUI.waitFor("permission notification") { feed.presented?.kind == .approval }
        let first = try XCTUnwrap(feed.presented)
        XCTAssertTrue(first.detail.contains("project"))
        let preview = NoticePreview(first, showDetails: true)
        XCTAssertEqual(preview.source, "ChatGPT")
        XCTAssertEqual(preview.session?.provider, "codex")
        XCTAssertFalse(preview.body.contains("ChatGPT"))
        let hidden = NoticePreview(first, showDetails: false)
        XCTAssertNil(hidden.session)
        XCTAssertEqual(hidden.source, NoticeCategory.agent.title)
        XCTAssertEqual(hidden.icon, "bell.fill")
        XCTAssertTrue(opened.isEmpty)
        XCTAssertEqual(manager.attentionCount, 1)
        state.handleSurfaceTap()
        XCTAssertEqual(opened.map(\.absoluteString), ["codex://threads/" + session])
        XCTAssertNil(feed.presented)
        XCTAssertEqual(manager.attentionCount, 0)
        XCTAssertEqual(feed.latestNotification?.id, first.id)

        let second = try AgentTestFixture.permission()
        manager.receive(second, generation: manager.lifecycleGeneration)
        manager.receive(second, generation: manager.lifecycleGeneration)
        XCTAssertEqual(feed.recentNotifications.count, 2)
        XCTAssertEqual(feed.presented?.action, .session(second.target))
        feed.activateNotification(first.id)
        XCTAssertEqual(opened.map(\.absoluteString), Array(repeating: "codex://threads/" + session, count: 2))
        XCTAssertEqual(manager.latestAlert?.id, second.id)
    }

    func testHistoryRetryConsumesOnlyTheOpenedRequestInTheSameTurn() throws {
        var handler = "other"
        var succeeds = false
        var opened: [URL] = []
        let navigator = AgentNavigator(handler: { _ in handler }, open: { url in opened.append(url); return succeeds })
        let (_, manager, feed, _, _) = try makeAlerts(navigator: navigator)
        let session = UUID().uuidString
        let earlier = try AgentTestFixture.permission(session)
        let later = try AgentTestFixture.permission(session)
        manager.receive(earlier, generation: manager.lifecycleGeneration)
        let earlierNotice = try XCTUnwrap(feed.latestNotification)
        manager.receive(later, generation: manager.lifecycleGeneration)
        let latest = try XCTUnwrap(feed.latestNotification)
        feed.activateNotification(latest.id)
        XCTAssertTrue(opened.isEmpty)
        XCTAssertEqual(feed.failureID, latest.id)
        handler = "com.openai.codex"
        feed.activateNotification(latest.id)
        XCTAssertEqual(opened.last, later.target.url)
        XCTAssertEqual(feed.failureID, latest.id)
        XCTAssertEqual(manager.attentionCount, 2)
        succeeds = true
        feed.activateNotification(latest.id)
        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(manager.latestAlert?.id, earlier.id)
        manager.setPanel(.activity, owner: UUID())
        XCTAssertEqual(manager.overview.alerts.map(\.id), [.event(earlier.id)])
        feed.activateNotification(earlierNotice.id)
        XCTAssertTrue(manager.overview.alerts.isEmpty)
        XCTAssertEqual(manager.overview.rows.map(\.target.id), [session])
        XCTAssertEqual(feed.recentNotifications.count, 2)
    }

    func testActivityHandoffPreservesOtherAlertsAcrossPanelClosure() throws {
        var succeeds = false
        let navigator = AgentNavigator(handler: { _ in "com.openai.codex" }, open: { _ in succeeds })
        let (state, manager, feed, _, bridge) = try makeAlerts(navigator: navigator)
        let owner = UUID()
        state.presentFullExpandedModule(.agent)
        manager.setPanel(.usage, owner: owner)
        let first = try AgentTestFixture.permission()
        let second = try AgentTestFixture.permission()
        manager.receive(first, generation: manager.lifecycleGeneration)
        manager.setPanel(nil, owner: owner)
        XCTAssertEqual(manager.attentionCount, 1)
        manager.setPanel(.activity, owner: owner)
        XCTAssertEqual(manager.attentionCount, 0)
        manager.setPanel(.usage, owner: owner)
        manager.receive(second, generation: manager.lifecycleGeneration)
        XCTAssertEqual(manager.attentionCount, 1)
        XCTAssertEqual(manager.latestAlert?.id, second.id)
        manager.setPanel(.activity, owner: owner)
        XCTAssertEqual(manager.attentionCount, 0)
        let row = try XCTUnwrap(manager.overview.alerts.first { $0.id == .event(first.id) })
        XCTAssertFalse(manager.open(row) { navigator.openSession($0, in: state) })
        XCTAssertEqual(manager.overview.alerts.count, 2)
        succeeds = true
        XCTAssertTrue(manager.open(row) { navigator.openSession($0, in: state) })
        XCTAssertNotEqual(state.currentState, .fullExpanded)
        manager.setPanel(nil, owner: owner)
        manager.setPanel(.activity, owner: owner)
        XCTAssertEqual(manager.overview.alerts.map(\.id), [.event(second.id)])
        XCTAssertEqual(manager.overview.rows.map(\.target.id), [first.sessionID])
        XCTAssertEqual(feed.recentNotifications.count, 2)
        state.agentEnabled = false
        bridge.reconcile()
        XCTAssertTrue(feed.recentNotifications.isEmpty)
    }

    func testPermissionsRespectBusyPageAndNoticePreferences() throws {
        let (state, manager, feed, _, _) = try makeAlerts(navigator: AgentNavigator())
        state.presentFullExpandedModule(.weather)
        let first = try AgentTestFixture.permission()
        manager.receive(first, generation: manager.lifecycleGeneration)
        manager.receive(try AgentTestFixture.permission(XCTUnwrap(first.sessionID)), generation: manager.lifecycleGeneration)
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.weather)))
        XCTAssertEqual(feed.recentNotifications.count, 2)
        XCTAssertNil(feed.presented)
        XCTAssertEqual(state.pendingIslandEvents, [.notification])
        feed.configure { $0.delivery["approval"] = .off }
        manager.receive(try AgentTestFixture.permission(), generation: manager.lifecycleGeneration)
        XCTAssertEqual(feed.recentNotifications.count, 2)
        XCTAssertTrue(state.pendingIslandEvents.isEmpty)
        XCTAssertNil(try AgentTestFixture.permission("../other").target.url)

        let generation = manager.lifecycleGeneration
        state.agentEnabled = false
        manager.setEnabled(false)
        XCTAssertEqual(manager.attentionCount, 0)
        manager.setEnabled(true)
        manager.receive(first, generation: generation)
        XCTAssertTrue(manager.recent.isEmpty)
    }
}
