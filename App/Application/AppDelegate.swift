import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var islandWindowController: IslandWindowController?
    private var onboardingWindowController: OnboardingWindowController?
    private var statusItem: NSStatusItem?
    private var menuBarDefaultsObserver: NSObjectProtocol?
    private var displayPreferences: AnyCancellable?
    private var connectivityPermissions = Set<AnyCancellable>()
    private var lockPause: AnyCancellable?
    private var quitHotkeyMonitor: Any?
    private var didBootstrapApp = false
    private let moduleRegistry = NativeModuleRegistry()
    private var modulePresentationBridge: ModulePresentationBridge?
    private var isUnitTestHost: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["NOTCHX_UNIT_TEST_HOST"] == "1"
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
        guard !isUnitTestHost else { return }
        installQuitHotkeyMonitor()

        // defaults write app.notchx "debug.alwaysShowOnboarding" -bool true
        let shouldShowOnboarding = !AppState.shared.onboardingCompleted || AppState.shared.debugAlwaysShowOnboarding
        if shouldShowOnboarding {
            showOnboardingIfNeeded()
        } else {
            bootstrapApp()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !isUnitTestHost else { return }
        didBootstrapApp = false
        stopObserving()
        islandWindowController?.hideIsland()
        islandWindowController = nil
        removeStatusItem()
        BluetoothManager.shared.requestBatteries = nil
        AppState.shared.automation.stop()
        modulePresentationBridge?.stop()
        modulePresentationBridge = nil
        AppState.shared.moduleEnablementDidChange = nil
        AppState.shared.moduleEnablementWillChange = nil
        AppState.shared.presentationPreferencesDidChange = nil
        moduleRegistry.shutdown()
        AppState.shared.refreshScheduler = nil
        ModuleRefreshScheduler.shared.shutdown()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !isUnitTestHost else { return }
        SettingsWindowController.shared.restoreAfterPermissionReturn()
        AppState.shared.setAppActive(true)
        if didBootstrapApp {
            activateModules(refreshPermissions: true)
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        guard !isUnitTestHost else { return }
        AppState.shared.setAppActive(false)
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
        guard !didBootstrapApp else { return }
        didBootstrapApp = true
        initializeManagers()
        setupIslandWindow()
        applyMenuBarVisibility()
        observeMenuBarSetting()
        observeDisplayPreferences()
        SettingsWindowController.shared.restoreAfterPermissionReturn(isLaunching: true)
    }

    private func showOnboardingIfNeeded() {
        applyMenuBarVisibility()
        observeMenuBarSetting()

        // LSUIElement apps can't reliably bring windows to the front.
        // Temporarily become a regular app so the onboarding window appears.
        NSApp.setActivationPolicy(.regular)

        guard onboardingWindowController == nil else {
            onboardingWindowController?.show()
            return
        }

        onboardingWindowController = OnboardingWindowController { [weak self] in
            self?.completeOnboarding()
        } onOpenSettings: {
            Self.showSettingsWindow()
        }
        onboardingWindowController?.show()
    }

    private func completeOnboarding() {
        AppState.shared.onboardingCompleted = true
        onboardingWindowController?.close()
        onboardingWindowController = nil

        // Revert to agent app (no dock icon) now that onboarding is done.
        NSApp.setActivationPolicy(.accessory)
        bootstrapApp()
    }

    // MARK: - Manager Initialization

    private func initializeManagers() {
        let state = AppState.shared
        state.refreshScheduler = .shared
        state.setIslandVisible(false)
        modulePresentationBridge = ModulePresentationBridge(state: state)
        state.moduleEnablementDidChange = { [weak self] in self?.activateModules() }
        state.moduleEnablementWillChange = { module, enabled in
            module != .tools || enabled || ToolsManager.shared.setEnabled(false)
        }
        state.presentationPreferencesDidChange = { [weak state] in
            if state?.calendarEnabled == true { CalendarManager.shared.refreshReminderSchedule() }
        }
        state.automation.batteryLevelsChanged = { levels in BluetoothManager.shared.updateBatteryLevels(levels) }
        BluetoothManager.shared.requestBatteries = { [weak state] devices in
            state?.automation.requestBatteries(devices)
        }
        state.automation.demandChanged = { [weak self] in self?.activateModules() }
        lockPause = state.$isKeepAwakeActive.combineLatest(state.$isKeyboardCleaningActive)
            .map { $0 || $1 }
            .removeDuplicates()
            .sink { [weak state] in state?.automation.setLockPaused($0) }
        state.automation.start()
        let permissions = PermissionState.shared.$snapshot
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
        rebuildStatusMenu()
    }

    private func activateModules(refreshPermissions: Bool = false) {
        let state = AppState.shared
        // Connect before start, disconnect before stop, so initial events are not lost.
        modulePresentationBridge?.reconcile()
        modulePresentationBridge?.connectEvents()
        moduleRegistry.activateEnabledModules(in: state, refreshPermissions: refreshPermissions,
                                              demand: state.automation.serviceDemand)
        if refreshPermissions { refreshNetworkPermission() }
    }

    private func refreshNetworkPermission() {
        AppState.shared.automation.refreshNetworkPermission(monitoring: moduleRegistry.owners[.connectivity] != nil)
    }

    private func installQuitHotkeyMonitor() {
        guard quitHotkeyMonitor == nil else { return }

        quitHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            QuitHotkeyGuard.shouldBlock(event) ? nil : event
        }
    }

    // MARK: - Island Window

    private func setupIslandWindow() {
        islandWindowController = IslandWindowController()
        islandWindowController?.showIsland()
    }

    // MARK: - Menu Bar

    private func applyMenuBarVisibility() {
        if AppState.shared.showMenuBarIcon {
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

    private func rebuildStatusMenu() {
        guard let item = statusItem else { return }
        item.menu = buildStatusMenu()
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(makeMenuItem(title: "Now Playing", action: #selector(showNowPlaying)))
        menu.addItem(makeMenuItem(title: "Battery", action: #selector(showBattery)))
        menu.addItem(NSMenuItem.separator())

        let modulesItem = NSMenuItem(title: L10n.text("Modules"), action: nil, keyEquivalent: "")
        let modulesMenu = NSMenu()

        for module in AppState.shared.orderedModules {
            let moduleItem = NSMenuItem(title: L10n.text(module.displayName), action: #selector(toggleModule(_:)), keyEquivalent: "")
            moduleItem.target = self
            moduleItem.representedObject = module.rawValue
            moduleItem.state = AppState.shared.isModuleEnabled(module) ? .on : .off
            moduleItem.image = NSImage(systemSymbolName: module.iconName, accessibilityDescription: module.displayName)
            modulesMenu.addItem(moduleItem)
        }

        modulesItem.submenu = modulesMenu
        menu.addItem(modulesItem)

        menu.addItem(NSMenuItem.separator())
        menu.addItem(makeMenuItem(title: "Settings...", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(makeMenuItem(title: "Quit NotchX", action: #selector(quitApp), keyEquivalent: "q"))
        return menu
    }

    private func removeStatusItem() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
    }

    private struct MenuPreferences: Equatable {
        let order: [ModuleType]
        let enabled: Set<ModuleType>
        let visible: Bool
        let language: String

        @MainActor init(_ state: AppState) {
            order = state.orderedModules
            enabled = state.moduleConfiguration.enabled
            visible = state.showMenuBarIcon
            language = L10n.languageCode
        }
    }

    private var menuPreferences: MenuPreferences?
    private var pendingPreferences: Task<Void, Never>?

    private func observeMenuBarSetting() {
        guard menuBarDefaultsObserver == nil else { return }
        menuPreferences = MenuPreferences(.shared)
        menuBarDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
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
            let state = AppState.shared
            state.reloadModulePreferences()
            let next = MenuPreferences(state)
            guard menuPreferences != next else { return }
            let needsRebuild = menuPreferences?.visible == true && next.visible
            if menuPreferences?.language != next.language || menuPreferences?.visible != next.visible {
                state.objectWillChange.send()
            }
            menuPreferences = next
            applyMenuBarVisibility()
            if needsRebuild { rebuildStatusMenu() }
        }
    }

    private func observeDisplayPreferences() {
        let power = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
        let accessibility = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        displayPreferences = Publishers.Merge(power, accessibility)
            .receive(on: RunLoop.main)
            .sink { _ in
                let state = AppState.shared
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

    @objc private func showNowPlaying() {
        AppState.shared.showHUD(module: .nowPlaying, autoDismiss: false)
    }

    @objc private func showBattery() {
        AppState.shared.showHUD(module: .battery, autoDismiss: false)
    }

    @objc private func toggleModule(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let module = ModuleType(rawValue: rawValue) else { return }

        let newState = !AppState.shared.isModuleEnabled(module)
        AppState.shared.setModuleEnabled(module, enabled: newState)
        sender.state = AppState.shared.isModuleEnabled(module) ? .on : .off
    }

    @objc private func openSettings() {
        // NSStatusItem menu actions run while the menu is still tracking.
        // Defer window presentation to the next runloop tick so it reliably appears.
        DispatchQueue.main.async {
            Self.showSettingsWindow()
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
