import Combine
import Foundation
import SwiftUI
import XCTest
@testable import NotchX

@MainActor
private final class AgentMessageFixtureSource: AgentInteractiveSource {
    var receive: (@MainActor (AgentSourceUpdate) -> Void)?
    var messages: [AgentMessageRequest] = []
    var pending: CheckedContinuation<AgentMessageDelivery, Never>?
    var completesImmediately = false
    func send(_ request: AgentMessageRequest) async -> AgentMessageDelivery {
        messages.append(request)
        if completesImmediately { return .accepted }
        return await withCheckedContinuation { pending = $0 }
    }
    func finish(_ delivery: AgentMessageDelivery) { pending?.resume(returning: delivery); pending = nil }
    func start(receive: @escaping @MainActor (AgentSourceUpdate) -> Void) { self.receive = receive; receive(.connection(.connected)) }
    func stop() { receive = nil }
    func respond(id: String, decision: AgentHookDecision) {}

}

@MainActor
struct AgentMeasuredViewport: View {
    @ObservedObject var state: AppState
    @ObservedObject var viewport: IslandViewport
    let manager: AgentManager

    var measuredHeight: CGFloat? { viewport.layout(for: state).readingSize?.height }

    var body: some View {
        AgentFullExpandedView(manager: manager)
            .modifier(IslandPageLayout(layout: viewport.layout(for: state)))
            .environmentObject(viewport).environmentObject(state).notchXLocalized()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

@MainActor
final class AgentExperienceTests: XCTestCase {
    func testComposerModesAndDraftsStayWithOriginalSessions() async throws {
        let source = AgentMessageFixtureSource(), manager = AgentManager(sourceFactory: { source })
        manager.setEnabled(true); defer { source.finish(.failed); manager.setEnabled(false) }
        publish(a, source: source); publish(b, source: source, status: .completed)
        source.receive?(.interaction(AgentInteractionSnapshot(primaryChannels: [a: .desktop, b: .daemon],
            primaryCapabilities: [a: [.steer, .queue], b: [.send]])))
        manager.setMessageDraft("literal $(text) 第二行\n", for: a)
        manager.setMessageDraft("another draft", for: b)
        XCTAssertEqual(manager.messageMode(for: a), .steer); XCTAssertEqual(manager.messageMode(for: b), .send)
        XCTAssertFalse(manager.canSendMessage(to: a, mode: .send))
        XCTAssertFalse(manager.canSendMessage(to: b, mode: .queue))
        manager.selectSession(b); manager.leavePanel(); manager.selectSession(a)
        XCTAssertEqual(manager.draft(for: a).text, "literal $(text) 第二行\n")
        manager.sendMessage(to: a, mode: .queue); manager.sendMessage(to: a, mode: .steer)
        try await NativeUI.waitFor("one original-session request") { source.pending != nil }
        XCTAssertEqual(source.messages.count, 1)
        XCTAssertEqual(source.messages.first?.sessionID, a); XCTAssertEqual(source.messages.first?.turnID, "turn-1")
        XCTAssertEqual(source.messages.first?.mode, .queue)
        manager.setMessageDraft("typed during submission", for: a)
        source.finish(.accepted)
        try await NativeUI.waitFor("queue acknowledgement") { manager.draft(for: a).delivery == .accepted }
        XCTAssertEqual(manager.draft(for: a).text, "typed during submission")
        XCTAssertEqual(manager.draft(for: b).text, "another draft")
        manager.sendMessage(to: b, mode: .send)
        try await NativeUI.waitFor("terminal original-session request") { source.pending != nil }
        source.finish(.accepted)
        try await NativeUI.waitFor("confirmed unchanged draft clears") { manager.draft(for: b).text.isEmpty }
        XCTAssertEqual(source.messages.last?.sessionID, b)
    }

    func testFailedAndUncertainSendsPreserveDraftAndPreventBlindResubmission() async throws {
        let source = AgentMessageFixtureSource(), manager = AgentManager(sourceFactory: { source })
        manager.setEnabled(true); defer { source.finish(.failed); manager.setEnabled(false) }
        publish(a, source: source)
        source.receive?(.interaction(AgentInteractionSnapshot(primaryCapabilities: [a: [.steer, .queue]])))
        manager.setMessageDraft("keep this message", for: a)
        manager.sendMessage(to: a, mode: .steer)
        try await NativeUI.waitFor("first attempt") { source.pending != nil }
        source.finish(.failed)
        try await NativeUI.waitFor("definite failure") { manager.draft(for: a).delivery == .failed }
        XCTAssertEqual(manager.draft(for: a).text, "keep this message")
        manager.sendMessage(to: a, mode: .steer)
        try await NativeUI.waitFor("manual second attempt") { source.pending != nil }
        source.finish(.uncertain)
        try await NativeUI.waitFor("unknown receipt") { manager.draft(for: a).delivery == .uncertain }
        manager.setMessageDraft("new text after unknown receipt", for: a)
        manager.sendMessage(to: a, mode: .queue)
        XCTAssertEqual(source.messages.count, 2)
        XCTAssertFalse(manager.canSendMessage(to: a, mode: .steer))
        manager.acknowledgeUncertainMessage(for: a)
        XCTAssertTrue(manager.canSendMessage(to: a, mode: .steer))
        manager.sendMessage(to: a, mode: .steer)
        try await NativeUI.waitFor("third attempt") { source.pending != nil }
        manager.setCodexEnabled(false)
        source.finish(.accepted)
        await NativeUI.drainMainQueue()
        XCTAssertEqual(manager.draft(for: a).delivery, .uncertain)
        XCTAssertEqual(manager.draft(for: a).text, "new text after unknown receipt")
    }

    func testComposerDoesNotSendWithoutLiveCapabilityOrWithOversizedOrBlankText() async throws {
        let source = AgentMessageFixtureSource(), manager = AgentManager(sourceFactory: { source })
        source.completesImmediately = true
        manager.setEnabled(true); defer { manager.setEnabled(false) }
        publish(a, source: source)
        manager.setMessageDraft("draft", for: a)
        XCTAssertFalse(manager.canSendMessage(to: a, mode: .steer))
        manager.sendMessage(to: a, mode: .steer)
        source.receive?(.interaction(AgentInteractionSnapshot(primaryCapabilities: [a: [.steer]])))
        for text in [" \n\t", String(repeating: "长", count: 11_000)] {
            manager.setMessageDraft(text, for: a)
            XCTAssertFalse(manager.canSendMessage(to: a, mode: .steer))
            manager.sendMessage(to: a, mode: .steer)
        }
        manager.setMessageDraft("valid", for: a)
        for (index, status) in [AgentActivityStatus.waitingInput, .waitingApproval, .unknown].enumerated() {
            publish(a, source: source, sequence: Int64(index + 2), status: status)
            XCTAssertFalse(manager.canSendMessage(to: a, mode: .steer))
            manager.sendMessage(to: a, mode: .steer)
        }
        await NativeUI.drainMainQueue()
        XCTAssertTrue(source.messages.isEmpty)
        publish(a, source: source, turn: "valid-turn", sequence: 6)
        manager.sendMessage(to: a, mode: .steer)
        try await NativeUI.waitFor("valid input reaches the same real dispatch entry") {
            source.messages.count == 1 && manager.draft(for: a).delivery == .accepted
        }
        XCTAssertEqual(source.messages.first?.text, "valid")
        XCTAssertEqual(source.messages.first?.sessionID, a)
        XCTAssertEqual(source.messages.first?.turnID, "valid-turn")
    }
    func testIndependentCodexChoicePersistsAndModuleEnableCannotRestartADisabledProvider() throws {
        let domain = "app.notchx.tests.agent-choice." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { preferences.removePersistentDomain(forName: domain) }
        let source = AgentMessageFixtureSource()
        var creations = 0
        let manager = AgentManager(sourceFactory: { creations += 1; return source }, preferenceStore: preferences)
        defer { manager.setEnabled(false) }
        XCTAssertTrue(manager.codexEnabled, "Existing users retain their previous opt-in through the module switch")
        manager.setEnabled(true)
        publish(a, source: source)
        let oldCallback = source.receive
        manager.setCodexEnabled(false)
        XCTAssertTrue(manager.isEnabled); XCTAssertFalse(manager.isCodexActive)
        XCTAssertNil(source.receive); XCTAssertTrue(manager.groups.isEmpty)
        XCTAssertFalse(preferences.bool(forKey: AgentManager.codexEnabledKey))
        oldCallback?(.connection(.connected))
        oldCallback?(.interaction(AgentInteractionSnapshot(receivedEvents: 99)))
        XCTAssertEqual(manager.connection, .disconnected); XCTAssertEqual(manager.interaction.receivedEvents, 0)
        manager.setEnabled(false); manager.setEnabled(true)
        XCTAssertEqual(creations, 1, "Module reactivation must not construct a disabled provider")
        let restored = AgentManager(sourceFactory: { creations += 1; return source }, preferenceStore: preferences)
        defer { restored.setEnabled(false) }
        restored.setEnabled(true)
        XCTAssertFalse(restored.codexEnabled); XCTAssertEqual(creations, 1)
        restored.setEnabled(false)
        restored.setCodexEnabled(true)
        XCTAssertEqual(creations, 1, "Changing a saved choice while the module is off cannot start I/O")
        restored.setEnabled(true)
        XCTAssertEqual(creations, 2); XCTAssertTrue(restored.isCodexActive)
        XCTAssertTrue(preferences.bool(forKey: AgentManager.codexEnabledKey))
        oldCallback?(.interaction(AgentInteractionSnapshot(receivedEvents: 100)))
        XCTAssertEqual(restored.interaction.receivedEvents, 0)
    }

    func testNotificationFeedTracksActualAgentRequestsAndCompletions() async throws {
        let domain = "app.notchx.tests.agent-feed.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        state.agentEnabled = true
        let source = AgentMessageFixtureSource()
        let agent = AgentManager(sourceFactory: { source })
        let bridge = ModulePresentationBridge(state: state, agent: { agent }, calendarAccessDidChange: {})
        let feed = NotificationManager(state: state)
        feed.setEnabled(true)
        bridge.reconcile()
        agent.setEnabled(true)
        defer {
            bridge.stop()
            agent.setEnabled(false)
            feed.setEnabled(false)
        }
        publish(a, source: source)
        let request = approval(a, key: "pending")
        source.receive?(.interaction(AgentInteractionSnapshot(approvals: [request], liveSessionIDs: [a])))
        try await NativeUI.waitFor("approval banner") { feed.latestNotification?.kind == .approval }
        XCTAssertEqual(feed.presented?.kind, .approval)
        source.receive?(.interaction(AgentInteractionSnapshot(liveSessionIDs: [a])))
        try await NativeUI.waitFor("withdrawn approval") { feed.recentNotifications.isEmpty }
        publish(a, source: source, sequence: 2, status: .completed)
        publish(a, source: source, sequence: 3, status: .completed)
        XCTAssertEqual(feed.recentNotifications.map(\.kind), [.completed])
        XCTAssertNil(feed.presented, "Only the approval should interrupt by default")
        XCTAssertEqual(state.currentState, .compact)
    }

    func testQueuedAgentRequestsReachHistoryWhileEditingAndWithdrawIndependently() async throws {
        let domain = "app.notchx.tests.queued-requests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        state.agentEnabled = true
        let source = AgentMessageFixtureSource()
        let agent = AgentManager(sourceFactory: { source })
        let bridge = ModulePresentationBridge(state: state, agent: { agent }, calendarAccessDidChange: {})
        let feed = NotificationManager(state: state)
        feed.setEnabled(true)
        bridge.reconcile()
        agent.setEnabled(true)
        defer {
            bridge.stop()
            agent.setEnabled(false)
            feed.setEnabled(false)
            state.endCompactControlInteraction()
        }
        publish(a, source: source)
        publish(b, source: source)
        state.presentFullExpandedModule(.agent)
        agent.selectSession(a)
        agent.setPanelEditing(true, owner: UUID())
        let context = AgentSessionContext(pendingInput: AgentPendingInput(id: "question", text: "Pick", asynchronous: true))
        var snapshot = AgentInteractionSnapshot(approvals: [approval(b, key: "one"), approval(b, key: "two")],
                                                liveSessionIDs: [a, b], contexts: [a: context])
        source.receive?(.interaction(snapshot))
        try await NativeUI.waitFor("all live requests recorded") { feed.recentNotifications.count == 3 }
        XCTAssertEqual(feed.recentNotifications.map(\.kind), [.approval, .approval, .input])
        XCTAssertEqual(agent.panel.route, .detail(a))
        XCTAssertNil(feed.presented)
        XCTAssertEqual(state.pendingIslandEvents, [.notification])
        feed.clearNotification(try XCTUnwrap(feed.latestNotification?.id))
        snapshot.approvals.removeFirst()
        source.receive?(.interaction(snapshot))
        try await NativeUI.waitFor("cleared request stays dismissed") { feed.recentNotifications.map(\.kind) == [.input] }
        XCTAssertTrue(state.pendingIslandEvents.isEmpty)
        publish(a, source: source, turn: "turn-2", sequence: 2, status: .completed)
        try await NativeUI.waitFor("ended input is gone") { feed.recentNotifications.isEmpty }
        XCTAssertTrue(state.pendingIslandEvents.isEmpty)
    }

    func testExpiringApprovalLeavesTheFeedWithoutAnotherProviderEvent() async throws {
        let domain = "app.notchx.tests.agent-expiry.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        let source = AgentMessageFixtureSource()
        let agent = AgentManager(sourceFactory: { source })
        let feed = NotificationManager(state: state)
        feed.setEnabled(true)
        agent.setEnabled(true)
        defer {
            agent.setEnabled(false)
            feed.setEnabled(false)
        }
        publish(a, source: source)
        let request = AgentApproval(id: "expiring", sessionID: a, turnID: "turn-1", tool: "Bash",
            command: "echo fixture", reason: nil, expiresAt: Date().addingTimeInterval(0.2))
        source.receive?(.interaction(AgentInteractionSnapshot(approvals: [request], liveSessionIDs: [a])))
        feed.reconcileAttention(agent)
        XCTAssertEqual(feed.latestNotification?.kind, .approval)
        try await NativeUI.waitFor("expired request leaves history") { feed.recentNotifications.isEmpty }
        XCTAssertNil(feed.latestNotification)
    }

    func testWithdrawnAttentionCannotOpenAgentOnTheNextRunLoop() async throws {
        let domain = "app.notchx.tests.agent-withdraw.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { preferences.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: preferences)
        state.agentEnabled = true
        let source = AgentMessageFixtureSource()
        let manager = AgentManager(sourceFactory: { source })
        let bridge = ModulePresentationBridge(state: state, agent: { manager }, calendarAccessDidChange: {})
        bridge.reconcile()
        manager.setEnabled(true)
        defer { bridge.stop(); manager.setEnabled(false); state.endCompactControlInteraction() }
        publish(a, source: source)
        let context = AgentSessionContext(pendingInput: AgentPendingInput(id: "q", text: "Pick one", asynchronous: true))
        for snapshot in [AgentInteractionSnapshot(approvals: [approval(a, key: "withdrawn")]),
                         AgentInteractionSnapshot(liveSessionIDs: [a], contexts: [a: context])] {
            source.receive?(.interaction(snapshot))
            XCTAssertNotNil(manager.attentionRequestID)
            source.receive?(.interaction(AgentInteractionSnapshot()))
            XCTAssertNil(manager.attentionRequestID)
            await NativeUI.drainMainQueue()
            XCTAssertEqual(state.currentState, .compact)
        }
        source.receive?(.interaction(AgentInteractionSnapshot(approvals: [approval(a, key: "live")])))
        try await NativeUI.waitFor("a current request still opens Agent") { state.currentState == .fullExpanded }
        XCTAssertEqual(manager.panel.route, .approval("live"))
    }

    func testQuestionAttentionWaitsForInteractionAndIsShownOnce() {
        let source = AgentMessageFixtureSource(), manager = AgentManager(sourceFactory: { source })
        manager.setEnabled(true); defer { manager.setEnabled(false) }
        publish(a, source: source); publish(b, source: source, status: .waitingInput)
        let editor = UUID()
        manager.selectSession(a)
        manager.setPanelEditing(true, owner: editor)
        let context = AgentSessionContext(pendingInput: AgentPendingInput(id: "question-1", text: "Pick one", asynchronous: true))
        source.receive?(.interaction(AgentInteractionSnapshot(liveSessionIDs: [a, b], contexts: [b: context])))
        XCTAssertEqual(manager.panel.route, .detail(a)); XCTAssertNil(manager.attentionRequestID)
        manager.setPanelEditing(false, owner: editor)
        XCTAssertEqual(manager.panel.route, .detail(b)); XCTAssertTrue(manager.attentionRequestID?.hasPrefix("input-") == true)
        let request = manager.attentionRequestID
        manager.setPanelEditing(false, owner: editor)
        XCTAssertEqual(manager.attentionRequestID, request)
    }

    func testUserPreviewNormalizesTextAndRejectsAttachmentOnlyOrUnclosedWrappers() {
        XCTAssertNil(AgentMessagePreview.userMessage(" \n\t "))
        XCTAssertNil(AgentMessagePreview.userMessage("<image name='fixture'>bytes</image>"))
        XCTAssertNil(AgentMessagePreview.userMessage("<image name='fixture'>unclosed"))
        XCTAssertEqual(AgentMessagePreview.userMessage("\n <image name='fixture'>bytes</image>\n检查\t当前布局\n再检查切换"), "检查 当前布局 再检查切换")
        XCTAssertEqual(AgentMessagePreview.userMessage("# Files mentioned by the user:\nattachment\n## My request:\n修复布局"), "修复布局")
        XCTAssertEqual(AgentMessagePreview.userMessage("Keep <custom>literal user content</custom>"), "Keep <custom>literal user content</custom>")
        XCTAssertEqual(AgentMessagePreview.userMessage(String(repeating: "长", count: 8000))?.count, 240)
    }

    func testUserPreviewStaysWithItsTurnAndSameTurnInputKeepsRealProgress() {
        var core = CodexAgentState()
        let id = CodexAgentState.id(AgentFixtures.thread)
        var first = AgentFixtures.envelope("UserPromptSubmit"); first.userPrompt = "\n  检查布局"
        _ = core.ingest(first)
        var work = AgentFixtures.envelope("PreToolUse"); work.toolName = "Read"; work.toolDetail = "App/Views/CompactView.swift"
        work.plan = [AgentPlanStep(step: "检查侧槽", status: "in_progress")]
        _ = core.ingest(work)
        var followUp = AgentFixtures.envelope("UserPromptSubmit"); followUp.userPrompt = "补充一项检查"
        _ = core.ingest(followUp)
        let context = core.snapshot.contexts[id]
        XCTAssertEqual(AgentPanelPresentation.userMessage(context: context, turnID: "turn-1"), "补充一项检查")
        XCTAssertEqual(context?.startedAt, first.sentAt)
        XCTAssertEqual(context?.plan, work.plan)
        XCTAssertEqual(context?.toolDetail, work.toolDetail)
        XCTAssertNil(AgentPanelPresentation.userMessage(context: context, turnID: "turn-2"))
        var next = AgentFixtures.envelope("UserPromptSubmit", turn: "turn-2")
        next.title = "A catalogue title is not a user prompt"
        _ = core.ingest(next)
        XCTAssertNil(AgentPanelPresentation.userMessage(context: core.snapshot.contexts[id], turnID: "turn-2"))
        XCTAssertEqual(core.snapshot.contexts[id]?.plan, [])
        XCTAssertNil(AgentPanelPresentation.userMessage(context: CodexAgentState().snapshot.contexts[id], turnID: "turn-2"))
    }

    func testActivityNeverFallsBackToAPlanOrReusesAnEndedReply() {
        var context = AgentSessionContext(toolDetail: "App/Views/CompactView.swift", plan: [AgentPlanStep(step: "检查布局", status: "in_progress")])
        XCTAssertEqual(AgentPanelPresentation.activity(group: group(a), context: context, tool: "Read"), .tool(name: "Read", detail: context.toolDetail))
        XCTAssertEqual(AgentPanelPresentation.activity(group: group(a), context: context, tool: nil), .waiting)
        context.plan = []
        XCTAssertEqual(AgentPanelPresentation.activity(group: group(a), context: context, tool: nil), .waiting)
        XCTAssertNil(AgentPanelPresentation.activity(group: group(a, status: .completed), context: context, tool: "Read"))
    }

    private let a = CodexAgentState.id(AgentFixtures.thread)
    private let b = CodexAgentState.id(AgentFixtures.other)

    private func group(_ id: AgentSessionID, status: AgentActivityStatus = .running, turn: String = "turn-1", date: TimeInterval = 0) -> AgentSessionGroup {
        AgentSessionGroup(root: AgentSessionSnapshot(id: id, runID: turn, requestID: nil, sequence: 1,
            parentID: nil, classification: .userSession, status: status, title: id.sessionID, summary: nil,
            updatedAt: Date(timeIntervalSince1970: date)), children: [])
    }
    private func approval(_ id: AgentSessionID, key: String) -> AgentApproval {
        AgentApproval(id: key, sessionID: id, turnID: "turn-1", tool: "Bash", command: "echo fixture",
            reason: nil, expiresAt: Date().addingTimeInterval(60))
    }
    private func publish(_ id: AgentSessionID, source: AgentMessageFixtureSource, turn: String = "turn-1", sequence: Int64 = 1, status: AgentActivityStatus = .running) {
        source.receive?(.event(AgentSessionEvent(id: id, runID: turn, requestID: nil, eventID: UUID().uuidString,
            sequence: sequence, parentID: nil, classification: .userSession, status: status,
            title: "Fixture", summary: nil, updatedAt: Date())))
    }

    func testStableListDefersPriorityChangesAndDoesNotReplaceAnActiveApproval() {
        var state = AgentPanelState(), interaction = AgentInteractionSnapshot()
        XCTAssertNil(state.reconcile(groups: [group(a), group(b)], interaction: interaction))
        XCTAssertEqual(state.order, [a,b])
        state.listInteractionOwners.insert(UUID())
        interaction.approvals = [approval(b, key: "b")]
        XCTAssertNil(state.reconcile(groups: [group(b, status: .waitingApproval), group(a, date: 20)], interaction: interaction))
        XCTAssertEqual(state.order, [a,b]); XCTAssertEqual(state.route, .sessions)
        state.listInteractionOwners.removeAll()
        XCTAssertEqual(state.reconcile(groups: [group(b, status: .waitingApproval), group(a)], interaction: interaction), "b")
        XCTAssertEqual(state.order, [b,a])
        state.route = .approval("b")
        interaction.approvals.append(approval(a, key: "a"))
        XCTAssertNil(state.reconcile(groups: [group(a, status: .waitingApproval), group(b, status: .waitingApproval)], interaction: interaction))
        XCTAssertEqual(state.route, .approval("b"))
        interaction.approvals.removeAll { $0.id == "b" }
        XCTAssertEqual(state.reconcile(groups: [group(a, status: .waitingApproval), group(b)], interaction: interaction), "a")
        XCTAssertEqual(state.route, .approval("a"), "The next queued request appears after resolving the current one")
    }

    func testSuggestionsDoNotChangeSessionRoutingOrAttention() {
        var state = AgentPanelState()
        state.route = .detail(a)
        let suggestion = AgentSuggestion(id: "suggestion", target: a, sourceTurnID: "turn-1",
            title: "Next", text: "Run a regression", targetTurnID: "turn-1")
        XCTAssertNil(state.reconcile(groups: [group(a, status: .completed)],
            interaction: AgentInteractionSnapshot(suggestions: [suggestion])))
        XCTAssertEqual(state.route, .detail(a))
        XCTAssertEqual(state.order, [a])
    }

    func testAgentMeasuresTheComposerAndKeepsTheSessionListVisibleAfterResize() async throws {
        let domain = "app.notchx.tests.agent-measure.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        state.agentEnabled = true
        state.presentFullExpandedModule(.agent)
        defer { state.endCompactControlInteraction() }
        let source = AgentMessageFixtureSource()
        let manager = AgentManager(sourceFactory: { source }, preferenceStore: defaults)
        manager.setEnabled(true)
        defer { manager.setEnabled(false) }
        publish(a, source: source)
        source.receive?(.interaction(AgentInteractionSnapshot(liveSessionIDs: [a], primaryCapabilities: [a: [.steer]])))
        manager.selectSession(a)
        let viewport = IslandViewport()
        let host = NSHostingView(rootView: AgentMeasuredViewport(state: state, viewport: viewport, manager: manager))
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 660, height: 480))
        defer { window.close() }
        try await NativeUI.waitFor("agent measures the initial editor", in: host) {
            viewport.layout(for: state).readingSize != nil
        }
        let initial = try XCTUnwrap(viewport.layout(for: state).readingSize)
        manager.setMessageDraft("One\nTwo\nThree", for: a)
        try await NativeUI.waitFor("multi-line draft increases natural height", in: host) {
            (viewport.layout(for: state).readingSize?.height ?? 0) > initial.height
        }
        viewport.updateScreen(IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: 720, height: 196)))
        func editorScroll() -> NSScrollView? {
            NativeUI.nativeViews(in: host).compactMap { $0 as? NSTextField }
                .first(where: { $0.isEditable })?.enclosingScrollView
        }
        func scrollSession(in scroll: NSScrollView) async throws -> (activity: CGFloat, input: CGFloat) {
            let activityID = "agent-current-activity-" + a.sessionID
            let activity = try NativeUI.frame(in: host, id: activityID)
            let input = try NativeUI.frame(in: host, id: "agent-message-input")
            let document = try XCTUnwrap(scroll.documentView)
            let start = scroll.contentView.bounds.minY
            document.scroll(NSPoint(x: 0, y: start > 0 ? 0 : 20))
            try await NativeUI.waitFor("scrolling moves the session activity", in: host) {
                guard let frame = NativeUI.find(in: host, id: activityID)?.accessibilityFrame?() else { return false }
                return scroll.contentView.bounds.minY != start && frame.minY != activity.minY
            }
            return (try NativeUI.frame(in: host, id: activityID).minY - activity.minY,
                    try NativeUI.frame(in: host, id: "agent-message-input").minY - input.minY)
        }
        try await NativeUI.waitFor("the three-line composer scrolls with the session", in: host) {
            let layout = viewport.layout(for: state)
            guard layout.readingSize?.width == layout.pageWidth, let scroll = editorScroll() else { return false }
            return scroll.contentSize == layout.pageSize && (scroll.documentView?.bounds.height ?? 0) > layout.pageSize.height
        }
        let combined = try await scrollSession(in: XCTUnwrap(editorScroll()))
        XCTAssertEqual(combined.input, combined.activity, accuracy: 0.5)
        let combinedHeight = try XCTUnwrap(viewport.layout(for: state).readingSize?.height)
        manager.setMessageDraft("One", for: a)
        try await NativeUI.waitFor("one line releases space for the session", in: host) {
            let layout = viewport.layout(for: state)
            guard let measured = layout.readingSize, let controls = editorScroll() else { return false }
            return measured.height < combinedHeight && controls.contentSize.height < layout.pageSize.height
        }
        let controls = try XCTUnwrap(editorScroll())
        let body = try XCTUnwrap(NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }.first {
            $0 !== controls && ($0.documentView?.bounds.height ?? 0) > $0.contentSize.height
        })
        let split = try await scrollSession(in: body)
        XCTAssertEqual(split.input, 0, accuracy: 0.5)
        manager.setMessageDraft("One\nTwo\nThree", for: a)
        viewport.updateScreen(IslandScreenGeometry())
        try await NativeUI.waitFor("draft returns to the full width", in: host) {
            let size = viewport.layout(for: state).readingSize
            return size?.width == initial.width && (size?.height ?? 0) > initial.height
        }
        manager.showSessionList()
        try await NativeUI.waitFor("list drops the composer height", in: host) {
            guard let measured = viewport.layout(for: state).readingSize else { return false }
            return measured.width == initial.width && measured.height < initial.height
        }
    }

    func testMusicAndTeleprompterSchedulingAcrossQueuedAgentApprovals() async throws {
        let domain = "app.notchx.tests.agent-editing.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { preferences.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: preferences, preferenceDomainName: domain)
        for module in ModuleType.allCases {
            state.setModuleEnabled(module, enabled: [.nowPlaying, .agent, .teleprompter].contains(module))
        }
        let viewport = IslandViewport(screen: IslandScreenGeometry(
            frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
            notch: NSRect(x: 630, y: 868, width: 180, height: 32)))
        let scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
        let source = AgentMessageFixtureSource()
        let manager = AgentManager(sourceFactory: { source }, preferenceStore: preferences)
        let music = try playingTrackFixture(scheduler: scheduler)
        let bridge = ModulePresentationBridge(state: state, music: { music }, agent: { manager })
        defer {
            bridge.stop()
            manager.setEnabled(false)
            state.endCompactControlInteraction()
            state.cancelFullExpandedDismiss()
            state.refreshScheduler = nil
            music.setEnabled(false)
            scheduler.shutdown()
        }
        state.refreshScheduler = scheduler
        bridge.reconcile()
        bridge.reconcile()
        manager.setEnabled(true)
        publish(a, source: source)
        publish(b, source: source)
        XCTAssertEqual(scheduler.diagnostics.map(\.id), ["nowPlaying.progress"])
        let musicFrame = viewport.windowFrame(for: viewport.layout(for: state))
        XCTAssertEqual(musicFrame.size, CGSize(width: 280, height: 36))
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 1)

        state.presentFullExpandedModule(.agent)
        let viewportPage = viewport.layout(for: state)
        viewport.measureReadingArea([CGSize(width: viewportPage.pageWidth, height: 140)], for: viewportPage.selection, in: state)
        let detail = viewport.windowFrame(for: viewport.layout(for: state))
        XCTAssertEqual(detail.height, 239)
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 0)
        let hiddenPosition = music.elapsedTime
        try await checkApprovalQueueWhileEditing(state: state, manager: manager, source: source)
        scheduler.runNow(id: "nowPlaying.progress")
        XCTAssertEqual(music.elapsedTime, hiddenPosition)
        XCTAssertEqual(viewport.windowFrame(for: viewport.layout(for: state)), detail)
        source.receive?(.interaction(AgentInteractionSnapshot()))
        state.dismiss()
        try await NativeUI.waitFor("music after approvals") { state.compactPresentationModule == .builtIn(.nowPlaying) }
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 1)

        let shortcuts = ShortcutRegistrationProbe()
        let prompter = TeleprompterManager(preferences: preferences, globalShortcuts: shortcuts, appState: state)
        defer { prompter.setEnabled(false) }
        prompter.globalShortcutsEnabled = true
        prompter.setEnabled(true)
        prompter.setScript("First paragraph\nSecond paragraph")
        prompter.countdownSeconds = 0
        prompter.play()
        state.dismiss()
        let held = viewport.layout(for: state)
        XCTAssertEqual(held.compactModule, .builtIn(.teleprompter))
        XCTAssertEqual(viewport.windowFrame(for: held).size, CGSize(width: 200, height: 36))
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 0)
        let pause = try XCTUnwrap(shortcuts.action)
        pause(.pause)
        XCTAssertFalse(prompter.isPlaying)
        XCTAssertEqual(state.activityState.compactModule, .builtIn(.nowPlaying))
        XCTAssertEqual(viewport.windowFrame(for: viewport.layout(for: state)), musicFrame)
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 1)
        scheduler.runNow(id: "nowPlaying.progress")
        XCTAssertGreaterThan(music.elapsedTime, hiddenPosition)
    }

    private func checkApprovalQueueWhileEditing(state: AppState, manager: AgentManager,
                                                source: AgentMessageFixtureSource) async throws {
        let input = state.beginControlInteraction(for: .agent)
        let firstPanel = UUID(), secondPanel = UUID()
        manager.setPanelVisible(true, owner: firstPanel)
        manager.setPanelVisible(true, owner: secondPanel)
        manager.selectSession(a)
        manager.setPanelEditing(true, owner: input.id)
        try await Task.sleep(for: .milliseconds(25))
        var changes = 0
        let observation = state.objectWillChange.sink { changes += 1 }
        for step in 1...5 {
            manager.setMessageDraft("draft \(step)", for: a)
            try await Task.sleep(for: .milliseconds(25))
        }
        observation.cancel()
        XCTAssertEqual(changes, 0)
        let second = approval(b, key: "second")
        source.receive?(.interaction(AgentInteractionSnapshot(approvals: [approval(b, key: "first"), second])))
        XCTAssertEqual(manager.panel.route, .detail(a))
        XCTAssertNil(manager.attentionRequestID)
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.agent)))
        manager.setPanelVisible(false, owner: secondPanel)
        manager.setPanelEditing(false, owner: secondPanel)
        XCTAssertEqual(manager.panel.route, .detail(a))
        XCTAssertTrue(manager.panel.isEditing)
        manager.setPanelEditing(false, owner: input.id)
        state.endControlInteraction(input)
        try await NativeUI.waitFor("first approval") { manager.attentionRequestID == "first" }
        XCTAssertEqual(manager.panel.route, .approval("first"))
        await NativeUI.drainMainQueue()
        state.dismiss()
        XCTAssertEqual(state.currentState, .compact)
        source.receive?(.interaction(AgentInteractionSnapshot(approvals: [second])))
        try await NativeUI.waitFor("second approval reopens Agent") { state.currentState == .fullExpanded }
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.agent)))
        XCTAssertEqual(manager.panel.route, .approval("second"))
        XCTAssertEqual(manager.attentionRequestID, "second")
        XCTAssertEqual(manager.draft(for: a).text, "draft 5")
        manager.setPanelVisible(false, owner: firstPanel)
    }

    func testCatalogueHistoryIsNotDisplayedAndOnlyConfirmedIdleSessionsAreFolded() {
        let source = AgentMessageFixtureSource(), manager = AgentManager(sourceFactory: { source })
        manager.setEnabled(true); defer { manager.setEnabled(false) }
        publish(a, source: source); publish(b, source: source, status: .unknown)
        source.receive?(.interaction(AgentInteractionSnapshot(liveSessionIDs: [a])))
        XCTAssertEqual(manager.liveGroups.map { $0.id }, [a])
        XCTAssertTrue(manager.idleGroups.isEmpty)
        XCTAssertEqual(manager.activeGroups.map { $0.id }, [a])
        XCTAssertEqual(manager.defaultDetailGroup?.id, a)
        manager.showSessionList()
        XCTAssertTrue(manager.panel.prefersSessionList)
        publish(b, source: source, sequence: 2, status: .completed)
        source.receive?(.interaction(AgentInteractionSnapshot(liveSessionIDs: [a, b])))
        XCTAssertEqual(manager.idleGroups.map { $0.id }, [b])
        XCTAssertNil(manager.defaultDetailGroup, "The list keeps idle sessions behind their disclosure")
        manager.selectSession(b)
        XCTAssertEqual(manager.currentGroup?.id, a, "A selected completed session cannot hide running work in the preview")
        manager.leavePanel()
        XCTAssertFalse(manager.panel.prefersSessionList)
        publish(a, source: source, sequence: 2, status: .completed)
        XCTAssertTrue(manager.activeGroups.isEmpty); XCTAssertEqual(manager.idleGroups.map { $0.id }, [b])
        XCTAssertNil(manager.defaultDetailGroup); XCTAssertEqual(manager.currentGroup?.id, a)
        publish(a, source: source, turn: "turn-2", sequence: 3)
        XCTAssertEqual(manager.activeGroups.map { $0.id }, [a])
        XCTAssertEqual(manager.idleGroups.map { $0.id }, [b])
    }

    func testRecentCompletionsAreBoundedByEventsAndClearedOnRestartDisconnectOrDisable() {
        let source = AgentMessageFixtureSource(), manager = AgentManager(sourceFactory: { source })
        manager.setEnabled(true); defer { manager.setEnabled(false) }
        let ids = (0..<5).map { CodexAgentState.id(String(format: "00000000-0000-4000-8000-%012d", $0)) }
        publish(ids[4], source: source, status: .completed)
        for id in ids.prefix(4) { publish(id, source: source) }
        source.receive?(.interaction(AgentInteractionSnapshot(liveSessionIDs: Set(ids))))
        XCTAssertTrue(manager.recentCompletedGroups.isEmpty, "Initial completed history is not a new completion")
        for (index, id) in ids.prefix(4).enumerated() {
            publish(id, source: source, sequence: 2, status: index == 1 ? .failed : index == 2 ? .cancelled : .completed)
        }
        XCTAssertTrue(manager.activeGroups.isEmpty)
        XCTAssertEqual(manager.recentCompletedGroups.map { $0.id }, [ids[3], ids[2], ids[1]])
        XCTAssertEqual(Set(manager.idleGroups.map { $0.id }), [ids[0], ids[4]])
        publish(ids[1], source: source, sequence: 3, status: .failed)
        XCTAssertEqual(manager.recentCompletedGroups.map { $0.id }, [ids[3], ids[2], ids[1]], "Repeated terminal metadata cannot reorder completions")
        publish(ids[2], source: source, turn: "turn-2", sequence: 3)
        XCTAssertEqual(manager.activeGroups.map { $0.id }, [ids[2]])
        XCTAssertEqual(manager.recentCompletedGroups.map { $0.id }, [ids[3], ids[1]])
        source.receive?(.interaction(AgentInteractionSnapshot(liveSessionIDs: Set(ids).subtracting([ids[3]]))))
        XCTAssertEqual(manager.recentCompletedGroups.map { $0.id }, [ids[1]])
        source.receive?(.connection(.disconnected))
        XCTAssertTrue(manager.defaultGroups.isEmpty)
        source.receive?(.connection(.connected))
        publish(ids[1], source: source, status: .completed)
        XCTAssertTrue(manager.recentCompletedGroups.isEmpty)
        publish(ids[0], source: source)
        publish(ids[0], source: source, sequence: 2, status: .completed)
        XCTAssertEqual(manager.recentCompletedGroups.count, 1)
        manager.setEnabled(false); manager.setEnabled(true)
        publish(ids[0], source: source, status: .completed)
        source.receive?(.interaction(AgentInteractionSnapshot(liveSessionIDs: [ids[0]])))
        XCTAssertTrue(manager.recentCompletedGroups.isEmpty)
    }
}
