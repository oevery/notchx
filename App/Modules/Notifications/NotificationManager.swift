import Foundation
import Intents
import Combine

@MainActor
final class NotificationManager: ObservableObject {
    static let shared = NotificationManager(isFocused: {
        let focus = INFocusStatusCenter.default
        return focus.authorizationStatus == .authorized && focus.focusStatus.isFocused == true
    })

    private let state: AppState
    private let isFocused: () -> Bool
    private var isEnabled = false
    private var engineObserver: AnyCancellable?
    private let navigator: AgentNavigator
    private var pauseExpiry: Task<Void, Never>?
    private var recentEvents: [String] = []
    private var pendingIDs = Set<String>()
    private static let pausedUntilKey = SettingsDefaults.Notifications.pausedUntilKey

    @Published private(set) var preferences: NoticePreferences
    @Published private(set) var recentNotifications: [NoticeEvent] = []
    @Published private(set) var failureID: String?
    @Published private var presentedID: String?
    @Published private(set) var alertsPausedUntil: Date?

    var alertsArePaused: Bool { alertsPausedUntil.map { $0 > Date() } ?? false }
    var latestNotification: NoticeEvent? { recentNotifications.first }
    var presented: NoticeEvent? {
        guard let presentedID else { return nil }
        return recentNotifications.first { $0.id == presentedID }
    }

    init(state: AppState? = nil, navigator: AgentNavigator? = nil, isFocused: @escaping () -> Bool = { false }) {
        let state = state ?? .shared
        self.state = state
        self.navigator = navigator ?? AgentNavigator()
        self.isFocused = isFocused
        preferences = NoticePreferences.read(state.modulePreferenceStore)
        alertsPausedUntil = state.modulePreferenceStore.object(forKey: Self.pausedUntilKey) as? Date
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled {
            state.notificationFeed = self
            scheduleResume()
            observeInternalEvents()
        } else {
            state.notificationFeed = nil
            state.automation.onActionFailure = nil
            engineObserver = nil
            pauseExpiry?.cancel()
            pendingIDs.removeAll()
            state.clearPendingEvents(for: .notifications)
            withdrawAgentRequests()
            endBanner()
        }
    }

    func pauseAlerts(for interval: TimeInterval?) {
        alertsPausedUntil = interval.map { Date().addingTimeInterval(min(86400, max(0, $0))) }
        if let alertsPausedUntil { state.modulePreferenceStore.set(alertsPausedUntil, forKey: Self.pausedUntilKey) }
        else { state.modulePreferenceStore.removeObject(forKey: Self.pausedUntilKey) }
        scheduleResume()
        if alertsArePaused {
            pendingIDs.removeAll()
            state.clearPendingEvents(for: .notifications)
            endBanner()
        }
    }

    private func scheduleResume() {
        pauseExpiry?.cancel()
        guard let until = alertsPausedUntil, until > Date() else { return }
        pauseExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow))
            if !Task.isCancelled, self?.alertsPausedUntil == until { self?.pauseAlerts(for: nil) }
        }
    }

    func configure(_ update: (inout NoticePreferences) -> Void) {
        let previous = preferences
        var next = previous
        update(&next)
        preferences = next
        if let data = try? JSONEncoder().encode(next) {
            state.modulePreferenceStore.set(data, forKey: NoticePreferences.key)
        }
        let silenced = presented.map { next.delivery(for: $0.kind) != .automatic } ?? false
        if previous.style != next.style || silenced {
            endBanner()
        }
        if previous.delivery != next.delivery {
            pendingIDs.formIntersection(recentNotifications.filter { next.delivery(for: $0.kind) == .automatic }.map(\.id))
            if pendingIDs.isEmpty { state.clearPendingEvents(for: .notifications) }
        }
    }

    func reloadDisplayPreferences() {
        preferences = NoticePreferences.read(state.modulePreferenceStore)
        alertsPausedUntil = state.modulePreferenceStore.object(forKey: Self.pausedUntilKey) as? Date
        endBanner()
        if isEnabled { scheduleResume() }
    }

    func applyRetentionLimit() {
        let count = state.notificationMaxRetainedItems
        let limit = count.isFinite ? Int(min(50, max(1, count.rounded()))) : 10
        guard recentNotifications.count > limit else { return }
        recentNotifications.removeLast(recentNotifications.count - limit)
        reconcileHistory()
    }

    func clearNotification(_ id: String) {
        clearNotifications([id])
    }

    func clearNotifications(_ ids: Set<String>) {
        recentNotifications.removeAll { ids.contains($0.id) }
        reconcileHistory()
    }

    private func reconcileHistory() {
        let retained = Set(recentNotifications.map(\.id))
        if let failureID, !retained.contains(failureID) { self.failureID = nil }
        if let presentedID, !retained.contains(presentedID) { endBanner() }
        pendingIDs.formIntersection(retained)
        if pendingIDs.isEmpty { state.clearPendingEvents(for: .notifications) }
    }

    func releasePresentation() {
        if presentedID != nil { presentedID = nil }
    }

    func endBanner() {
        releasePresentation()
        state.notificationPanel?.close()
        if state.currentState == .expanded, state.activeBuiltInModule == .notifications {
            state.dismiss()
        }
    }

    func activateNotification(_ id: String) {
        guard isEnabled, state.notificationsEnabled, !state.isKeyboardCleaningActive,
              let current = recentNotifications.first(where: { $0.id == id }) else { return }
        failureID = nil
        if current.action.open(in: state, navigator: navigator) {
            current.onOpened?()
            endBanner()
        } else {
            failureID = current.id
            state.presentNotificationsFullExpanded()
        }
    }

    func displayNotification(_ event: NoticeEvent) -> NoticePreview {
        NoticePreview(event, showDetails: state.notificationPreviewsEnabled)
    }

    private func observeInternalEvents() {
        engineObserver = state.automation.session.$status.removeDuplicates().dropFirst()
            .sink { [weak self] status in
                if status == .failed {
                    self?.post(.engine, action: .automation)
                }
            }
        state.automation.onActionFailure = { [weak self] receipt, name in
            self?.post(.automation, id: "\(receipt.ruleID)-\(receipt.date.timeIntervalSince1970)",
                       detail: name, action: .rule(receipt.ruleID))
        }
    }

    func post(_ kind: NoticeEvent.Kind, id: String = UUID().uuidString, detail: String = "",
              action: NoticeEvent.Action, onOpened: (@MainActor () -> Void)? = nil) {
        let delivery = preferences.delivery(for: kind)
        guard isEnabled, state.notificationsEnabled, delivery != .off else { return }
        let key = "\(kind.rawValue):\(id)"
        if let index = recentNotifications.firstIndex(where: { $0.id == key }) {
            guard recentNotifications[index].action == action, recentNotifications[index].detail != detail else { return }
            let original = recentNotifications[index]
            recentNotifications[index] = NoticeEvent(id: key, kind: kind, action: action,
                                                     timestamp: original.timestamp, detail: detail,
                                                     onOpened: original.onOpened)
            return
        }
        // A late update must not bring a dismissed or evicted event back into the feed.
        guard !recentEvents.contains(key) else { return }
        recentEvents.append(key)
        if recentEvents.count > 100 { recentEvents.removeFirst() }

        let item = NoticeEvent(id: key, kind: kind, action: action, timestamp: .now, detail: detail,
                               onOpened: onOpened)
        let protected = state.notificationPanel?.interacting == true ||
            (state.currentState == .expanded && state.activeBuiltInModule == .notifications && state.protectsCurrentActivity)
        recentNotifications.insert(item, at: 0)
        applyRetentionLimit()
        if delivery == .automatic && !protected { deliver(item) }
    }

    func withdrawAgentRequests() {
        recentNotifications.removeAll { $0.kind == .approval || $0.kind == .input }
        reconcileHistory()
    }

    private func deliver(_ item: NoticeEvent) {
        guard state.hasVisibleIsland, !alertsArePaused, state.presentationPreferences[.notification].enabled,
              !isFocused() else { return }
        let sourceEvent: IslandEventKind
        switch item.kind {
        case .calendar: sourceEvent = .calendarReminder
        case .battery: sourceEvent = .lowBattery
        default: sourceEvent = .notification
        }
        if presented?.urgent == true && !item.urgent &&
            (state.notificationPanel?.visible == true || state.activeBuiltInModule == .notifications && state.currentState == .expanded) {
            return
        }
        let duration = state.presentationPreferences[sourceEvent].duration
        if preferences.style != .integrated, state.canFloatNotification, let panel = state.notificationPanel {
            presentedID = item.id
            panel.show(manager: self, style: preferences.style, duration: duration)
            return
        }
        // Preserve the source-specific pending action while busy. Visible banners
        // always use the notification preview, including in the island.
        if sourceEvent != .notification && state.protectsCurrentActivity {
            state.presentEvent(sourceEvent)
            return
        }
        if !state.pendingIslandEvents.contains(.notification) { pendingIDs.removeAll() }
        state.presentEvent(.notification, duration: duration)
        if state.currentState == .expanded, state.activeBuiltInModule == .notifications { presentedID = item.id }
        if state.pendingIslandEvents.contains(.notification) { pendingIDs.insert(item.id) }
    }
}
