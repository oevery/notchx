import AppKit
import SwiftUI
import XCTest
@testable import NotchX

@MainActor
final class InterfaceIntegrationTests: XCTestCase {
    /// Real panel trees share navigation but have different screen and input owners.
    private func panels(in state: AppState, shelf: ShelfStore? = nil) -> [IslandPanel] {
        let screens = [
            IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                 notch: NSRect(x: 630, y: 868, width: 180, height: 32)),
            IslandScreenGeometry(frame: NSRect(x: 1440, y: 0, width: 1280, height: 800))
        ]
        state.updateDisplayTargets(screens)
        return screens.enumerated().map { index, screen in
            let panel = IslandPanel(geometry: screen)
            panel.isReleasedWhenClosed = false
            panel.setFrame(NSRect(x: 60 + index * 240, y: 100 + index * 120, width: 820, height: 535), display: false)
            panel.contentView = NSHostingView(rootView: IslandContainerView(viewport: panel.viewport, shelf: shelf)
                .environmentObject(state))
            panel.orderFront(nil)
            return panel
        }
    }

    private func close(_ panels: [IslandPanel], state: AppState) {
        for panel in panels {
            panel.viewport.setActive(false, in: state)
            panel.makeFirstResponder(nil)
            panel.contentView = nil
            panel.close()
        }
        state.cancelHoverActivation()
        state.endCompactControlInteraction()
        state.cancelFullExpandedDismiss()
        state.cancelAutoDismiss()
    }

    private func select(_ module: ModuleType, in host: NSView) async throws {
        let picker = try await NativeUI.waitForMenuButton(in: host, id: "island-all-modules")
        let menu = try XCTUnwrap(picker.menu)
        let item = try XCTUnwrap(menu.item(withTitle: L10n.text(module.displayName)))
        XCTAssertTrue(item.isEnabled)
        menu.performActionForItem(at: menu.index(of: item))
    }

    private func hourlyScroll(in host: NSView) async throws -> NSScrollView {
        var result: NSScrollView?
        try await NativeUI.waitFor("hourly forecast", in: host) {
            result = NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }.first {
                ($0.documentView?.bounds.width ?? 0) > $0.contentSize.width + 100 && $0.contentSize.width > 0
            }
            return result != nil
        }
        return try XCTUnwrap(result)
    }

    func testPlaybackToHomeVolumeAndIndependentWeatherScrolling() async throws {
        let domain = "app.notchx.tests.navigation.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let state = AppState(preferenceStore: defaults, preferenceDomainName: domain)
        let scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
        state.refreshScheduler = scheduler
        state.calendarManager = CalendarManager(preferences: defaults, authorization: { .denied })
        state.mediaAppVolumeManager = MediaAppVolumeManager(scheduler: scheduler, hasAutomationAccess: { _ in false })
        state.weatherManager = WeatherManager(preferenceStore: defaults, locationManager: WeatherLocationProbe())
        let music = NowPlayingManager.shared
        let original = (music.title, music.isPlaying, music.providerStatus)
        defer {
            (music.title, music.isPlaying, music.providerStatus) = original
            state.mediaAppVolumeManager.stop()
            scheduler.shutdown()
            defaults.removePersistentDomain(forName: domain)
        }
        try NativeUI.loadHourlyForecast(into: state.weatherManager)
        state.lockFullExpandedInPlace = true
        state.presentationPreferences[.volume].enabled = false
        music.title = "Blue Hour"
        music.providerStatus = .playing("Music")
        music.isPlaying = true
        state.updateActivity(ActivityFacts(music: music, agent: nil), trackID: "sample")
        let windows = panels(in: state)
        defer { close(windows, state: state) }
        let first = try XCTUnwrap(windows[0].contentView)
        let second = try XCTUnwrap(windows[1].contentView)
        let entry = try await NativeUI.waitForElement(in: first, id: "compact-open-playback")
        _ = try await NativeUI.waitForElement(in: second, id: "compact-open-playback")
        state.presentEvent(.volume)
        XCTAssertEqual(state.currentState, .compact)
        XCTAssertEqual(entry.accessibilityPerformPress?(), true)
        for (index, host) in [first, second].enumerated() {
            _ = try await NativeUI.waitForElement(in: host, id: "island-tab-home")
            let layout = windows[index].viewport.layout(for: state)
            XCTAssertEqual(layout.tab, .module(.builtIn(.nowPlaying)))
            XCTAssertEqual(layout.hasFullExpandedShoulderBarSpace, index == 0)
        }
        XCTAssertTrue(music.isPlaying)
        let home = try await NativeUI.waitForElement(in: second, id: "island-tab-home")
        XCTAssertEqual(home.accessibilityPerformPress?(), true)
        try await NativeUI.waitFor("both windows return home", in: first) {
            state.fullExpandedSelectedTab == .home && !state.isSurfaceMotionActive
        }
        for host in [first, second] {
            let menu = try await NativeUI.waitForMenuButton(in: host, id: "island-all-modules")
            try await NativeUI.waitFor("no module selected on Home", in: host) {
                menu.menu?.items.dropFirst().allSatisfy { $0.state == .off } == true
            }
        }
        try await select(.volumeHUD, in: first)
        for host in [first, second] { _ = try await NativeUI.waitForElement(in: host, id: "volume-mute") }
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 1)
        windows[0].viewport.setActive(false, in: state)
        try await NativeUI.waitFor("volume leaves first viewport", in: first) {
            NativeUI.find(in: first, id: "volume-mute") == nil
        }
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 1)
        try await select(.weather, in: second)
        let other = try await hourlyScroll(in: second)
        try await NativeUI.waitFor("last volume page releases scan") { scheduler.jobCountForTesting == 0 }
        windows[0].viewport.setActive(true, in: state)
        let local = try await hourlyScroll(in: first)
        let previous = other.contentView.bounds.origin
        let row = try XCTUnwrap(local.documentView)
        row.scroll(NSPoint(x: row.bounds.width - local.contentSize.width, y: 0))
        try await NativeUI.waitFor("local scroll reaches last hour", in: first) {
            local.contentView.bounds.minX > 0 && local.contentView.bounds.maxX >= row.bounds.maxX - 1
        }
        XCTAssertEqual(other.contentView.bounds.origin, previous)
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.weather)))
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 0)
    }

    func testShelfEditingSurvivesAgentAlertsAndDisplayHandoffs() async throws {
        let domain = "app.notchx.tests.handoff.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let state = AppState(preferenceStore: defaults, preferenceDomainName: domain)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let shelf = ShelfStore(preferences: defaults, managedRoot: root, appState: state)
        let path = AgentTestFixture.socket()
        let agent = AgentManager(server: AgentHookServer(path: path), gateway: nil)
        var canOpen = false
        var targets: [URL] = []
        let navigator = AgentNavigator(handler: { _ in "com.openai.codex" }, open: {
            targets.append($0)
            return canOpen
        })
        let feed = NotificationManager(state: state, navigator: navigator)
        let bridge = ModulePresentationBridge(state: state, agent: { agent }, calendarAccessDidChange: {})
        state.agentEnabled = true
        state.notificationsEnabled = true
        feed.setEnabled(true)
        bridge.reconcile()
        agent.setEnabled(true)
        shelf.setEnabled(true)
        defer {
            bridge.stop()
            agent.setEnabled(false)
            feed.setEnabled(false)
            shelf.setEnabled(false)
            AgentTestFixture.removeSocketDirectory(path)
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: root)
        }
        let item = ShelfItem(kind: .text, displayName: "Report", textValue: "季度报告")
        let hidden = ShelfItem(kind: .text, displayName: "Private", textValue: "Other")
        shelf.add([item, hidden])
        state.expandedAutoDismissDelay = 0.1
        state.isHovering = true
        state.presentFullExpandedModule(.shelf)
        state.endCompactControlInteraction()
        let windows = panels(in: state, shelf: shelf)
        defer { close(windows, state: state) }
        let first = try XCTUnwrap(windows[0].contentView)
        let second = try XCTUnwrap(windows[1].contentView)
        let match = "shelf-item-\(item.id)"
        let excluded = "shelf-item-\(hidden.id)"
        _ = try await NativeUI.waitForElement(in: first, id: match)
        _ = try await NativeUI.waitForElement(in: second, id: excluded)
        windows[0].makeKeyAndOrderFront(nil)
        try await NativeUI.waitFor("first panel receives keyboard") { windows[0].isKeyWindow }
        try NativeUI.postKey(3, modifiers: .command, to: windows[0])
        try await NativeUI.waitFor("search editing", in: first) {
            windows[0].firstResponder is NSTextView && state.isControlInteractionActive
        }
        let editor = try XCTUnwrap(windows[0].firstResponder as? NSTextView)
        editor.insertText("季度", replacementRange: NSRange(location: 0, length: 0))
        try await NativeUI.waitFor("search filters only its own window", in: first) {
            NativeUI.find(in: first, id: match) != nil && NativeUI.find(in: first, id: excluded) == nil
        }
        state.handlePointerSample(hovering: false, moved: true, leftButtonDown: false)
        let sessions = [UUID().uuidString.lowercased(), UUID().uuidString.lowercased()]
        for session in sessions {
            try await AgentTestFixture.invokeBridge(AgentTestFixture.payload(session), path: path)
        }
        try await NativeUI.waitFor("two records, one pending entry") {
            feed.recentNotifications.count == 2 && state.pendingIslandEvents == [.notification]
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(windows[0].firstResponder === editor)
        XCTAssertEqual(editor.string, "季度")
        XCTAssertNotNil(NativeUI.find(in: second, id: excluded))
        XCTAssertEqual(state.currentState, .fullExpanded)
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.shelf)))
        XCTAssertNil(feed.presented)
        XCTAssertTrue(targets.isEmpty)
        state.handlePointerSample(hovering: true, moved: true)
        try NativeUI.postKey(36, to: windows[0])
        _ = try await NativeUI.waitForElement(in: first, id: "shelf-remove-selected")
        try await NativeUI.waitFor("Return transfers focus to the selection", in: first) {
            !state.isControlInteractionActive && !(windows[0].firstResponder is NSTextView)
        }
        let pending = try await NativeUI.waitForMenuButton(in: first, id: "island-pending-events")
        let menu = try XCTUnwrap(pending.menu)
        XCTAssertEqual(menu.items.count, 2)
        menu.performActionForItem(at: 1)
        try await NativeUI.waitFor("viewing notices clears pending status", in: first) {
            state.fullExpandedSelectedTab == .module(.builtIn(.notifications)) && state.pendingIslandEvents.isEmpty
        }
        func waitForSurfaces() async throws {
            try await NativeUI.waitFor("both surfaces settle", in: first) {
                !state.isSurfaceMotionActive && windows.allSatisfy { !$0.viewport.hasPendingLayout(for: state) }
            }
        }
        try await waitForSurfaces()
        let latest = try XCTUnwrap(feed.latestNotification)
        feed.activateNotification(latest.id)
        XCTAssertEqual(feed.failureID, latest.id)
        XCTAssertEqual(agent.attentionCount, 2)
        XCTAssertEqual(state.currentState, .fullExpanded)
        canOpen = true
        feed.activateNotification(latest.id)
        XCTAssertEqual(targets.map(\.absoluteString), Array(repeating: "codex://threads/" + sessions[1], count: 2))
        XCTAssertEqual(agent.attentionCount, 1)
        XCTAssertEqual(state.currentState, .compact)
        try await waitForSurfaces()
        state.lockFullExpandedInPlace = true
        state.presentFullExpandedModule(.notifications)
        try await waitForSurfaces()
        let settings = SettingsWindowController(appState: state)
        settings.show(fromIsland: state, sourceWindow: windows[0])
        defer { settings.window?.close() }
        try await NativeUI.waitFor("locked island hands focus to settings") { settings.window?.isKeyWindow == true }
        XCTAssertEqual(state.currentState, .fullExpanded)
        XCTAssertEqual(state.presentationHandoffs.count, 1)
        windows[1].makeKeyAndOrderFront(nil)
        try await NativeUI.waitFor("transfer to surviving window") { windows[1].isKeyWindow }
        state.presentFullExpandedModule(.shelf)
        windows[0].viewport.setActive(false, in: state)
        windows[0].orderOut(nil)
        _ = try await NativeUI.waitForElement(in: second, id: match)
        settings.window?.close()
        try await NativeUI.waitFor("outdated settings close releases its handoff") { state.presentationHandoffs.isEmpty }
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.shelf)))
        try NativeUI.postKey(3, modifiers: .command, to: windows[1])
        try await NativeUI.waitFor("surviving window can search") {
            windows[1].firstResponder is NSTextView && state.isControlInteractionActive
        }
        state.agentEnabled = false
        bridge.reconcile()
        XCTAssertTrue(feed.recentNotifications.isEmpty)
        XCTAssertTrue(windows[1].firstResponder is NSTextView)
        try NativeUI.postKey(53, to: windows[1])
        try await NativeUI.waitFor("last edit hold released", in: second) {
            !state.isControlInteractionActive && !(windows[1].firstResponder is NSTextView)
        }
        state.handlePointerSample(hovering: false, moved: true)
        state.endCompactControlInteraction()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(state.currentState, .fullExpanded)
        state.toggleFullExpandedLock()
        try await NativeUI.waitFor("normal dismissal resumes") { state.currentState == .compact }
    }
}
