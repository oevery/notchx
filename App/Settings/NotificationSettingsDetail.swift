import AppKit
import SwiftUI
import UserNotifications

struct NotificationSettingsDetail: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var notificationManager = NotificationManager.shared
    var body: some View {
        IslandEventSettings(module: .notifications)
        SettingSectionLabel(title: "Privacy and filtering")
        SettingGroup {
            SettingToggleRow(title: "Show previews", description: "Display sender and message text when available.",
                             isOn: notificationPreviewsBinding, identifier: "settings-notification-previews")
            SettingRowDivider()
            notificationRetentionRow
            SettingRowDivider()
            SettingDisclosureGroup(title: "Application filters") {
                if notificationManager.knownApplications.isEmpty {
                    SettingNote("Applications appear here after their first supported notification.")
                }
                ForEach(notificationManager.knownApplications) { app in
                    SettingToggleRow(title: L10n.format("Show %@ notifications", app.name), isOn: Binding(
                        get: { !notificationManager.mutedApplicationIDs.contains(app.id) },
                        set: { notificationManager.setApplicationMuted(app.id, muted: !$0) }))
                }
            }
        }
        SettingGroup {
            SettingDisclosureGroup(title: "Compatibility and permissions") {
                ForEach(NotificationFeedSource.allCases) { source in
                    SettingToggleRow(title: source.title, description: source.description, isOn: notificationSourceBinding(for: source))
                }
                SettingNote("The feed supports compatible app broadcasts and existing WhatsApp observation paths. It does not read every macOS notification.")
                SettingNote("Notification permission only allows NotchX to send its own alerts. Clearing removes items from NotchX only; clicking opens the source app.")
                notificationPermissionRow
            }
        }
        .onAppear { notificationManager.checkPermission() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            notificationManager.checkPermission()
        }
    }
    private var notificationPermissionRow: some View {
        SettingActionRow(title: "Permission", description: notificationPermissionDescription,
                         buttonTitle: notificationPermissionButtonTitle, action: handleNotificationPermissionAction)
    }

    private var notificationRetentionRow: some View {
        SettingNumberRow(title: "Retained items", description: "How many feed items stay available in the island.",
                         value: notificationMaxRetainedBinding, step: 1, range: 1...50, unit: "")
    }

    private var notificationPreviewsBinding: Binding<Bool> {
        Binding(
            get: { appState.notificationPreviewsEnabled },
            set: { newValue in
                appState.notificationPreviewsEnabled = newValue
                notificationManager.applyFeedPreferences()
            }
        )
    }

    private var notificationMaxRetainedBinding: Binding<Double> {
        Binding(
            get: { appState.notificationMaxRetainedItems },
            set: { newValue in
                appState.notificationMaxRetainedItems = newValue
                notificationManager.applyFeedPreferences()
            }
        )
    }

    private func notificationSourceBinding(for source: NotificationFeedSource) -> Binding<Bool> {
        Binding(
            get: { appState.isNotificationSourceEnabled(source) },
            set: { newValue in
                appState.setNotificationSource(source, enabled: newValue)
                notificationManager.applyFeedPreferences()
            }
        )
    }

    private var notificationPermissionDescription: String {
        switch notificationManager.authorizationStatus {
        case .authorized:
            return L10n.text("Allowed. NotchX can send its own notifications.")
        case .denied:
            return L10n.text("Denied. Open System Settings to allow NotchX notifications.")
        case .notDetermined:
            return L10n.text("Not requested. Allow this when you want NotchX to send macOS notifications.")
        case .provisional, .ephemeral:
            return L10n.text("Allowed with limited delivery.")
        @unknown default:
            return L10n.text("Unknown. Check macOS notification settings.")
        }
    }

    private var notificationPermissionButtonTitle: String {
        switch notificationManager.authorizationStatus {
        case .notDetermined:
            return L10n.text("Request")
        default:
            return L10n.text("Open Settings")
        }
    }

    private func handleNotificationPermissionAction() {
        SettingsWindowController.shared.beginPermissionRequest()
        switch notificationManager.authorizationStatus {
        case .notDetermined:
            notificationManager.requestPermission()
        default:
            notificationManager.openNotificationSettings()
        }
    }
}
