import EventKit
import SwiftUI

struct CalendarSettingsDetail: View {
    @ObservedObject private var calendarManager = CalendarManager.shared
    var body: some View {
        IslandEventSettings(module: .calendar, reminderLeadTime: $calendarManager.preEventMinutes)
        SettingGroup {
            calendarPermissionRow
            if calendarManager.hasAccess {
                SettingRowDivider()
                calendarLookaheadRow
                SettingRowDivider()
                SettingDisclosureGroup(title: "Calendars and filtering") {
                    SettingToggleRow(title: "Collapse duplicate events", description: "Hide repeated holidays or birthdays with the same title and time.", isOn: $calendarManager.collapseDuplicates)
                    SettingToggleRow(title: "Hide holidays", isOn: $calendarManager.hideHolidays)
                    SettingToggleRow(title: "Hide birthdays", isOn: $calendarManager.hideBirthdays)
                    calendarSourceRows
                }
            }
        }
        .onAppear { calendarManager.refreshAccessStatus() }
    }
    private var calendarPermissionRow: some View {
        SettingPermissionRow(title: "Calendar access", description: calendarPermissionDescription, isGranted: calendarManager.hasAccess) {
            Button(L10n.text(calendarPermissionButtonTitle)) { handleCalendarPermissionAction() }
        }
    }

    private var calendarLookaheadRow: some View {
        SettingNumberRow(title: "Upcoming range", description: "How many days appear in the Upcoming column.",
                         value: calendarLookaheadBinding, step: 1, range: 1...30, unit: "d")
    }

    @ViewBuilder
    private var calendarSourceRows: some View {
        if calendarManager.calendarSourceGroups.isEmpty {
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
        SettingsWindowController.shared.beginPermissionRequest()
        switch calendarManager.authorizationStatus {
        case .notDetermined:
            calendarManager.requestAccess()
        default:
            calendarManager.openCalendarSettings()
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
