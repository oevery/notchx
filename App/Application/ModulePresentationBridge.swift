import AppKit
import Combine
import Foundation

/// The host owns its cross-module consumers. Module runtimes never notify a
/// global AppState, and disabled modules retain no host subscriptions.
@MainActor
final class ModulePresentationBridge {
    private weak var state: AppState?
    private let music: @MainActor () -> NowPlayingManager
    private let agent: @MainActor () -> AgentManager
    private let permissions: PermissionState
    private let calendarAccessDidChange: @MainActor () -> Void
    private var playback: NowPlayingManager?
    private var sessions: AgentManager?
    private var subscriptions: [ModuleType: Set<AnyCancellable>] = [:]
    var subscribedModules: Set<ModuleType> { Set(subscriptions.keys) }

    init(state: AppState, music: @escaping @MainActor () -> NowPlayingManager = { .shared },
         agent: @escaping @MainActor () -> AgentManager = { .shared },
         permissions: PermissionState? = nil,
         calendarAccessDidChange: @escaping @MainActor () -> Void = { CalendarManager.shared.refreshAccessStatus() }) {
        self.state = state
        self.music = music
        self.agent = agent
        self.permissions = permissions ?? .shared
        self.calendarAccessDidChange = calendarAccessDidChange
    }

    func reconcile() {
        guard let state else { stop(); return }
        for module in Array(subscriptions.keys) where !state.isModuleEnabled(module) {
            subscriptions.removeValue(forKey: module)
            if module == .nowPlaying { playback = nil }
            if module == .agent {
                sessions?.onTurnEnded = nil
                sessions = nil
                state.notificationFeed?.withdrawAgentRequests()
            }
        }
        for module in [ModuleType.nowPlaying, .agent, .calendar] where state.isModuleEnabled(module) && subscriptions[module] == nil {
            var observers = Set<AnyCancellable>()
            switch module {
            case .nowPlaying:
                let manager = music()
                playback = manager
                manager.presentationChanges
                    .sink { [weak self] in self?.publishActivity() }
                    .store(in: &observers)
            case .agent:
                let manager = agent()
                sessions = manager
                manager.onTurnEnded = { [weak state, weak manager] event in
                    guard let state, state.agentEnabled, let manager else { return }
                    let viewing = state.currentState == .fullExpanded &&
                        state.fullExpandedSelectedTab == .module(.builtIn(.agent)) &&
                        manager.displayedRoute == .detail(event.id)
                    state.notificationFeed?.post(event.status == .failed ? .failed : .completed,
                        id: [event.id.providerID, event.id.sessionID, event.runID ?? event.eventID].joined(separator: ":"),
                        detail: event.title, action: .session(event.id), silent: viewing)
                }
                let liveSessions = manager.$interaction.map(\.liveSessionIDs).removeDuplicates()
                manager.$groups.combineLatest(manager.$attentionCount, liveSessions)
                    .dropFirst()
                    .debounce(for: .milliseconds(1), scheduler: RunLoop.main)
                    .sink { [weak self] _ in self?.publishActivity() }
                    .store(in: &observers)
                // History follows live requests even while editing or viewing another approval.
                manager.$interaction.combineLatest(manager.$connection, manager.$groups)
                    .receive(on: RunLoop.main)
                    .sink { [weak state, weak manager] _ in
                        guard let state, state.agentEnabled, let manager else { return }
                        state.notificationFeed?.reconcileAttention(manager)
                    }.store(in: &observers)
                manager.$attentionRequestID.removeDuplicates()
                    .receive(on: RunLoop.main)
                    .sink { [weak state, weak manager] request in
                        guard let state, state.agentEnabled, state.notificationFeed == nil,
                              let request, manager?.isCurrentAttention(request) == true else { return }
                        state.presentAgentAttentionIfAvailable()
                    }.store(in: &observers)
                manager.$codexEnabled.removeDuplicates()
                    .receive(on: RunLoop.main)
                    .sink { [weak state] enabled in
                        if !enabled { state?.clearPendingEvents(for: .agent) }
                    }.store(in: &observers)
            case .calendar:
                state.$currentState.removeDuplicates().dropFirst()
                    .filter { $0 == .compact }
                    .sink { [weak state] _ in
                        state?.calendarManager.selectToday()
                        state?.calendarManager.discardUndo()
                    }.store(in: &observers)
                // The island can regain pointer interaction without activating the app.
                state.$isHovering.removeDuplicates().dropFirst().filter { $0 }
                    .sink { [weak state, calendarAccessDidChange] _ in
                        guard state?.activityState.isVisible(.builtIn(.calendar)) == true else { return }
                        calendarAccessDidChange()
                    }.store(in: &observers)
                NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didDeactivateApplicationNotification)
                    .receive(on: RunLoop.main)
                    .sink { [weak state, calendarAccessDidChange] notification in
                        guard state?.calendarEnabled == true,
                              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                              app.bundleIdentifier == "com.apple.systempreferences" else { return }
                        calendarAccessDidChange()
                    }.store(in: &observers)
                permissions.$snapshot.compactMap { $0?.granted.contains(.calendar) }
                    .removeDuplicates()
                    .receive(on: RunLoop.main)
                    .sink { [weak state, calendarAccessDidChange] _ in
                        guard state?.calendarEnabled == true else { return }
                        calendarAccessDidChange()
                    }.store(in: &observers)
            default: break
            }
            subscriptions[module] = observers
        }
        publishActivity()
    }

    private func publishActivity() {
        let facts = ActivityFacts(music: playback, agent: sessions)
        let trackID = facts.hasMedia ? playback?.presentationTrackID : nil
        state?.updateActivity(facts, trackID: trackID ?? "")
    }

    private var eventModules: Set<ModuleType> = []

    /// Called by the live host only. An automation rule can outlive its HUD,
    /// so clearing the callback cannot depend on the audio service stopping.
    func connectEvents() {
        guard let state else { return }
        let next = state.moduleConfiguration.enabled
        if eventModules.contains(.volumeHUD), !next.contains(.volumeHUD) {
            VolumeManager.shared.onVolumeChanged = nil
            MediaAppVolumeManager.shared.stop()
        }
        var added = next.subtracting(eventModules)
        // Losing Bluetooth permission stops its manager without disabling Wi-Fi.
        if next.contains(.connectivity), BluetoothManager.shared.onConnectionChanged == nil {
            added.insert(.connectivity)
        }
        for module in added { configurePresentation(for: module, state: state) }
        eventModules = next
    }

    private func configurePresentation(for module: ModuleType, state: AppState) {
        switch module {
        case .nowPlaying:
            playback?.onPlaybackAvailable = { [weak state] in state?.setActiveModule(.nowPlaying) }
        case .volumeHUD:
            VolumeManager.shared.onVolumeChanged = { [weak state] in state?.presentEvent(.volume) }
        case .battery:
            BatteryManager.shared.lowBatteryThreshold = { [weak state] in state?.presentationPreferences.lowBatteryThreshold ?? 20 }
            BatteryManager.shared.onPowerEvent = { [weak state] event in
                guard let state else { return }
                if event == .lowBattery, let feed = state.notificationFeed, state.presentationPreferences[event].enabled {
                    feed.post(.battery, action: .module(.battery))
                } else { state.presentEvent(event) }
            }
            BatteryManager.shared.onBatteryPower = { EnergySuggestionPresenter.shared.suggestLowPower(reason: .battery) }
        case .connectivity:
            BluetoothManager.shared.onConnectionChanged = { [weak state] device in
                let event: IslandEventKind = device.isConnected ? .bluetoothConnected : .bluetoothDisconnected
                guard let state, state.connectivityEnabled, state.presentationPreferences[event].enabled,
                      !state.presentationPreferences.ignoredBluetoothDeviceIDs.contains(device.id) else { return }
                BluetoothManager.shared.lastEvent = device
                state.presentEvent(event)
            }
        case .calendar:
            let manager = state.calendarManager
            manager.remindersEnabled = { [weak state] in state?.presentationPreferences[.calendarReminder].enabled == true }
            manager.onReminderPresented = { [weak state] in
                guard let state else { return }
                if let feed = state.notificationFeed, let reminder = state.calendarManager.reminderEvent {
                    feed.post(.calendar, detail: reminder.title ?? "", action: .reminder(reminder.id))
                } else { state.presentEvent(.calendarReminder) }
            }
            manager.onReminderRestored = { [weak state] in state?.calendarReminderRestored() }
            manager.onReminderCleared = { [weak state] in
                state?.clearPendingEvents(for: .calendar)
                if state?.notificationFeed?.presented?.kind == .calendar {
                    state?.notificationFeed?.endBanner()
                }
            }
            manager.onReminderSnoozed = { [weak state] in
                if state?.currentState == .expanded, state?.activeBuiltInModule == .calendar { state?.dismiss() }
            }
        default: break
        }
    }

    func stop() {
        subscriptions.removeAll()
        playback = nil
        sessions?.onTurnEnded = nil
        sessions = nil
        state?.notificationFeed?.withdrawAgentRequests()
        publishActivity()
        if eventModules.contains(.volumeHUD) {
            VolumeManager.shared.onVolumeChanged = nil
            MediaAppVolumeManager.shared.stop()
        }
        if eventModules.contains(.connectivity) { BluetoothManager.shared.onConnectionChanged = nil }
        eventModules.removeAll()
    }
}
