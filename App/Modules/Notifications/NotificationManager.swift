import Foundation
import UserNotifications
import Combine
import AppKit

/// Native notification actions open the originating app; no plugin code executes.
struct NotificationTapAction: Equatable {
    let bundleIdentifier: String
}

struct NotificationApplication: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    static func key(for notification: IslandNotification) -> String {
        if let bundle = notification.bundleIdentifier, !bundle.isEmpty { return bundle.lowercased() }
        return "name:" + notification.appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

struct IslandNotification: Identifiable {
    var id: String { sourceID }
    let sourceID: String
    let appName: String
    let bundleIdentifier: String?
    let appIcon: String
    let appIconURL: String?
    let title: String
    let body: String
    let senderName: String?
    let previewText: String?
    let avatarURL: String?
    let timestamp: Date
    let tapAction: NotificationTapAction?

    static func sanitizedString(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func looksLikeAppLabel(_ value: String) -> Bool {
        let lowered = value.lowercased()
        if lowered == "whatsapp" || lowered == "new whatsapp message" || lowered == "new message" || lowered == "message" {
            return true
        }
        return lowered.contains("whatsapp")
    }
}

enum NotificationFeedSource: String, CaseIterable, Identifiable {
    case whatsApp
    case compatibleApps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .whatsApp: return "WhatsApp"
        case .compatibleApps: return "Compatible app broadcasts"
        }
    }

    var description: String {
        switch self {
        case .whatsApp:
            return "Notifications observed from the native WhatsApp app."
        case .compatibleApps:
            return "Notification-like events from apps that publish public distributed notifications."
        }
    }

    static var defaultEnabledRawValue: String {
        allCases.map(\.rawValue).joined(separator: ",")
    }
}

@MainActor
final class NotificationManager: ObservableObject {

    private struct DismissedNotificationRecord {
        let sourceID: String
        let appName: String
        let senderName: String?
        let previewText: String?
        let timestamp: Date
        let dismissedAt: Date
        let qualityScore: Int
    }

    static let shared = NotificationManager()
    private let state: AppState
    private let sources: NotificationSources?
    private let presentNotification: () -> Void
    static let mutedAppsKey = SettingsDefaults.Notifications.mutedAppsKey
    static let pausedUntilKey = SettingsDefaults.Notifications.pausedUntilKey
    private static let knownAppsKey = "notifications.knownApps"
    @Published private(set) var knownApplications: [NotificationApplication] = []
    @Published private(set) var mutedApplicationIDs: Set<String> = []
    @Published private(set) var alertsPausedUntil: Date?
    var alertsArePaused: Bool { alertsPausedUntil.map { $0 > Date() } ?? false }

    @Published var latestNotification: IslandNotification?
    @Published var recentNotifications: [IslandNotification] = []
    @Published var hasPermission: Bool = false
    @Published var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private let permissions: PermissionState
    private var permissionObservation: AnyCancellable?
    private var isMonitoring = false
    private var monitoringGeneration = 0
    private let maxDismissedNotifications = 80
    private let dismissedNotificationRetention: TimeInterval = 300
    private let lowInformationSuppressionWindow: TimeInterval = 10
    private var dismissedNotifications: [DismissedNotificationRecord] = []
    init(state: AppState? = nil, observesSystemEvents: Bool = true, permissions: PermissionState? = nil,
         presentNotification: (() -> Void)? = nil) {
        let state = state ?? .shared
        self.state = state
        sources = observesSystemEvents ? NotificationSources() : nil
        self.permissions = permissions ?? .shared
        self.presentNotification = presentNotification ?? {
            state.presentEvent(.notification)
        }
        mutedApplicationIDs = Set(state.modulePreferenceStore.stringArray(forKey: Self.mutedAppsKey) ?? [])
        alertsPausedUntil = state.modulePreferenceStore.object(forKey: Self.pausedUntilKey) as? Date
        knownApplications = state.modulePreferenceStore.data(forKey: Self.knownAppsKey).flatMap { try? JSONDecoder().decode([NotificationApplication].self, from: $0) } ?? []
        // Host activation starts monitoring; observing settings must stay inert.
    }

    // MARK: - Permission

    func checkPermission() {
        let generation = monitoringGeneration
        Task { [weak self, permissions] in
            await permissions.refresh()
            guard let self, self.monitoringGeneration == generation, let snapshot = permissions.snapshot else { return }
            self.applyPermissionSnapshot(snapshot)
        }
    }

    func requestPermission() {
        let generation = monitoringGeneration
        Task { [weak self, permissions] in
            await permissions.request(.notifications)
            guard let self, self.monitoringGeneration == generation, let snapshot = permissions.snapshot else { return }
            self.applyPermissionSnapshot(snapshot)
        }
    }

    func openNotificationSettings() {
        PermissionsManager.shared.openNotificationsSettings()
    }

    private func applyPermissionSnapshot(_ snapshot: PermissionSnapshot) {
        if authorizationStatus != snapshot.notifications { authorizationStatus = snapshot.notifications }
        let granted = snapshot.granted.contains(.notifications)
        if hasPermission != granted { hasPermission = granted }
    }

    // MARK: - Monitoring

    func setEnabled(_ enabled: Bool) {
        guard isMonitoring != enabled else { return }
        isMonitoring = enabled
        monitoringGeneration += 1
        if enabled {
            permissionObservation = permissions.$snapshot.compactMap { $0 }
                .sink { [weak self] in self?.applyPermissionSnapshot($0) }
            guard let sources else { return }
            checkPermission()
            sources.start { [weak self] in self?.addNotification($0) }
            sources.setWhatsAppEnabled(state.isNotificationSourceEnabled(.whatsApp))
        } else {
            permissionObservation = nil
            sources?.stop()
        }
    }

    // MARK: - Public API

    func addNotification(_ notification: IslandNotification) {
        let normalized = normalizedNotification(notification)
        guard isMonitoring, state.notificationsEnabled else { return }
        let app = NotificationApplication(id: NotificationApplication.key(for: normalized), name: normalized.appName)
        if !knownApplications.contains(where: { $0.id == app.id }) {
            knownApplications.append(app)
            knownApplications.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if knownApplications.count > 100 { knownApplications.removeFirst(knownApplications.count - 100) }
            if let data = try? JSONEncoder().encode(knownApplications) { state.modulePreferenceStore.set(data, forKey: Self.knownAppsKey) }
        }
        guard isNotificationAllowed(normalized) else { return }
        recentNotifications.removeAll { !isNotificationAllowed($0) }
        if let latestNotification, !isNotificationAllowed(latestNotification) { self.latestNotification = nil }
        guard !shouldSuppressIncomingNotification(normalized) else { return }

        // Merge matching broadcasts, delivered notifications and log entries.
        var mergedNotification = normalized
        if let duplicateIndex = self.duplicateNotificationIndex(for: normalized) {
            mergedNotification = self.mergeDuplicateNotification(
                existing: self.recentNotifications[duplicateIndex],
                incoming: normalized
            )
            self.recentNotifications.remove(at: duplicateIndex)
        }

        self.latestNotification = mergedNotification
        self.recentNotifications.removeAll { $0.sourceID == mergedNotification.sourceID }
        self.recentNotifications.insert(mergedNotification, at: 0)
        if self.recentNotifications.count > self.maxRetainedNotifications {
            self.recentNotifications.removeLast(self.recentNotifications.count - self.maxRetainedNotifications)
        }
        if !alertsArePaused { presentNotification() }
    }

    func setApplicationMuted(_ id: String, muted: Bool) {
        if muted { mutedApplicationIDs.insert(id) } else { mutedApplicationIDs.remove(id) }
        state.modulePreferenceStore.set(mutedApplicationIDs.sorted(), forKey: Self.mutedAppsKey)
        applyFeedPreferences()
    }

    func pauseAlerts(for interval: TimeInterval?) {
        alertsPausedUntil = interval.map { Date().addingTimeInterval(min(86400, max(0, $0))) }
        if let alertsPausedUntil { state.modulePreferenceStore.set(alertsPausedUntil, forKey: Self.pausedUntilKey) }
        else { state.modulePreferenceStore.removeObject(forKey: Self.pausedUntilKey) }
        state.clearPendingEvents(for: .notifications)
    }

    func reloadDisplayPreferences() {
        mutedApplicationIDs = Set(state.modulePreferenceStore.stringArray(forKey: Self.mutedAppsKey) ?? [])
        alertsPausedUntil = state.modulePreferenceStore.object(forKey: Self.pausedUntilKey) as? Date
        sources?.setWhatsAppEnabled(state.isNotificationSourceEnabled(.whatsApp))
    }

    func applyFeedPreferences() {
        sources?.setWhatsAppEnabled(state.isNotificationSourceEnabled(.whatsApp))
        recentNotifications = recentNotifications
            .map { normalizedNotification($0) }
            .filter { isNotificationAllowed($0) }
        if let latestNotification {
            let normalizedLatest = normalizedNotification(latestNotification)
            self.latestNotification = isNotificationAllowed(normalizedLatest)
                ? normalizedLatest
                : recentNotifications.first
        } else {
            latestNotification = recentNotifications.first
        }
        if recentNotifications.count > maxRetainedNotifications {
            recentNotifications.removeLast(recentNotifications.count - maxRetainedNotifications)
        }
        if recentNotifications.isEmpty { state.clearPendingEvents(for: .notifications) }
    }

    func updateNotificationAvatar(sourceID: String, avatarURL: String) {
        guard isMonitoring else { return }
        let generation = monitoringGeneration
        guard let cleanedAvatarURL = cleanText(avatarURL) else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.isMonitoring, self.monitoringGeneration == generation else { return }

            if let latest = self.latestNotification,
               latest.sourceID == sourceID,
               latest.avatarURL != cleanedAvatarURL {
                self.latestNotification = self.notification(
                    from: latest,
                    replacingAvatarURL: cleanedAvatarURL
                )
            }

            guard let index = self.recentNotifications.firstIndex(where: { $0.sourceID == sourceID }),
                  self.recentNotifications[index].avatarURL != cleanedAvatarURL else {
                return
            }

            self.recentNotifications[index] = self.notification(
                from: self.recentNotifications[index],
                replacingAvatarURL: cleanedAvatarURL
            )
        }
    }

    func clearNotification(_ id: String) {
        sources?.cancelEnrichment(for: id)
        if let dismissedNotification = recentNotifications.first(where: { $0.id == id })
            ?? (latestNotification?.id == id ? latestNotification : nil) {
            rememberDismissedNotification(dismissedNotification)
        }

        recentNotifications.removeAll { $0.id == id }
        if latestNotification?.id == id {
            latestNotification = recentNotifications.first
        }
        if recentNotifications.isEmpty { state.clearPendingEvents(for: .notifications) }
    }

    func clearAll() {
        state.clearPendingEvents(for: .notifications)
        sources?.cancelEnrichment()
        var seenSourceIDs: Set<String> = []
        let notificationsToDismiss = (recentNotifications + [latestNotification].compactMap { $0 }).filter { notification in
            seenSourceIDs.insert(notification.sourceID).inserted
        }
        notificationsToDismiss.forEach(rememberDismissedNotification)
        recentNotifications.removeAll()
        latestNotification = nil
    }

    func activateNotification(_ notification: IslandNotification) {
        guard let bundleIdentifier = notification.tapAction?.bundleIdentifier ?? notification.bundleIdentifier,
              let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return
        }
        let generation = monitoringGeneration
        state.openExternalApplication(at: applicationURL, for: .notifications, isCurrent: { [weak self] in
            self?.isMonitoring == true && self?.monitoringGeneration == generation
        })
    }

    private var maxRetainedNotifications: Int {
        min(50, max(1, Int(state.notificationMaxRetainedItems.rounded())))
    }

    private func isNotificationAllowed(_ notification: IslandNotification) -> Bool {
        state.isNotificationSourceEnabled(feedSource(for: notification)) && !mutedApplicationIDs.contains(NotificationApplication.key(for: notification))
    }

    private func feedSource(for notification: IslandNotification) -> NotificationFeedSource {
        if isWhatsAppNotification(notification) {
            return .whatsApp
        }

        return .compatibleApps
    }

    func displayNotification(_ notification: IslandNotification) -> IslandNotification {
        guard !state.notificationPreviewsEnabled else { return notification }

        return IslandNotification(
            sourceID: notification.sourceID,
            appName: notification.appName,
            bundleIdentifier: notification.bundleIdentifier,
            appIcon: notification.appIcon,
            appIconURL: notification.appIconURL,
            title: notification.appName,
            body: "Preview hidden",
            senderName: nil,
            previewText: nil,
            avatarURL: nil,
            timestamp: notification.timestamp,
            tapAction: notification.tapAction
        )
    }

    private func normalizedNotification(_ notification: IslandNotification) -> IslandNotification {
        let title = cleanText(notification.title)
        let body = cleanText(notification.body)
        let senderName = cleanText(notification.senderName)
        let previewText = cleanText(notification.previewText)
        let appName = cleanText(notification.appName) ?? "Notification"

        let resolvedTitle = senderName ?? title ?? appName
        let resolvedPreview = previewText ?? body

        return IslandNotification(
            sourceID: notification.sourceID,
            appName: appName,
            bundleIdentifier: notification.bundleIdentifier,
            appIcon: notification.appIcon,
            appIconURL: cleanText(notification.appIconURL),
            title: resolvedTitle,
            body: resolvedPreview ?? "",
            senderName: senderName,
            previewText: resolvedPreview,
            avatarURL: cleanText(notification.avatarURL),
            timestamp: notification.timestamp,
            tapAction: notification.tapAction
        )
    }

    private func notification(
        from notification: IslandNotification,
        replacingAvatarURL avatarURL: String?
    ) -> IslandNotification {
        IslandNotification(
            sourceID: notification.sourceID,
            appName: notification.appName,
            bundleIdentifier: notification.bundleIdentifier,
            appIcon: notification.appIcon,
            appIconURL: notification.appIconURL,
            title: notification.title,
            body: notification.body,
            senderName: notification.senderName,
            previewText: notification.previewText,
            avatarURL: avatarURL,
            timestamp: notification.timestamp,
            tapAction: notification.tapAction
        )
    }

    private func mergeDuplicateNotification(
        existing: IslandNotification,
        incoming: IslandNotification
    ) -> IslandNotification {
        let preferred = preferredNotification(between: existing, and: incoming)
        let secondary = preferred.sourceID == existing.sourceID ? incoming : existing
        let mergedSourceID = sourcePriority(for: secondary.sourceID) > sourcePriority(for: preferred.sourceID)
            ? secondary.sourceID
            : preferred.sourceID
        if existing.sourceID != incoming.sourceID {
            let discarded = mergedSourceID == existing.sourceID ? incoming.sourceID : existing.sourceID
            sources?.cancelEnrichment(for: discarded)
        }

        return IslandNotification(
            sourceID: mergedSourceID,
            appName: preferred.appName,
            bundleIdentifier: preferred.bundleIdentifier ?? secondary.bundleIdentifier,
            appIcon: preferred.appIcon,
            appIconURL: preferred.appIconURL ?? secondary.appIconURL,
            title: preferred.title,
            body: preferred.body.isEmpty ? secondary.body : preferred.body,
            senderName: preferred.senderName ?? secondary.senderName,
            previewText: preferred.previewText ?? secondary.previewText,
            avatarURL: preferred.avatarURL ?? secondary.avatarURL,
            timestamp: incoming.timestamp >= existing.timestamp ? incoming.timestamp : existing.timestamp,
            tapAction: preferred.tapAction ?? secondary.tapAction
        )
    }

    private func duplicateNotificationIndex(for incoming: IslandNotification) -> Int? {
        recentNotifications.firstIndex { existing in
            notificationsMatch(existing, incoming)
        }
    }

    private func notificationsMatch(_ existing: IslandNotification, _ incoming: IslandNotification) -> Bool {
        if existing.sourceID == incoming.sourceID {
            return true
        }

        if existing.appName.localizedCaseInsensitiveCompare(incoming.appName) == .orderedSame &&
            existing.title == incoming.title &&
            existing.body == incoming.body &&
            abs(existing.timestamp.timeIntervalSince(incoming.timestamp)) <= 15 {
            return true
        }

        guard isWhatsAppNotification(existing), isWhatsAppNotification(incoming) else {
            return false
        }

        let timeDelta = abs(existing.timestamp.timeIntervalSince(incoming.timestamp))
        guard timeDelta <= 8 else {
            return false
        }

        if isLowInformationWhatsApp(existing) && notificationQualityScore(incoming) > notificationQualityScore(existing) {
            return true
        }

        if isLowInformationWhatsApp(incoming) && notificationQualityScore(existing) > notificationQualityScore(incoming) {
            return true
        }

        return false
    }

    private func shouldSuppressIncomingNotification(_ notification: IslandNotification) -> Bool {
        pruneDismissedNotifications()

        if dismissedNotifications.contains(where: { $0.sourceID == notification.sourceID }) {
            return true
        }

        if dismissedNotifications.contains(where: { dismissed in
            notificationsAreSemanticallyEquivalent(notification, dismissed: dismissed)
        }) {
            return true
        }

        guard isLowInformationWhatsApp(notification) else {
            return false
        }

        let richerExistingNotification = notificationCandidatesForSuppression.contains { existing in
            guard isWhatsAppNotification(existing) else { return false }
            guard notificationQualityScore(existing) > notificationQualityScore(notification) else { return false }
            return abs(existing.timestamp.timeIntervalSince(notification.timestamp)) <= lowInformationSuppressionWindow
        }
        if richerExistingNotification {
            return true
        }

        return dismissedNotifications.contains { dismissed in
            dismissed.appName.localizedCaseInsensitiveCompare("WhatsApp") == .orderedSame &&
            dismissed.qualityScore > notificationQualityScore(notification) &&
            abs(dismissed.timestamp.timeIntervalSince(notification.timestamp)) <= lowInformationSuppressionWindow
        }
    }

    private var notificationCandidatesForSuppression: [IslandNotification] {
        if let latestNotification {
            return [latestNotification] + recentNotifications
        }
        return recentNotifications
    }

    private func notificationsAreSemanticallyEquivalent(
        _ notification: IslandNotification,
        dismissed: DismissedNotificationRecord
    ) -> Bool {
        guard notification.appName.localizedCaseInsensitiveCompare(dismissed.appName) == .orderedSame,
              abs(dismissed.timestamp.timeIntervalSince(notification.timestamp)) <= lowInformationSuppressionWindow else {
            return false
        }

        let preview = cleanText(notification.previewText) ?? cleanText(notification.body)
        let senderName = cleanText(notification.senderName)

        if let dismissedPreview = dismissed.previewText, let preview {
            guard dismissedPreview.localizedCaseInsensitiveCompare(preview) == .orderedSame else { return false }
            if let dismissedSender = dismissed.senderName, let senderName {
                return dismissedSender.localizedCaseInsensitiveCompare(senderName) == .orderedSame
            }
            return true
        }

        if let dismissedSenderName = dismissed.senderName,
           let senderName,
           dismissedSenderName.localizedCaseInsensitiveCompare(senderName) == .orderedSame {
            return true
        }

        return false
    }

    private func rememberDismissedNotification(_ notification: IslandNotification) {
        pruneDismissedNotifications()
        dismissedNotifications.removeAll { $0.sourceID == notification.sourceID }
        dismissedNotifications.append(
            DismissedNotificationRecord(
                sourceID: notification.sourceID,
                appName: notification.appName,
                senderName: cleanText(notification.senderName),
                previewText: cleanText(notification.previewText) ?? cleanText(notification.body),
                timestamp: notification.timestamp,
                dismissedAt: Date(),
                qualityScore: notificationQualityScore(notification)
            )
        )

        if dismissedNotifications.count > maxDismissedNotifications {
            dismissedNotifications.removeFirst(dismissedNotifications.count - maxDismissedNotifications)
        }
    }

    private func pruneDismissedNotifications(now: Date = Date()) {
        dismissedNotifications.removeAll { now.timeIntervalSince($0.dismissedAt) > dismissedNotificationRetention }
    }

    private func preferredNotification(
        between existing: IslandNotification,
        and incoming: IslandNotification
    ) -> IslandNotification {
        let existingScore = notificationQualityScore(existing)
        let incomingScore = notificationQualityScore(incoming)

        if incomingScore != existingScore {
            return incomingScore > existingScore ? incoming : existing
        }

        let existingPriority = sourcePriority(for: existing.sourceID)
        let incomingPriority = sourcePriority(for: incoming.sourceID)
        if incomingPriority != existingPriority {
            return incomingPriority > existingPriority ? incoming : existing
        }

        return incoming.timestamp >= existing.timestamp ? incoming : existing
    }

    private func notificationQualityScore(_ notification: IslandNotification) -> Int {
        var score = 0

        if let senderName = cleanText(notification.senderName), !IslandNotification.looksLikeAppLabel(senderName) {
            score += 4
        }

        if let previewText = cleanText(notification.previewText) ?? cleanText(notification.body),
           !IslandNotification.looksLikeAppLabel(previewText) {
            score += 5
            if previewText.count >= 8 {
                score += 1
            }
        }

        if let title = cleanText(notification.title), !IslandNotification.looksLikeAppLabel(title) {
            score += 2
        }

        if cleanText(notification.avatarURL) != nil {
            score += 1
        }

        score += sourcePriority(for: notification.sourceID)
        return score
    }

    private func sourcePriority(for sourceID: String) -> Int {
        if sourceID.hasPrefix("delivered:") {
            return 3
        }
        if sourceID.hasPrefix("whatsapp-log:") {
            return 2
        }
        return 1
    }

    private func isWhatsAppNotification(_ notification: IslandNotification) -> Bool {
        notification.appName.localizedCaseInsensitiveContains("whatsapp")
            || (notification.bundleIdentifier?.localizedCaseInsensitiveContains("whatsapp") ?? false)
            || notification.sourceID.localizedCaseInsensitiveContains("whatsapp")
    }

    private func isLowInformationWhatsApp(_ notification: IslandNotification) -> Bool {
        guard isWhatsAppNotification(notification) else { return false }
        let senderName = cleanText(notification.senderName)
        let previewText = cleanText(notification.previewText) ?? cleanText(notification.body)
        let title = cleanText(notification.title)
        return senderName == nil && previewText == nil && (title == nil || IslandNotification.looksLikeAppLabel(title!))
    }

    private func cleanText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        if lowered == "undefined" || lowered == "null" || lowered == "(null)" {
            return nil
        }
        return trimmed
    }
}
