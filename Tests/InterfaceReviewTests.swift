import AppKit
import SwiftUI
import XCTest
@testable import NotchX

/// Render only the hosted views. Neither the desktop nor personal files are captured.
@MainActor
final class InterfaceReviewTests: XCTestCase {
    private struct Agenda: CalendarEventServing {
        let calendar = CalendarDisplayOption(id: "local", title: "Studio", sourceID: "local",
                                            sourceTitle: "Studio", colorComponents: [0.3, 0.7, 1, 1], type: .local)
        let title: String
        let meeting: Date
        func calendars() async -> [CalendarDisplayOption] { [calendar] }
        func events(start: Date, end: Date) async -> [CalendarEventSnapshot] {
            guard meeting >= start, meeting < end else { return [] }
            return [CalendarEventSnapshot(eventIdentifier: "meeting", title: title, startDate: meeting,
                                          endDate: meeting.addingTimeInterval(1800), isAllDay: false,
                                          location: nil, notes: nil, calendar: calendar)]
        }
    }

    private func render<Content: View>(_ view: Content, name: String, size: CGSize,
                                       id: String, dark: Bool = true, viewport: IslandViewport? = nil,
                                       state: AppState, settingsWindow: Bool = false,
                                       inspect: ((NSView) async throws -> Void)? = nil) async throws {
        let scheme: ColorScheme = dark ? .dark : .light
        let host = NSHostingView(rootView: view.environmentObject(state)
            .environment(\.locale, L10n.locale)
            .background(dark ? Color(white: 0.11) : Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme))
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window: NSWindow
        if settingsWindow && NativeUI.captureImages {
            window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
            window.appearance = appearance
            window.contentView = host
            window.isReleasedWhenClosed = false
            window.center()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window = NativeUI.offscreenWindow(host, appearance: appearance, size: size)
        }
        defer {
            window.contentView = nil
            window.close()
        }
        if settingsWindow && NativeUI.captureImages {
            try await NativeUI.waitFor("active settings controls", in: host) { window.isKeyWindow && NSApp.isActive }
        }
        _ = try await NativeUI.waitForElement(in: host, id: id)
        try await NativeUI.waitFor("settled \(name)", in: host) {
            !state.isSurfaceMotionActive && viewport?.hasPendingLayout(for: state) != true
        }
        XCTAssertTrue(window.frame.insetBy(dx: -1, dy: -1).contains(try NativeUI.frame(in: host, id: id)), name)
        var bounds = host.bounds
        if let viewport {
            let height = min(bounds.height, viewport.layout(for: state).currentSize.height + 28)
            if !host.isFlipped { bounds.origin.y = bounds.maxY - height }
            bounds.size.height = height
        } else if settingsWindow {
            // The composited sidebar selection cannot be captured by cacheDisplay.
            bounds = bounds.divided(atDistance: 201, from: .minXEdge).remainder
        }
        try await saveImage(host, name: name, in: bounds)
        try await inspect?(host)
    }

    private func saveImage(_ host: NSView, name: String, in bounds: NSRect) async throws {
        guard NativeUI.captureImages else { return }
        try await Task.sleep(for: .milliseconds(220))
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/verification/interface-redesign/screens")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try NativeUI.snapshotPNG(of: host, in: bounds)
            .write(to: folder.appendingPathComponent("\(L10n.languageCode)-\(name).png"))
    }

    func testRepresentativeLayoutsAndUnavailableStatesInBothLanguages() async throws {
        let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let previousPane = SettingsNavigation.shared.selectedPane
        let music = NowPlayingManager.shared
        let previous = (music.title, music.artist, music.sourceName, music.providerStatus, music.isPlaying)
        defer {
            (music.title, music.artist, music.sourceName, music.providerStatus, music.isPlaying) = previous
            SettingsNavigation.shared.selectedPane = previousPane
            UserDefaults.standard.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
        }
        for language in ["zh-Hans", "en"] {
            UserDefaults.standard.setVolatileDomain(args.merging([L10n.preferenceKey: language]) { _, value in value },
                                                    forName: UserDefaults.argumentDomain)
            try await review(chinese: language == "zh-Hans")
        }
    }

    private func review(chinese: Bool) async throws {
        let domain = "app.notchx.tests.review.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let state = AppState(preferenceStore: defaults, preferenceDomainName: domain)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
        let shelf = ShelfStore(preferences: defaults, managedRoot: root, appState: state)
        let feed = NotificationManager(state: state)
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(36000)
        let agenda = Agenda(title: chinese ? "设计评审" : "Design review", meeting: now.addingTimeInterval(1800))
        state.calendarManager = CalendarManager(service: agenda, preferences: defaults, authorization: { .fullAccess },
                                                scheduler: scheduler, currentTime: { now })
        state.weatherManager = WeatherManager(preferenceStore: defaults, locationManager: WeatherLocationProbe())
        state.mediaAppVolumeManager = MediaAppVolumeManager(scheduler: scheduler, hasAutomationAccess: { _ in false })
        state.refreshScheduler = scheduler
        state.lockFullExpandedInPlace = true
        state.reduceMotion = true
        state.agentEnabled = true
        state.teleprompterEnabled = true
        state.notificationsEnabled = true
        state.automation.start(store: AutomationStore(directory: root.appendingPathComponent("rules")))
        state.calendarManager.setEnabled(true)
        feed.setEnabled(true)
        defer {
            feed.setEnabled(false)
            state.calendarManager.setEnabled(false)
            state.mediaAppVolumeManager.stop()
            state.automation.stop()
            scheduler.shutdown()
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: root)
        }
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let notch = NSRect(x: 630, y: 868, width: 180, height: 32)
        func island(_ name: String, notched: Bool = false, id: String = "island-module-navigation",
                    inspect: ((NSView) async throws -> Void)? = nil) async throws {
            let viewport = IslandViewport(screen: IslandScreenGeometry(frame: screen, notch: notched ? notch : nil))
            defer { viewport.setActive(false, in: state) }
            let content = IslandContainerView(viewport: viewport, shelf: shelf)
                .background(Color(red: 0.25, green: 0.34, blue: 0.46))
            try await render(content, name: name, size: CGSize(width: 820, height: 520),
                             id: id, viewport: viewport, state: state, inspect: inspect)
        }
        let music = NowPlayingManager.shared
        (music.title, music.artist, music.sourceName) = ("Blue Hour", "North Shore", "Music")
        music.providerStatus = .playing("Music")
        music.isPlaying = true
        state.updateActivity(ActivityFacts(music: music, agent: nil), trackID: "blue-hour")
        try NativeUI.loadHourlyForecast(into: state.weatherManager)
        state.weatherManager.weather.locationName = chinese ? "札幌" : "Sapporo"
        try await island("compact-notch", notched: true, id: "compact-open-playback")
        try await island("compact-wide", id: "compact-open-playback")
        state.presentNowPlaying()
        try await island("playback", notched: true)
        state.presentHome()
        try await NativeUI.waitFor("fixture calendar") { !state.calendarManager.todayEvents.isEmpty }
        try await island("home")
        try await island("home-notch", notched: true)
        state.presentFullExpandedModule(.weather)
        try await island("hourly")
        state.weatherManager = WeatherManager(preferenceStore: defaults, locationManager: WeatherLocationProbe())
        try await island("weather")
        state.calendarManager.setEnabled(false)
        state.calendarManager = CalendarManager(preferences: defaults, authorization: { .denied })
        (music.title, music.artist, music.sourceName) = ("", "", "")
        music.isPlaying = false
        music.providerStatus = .idle
        state.updateActivity(ActivityFacts(music: music, agent: nil), trackID: "")
        state.presentFullExpandedModule(.volumeHUD)
        try await island("volumeHUD", id: "volume-mute") { host in
            let output = try await NativeUI.waitForMenuButton(in: host, id: "volume-output-device")
            XCTAssertEqual(output.menu?.items.first?.title, chinese ? "未知" : "Unknown")
        }
        for module in [ModuleType.nowPlaying, .battery, .connectivity, .calendar, .shelf, .notifications] {
            state.presentFullExpandedModule(module)
            try await island(module.rawValue)
        }
        state.notificationPreviewsEnabled = false
        feed.post(.automation, detail: "Private", action: .automation)
        feed.post(.battery, action: .module(.battery))
        try await island("redacted")
        try await reviewDetails(state: state, chinese: chinese)
        try await reviewSettings(state: state, chinese: chinese)
    }

    private func reviewDetails(state: AppState, chinese: Bool) async throws {
        let viewport = IslandViewport()
        func detail<Content: View>(_ view: Content, module: ModuleType, id: String, height: CGFloat,
                                   inspect: ((NSView) async throws -> Void)? = nil) async throws {
            state.presentFullExpandedModule(module)
            let page = view.environmentObject(viewport)
                .environment(\.islandPresentationState, .fullExpanded)
                .environment(\.islandContentSelection, .fullExpanded(.module(.builtIn(module))))
                .padding(20).background(Color.black)
            try await render(page, name: module.rawValue, size: CGSize(width: 620, height: height), id: id, state: state, inspect: inspect)
        }
        let path = AgentTestFixture.socket()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MagpieFixture.self]
        let agent = AgentManager(server: AgentHookServer(path: path), gateway: MagpieClient(configuration: config)) {
            let title = chinese ? "整理设置与自动化规则" : "Review automation settings"
            let session = #"{"agent":"codex","id":"ed5ac045-635e-4937-826b-bfa482d135c7","title":"\#(title)","role":"main","cwd":"/private/work/NotchX"}"#
            return try JSONDecoder().decode([MagpieSession].self, from: Data("[\(session)]".utf8))
        }
        defer {
            agent.setEnabled(false)
            AgentTestFixture.removeSocketDirectory(path)
        }
        agent.setEnabled(true)
        let owner = UUID()
        agent.setPanel(.activity, owner: owner)
        try await NativeUI.waitFor("sample activity and usage") { agent.usage != nil && !agent.overview.rows.isEmpty }
        agent.receive(try AgentTestFixture.permission("b3397d77-ae7e-417d-b81c-f14b5e702d92"), generation: agent.lifecycleGeneration)
        try await detail(AgentFullExpandedView(manager: agent), module: .agent, id: "agent-sections", height: 376) { host in
            let picker = try XCTUnwrap(NativeUI.nativeViews(in: host).compactMap { $0 as? NSSegmentedControl }.first)
            picker.selectedSegment = 1
            XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
            try await NativeUI.waitFor("usage section selected", in: host) { picker.selectedSegment == 1 }
            try await self.saveImage(host, name: "usage", in: host.bounds)
        }
        agent.setPanel(nil, owner: owner)
        let reader = TeleprompterManager(preferences: state.modulePreferenceStore, appState: state)
        try await detail(TeleprompterExpandedView(manager: reader), module: .teleprompter,
                         id: "teleprompter-empty-title", height: 224)
        let keyboard = TestKeyboardBlocker()
        keyboard.hasAccessibility = false
        let assertion = TestAwakeAssertion()
        let tools = ToolsManager(assertion: assertion, keyboard: keyboard, appState: { state }, monitorsSystem: false)
        tools.setEnabled(true)
        defer {
            assertion.releaseSucceeds = true
            tools.setEnabled(false)
        }
        tools.startKeepingAwake(for: .forever)
        assertion.releaseSucceeds = false
        tools.stopKeepingAwake()
        XCTAssertNotNil(tools.awakeError)
        try await detail(ToolsView(manager: tools), module: .tools, id: "tools-awake-title", height: 215)
    }

    private func reviewSettings(state: AppState, chinese: Bool) async throws {
        let rule = AutomationRule(name: chinese ? "工作室" : "Studio", wifi: "Studio", outputUID: "speaker",
                                  outputName: chinese ? "扬声器" : "Speakers", volume: 25)
        let lock = AutomationRule(name: chinese ? "夜间" : "Evening", hours: .init(start: 1200, end: 420), idleLockMinutes: 10)
        XCTAssertTrue(state.automation.save(.init(rules: [rule, lock])))
        for pane in [SettingsPane.modules, .automation] {
            SettingsNavigation.shared.selectedPane = pane
            let id = pane == .modules ? "module-row-nowPlaying" : "automation-add"
            let size = pane == .modules ? CGSize(width: 960, height: 810) : CGSize(width: chinese ? 960 : 800, height: 680)
            try await render(SettingsView(), name: "settings-" + pane.id, size: size,
                             id: id, dark: !chinese, state: state, settingsWindow: true)
        }
    }
}
