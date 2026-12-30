import SwiftUI

struct CalendarAccessView: View {
    @EnvironmentObject private var appState: AppState
    let issue: CalendarIssue
    var openSystemSettings: () -> Bool = { PermissionsManager.shared.openCalendarSettings() }
    @State private var openFailed = false

    var body: some View {
        VStack(spacing: 8) {
            Text(issue.message).font(IslandTypography.secondary).multilineTextAlignment(.center)
            if let action = issue.action {
                Button(openFailed ? L10n.text("Retry") : action) {
                    if issue == .denied || issue == .writeOnly {
                        openFailed = !appState.performExternalAction(for: .calendar, action: openSystemSettings)
                    } else {
                        Self.showSettings(from: appState, sources: issue == .noSelection || issue == .noCalendars)
                    }
                }
                .buttonStyle(IslandButtonStyle(.secondary))
                .basicControlSize(.small)
            }
            if openFailed {
                Text("Could not open System Settings.").font(IslandTypography.metadata)
                Button("Calendar settings") { Self.showSettings(from: appState, sources: false) }
                    .buttonStyle(IslandButtonStyle())
            }
        }
        .onChange(of: issue) { _, _ in openFailed = false }
        .frame(maxWidth: .infinity)
    }

    static func showSettings(from state: AppState, sources: Bool = true) {
        SettingsNavigation.shared.showCalendar(sources: sources)
        AppDelegate.showSettingsWindow(fromIsland: state)
    }
}

struct CalendarEventActions: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var manager: CalendarManager
    let event: CalendarEventSnapshot
    let scope: CalendarManager.EventScope
    let links: CalendarEventLinks
    @State private var feedback: String?
    @State private var failedURL: URL?

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 4) {
                if let url = links.meeting, event.endDate > manager.clockNow {
                    let prominent = shouldEmphasizeJoin
                    let action = links.platform.map { L10n.format("Join via %@", $0) } ?? L10n.text("Open meeting link")
                    Button {
                        manager.updateClock()
                        guard event.endDate > manager.clockNow else { return }
                        open(url)
                    } label: {
                        if prominent {
                            Text("Join")
                        } else {
                            Image(systemName: "video.fill")
                        }
                    }
                    .buttonStyle(IslandButtonStyle(prominent ? .primary : .icon))
                    .accessibilityLabel(Text(L10n.format("Join %@", event.displayTitle)))
                    .accessibilityHint(Text(action))
                    .help(action)
                }
                if case .selected = scope {
                    IslandMenuButton(label: L10n.format("More actions for %@", event.displayTitle), symbol: "ellipsis",
                                     module: .calendar, items: menuItems)
                        .frame(width: 32, height: 24)
                }
            }
            if let failedURL {
                Button(L10n.text("Failed · Copy link")) { copy(failedURL) }
                    .buttonStyle(IslandButtonStyle())
                    .font(IslandTypography.metadata)
                    .help(L10n.text("Could not open the link. Try again or copy it."))
            } else if let feedback {
                Text(feedback).font(IslandTypography.metadata)
            }
        }
        .fixedSize()
        .basicControlSize(.small)
        .onChange(of: event) { _, _ in
            failedURL = nil
            feedback = nil
        }
        .task(id: feedback) {
            guard feedback != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            feedback = nil
        }
    }

    private var shouldEmphasizeJoin: Bool {
        if case .reminder = scope { return true }
        if case .selected = scope, manager.reminderEvent?.id == event.id { return false }
        return event.startDate.timeIntervalSince(manager.clockNow) <= Double(manager.preEventMinutes * 60)
    }

    private var menuItems: [IslandMenuItem] {
        var items: [IslandMenuItem] = []
        if let url = links.meeting {
            if event.endDate <= manager.clockNow {
                items.append(IslandMenuItem(title: L10n.text("Open meeting link"), symbol: "video") { open(url) })
            }
            items.append(IslandMenuItem(title: L10n.text("Copy meeting link"), symbol: "doc.on.doc") { copy(url) })
        }
        if let url = links.webpage {
            items.append(IslandMenuItem(title: L10n.text("Open link"), symbol: "link") { open(url) })
            items.append(IslandMenuItem(title: L10n.text("Copy link"), symbol: "doc.on.doc") { copy(url) })
        }
        let calendar = event.calendar
        let title = L10n.format("Hide calendar “%@” (%@)", calendar.title, calendar.sourceTitle)
        items.append(IslandMenuItem(title: title, symbol: "eye.slash") {
            guard manager.allows(event, in: scope) else { return }
            manager.hideCalendar(for: event)
        })
        items.append(IslandMenuItem(title: L10n.text("Manage calendars…"), symbol: "gearshape") {
            guard manager.allows(event, in: scope) else { return }
            CalendarAccessView.showSettings(from: appState)
        })
        return items
    }

    private func open(_ url: URL) {
        guard manager.allows(event, in: scope) else { return }
        feedback = nil
        failedURL = appState.openExternalURL(url, for: .calendar) ? nil : url
    }

    private func copy(_ url: URL) {
        guard manager.allows(event, in: scope) else { return }
        NSPasteboard.general.clearContents()
        failedURL = nil
        feedback = NSPasteboard.general.setString(url.absoluteString, forType: .string)
            ? L10n.text("Copied") : L10n.text("Copy failed")
    }
}

struct CalendarReminderView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var manager: CalendarManager
    let event: CalendarEventSnapshot
    let inline: Bool

    var body: some View {
        let links = CalendarEventLinks(event)
        let layout = inline ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 4))
        layout {
            Button {
                guard manager.allows(event, in: .reminder) else { return }
                manager.selectDate(event.startDate, event: event)
                appState.presentFullExpandedModule(.calendar)
            } label: {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(cgColor: event.calendar.color)).frame(width: 3)
                    VStack(alignment: .leading, spacing: 2) {
                        let tomorrow = !manager.calendar.isDate(event.startDate, inSameDayAs: manager.clockNow)
                        Text(tomorrow ? L10n.text("Tomorrow") + " · " + event.displayTitle : event.displayTitle)
                            .font(IslandTypography.heading)
                        if !inline {
                            let location = links.platform ?? event.location
                            Text([event.timeLabel(calendar: manager.calendar), location].compactMap { $0 }.joined(separator: " · "))
                                .font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Text(event.countdown(at: manager.clockNow) ?? L10n.text("now"))
                        .monospacedDigit().font(IslandTypography.secondary).fixedSize()
                }
                .lineLimit(1)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
            }
            .buttonStyle(IslandButtonStyle(.row))
            HStack(spacing: 6) {
                if !inline { Spacer(minLength: 0) }
                Button("Snooze") {
                    if manager.allows(event, in: .reminder) { manager.snoozeReminder() }
                }
                .help(L10n.text("Snooze up to 5 min"))
                Button("Ignore") {
                    if manager.allows(event, in: .reminder) {
                        manager.ignoreReminder()
                        if !inline { appState.dismiss() }
                    }
                }
                .help(L10n.text("Ignore this reminder"))
                CalendarEventActions(manager: manager, event: event, scope: .reminder, links: links)
            }
            .buttonStyle(IslandButtonStyle(.secondary))
        }
        .basicControlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
    }
}
