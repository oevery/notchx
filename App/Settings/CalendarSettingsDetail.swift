import EventKit
import SwiftUI

struct CalendarSettingsDetail: View {
    @ObservedObject var navigation = SettingsNavigation.shared
    @ObservedObject var calendarManager = CalendarManager.shared
    var openSystemSettings: () -> Bool = { PermissionsManager.shared.openCalendarSettings() }
    @State private var openFailed = false
    var body: some View {
        IslandEventSettings(module: .calendar, reminderLeadTime: $calendarManager.preEventMinutes)
        SettingGroup {
            calendarPermissionRow
            if calendarManager.hasAccess {
                SettingRowDivider()
                calendarLookaheadRow
                SettingRowDivider()
                SettingDisclosureGroup(title: "Calendars and filtering", expandRequest: navigation.calendarSourcesRequest) {
                    SettingToggleRow(title: "Collapse duplicate events", description: "Hide repeated holidays or birthdays with the same title and time.", isOn: $calendarManager.collapseDuplicates)
                    SettingToggleRow(title: "Hide holidays", isOn: $calendarManager.hideHolidays)
                    SettingToggleRow(title: "Hide birthdays", isOn: $calendarManager.hideBirthdays)
                    calendarSourceRows
                }
                .settingsDestination(.calendarSources)
            }
        }
        .onAppear { calendarManager.refreshAccessStatus() }
        .onChange(of: calendarManager.authorizationStatus) { _, _ in openFailed = false }
    }
    private var calendarPermissionRow: some View {
        SettingPermissionRow(title: "Calendar access", description: calendarPermissionDescription, isGranted: calendarManager.hasAccess) {
            Button(openFailed ? L10n.text("Retry") : calendarPermissionButtonTitle) { handleCalendarPermissionAction() }
        }
    }

    private var calendarLookaheadRow: some View {
        SettingNumberRow(title: "Upcoming range", description: "Number of days to show starting tomorrow.",
                         value: calendarLookaheadBinding, step: 1, range: 1...30, unit: "d")
    }

    @ViewBuilder
    private var calendarSourceRows: some View {
        if !calendarManager.isEnabled {
            SettingRowDivider()
            SettingNote("Enable Calendar to load calendars.")
        } else if !calendarManager.hasLoadedCalendars {
            SettingRowDivider()
            SettingNote("Loading calendars…")
        } else if calendarManager.calendarSourceGroups.isEmpty {
            SettingRowDivider()
            SettingNote("No calendars available")
        } else {
            ForEach(calendarManager.calendarSourceGroups) { group in
                SettingRowDivider()
                SettingNote(group.title, localizesText: false)

                ForEach(group.calendars) { calendar in
                    calendarSourceRow(calendar)
                    if calendar.id != group.calendars.last?.id {
                        SettingRowDivider()
                    }
                }
            }
        }
    }

    private func calendarSourceRow(_ calendar: CalendarDisplayOption) -> some View {
        SettingRow(title: calendar.title, description: calendarTypeLabel(calendar.type), localizesTitle: false) {
            Circle().fill(Color(cgColor: calendar.color)).frame(width: 9, height: 9).accessibilityHidden(true)
            SettingSwitch(title: calendar.title, isOn: calendarEnabledBinding(for: calendar.id), localizesTitle: false)
        }
    }

    private var calendarLookaheadBinding: Binding<Double> {
        Binding(
            get: { Double(calendarManager.lookaheadDays) },
            set: { calendarManager.lookaheadDays = Int($0) }
        )
    }

    private var calendarPermissionDescription: String {
        if openFailed { return L10n.text("Could not open System Settings.") }
        switch calendarManager.authorizationStatus {
        case .fullAccess:
            return L10n.text("Allowed. Choose which calendars appear in NotchX.")
        case .notDetermined:
            return L10n.text("Not requested. Allow access to show upcoming events.")
        case .denied:
            return L10n.text("Denied. Open System Settings to allow Calendar access.")
        case .restricted:
            return L10n.text("Restricted by macOS settings.")
        case .writeOnly:
            return L10n.text("Write-only access is not enough to display events.")
        @unknown default:
            return L10n.text("Unknown. Check macOS Calendar privacy settings.")
        }
    }

    private var calendarPermissionButtonTitle: String {
        switch calendarManager.authorizationStatus {
        case .notDetermined:
            return L10n.text("Request")
        default:
            return L10n.text("Open Settings")
        }
    }

    private func handleCalendarPermissionAction() {
        if calendarManager.authorizationStatus == .notDetermined {
            SettingsWindowController.shared.beginPermissionRequest()
            calendarManager.requestAccess()
        } else {
            openFailed = !openSystemSettings()
            if !openFailed { SettingsWindowController.shared.beginPermissionRequest() }
        }
    }

    private func calendarTypeLabel(_ type: CalendarKind) -> String {
        switch type {
        case .local:
            return L10n.text("Local")
        case .calDAV:
            return "CalDAV"
        case .exchange:
            return "Exchange"
        case .subscription:
            return L10n.text("Subscription")
        case .birthday:
            return L10n.text("Birthdays")
        case .unknown:
            return L10n.text("Calendar")
        }
    }

    private func calendarEnabledBinding(for calendarID: String) -> Binding<Bool> {
        Binding(
            get: { calendarManager.isCalendarEnabled(calendarID) },
            set: { calendarManager.setCalendar(calendarID, enabled: $0) }
        )
    }
}
