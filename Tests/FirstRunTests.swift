import AppKit
import XCTest
@testable import NotchX

@MainActor
final class FirstRunTests: XCTestCase {
    @MainActor
    private final class Host {
        let domain = "app.notchx.tests.first-run.\(UUID())"
        let store = AutomationStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        lazy var defaults = UserDefaults(suiteName: domain)!
        let output = TestOutput()
        let wifi = TestNetwork()
        lazy var state = makeState()
        private(set) lazy var registry = makeRegistry()

        private func makeState() -> AppState {
            let automation = AutomationController(audio: { [output] in output }, network: { [wifi] in wifi })
            return AppState(preferenceStore: defaults, preferenceDomainName: domain, automation: automation)
        }

        lazy var feed = NotificationManager(state: state)
        lazy var weather = WeatherManager(session: network, preferenceStore: defaults, locationManager: WeatherLocationProbe())
        let network: URLSession
        var starts: [ObjectIdentifier: Int] = [:]
        var requests = 0
        private let previousPane = SettingsNavigation.shared.selectedPane
        lazy var delegate = makeDelegate()
        lazy var permissions = makePermissions()

        private func makePermissions() -> PermissionState {
            PermissionState(read: { PermissionSnapshot(granted: [.bluetooth]) },
                            request: { [unowned self] _ in requests += 1 })
        }

        private func makeRegistry() -> NativeModuleRegistry {
            NativeModuleRegistry(updateManager: { [unowned self] type, enabled in
                if enabled { starts[ObjectIdentifier(type), default: 0] += 1 }
                if type == WeatherManager.self { weather.setEnabled(enabled) }
                if type == NotificationManager.self { feed.setEnabled(enabled) }
                return true
            }, bluetoothAllowed: { [unowned self] in
                permissions.snapshot?.granted.contains(.bluetooth) == true
            }, refreshCalendarAccess: {}, configureWiFi: { _, _ in })
        }

        private func makeDelegate() -> AppDelegate {
            state.weatherManager = weather
            return AppDelegate(state: state, registry: registry, store: store, permissions: permissions)
        }

        func restart() {
            terminate()
            defaults = UserDefaults(suiteName: domain)!
            state = makeState()
            feed = NotificationManager(state: state)
            weather = WeatherManager(session: network, preferenceStore: defaults, locationManager: WeatherLocationProbe())
            permissions = makePermissions()
            registry = makeRegistry()
            delegate = makeDelegate()
            launch()
        }

        init() {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [WeatherFixtureProtocol.self]
            network = URLSession(configuration: config)
            SettingsNavigation.shared.selectedPane = .general
            for module in ModuleType.allCases {
                state.setModuleEnabled(module, enabled: [.battery, .notifications, .weather].contains(module))
            }
        }

        func launch() {
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        }

        func terminate() {
            delegate.settings.window?.close()
            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        }

        func cleanUp() {
            terminate()
            network.invalidateAndCancel()
            defaults.removePersistentDomain(forName: domain)
            if FileManager.default.fileExists(atPath: store.directory.path) {
                XCTAssertNoThrow(try FileManager.default.removeItem(at: store.directory))
            }
            SettingsNavigation.shared.selectedPane = previousPane
            XCTAssertEqual(requests, 0)
        }

        func menu() throws -> NSMenu {
            let menu = try XCTUnwrap(delegate.statusItem?.menu)
            delegate.menuNeedsUpdate(menu)
            return menu
        }

        func reopen() {
            XCTAssertFalse(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        }
    }

    private func press(_ id: String, in window: NSWindow) async throws {
        await NativeUI.drainMainQueue()
        window.layoutIfNeeded()
        let root = try XCTUnwrap(window.contentView)
        let button = try await NativeUI.waitForElement(in: root, id: id)
        let frame = try NativeUI.frame(in: root, id: id)
        XCTAssertTrue(window.frame.contains(frame), "\(id) \(frame) outside window \(window.frame)")
        XCTAssertEqual(button.accessibilityPerformPress?(), true, id)
        await NativeUI.drainMainQueue()
    }

    private func send(_ item: NSMenuItem?) throws {
        let item = try XCTUnwrap(item)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    }

    func testSetupRestoresAndFinishesIntoWorkingSettingsOnlyOnce() async throws {
        let host = Host()
        defer { host.cleanUp() }
        host.launch()
        let setup = try XCTUnwrap(host.delegate.onboardingWindowController)
        let finish = try XCTUnwrap(setup.onFinish)
        let menu = try host.menu()
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.count, 2)
        try await press("setup-next", in: setup.window)
        setup.window.performClose(nil)
        XCTAssertFalse(host.state.onboardingCompleted)
        try send(menu.items.first)
        try await NativeUI.waitFor("setup resumes") { setup.window.isVisible }
        XCTAssertEqual(setup.session.step, 1)
        setup.window.miniaturize(nil)
        try await NativeUI.waitFor("setup minimized") { setup.window.isMiniaturized }
        host.reopen()
        try await NativeUI.waitFor("setup restored") { !setup.window.isMiniaturized }
        host.delegate.requestSettings()
        XCTAssertTrue(host.delegate.onboardingWindowController === setup)
        XCTAssertNil(host.delegate.settings.window)
        XCTAssertTrue(host.starts.isEmpty)
        XCTAssertEqual(host.state.automation.session.status, .stopped)
        try await press("setup-next", in: setup.window)
        try await press("setup-menu", in: setup.window)
        XCTAssertNotNil(host.delegate.statusItem)
        try await press("setup-settings", in: setup.window)
        finish(false)
        host.launch()
        let settings = try XCTUnwrap(host.delegate.settings.window)
        XCTAssertFalse(setup.window.isVisible)
        XCTAssertTrue(settings.isVisible)
        XCTAssertTrue(host.state.onboardingCompleted)
        XCTAssertNil(host.delegate.statusItem)
        XCTAssertFalse(host.state.showMenuBarIcon)
        XCTAssertNil(host.delegate.onboardingWindowController)
        XCTAssertEqual(host.state.notificationPanel?.visible, false)
        XCTAssertEqual(host.starts.count, 3)
        XCTAssertTrue(host.starts.values.allSatisfy { $0 == 1 })
        settings.close()
        host.reopen()
        XCTAssertTrue(host.delegate.settings.window === settings)
        XCTAssertTrue(settings.isVisible)

        let controller = host.state.automation
        XCTAssertEqual(controller.session.status, .stopped)
        let rule = AutomationRule(name: "Preview", wifi: "Studio", outputUID: "speaker", outputName: "Speaker", volume: 20)
        host.wifi.identity = .network("Studio")
        await host.permissions.refresh()
        XCTAssertEqual(host.permissions.snapshot?.granted, [.bluetooth])
        if ProcessInfo.processInfo.environment["NOTCHX_AUTOMATION_INTEGRATION"] == "1" {
            XCTContext.runActivity(named: "First-run embedded engine preview") { _ in controller.preview(rule) }
            try await NativeUI.waitFor("first-run embedded engine preview", timeout: .seconds(10)) {
                controller.previewResult?.match == .matched
            }
        }
        XCTAssertTrue(controller.save(.init(rules: [rule])))
        XCTAssertEqual(try host.store.load().rules, [rule])
        XCTAssertTrue(host.output.writes.isEmpty)
        SettingsNavigation.shared.selectedPane = .automation
        let content = try XCTUnwrap(settings.contentView)
        _ = try await NativeUI.waitForElement(in: content, id: "rule-" + rule.id.uuidString)
        SettingsNavigation.shared.selectedPane = .general
        WeatherFixtureProtocol.respond { _ in
            (200, Data(#"{"results":[{"name":"Tokyo","latitude":35.7,"longitude":139.7}]}"#.utf8))
        }
        host.weather.searchCities("Tokyo")
        try await NativeUI.waitFor("search after startup") { host.weather.cityResults.first?.name == "Tokyo" }
        WeatherFixtureProtocol.respond { _ in (503, Data()) }
        host.weather.searchCities("Osaka")
        try await NativeUI.waitFor("service failure returned") { !host.weather.isSearchingCities }
        XCTAssertTrue(host.weather.cityResults.isEmpty)
        XCTAssertEqual(host.weather.citySearchError, L10n.text("City search failed. Try again."))

        // Change all three preferences in the same session as the saved rule.
        let original = host.state
        original.nowPlayingEnabled = true
        original.connectivityEnabled = true
        let bluetooth = ObjectIdentifier(BluetoothManager.self)
        XCTAssertEqual(host.starts[bluetooth], 1)
        original.moveModule(.weather, to: .nowPlaying)
        original.setHomePanel(.weather, for: .leading)
        original.setHomePanel(.nowPlaying, for: .trailing)
        original.updateDisplayTargets([IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                                            notch: NSRect(x: 630, y: 868, width: 180, height: 32))])
        try await press("settings-hide-side-slots", in: settings)
        XCTAssertTrue(original.hideSideSlots)
        let order = original.orderedModules
        XCTAssertEqual(order.first, .weather)
        XCTAssertEqual(original.homePanels, [.weather, .nowPlaying])
        host.restart()
        XCTAssertTrue(host.state.connectivityEnabled)
        XCTAssertEqual(host.starts[bluetooth], 1)
        await host.permissions.refresh()
        try await NativeUI.waitFor("restored Bluetooth permission activates its service") {
            host.starts[bluetooth] == 2
        }
        XCTAssertEqual(host.state.orderedModules, order)
        XCTAssertEqual(host.state.homePanels, [.weather, .nowPlaying])
        XCTAssertTrue(host.state.hideSideSlots)
        XCTAssertTrue(host.state.onboardingCompleted)
        XCTAssertNil(host.delegate.onboardingWindowController)
        XCTAssertNil(host.delegate.settings.window)
        XCTAssertNil(host.delegate.statusItem)
        XCTAssertEqual(host.state.automation.preferences.rules, [rule])
        XCTAssertEqual(host.state.notificationPanel?.visible, false)
        host.reopen()
        XCTAssertTrue(host.delegate.settings.window?.isVisible == true)
        host.state.showMenuBarIcon = true
        try await NativeUI.waitFor("restored menu") { host.delegate.statusItem != nil }
        let modules = try XCTUnwrap(try host.menu().items.compactMap(\.submenu).first)
        XCTAssertEqual(modules.items.compactMap { $0.representedObject as? String }, order.map(\.rawValue))
        host.state.presentNowPlaying()
        try send(modules.item(withTitle: L10n.text("Now Playing")))
        XCTAssertEqual(host.state.fullExpandedSelectedTab, .home)
        XCTAssertFalse(try host.menu().items[1].isEnabled)
        XCTAssertEqual(host.state.homePanels, [.weather])
        XCTAssertEqual(host.state.automation.preferences.rules, [rule])
        host.state.nowPlayingEnabled = true
        XCTAssertEqual(host.state.homePanels, [.weather, .nowPlaying])
        if ProcessInfo.processInfo.environment["NOTCHX_AUTOMATION_INTEGRATION"] == "1" {
            host.state.volumeHUDEnabled = true
            let restored = host.state.automation
            XCTAssertTrue(restored.save(.init(enabled: true, rules: [rule])))
            try await NativeUI.waitFor("rule restored without performing its action", timeout: .seconds(10)) {
                restored.policy.volumeWinner == rule
            }
            XCTAssertEqual(host.registry.owners[.volumeHUD], [.module, .rule(rule.id)])
            host.state.volumeHUDEnabled = false
            host.state.connectivityEnabled = false
            XCTAssertEqual(host.registry.owners[.volumeHUD], [.rule(rule.id)])
            XCTAssertEqual(host.registry.owners[.connectivity], [.rule(rule.id)])
            XCTAssertEqual(host.output.observationCount, 1)
            XCTAssertTrue(host.output.writes.isEmpty)
            XCTAssertTrue(restored.save(.init(rules: [rule])))
            XCTAssertNil(host.registry.owners[.volumeHUD])
            XCTAssertNil(host.registry.owners[.connectivity])
            XCTAssertEqual(host.output.cancellationCount, 1)
        }
    }

    func testDemoIsLocalAndWelcomeOpensHomeOnce() async throws {
        let host = Host()
        defer { host.cleanUp() }
        host.launch()
        let setup = try XCTUnwrap(host.delegate.onboardingWindowController)
        try await NativeUI.waitFor("setup ready", in: setup.window.contentView) { setup.window.isKeyWindow }
        try await press("setup-next", in: setup.window)
        setup.session.notched = true
        try await press("demo-battery", in: setup.window)
        XCTAssertEqual(setup.session.page, .battery)
        let root = try XCTUnwrap(setup.window.contentView)
        _ = try await NativeUI.waitForElement(in: root, id: "demo-level")
        try await press("demo-home", in: setup.window)
        XCTAssertEqual(setup.session.page, .home)
        try await press("demo-music", in: setup.window)
        XCTAssertEqual(setup.session.page, .music)
        _ = try await NativeUI.waitForElement(in: root, id: "demo-track")
        try await NativeUI.waitFor("setup ready for native input", in: root) {
            setup.window.isKeyWindow && NSApp.isActive
        }
        let home = try NativeUI.frame(in: root, id: "demo-home")
        try await NativeUI.dragLeft(in: setup.window, from: NSPoint(x: setup.window.frame.midX, y: home.midY))
        try await NativeUI.waitFor("demo surface changes page") { setup.session.page == .battery }
        setup.session.notched = false
        try await press("demo-toggle", in: setup.window)
        XCTAssertEqual(setup.session.page, .compact)
        try await press("demo-toggle", in: setup.window)
        XCTAssertEqual(setup.session.page, .home)
        XCTAssertEqual(host.state.currentState, .compact)
        XCTAssertTrue(host.starts.isEmpty)
        try await press("setup-next", in: setup.window)
        try await press("setup-start", in: setup.window)
        XCTAssertTrue(host.state.onboardingCompleted)
        let hint = try await NativeUI.window(containing: "first-run-home")
        try await press("first-run-home", in: hint)
        XCTAssertEqual(host.state.currentState, .fullExpanded)
        XCTAssertEqual(host.state.fullExpandedSelectedTab, .home)
        XCTAssertTrue(host.feed.recentNotifications.isEmpty)
        XCTAssertEqual(host.state.notificationPanel?.visible, false)
        host.state.dismiss()
        let starts = host.starts
        try send(try host.menu().item(withTitle: L10n.text("User Guide…")))
        try await NativeUI.waitFor("guide") { host.delegate.onboardingWindowController != nil }
        let guide = try XCTUnwrap(host.delegate.onboardingWindowController)
        XCTAssertTrue(guide.session.reviewing)
        try await press("setup-next", in: guide.window)
        try await press("setup-next", in: guide.window)
        XCTAssertNil(NativeUI.find(in: try XCTUnwrap(guide.window.contentView), id: "setup-menu"))
        try await press("setup-start", in: guide.window)
        XCTAssertNil(host.delegate.onboardingWindowController)
        XCTAssertEqual(host.state.notificationPanel?.visible, false)
        XCTAssertEqual(host.starts, starts)
    }

    func testSkipAndMenuRespectAvailabilityAndReadBackChanges() async throws {
        let host = Host()
        defer { host.cleanUp() }
        host.launch()
        let setup = try XCTUnwrap(host.delegate.onboardingWindowController)
        try await press("setup-skip", in: setup.window)
        XCTAssertTrue(host.state.onboardingCompleted)
        XCTAssertEqual(host.state.notificationPanel?.visible, true)
        let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(args, forName: UserDefaults.argumentDomain) }
        for language in ["en", "zh-Hans"] {
            UserDefaults.standard.setVolatileDomain(args.merging([L10n.preferenceKey: language]) { _, value in value },
                                                    forName: UserDefaults.argumentDomain)
            let translated = try host.menu()
            let toggles = try XCTUnwrap(translated.items.compactMap(\.submenu).first)
            XCTAssertEqual(toggles.items.prefix(ModuleType.allCases.count).map(\.title),
                           host.state.orderedModules.map { L10n.text($0.displayName) })
            XCTAssertEqual(translated.items[0].title, language == "en" ? "Open Home" : "打开主页")
        }
        let menu = try host.menu()
        XCTAssertFalse(menu.items[1].isEnabled)
        let modules = try XCTUnwrap(menu.items.compactMap(\.submenu).first)
        XCTAssertEqual(modules.items.compactMap { $0.representedObject as? String }, host.state.orderedModules.map(\.rawValue))
        let music = try XCTUnwrap(modules.item(withTitle: L10n.text(ModuleType.nowPlaying.displayName)))
        XCTAssertEqual(music.state, .off)
        try send(music)
        XCTAssertEqual(music.state, .on)
        let open = try XCTUnwrap(try host.menu().item(withTitle: L10n.text("Open Now Playing")))
        try send(open)
        XCTAssertEqual(host.state.fullExpandedSelectedTab, .module(.builtIn(.nowPlaying)))
        XCTAssertEqual(host.state.notificationPanel?.visible, false)
        try send(try host.menu().item(withTitle: L10n.text("Open Battery")))
        XCTAssertEqual(host.state.fullExpandedSelectedTab, .module(.builtIn(.battery)))
        host.state.batteryEnabled = false
        XCTAssertFalse(try host.menu().items[2].isEnabled)
        host.state.batteryEnabled = true
        try send(try host.menu().items[2])
        host.state.nowPlayingEnabled = false
        try send(open)
        XCTAssertEqual(host.state.fullExpandedSelectedTab, .module(.builtIn(.battery)))
        host.state.setKeyboardCleaningActive(true)
        XCTAssertFalse(try host.menu().items[0].isEnabled)
        host.state.setKeyboardCleaningActive(false)
        host.state.setIslandVisible(false)
        XCTAssertFalse(try host.menu().items[2].isEnabled)
        host.state.setIslandVisible(true)
        host.state.allowQuitHotkey = false
        XCTAssertEqual(try host.menu().items.last?.keyEquivalent, "")
        try send(try host.menu().items.first)
        XCTAssertEqual(host.state.fullExpandedSelectedTab, .home)
        let manage = try XCTUnwrap(try host.menu().items.compactMap(\.submenu).first?.items.last)
        try send(manage)
        try await NativeUI.waitFor("module management") {
            SettingsNavigation.shared.selectedPane == .modules && host.delegate.settings.window?.isVisible == true
        }
        let settings = try XCTUnwrap(host.delegate.settings.window)
        try send(try host.menu().item(withTitle: L10n.text("Settings...")))
        await NativeUI.drainMainQueue()
        XCTAssertTrue(host.delegate.settings.window === settings)
        XCTAssertEqual(SettingsNavigation.shared.selectedPane, .modules)
        host.state.toolsEnabled = true
        host.state.moduleEnablementWillChange = { module, enabled in module != .tools || enabled }
        let toggles = try XCTUnwrap(try host.menu().items.compactMap(\.submenu).first)
        let tools = try XCTUnwrap(toggles.item(withTitle: L10n.text(ModuleType.tools.displayName)))
        try send(tools)
        XCTAssertEqual(tools.state, .on)
        try await NativeUI.waitFor("tools recovery") { SettingsNavigation.shared.selectedPane == .module(.tools) }
    }

    func testKeyboardLanguageAndDelayedDemoActionsStayInSetup() async throws {
        let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(args, forName: UserDefaults.argumentDomain) }
        let host = Host()
        defer { host.cleanUp() }
        host.launch()
        let setup = try XCTUnwrap(host.delegate.onboardingWindowController)
        let window = setup.window
        let session = setup.session
        let root = try XCTUnwrap(window.contentView)
        func key(_ code: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            NSApp.sendEvent(event)
        }
        try await NativeUI.waitFor("setup key window", in: root) { window.isKeyWindow }
        try key(36, "\r")
        try await NativeUI.waitFor("Return advances", in: root) { session.step == 1 }
        session.hover(true, after: 0.02)
        try await NativeUI.waitFor("idle hover") { session.page == .home }
        session.hover(false, after: 0.02)
        try await NativeUI.waitFor("leave") { session.page == .compact }
        session.hover(true, after: 0.5)
        try await press("demo-battery", in: window)
        for language in ["en", "zh-Hans"] {
            UserDefaults.standard.setVolatileDomain(args.merging([L10n.preferenceKey: language]) { _, value in value },
                                                    forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
            try await NativeUI.waitFor("localized setup title", in: root) {
                window.title == (language == "en" ? "NotchX Setup" : "NotchX 初始设置")
            }
            XCTAssertEqual(session.step, 1)
            XCTAssertEqual(session.page, .battery)
            try await press("setup-next", in: window)
            let action = try await NativeUI.waitForElement(in: root, id: "setup-settings")
            XCTAssertEqual(action.accessibilityLabel?(), L10n.text("Finish and Open Settings"))
            XCTAssertGreaterThan(try NativeUI.frame(in: root, id: "setup-settings").minX, window.frame.midX + 22)
            try await press("setup-back", in: window)
        }
        session.hover(false, after: 0.1)
        try key(53, "\u{1b}")
        try await NativeUI.waitFor("Escape closes") { !window.isVisible }
        try await Task.sleep(for: .milliseconds(120))
        host.delegate.requestSettings()
        XCTAssertEqual(session.page, .battery)
        XCTAssertTrue(window.isVisible)
        try await NativeUI.waitFor("restored key window") { window.isKeyWindow }
        try key(13, "w", modifiers: .command)
        try await NativeUI.waitFor("Command-W closes") { !window.isVisible }
        XCTAssertFalse(host.state.onboardingCompleted)
        XCTAssertTrue(host.starts.isEmpty)
        host.terminate()
        XCTAssertFalse(host.defaults.bool(forKey: "onboarding.completed"))
    }

    func testWelcomeYieldsToNotificationsAndExpiresWithoutHistory() async throws {
        let host = Host()
        defer { host.cleanUp() }
        host.launch()
        let setup = try XCTUnwrap(host.delegate.onboardingWindowController)
        try await press("setup-skip", in: setup.window)
        let panel = try XCTUnwrap(host.state.notificationPanel)
        XCTAssertTrue(panel.visible)
        try await NativeUI.waitFor("welcome timeout", timeout: .seconds(5)) { !panel.visible }
        XCTAssertTrue(host.feed.recentNotifications.isEmpty)
        let token = host.state.beginControlInteraction()
        panel.showWelcome()
        XCTAssertFalse(panel.visible)
        host.state.endControlInteraction(token)
        panel.showWelcome()
        XCTAssertTrue(panel.visible)
        host.feed.post(.battery, action: .module(.battery))
        XCTAssertEqual(host.feed.presented?.kind, .battery)
        XCTAssertEqual(host.feed.recentNotifications.count, 1)
        _ = try await NativeUI.window(containing: "notification-banner-primary")
    }
}
