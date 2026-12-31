import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Phase { case launching, setup, starting, running, stopped }
    private var phase = Phase.launching
    private lazy var state = AppState.shared
    private(set) lazy var settings = SettingsWindowController.shared
    private lazy var scheduler = ModuleRefreshScheduler.shared
    private lazy var permissions = PermissionState.shared
    private var automationStore: AutomationStore?
    private var ownsProcess = true

    private var islandWindowController: IslandWindowController?
    private(set) var onboardingWindowController: OnboardingWindowController?
    private(set) var statusItem: NSStatusItem?
    private var menuBarDefaultsObserver: NSObjectProtocol?
    private var displayPreferences: AnyCancellable?
    private var connectivityPermissions = Set<AnyCancellable>()
    private var lockPause: AnyCancellable?
    private var quitHotkeyMonitor: Any?
    private var moduleRegistry = NativeModuleRegistry()
    private var modulePresentationBridge: ModulePresentationBridge?
    #if DEBUG
    // Drive the delegate entry points in a native test window without changing
    // the test runner's activation policy, login item or shared services.
    convenience init(state: AppState, registry: NativeModuleRegistry, store: AutomationStore, permissions: PermissionState) {
        self.init()
        ownsProcess = false
        self.state = state
        moduleRegistry = registry
        self.permissions = permissions
        scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
        settings = SettingsWindowController(appState: state)
        automationStore = store
        islandWindowController = IslandWindowController(appState: state, pointerSource: {
            IslandPointerSnapshot(location: NSPoint(x: -100_000, y: -100_000), pressedButtons: 0)
        })
    }
    #endif

    private var isUnitTestHost: Bool {
        #if DEBUG
        return ownsProcess && ProcessInfo.processInfo.environment["NOTCHX_UNIT_TEST_HOST"] == "1"
        #else
        return false
        #endif
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // Core tests use the real host without permitting it to activate or show
        // windows. Desktop interaction is a separate, explicitly selected plan.
        if isUnitTestHost && ProcessInfo.processInfo.environment["NOTCHX_DESKTOP_UI"] != "1" {
            NSApp.setActivationPolicy(.prohibited)
        }
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isUnitTestHost, phase == .launching else { return }
        if ownsProcess { installQuitHotkeyMonitor() }
        if !state.onboardingCompleted || state.debugAlwaysShowOnboarding {
            phase = .setup
            if ownsProcess { NSApp.setActivationPolicy(.regular) }
            applyMenuBarVisibility()
            observeMenuBarSetting()
            showGuide()
        } else {
            bootstrapApp()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !isUnitTestHost else { return false }
        requestSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !isUnitTestHost, phase != .stopped else { return }
        let wasRunning = phase == .running
        phase = .stopped
        stopObserving()
        onboardingWindowController?.close()
        onboardingWindowController = nil
        removeStatusItem()
        guard wasRunning else { return }
        islandWindowController?.hideIsland()
        islandWindowController = nil
        if ownsProcess { BluetoothManager.shared.requestBatteries = nil }
        state.automation.stop()
        modulePresentationBridge?.stop()
        modulePresentationBridge = nil
        state.moduleEnablementDidChange = nil
        state.moduleEnablementWillChange = nil
        state.presentationPreferencesDidChange = nil
        moduleRegistry.shutdown()
        state.refreshScheduler = nil
        scheduler.shutdown()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !isUnitTestHost else { return }
        state.setAppActive(true)
        if phase == .running {
            settings.restoreAfterPermissionReturn()
            activateModules(refreshPermissions: true)
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        guard !isUnitTestHost else { return }
        state.setAppActive(false)
    }

    private func stopObserving() {
        connectivityPermissions.removeAll()
        lockPause = nil
        pendingPreferences?.cancel()
        pendingPreferences = nil
        if let quitHotkeyMonitor {
            NSEvent.removeMonitor(quitHotkeyMonitor)
            self.quitHotkeyMonitor = nil
        }
        if let menuBarDefaultsObserver {
            NotificationCenter.default.removeObserver(menuBarDefaultsObserver)
            self.menuBarDefaultsObserver = nil
        }
        displayPreferences = nil
    }

    isolated deinit {
        stopObserving()
    }

    private func bootstrapApp() {
        guard phase == .launching || phase == .setup else { return }
        let firstRun = phase == .setup
        phase = .starting
        if firstRun {
            state.onboardingCompleted = true
            onboardingWindowController?.close()
            onboardingWindowController = nil
            if ownsProcess { NSApp.setActivationPolicy(.accessory) }
        }
        initializeManagers()
        setupIslandWindow()
        observeDisplayPreferences()
        phase = .running
        applyMenuBarVisibility()
        observeMenuBarSetting()
        if firstRun, let menu = statusItem?.menu { menuNeedsUpdate(menu) }
        if !firstRun { settings.restoreAfterPermissionReturn(isLaunching: true) }
    }

    private func showGuide() {
        guard phase == .setup || phase == .running else { return }
        if onboardingWindowController == nil {
            let guide = OnboardingWindowController(state: state, reviewing: phase == .running)
            guide.onFinish = { [weak self, weak guide] openSettings in
                guard let self, let guide, self.onboardingWindowController === guide else { return }
                if self.phase == .setup {
                    self.bootstrapApp()
                    if !openSettings {
                        self.islandWindowController?.samplePointer()
                        self.state.notificationPanel?.showWelcome()
                    }
                } else {
                    guide.close()
                    self.onboardingWindowController = nil
                }
                if openSettings { self.requestSettings() }
            }
            onboardingWindowController = guide
        }
        onboardingWindowController?.show()
    }

    func requestSettings() {
        switch phase {
        case .setup: showGuide()
        case .running: settings.show()
        case .launching, .starting, .stopped: break
        }
    }

    // MARK: - Manager Initialization

    private func initializeManagers() {
        let state = self.state
        state.refreshScheduler = scheduler
        state.setIslandVisible(false)
        modulePresentationBridge = ModulePresentationBridge(state: state, permissions: permissions)
        state.moduleEnablementDidChange = { [weak self] in self?.activateModules() }
        state.moduleEnablementWillChange = { module, enabled in
            module != .tools || enabled || ToolsManager.shared.setEnabled(false)
        }
        state.presentationPreferencesDidChange = { [weak state] in
            if state?.calendarEnabled == true { CalendarManager.shared.refreshReminderSchedule() }
        }
        if ownsProcess {
            state.automation.batteryLevelsChanged = { levels in BluetoothManager.shared.updateBatteryLevels(levels) }
            BluetoothManager.shared.requestBatteries = { [weak state] devices in
                state?.automation.requestBatteries(devices)
            }
        }
        state.automation.demandChanged = { [weak self] in self?.activateModules() }
        lockPause = state.$isKeepAwakeActive.combineLatest(state.$isKeyboardCleaningActive)
            .map { $0 || $1 }
            .removeDuplicates()
            .sink { [weak state] in state?.automation.setLockPaused($0) }
        if let automationStore { state.automation.start(store: automationStore) }
        else { state.automation.start() }
        let permissions = self.permissions.$snapshot
        permissions.map { $0?.granted.contains(.bluetooth) }
            .removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.activateModules() }
            .store(in: &connectivityPermissions)
        permissions.map { $0?.granted.contains(.location) }
            .removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshNetworkPermission() }
            .store(in: &connectivityPermissions)
    }

    private func activateModules(refreshPermissions: Bool = false) {
        // Connect before start, disconnect before stop, so initial events are not lost.
        guard phase == .starting || phase == .running else { return }
        modulePresentationBridge?.reconcile()
        modulePresentationBridge?.connectEvents()
        moduleRegistry.activateEnabledModules(in: state, refreshPermissions: refreshPermissions,
                                              demand: state.automation.serviceDemand)
        if refreshPermissions { refreshNetworkPermission() }
    }

    private func refreshNetworkPermission() {
        state.automation.refreshNetworkPermission(monitoring: moduleRegistry.owners[.connectivity] != nil)
    }

    private func installQuitHotkeyMonitor() {
        guard quitHotkeyMonitor == nil else { return }

        quitHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            QuitHotkeyGuard.shouldBlock(event) ? nil : event
        }
    }

    // MARK: - Island Window

    private func setupIslandWindow() {
        if islandWindowController == nil { islandWindowController = IslandWindowController(appState: state) }
        islandWindowController?.showIsland()
    }

    // MARK: - Menu Bar

    private func applyMenuBarVisibility() {
        if phase == .setup || state.showMenuBarIcon {
            installStatusItem()
        } else {
            removeStatusItem()
        }
    }

    private func installStatusItem() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = item.button {
            button.image = NSImage(systemSymbolName: Constants.menuBarIconName, accessibilityDescription: "NotchX")
        }

        item.menu = buildStatusMenu()
        statusItem = item
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Rebuild on open. Replacing a tracking menu from a preference
        // observer can interrupt keyboard selection and action dispatch.
        menu.removeAllItems()
        if phase == .setup {
            menu.addItem(makeMenuItem(title: "Continue Setup…", action: #selector(openGuide)))
        } else if phase == .running {
            addNavigationItem(to: menu, module: nil, title: "Open Home", symbol: "house")
            addNavigationItem(to: menu, module: .nowPlaying, title: "Open Now Playing", symbol: ModuleType.nowPlaying.iconName)
            addNavigationItem(to: menu, module: .battery, title: "Open Battery", symbol: ModuleType.battery.iconName)
            menu.addItem(.separator())
            menu.addItem(moduleMenu())
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(title: "Settings...", action: #selector(openSettings), keyEquivalent: ","))
            menu.addItem(makeMenuItem(title: "User Guide…", action: #selector(openGuide)))
        }
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(title: "Quit NotchX", action: #selector(quitApp),
                                  keyEquivalent: state.allowQuitHotkey ? "q" : ""))
    }

    private func unavailableReason(_ module: ModuleType?) -> String? {
        if let module, !state.isModuleEnabled(module) { return L10n.text("Disabled") }
        if state.isKeyboardCleaningActive { return L10n.text("Keyboard Cleaning") }
        if !state.hasVisibleIsland { return L10n.text("Island hidden") }
        return nil
    }

    private func addNavigationItem(to menu: NSMenu, module: ModuleType?, title: String, symbol: String) {
        let item = makeMenuItem(title: title, action: #selector(openPage(_:)))
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.representedObject = module?.rawValue
        if let reason = unavailableReason(module) {
            item.title = L10n.format("%@ — %@", item.title, reason)
            item.isEnabled = false
        }
        menu.addItem(item)
    }

    private func moduleMenu() -> NSMenuItem {
        let parent = NSMenuItem(title: L10n.text("Enable Modules"), action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.autoenablesItems = false
        for module in state.orderedModules {
            let item = makeMenuItem(title: module.displayName, action: #selector(toggleModule(_:)))
            item.representedObject = module.rawValue
            item.state = state.isModuleEnabled(module) ? .on : .off
            item.image = NSImage(systemSymbolName: module.iconName, accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(title: "Manage Modules…", action: #selector(manageModules)))
        parent.submenu = menu
        return parent
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    private struct MenuPreferences: Equatable {
        let visible: Bool
        let language: String

        @MainActor init(_ state: AppState) {
            visible = state.showMenuBarIcon
            language = L10n.languageCode
        }
    }

    private var menuPreferences: MenuPreferences?
    private var pendingPreferences: Task<Void, Never>?

    private func observeMenuBarSetting() {
        guard menuBarDefaultsObserver == nil else { return }
        menuPreferences = MenuPreferences(state)
        menuBarDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: state.modulePreferenceStore,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePreferenceUpdate() }
        }
    }

    private func schedulePreferenceUpdate() {
        guard pendingPreferences == nil else { return }
        pendingPreferences = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            pendingPreferences = nil
            let state = self.state
            state.reloadModulePreferences()
            let next = MenuPreferences(state)
            guard menuPreferences != next else { return }
            state.objectWillChange.send()
            menuPreferences = next
            applyMenuBarVisibility()
        }
    }

    private func observeDisplayPreferences() {
        let power = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
        let accessibility = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        displayPreferences = Publishers.Merge(power, accessibility)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let state = self?.state else { return }
                state.objectWillChange.send()
                state.refreshEnergyState()
            }
    }

    private func makeMenuItem(title: String, action: Selector, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: L10n.text(title), action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    // MARK: - Menu Actions

    @objc private func openPage(_ sender: NSMenuItem) {
        guard phase == .running else { return }
        let module = (sender.representedObject as? String).flatMap(ModuleType.init(rawValue:))
        guard unavailableReason(module) == nil else { return }
        if let module { state.presentFullExpandedModule(module) }
        else { state.presentHome() }
    }

    @objc private func toggleModule(_ sender: NSMenuItem) {
        guard phase == .running, let rawValue = sender.representedObject as? String,
              let module = ModuleType(rawValue: rawValue) else { return }
        let requested = !state.isModuleEnabled(module)
        state.setModuleEnabled(module, enabled: requested)
        let enabled = state.isModuleEnabled(module)
        sender.state = enabled ? .on : .off
        if enabled != requested { openSettingsAfterTracking(.module(module)) }
    }

    @objc private func openGuide() {
        let requestedPhase = phase
        DispatchQueue.main.async { [weak self] in
            guard let self, self.phase == requestedPhase else { return }
            self.showGuide()
        }
    }

    @objc private func manageModules() { openSettingsAfterTracking(.modules) }
    @objc private func openSettings() { openSettingsAfterTracking(nil) }

    private func openSettingsAfterTracking(_ pane: SettingsPane?) {
        // A status item still tracks its menu during action dispatch.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.phase == .running else { return }
            if let pane { SettingsNavigation.shared.selectedPane = pane }
            self.requestSettings()
        }
    }

    static func showSettingsWindow(fromIsland appState: AppState? = nil) {
        // Avoid opening the SwiftUI Settings scene via AppKit selectors in menu-bar mode.
        // macOS may reject those calls with a "use SettingsLink" warning.
        SettingsWindowController.shared.show(fromIsland: appState, sourceWindow: NSApp.currentEvent?.window)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
