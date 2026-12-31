import SwiftUI
import AppKit

struct IslandEventSettings: View {
    @EnvironmentObject private var appState: AppState
    let module: ModuleType
    var reminderLeadTime: Binding<Int>? = nil

    private var events: [IslandEventKind] { IslandEventKind.allCases.filter { $0.module == module } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingSectionLabel(title: "Automatic display")
            SettingGroup {
                ForEach(events) { event in
                    SettingToggleRow(title: event.title, isOn: Binding(
                        get: { appState.presentationPreferences[event].enabled },
                        set: { appState.presentationPreferences[event].enabled = $0 }),
                        identifier: "event-enabled-" + event.rawValue)
                    if appState.presentationPreferences[event].enabled {
                        if event == .calendarReminder, let leadTime = reminderLeadTime {
                            SettingNumberRow(title: "Reminder lead time", value: .settingInteger(leadTime),
                                             step: 1, range: 1...60, unit: "min", identifier: "settings-calendar-lead-time")
                        }
                        SettingSliderNumberRow(title: "Display duration", value: Binding(
                            get: { appState.presentationPreferences[event].duration },
                            set: { appState.presentationPreferences[event].duration = $0 }),
                            range: 1...30, commonRange: event.commonDurationRange, unit: "s", identifier: "event-duration-" + event.rawValue)
                        if event == .lowBattery {
                            SettingNumberRow(title: "Low battery threshold",
                                value: .settingInteger($appState.presentationPreferences.lowBatteryThreshold),
                                step: 5, range: 5...50, unit: "%")
                        }
                    }
                    if event != events.last { SettingRowDivider() }
                }
            }
        }
    }
}

struct PendingIslandEventsMenu: View {
    @EnvironmentObject private var appState: AppState
    var width: CGFloat = Constants.islandControlHeight
    var body: some View {
        if !appState.pendingIslandEvents.isEmpty {
            PendingEventButton(calendar: appState.calendarManager, width: width)
        }
    }
}

private struct PendingEventButton: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var calendar: CalendarManager
    let width: CGFloat

    var body: some View {
        IslandIconMenu(label: L10n.text("Pending island events"), symbol: "bell.badge.fill",
            identifier: "island-pending-events", module: nil,
            items: appState.pendingIslandEvents.map { event in
                let reminder = calendar.reminderEvent?.id
                return IslandMenuItem(title: L10n.text(event.title), isEnabled: event != .calendarReminder || reminder != nil) {
                    guard event != .calendarReminder || reminder == calendar.reminderEvent?.id else { return }
                    appState.viewPendingEvent(event)
                }
            }, width: width)
        .hoverPointer()
        .help("View reminders without interrupting the current activity")
    }
}

struct ConnectivitySettingsDetail: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var manager = BluetoothManager.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            IslandEventSettings(module: .connectivity)
            ConnectivityAccess(session: appState.automation.session)
            SettingGroup {
                SettingDisclosureGroup(title: "Device alert exclusions") {
                    if manager.knownDevices.isEmpty {
                        SettingNote("Paired devices appear here when available.")
                    }
                    ForEach(manager.knownDevices) { device in
                        SettingToggleRow(title: device.name, isOn: $appState.presentationPreferences[ignoringBluetooth: device.id])
                    }
                    SettingNote("Ignore connection alerts for selected devices. Battery information is shown only when available.")
                }
            }
        }
    }
}

private struct ConnectivityAccess: View {
    @ObservedObject var session: AutomationSession

    var body: some View {
        SettingGroup {
            SharedPermissionRow(permission: .location, title: "Location",
                                description: "Location access is needed for Wi-Fi names.")
            SettingRowDivider()
            SharedPermissionRow(permission: .bluetooth, title: "Bluetooth",
                                description: "Connected device notifications and battery levels")
            if session.bluetoothAllowed == false {
                SettingNote("The automation engine needs Bluetooth access to read battery levels.")
            } else if session.bluetoothAllowed == nil {
                SettingNote("Battery access is checked when viewing connected devices.")
            }
        }
    }
}
