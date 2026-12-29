import AppKit
import UserNotifications

/// The feed owns retention and user actions. This object owns system callbacks
/// and the bounded work needed to turn them into notification values.
@MainActor
final class NotificationSources: NSObject {
    private var receive: ((IslandNotification) -> Void)?
    private let banner = WhatsAppBannerReader()
    private var isMonitoring: Bool { receive != nil }
    private var monitoringGeneration = 0
    private var lastLogScan: Date?
    private var logMonitorTask: Task<Void, Never>?
    private var deliveredPollID: UUID?
    private var enrichmentTasks: [String: Task<Void, Never>] = [:]
    private var whatsappLogRefreshToken: ModuleRefreshToken?
    private var deliveredNotificationRefreshToken: ModuleRefreshToken?
    private var seenWhatsAppEventIDs: [String] = []
    private var seenDeliveredNotificationIDs: [String] = []
    private let maxSeenWhatsAppEventIDs = 80
    private let maxSeenDeliveredNotificationIDs = 200

    func start(receive: @escaping (IslandNotification) -> Void) {
        guard !isMonitoring else { return }
        self.receive = receive
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(handleDistributedNotification(_:)), name: nil, object: nil
        )
    }

    func setWhatsAppEnabled(_ enabled: Bool) {
        guard isMonitoring, enabled != (whatsappLogRefreshToken != nil) else { return }
        if enabled {
            startWhatsAppLogMonitor()
            startDeliveredNotificationMonitor()
        } else {
            monitoringGeneration += 1
            logMonitorTask?.cancel()
            logMonitorTask = nil
            deliveredPollID = nil
            cancelEnrichment()
            ModuleRefreshScheduler.shared.unregister(whatsappLogRefreshToken)
            ModuleRefreshScheduler.shared.unregister(deliveredNotificationRefreshToken)
            whatsappLogRefreshToken = nil
            deliveredNotificationRefreshToken = nil
        }
    }

    func stop() {
        setWhatsAppEnabled(false)
        receive = nil
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func cancelEnrichment(for sourceID: String) {
        enrichmentTasks.removeValue(forKey: sourceID)?.cancel()
    }

    func cancelEnrichment() {
        enrichmentTasks.values.forEach { $0.cancel() }
        enrichmentTasks.removeAll()
    }

    @objc private func handleDistributedNotification(_ notification: Notification) {
        guard isMonitoring else { return }
        // Filter for notification-like events
        let name = notification.name.rawValue
        guard name.contains("notification") || name.contains("Notification") else { return }

        let extracted = extractNotificationFields(from: notification)
        let sourceID = "distributed:\(UUID().uuidString)"

        let notif = IslandNotification(
            sourceID: sourceID,
            appName: extracted.appName,
            bundleIdentifier: extracted.bundleIdentifier,
            appIcon: iconName(for: extracted.appName),
            appIconURL: nil,
            title: extracted.title.isEmpty ? name : extracted.title,
            body: extracted.body,
            senderName: extracted.senderName,
            previewText: extracted.body.isEmpty ? nil : extracted.body,
            avatarURL: extracted.avatarURL,
            timestamp: Date(),
            tapAction: extracted.appName.localizedCaseInsensitiveContains("whatsapp")
                ? NotificationTapAction(bundleIdentifier: "net.whatsapp.WhatsApp")
                : nil
        )

        receive?(notif)
    }

    private func extractNotificationFields(
        from notification: Notification
    ) -> (appName: String, bundleIdentifier: String?, title: String, body: String, senderName: String?, avatarURL: String?) {
        let userInfo = notification.userInfo ?? [:]

        let bundleIdentifierCandidates: [String?] = [
            userInfo["bundleIdentifier"] as? String,
            userInfo["bundleID"] as? String,
            userInfo["applicationBundleIdentifier"] as? String,
            userInfo["com.apple.UNNotificationSourceBundleIdentifier"] as? String
        ]

        let appNameCandidates: [String?] = [
            notification.object as? String,
            userInfo["appName"] as? String,
            userInfo["applicationName"] as? String,
            userInfo["NSApplicationName"] as? String,
            userInfo["sender"] as? String,
            userInfo["bundleIdentifier"] as? String,
            userInfo["bundleID"] as? String,
            userInfo["com.apple.UNNotificationSourceBundleIdentifier"] as? String
        ]

        let titleCandidates: [String?] = [
            userInfo["title"] as? String,
            userInfo["summary"] as? String,
            userInfo["subject"] as? String,
            userInfo["message"] as? String,
            notification.name.rawValue
        ]

        let bodyCandidates: [String?] = [
            userInfo["body"] as? String,
            userInfo["subtitle"] as? String,
            userInfo["informativeText"] as? String,
            userInfo["messageBody"] as? String
        ]

        let senderNameCandidates: [String?] = [
            userInfo["sender"] as? String,
            userInfo["senderName"] as? String,
            userInfo["from"] as? String
        ]

        let avatarURLCandidates: [String?] = [
            userInfo["avatarURL"] as? String,
            userInfo["imageURL"] as? String,
            userInfo["senderImageURL"] as? String,
            userInfo["iconURL"] as? String
        ]

        let bundleIdentifier = firstNonEmptyString(in: bundleIdentifierCandidates)
        let rawAppName = firstNonEmptyString(in: appNameCandidates) ?? "System"
        let appName = prettifiedAppName(from: rawAppName)
        let title = firstNonAppLabel(in: titleCandidates) ?? firstNonEmptyString(in: titleCandidates) ?? notification.name.rawValue
        let body = firstNonEmptyString(in: bodyCandidates) ?? ""
        let senderName = firstNonAppLabel(
            in: senderNameCandidates + [userInfo["subtitle"] as? String, title]
        )
        let avatarURL = firstNonEmptyString(in: avatarURLCandidates)

        return (
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            title: title,
            body: body,
            senderName: senderName,
            avatarURL: avatarURL
        )
    }

    private func firstNonEmptyString(in values: [String?]) -> String? {
        for value in values {
            guard let value else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    private func firstNonAppLabel(in values: [String?]) -> String? {
        for value in values {
            guard let trimmed = IslandNotification.sanitizedString(value) else { continue }
            if !IslandNotification.looksLikeAppLabel(trimmed) {
                return trimmed
            }
        }
        return nil
    }

    private func prettifiedAppName(from rawValue: String) -> String {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "System" }

        if trimmed.localizedCaseInsensitiveContains("whatsapp") {
            return "WhatsApp"
        }

        if trimmed.contains("."), let last = trimmed.split(separator: ".").last, !last.isEmpty {
            return String(last)
        }

        return trimmed
    }

    private func iconName(for appName: String) -> String {
        if appName.localizedCaseInsensitiveContains("whatsapp") {
            return "message.fill"
        }
        return "app.badge"
    }

    private func startWhatsAppLogMonitor() {
        lastLogScan = Date()
        whatsappLogRefreshToken = ModuleRefreshScheduler.shared.register(
            id: "notifications.whatsappLog",
            name: "WhatsApp notification log scan",
            module: .builtIn(.notifications),
            policy: .interval(15, tolerance: 5),
            enabled: { [weak self] in self?.isMonitoring == true }
        ) { [weak self] in
            guard let self, self.isMonitoring, self.logMonitorTask == nil else { return }

            let generation = self.monitoringGeneration
            let start = Date()
            let seconds = WhatsAppLogSource.lookback(lastSuccess: self.lastLogScan, now: start)
            self.logMonitorTask = Task { [weak self] in
                let events = await WhatsAppLogSource.fetch(seconds: seconds)
                guard let self, !Task.isCancelled, self.isMonitoring, self.monitoringGeneration == generation else { return }
                self.logMonitorTask = nil
                guard let events else { return }
                self.lastLogScan = start
                self.ingestWhatsAppLogEvents(events)
            }
        }
    }

    private func ingestWhatsAppLogEvents(_ events: [WhatsAppLogEvent]) {
        for event in events.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard !seenWhatsAppEventIDs.contains(event.eventID) else { continue }
            seenWhatsAppEventIDs.append(event.eventID)
            if seenWhatsAppEventIDs.count > maxSeenWhatsAppEventIDs {
                seenWhatsAppEventIDs.removeFirst(seenWhatsAppEventIDs.count - maxSeenWhatsAppEventIDs)
            }

            let bannerSnapshot = banner.capture()
            if banner.snapshotHasSignal(bannerSnapshot) {
                // The feed can merge this ID away synchronously during delivery.
                if !banner.snapshotIsComplete(bannerSnapshot) {
                    scheduleWhatsAppEnrichment(for: event, emitFallbackIfNeeded: false)
                }
                receive?(buildWhatsAppNotification(event: event, snapshot: bannerSnapshot))
            } else {
                // Delay the generic fallback slightly so we can capture sender/preview
                // from the live banner before it disappears.
                scheduleWhatsAppEnrichment(for: event, emitFallbackIfNeeded: true)
            }
        }
    }

    private func buildWhatsAppNotification(
        event: WhatsAppLogEvent,
        snapshot: (senderName: String?, previewText: String?)
    ) -> IslandNotification {
        let senderName = snapshot.senderName
        let previewText = snapshot.previewText
        let title = senderName ?? "New WhatsApp message"

        return IslandNotification(
            sourceID: "whatsapp-log:\(event.eventID)",
            appName: "WhatsApp",
            bundleIdentifier: "net.whatsapp.WhatsApp",
            appIcon: "message.fill",
            appIconURL: nil,
            title: title,
            body: previewText ?? "",
            senderName: senderName,
            previewText: previewText,
            avatarURL: event.avatarURL,
            timestamp: event.timestamp,
            tapAction: NotificationTapAction(bundleIdentifier: "net.whatsapp.WhatsApp")
        )
    }

    private func scheduleWhatsAppEnrichment(for event: WhatsAppLogEvent, emitFallbackIfNeeded: Bool) {
        guard isMonitoring else { return }
        let generation = monitoringGeneration
        let taskID = "whatsapp-log:\(event.eventID)"
        guard enrichmentTasks[taskID] == nil else { return }
        let delaysMS: [UInt64] = [80, 180, 320, 520, 850, 1300, 2000, 2900, 4000]
        enrichmentTasks[taskID] = Task { @MainActor [weak self] in
            defer {
                // Cancellation already removed this task, possibly before a new scan for the same event.
                if !Task.isCancelled { self?.enrichmentTasks.removeValue(forKey: taskID) }
            }
            var bestSnapshot: (senderName: String?, previewText: String?) = (nil, nil)
            for delayMS in delaysMS {
                do { try await Task.sleep(nanoseconds: delayMS * 1_000_000) }
                catch { return }
                guard let self, self.isMonitoring, self.monitoringGeneration == generation,
                      !Task.isCancelled else { return }
                let snapshot = self.banner.capture()
                if self.banner.snapshotScore(snapshot) > self.banner.snapshotScore(bestSnapshot) {
                    bestSnapshot = snapshot
                }

                guard self.banner.snapshotHasSignal(snapshot) else { continue }

                let notif = self.buildWhatsAppNotification(event: event, snapshot: snapshot)
                self.receive?(notif)

                if self.banner.snapshotIsComplete(snapshot) {
                    return
                }
            }

            guard let self, !Task.isCancelled, self.banner.snapshotHasSignal(bestSnapshot) || emitFallbackIfNeeded else { return }
            self.receive?(self.buildWhatsAppNotification(event: event, snapshot: bestSnapshot))
        }
    }

    private func startDeliveredNotificationMonitor() {
        deliveredNotificationRefreshToken = ModuleRefreshScheduler.shared.register(
            id: "notifications.delivered",
            name: "Delivered notification scan",
            module: .builtIn(.notifications),
            policy: .interval(10, tolerance: 3),
            enabled: { [weak self] in self?.isMonitoring == true }
        ) { [weak self] in
            self?.pollDeliveredNotifications()
        }
    }

    private func pollDeliveredNotifications() {
        guard isMonitoring, deliveredPollID == nil else { return }
        let generation = monitoringGeneration
        let pollID = UUID()
        deliveredPollID = pollID
        UNUserNotificationCenter.current().getDeliveredNotifications { [weak self] delivered in
            Task { @MainActor [weak self] in
                guard let self, self.isMonitoring, self.monitoringGeneration == generation else { return }
                guard self.deliveredPollID == pollID else { return }
                self.deliveredPollID = nil
                let parsed = self.parseWhatsAppDeliveredNotifications(delivered)
                guard !parsed.isEmpty else { return }
                self.ingestDeliveredNotifications(parsed)
            }
        }
    }

    private func parseWhatsAppDeliveredNotifications(_ delivered: [UNNotification]) -> [IslandNotification] {
        var parsed: [IslandNotification] = []

        for notification in delivered {
            let request = notification.request
            let content = request.content
            let userInfo = content.userInfo

            let identifier = request.identifier
            let bundleIdentifier = firstNonEmptyString(in: [
                userInfo["bundleIdentifier"] as? String,
                userInfo["bundleID"] as? String,
                userInfo["applicationBundleIdentifier"] as? String,
                userInfo["com.apple.UNNotificationSourceBundleIdentifier"] as? String
            ])

            let looksLikeWhatsApp =
                identifier.localizedCaseInsensitiveContains("whatsapp")
                || (bundleIdentifier?.localizedCaseInsensitiveContains("whatsapp") ?? false)
                || (userInfo.description.localizedCaseInsensitiveContains("whatsapp"))
                || content.title.localizedCaseInsensitiveContains("whatsapp")
                || content.subtitle.localizedCaseInsensitiveContains("whatsapp")

            guard looksLikeWhatsApp else { continue }

            let titleText = IslandNotification.sanitizedString(content.title)
            let subtitleText = IslandNotification.sanitizedString(content.subtitle)
            let bodyText = IslandNotification.sanitizedString(content.body)

            let senderName = firstNonAppLabel(in: [
                userInfo["senderName"] as? String,
                userInfo["sender"] as? String,
                userInfo["from"] as? String,
                userInfo["contactName"] as? String,
                userInfo["author"] as? String,
                userInfo["chatName"] as? String,
                userInfo["threadName"] as? String,
                subtitleText,
                IslandNotification.sanitizedString(content.summaryArgument),
                IslandNotification.sanitizedString(content.threadIdentifier),
                titleText
            ])

            var previewText = firstNonEmptyString(in: [
                userInfo["message"] as? String,
                userInfo["messageBody"] as? String,
                userInfo["body"] as? String,
                userInfo["text"] as? String,
                userInfo["previewText"] as? String,
                bodyText,
                subtitleText
            ])
            if let unwrappedPreviewText = previewText,
               let senderName,
               unwrappedPreviewText.localizedCaseInsensitiveCompare(senderName) == .orderedSame {
                previewText = nil
            }
            if let unwrappedPreviewText = previewText, IslandNotification.looksLikeAppLabel(unwrappedPreviewText) {
                previewText = nil
            }

            let title = senderName
                ?? firstNonAppLabel(in: [titleText, subtitleText])
                ?? "New WhatsApp message"

            let avatarURL = firstNonEmptyString(in: [
                content.attachments.first?.url.absoluteString,
                userInfo["avatarURL"] as? String,
                userInfo["senderImageURL"] as? String,
                userInfo["imageURL"] as? String,
                userInfo["iconURL"] as? String
            ])
            let sourceID = "delivered:\(identifier):\(title):\(previewText ?? ""):\(Int(notification.date.timeIntervalSince1970))"

            parsed.append(
                IslandNotification(
                    sourceID: sourceID,
                    appName: "WhatsApp",
                    bundleIdentifier: bundleIdentifier ?? "net.whatsapp.WhatsApp",
                    appIcon: "message.fill",
                    appIconURL: nil,
                    title: title,
                    body: previewText ?? "",
                    senderName: senderName,
                    previewText: previewText,
                    avatarURL: avatarURL,
                    timestamp: notification.date,
                    tapAction: NotificationTapAction(bundleIdentifier: "net.whatsapp.WhatsApp")
                )
            )
        }

        return parsed
    }

    private func ingestDeliveredNotifications(_ notifications: [IslandNotification]) {
        for notification in notifications {
            guard !seenDeliveredNotificationIDs.contains(notification.sourceID) else { continue }
            seenDeliveredNotificationIDs.append(notification.sourceID)
            if seenDeliveredNotificationIDs.count > maxSeenDeliveredNotificationIDs {
                seenDeliveredNotificationIDs.removeFirst(
                    seenDeliveredNotificationIDs.count - maxSeenDeliveredNotificationIDs
                )
            }
            receive?(notification)
        }
    }

    deinit {
        logMonitorTask?.cancel()
        enrichmentTasks.values.forEach { $0.cancel() }
        let whatsappToken = whatsappLogRefreshToken
        let deliveredToken = deliveredNotificationRefreshToken
        Task { @MainActor in
            ModuleRefreshScheduler.shared.unregister(whatsappToken)
            ModuleRefreshScheduler.shared.unregister(deliveredToken)
        }
        DistributedNotificationCenter.default().removeObserver(self)
    }
}
