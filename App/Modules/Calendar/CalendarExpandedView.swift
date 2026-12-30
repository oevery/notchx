import SwiftUI

struct CalendarExpandedView: View {
    @ObservedObject var manager = CalendarManager.shared
    @EnvironmentObject private var appState: AppState
    @Environment(\.islandPresentationState) private var presentationState
    @Environment(\.islandContentActive) private var active
    @State private var bannerHeight: CGFloat = 0
    @State private var expanded: CalendarEventSnapshot.ID?
    @FocusState private var focusedDate: Date?

    private enum AgendaAnchor: Hashable {
        case start
        case day(Date)
        case event(CalendarEventSnapshot.ID)
    }

    private var calendar: Calendar { manager.calendar }

    var body: some View {
        Group {
            if (presentationState ?? appState.currentState) == .fullExpanded {
                GeometryReader { page in
                    let days = gridDays
                    let header = hasBanner ? bannerHeight : 0
                    let ideal = header + 46 + CGFloat(days.count / 7) * 24
                    let combined = page.size.height < header + 46 + FullExpandedLayout.minimumReadingHeight
                    ScrollViewReader { scroll in
                        Group {
                            if combined {
                                StableScrollView(showsIndicators: false) {
                                    pageContent(width: page.size.width, days: days, combined: true)
                                }
                            } else {
                                pageContent(width: page.size.width, days: days, combined: false)
                            }
                        }
                        .islandReadingSize(CGSize(width: page.size.width, height: ideal))
                        .onChange(of: manager.selectionRevision) { _, _ in expanded = nil }
                        .onChange(of: manager.navigationRevision, initial: true) { previous, revision in
                            guard active else { return }
                            if !combined || (previous != revision && manager.targetEvent == nil) {
                                scroll.scrollTo(AgendaAnchor.day(manager.selectedDate))
                            }
                        }
                        // Reloading the catalog can rebuild the agenda while the month stays mounted.
                        .onChange(of: manager.selectionLoaded ? manager.navigationRevision : nil, initial: true) { _, revision in
                            guard revision != nil, active else { return }
                            if combined && manager.targetEvent == nil { return }
                            let target = manager.targetEvent ?? (manager.isTodaySelected ? (manager.currentEvent ?? manager.nextEvent)?.id : nil)
                            if let target, manager.selectedDateEvents.contains(where: { $0.id == target }) {
                                scroll.scrollTo(AgendaAnchor.event(target), anchor: .top)
                            } else if !combined {
                                scroll.scrollTo(AgendaAnchor.start, anchor: .top)
                            }
                        }
                    }
                }
            } else if let reminder = manager.reminderEvent {
                CalendarReminderView(manager: manager, event: reminder, inline: false)
                    .padding(.trailing, appState.pendingIslandEvents.isEmpty ? 0 : Constants.islandControlHeight + 4)
            } else if let issue = manager.issue {
                CalendarAccessView(issue: issue)
            } else if let event = manager.featuredEvent {
                HStack {
                    Text(event.displayTitle).lineLimit(1)
                    Spacer()
                    Text(event.countdown(at: manager.clockNow) ?? L10n.text("All Day"))
                        .font(IslandTypography.secondary)
                    CalendarEventActions(manager: manager, event: event, scope: .today, links: CalendarEventLinks(event))
                }
            } else if let message = manager.todayMessage {
                Text(message).font(IslandTypography.secondary)
            }
        }
        .onChange(of: active, initial: true) { _, visible in
            if visible { manager.refreshVisibleContent() }
        }
    }

    private var hasBanner: Bool { manager.reminderEvent != nil || manager.hiddenCalendar != nil }

    private func pageContent(width: CGFloat, days: [Date?], combined: Bool) -> some View {
        let usable = max(0, width - 42)
        return VStack(alignment: .leading, spacing: 0) {
            if hasBanner {
                VStack(spacing: 4) {
                    if let reminder = manager.reminderEvent {
                        CalendarReminderView(manager: manager, event: reminder, inline: true)
                    }
                    if let hidden = manager.hiddenCalendar {
                        HStack {
                            Text(L10n.format("All events in “%@” are hidden.", hidden.title))
                                .font(IslandTypography.secondary).lineLimit(2)
                            Spacer()
                            Button("Undo") { manager.undoHide() }
                            Button("Manage calendars…") { CalendarAccessView.showSettings(from: appState) }
                        }
                        .buttonStyle(IslandButtonStyle(.secondary))
                    }
                }
                .padding(.bottom, 6)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { bannerHeight = $0 }
            }
            HStack(alignment: .top, spacing: 10) {
                monthPanel(days, combined: combined)
                    .frame(width: usable * 0.31)
                divider
                if let issue = manager.issue {
                    columnScroll(combined) { CalendarAccessView(issue: issue).padding(.vertical, 8) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    agenda(combined: combined).frame(width: usable * 0.41)
                    divider
                    upcoming(combined: combined).frame(width: usable * 0.28)
                }
            }
        }
        .basicControlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var divider: some View {
        Rectangle().fill(IslandPalette.separator).frame(width: 1)
    }

    @ViewBuilder
    private func columnScroll<Rows: View>(_ combined: Bool, @ViewBuilder rows: () -> Rows) -> some View {
        if combined { rows() }
        else {
            StableScrollView(showsIndicators: false) { rows() }
                .islandLocalGestures()
                .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func format(_ date: Date, _ template: String) -> String {
        CalendarPresentation.formatted(date, template: template, timeZone: calendar.timeZone)
    }

    // MARK: - Month

    private var gridDays: [Date?] {
        let start = manager.displayedMonthStart
        let padding = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: start)?.count ?? 0
        var days = [Date?](repeating: nil, count: padding)
        for index in 0..<count {
            days.append(calendar.date(byAdding: .day, value: index, to: start))
        }
        while days.count % 7 != 0 { days.append(nil) }
        return days
    }

    private func monthPanel(_ days: [Date?], combined: Bool) -> some View {
        var localized = calendar
        localized.locale = L10n.locale
        let symbols = localized.veryShortStandaloneWeekdaySymbols
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 2), count: 7)
        return VStack(spacing: 4) {
            HStack(spacing: 2) {
                Button { manager.showPreviousMonth() } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel(Text("Previous month"))
                Text(format(manager.displayedMonthStart, "MMMyyyy"))
                    .font(IslandTypography.heading).lineLimit(1).minimumScaleFactor(0.85)
                Button { manager.showNextMonth() } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel(Text("Next month"))
                Spacer(minLength: 0)
                Button("Today") { manager.selectToday() }
                    .buttonStyle(IslandButtonStyle(.secondary))
                    .fixedSize()
            }
            .buttonStyle(IslandButtonStyle(.icon))
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(0..<7, id: \.self) { offset in
                    Text(symbols[(offset + calendar.firstWeekday - 1) % 7])
                        .font(IslandTypography.metadata)
                        .foregroundStyle(IslandPalette.secondary)
                }
            }
            columnScroll(combined) {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                        if let day { dayCell(day).id(AgendaAnchor.day(day)) }
                        else { Color.clear.frame(height: 22) }
                    }
                }
            }
        }
    }

    private func dayCell(_ day: Date) -> some View {
        let today = calendar.isDate(day, inSameDayAs: manager.clockNow)
        let selected = calendar.isDate(day, inSameDayAs: manager.selectedDate)
        let hasEvents = manager.hasEvents(on: day)
        let state = manager.loaded.contains(.month) ? (hasEvents ? L10n.text("Has events") : L10n.text("No events"))
            : (manager.issue?.message ?? L10n.text("Fetching events…"))
        return Button { manager.selectDate(day) } label: {
            Text(verbatim: String(calendar.component(.day, from: day)))
                .font(.system(size: 11, weight: today || selected ? .semibold : .regular))
                .padding(.bottom, 3)
                .frame(maxWidth: .infinity, minHeight: 22)
                .overlay(alignment: .bottom) {
                    if hasEvents { Circle().frame(width: 3, height: 3).padding(.bottom, 2) }
                }
                .overlay {
                    if today { RoundedRectangle(cornerRadius: 6).strokeBorder(IslandPalette.primary, lineWidth: 1) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle(.quiet, selected: selected))
        .accessibilityLabel(Text(format(day, "yMMMMdEEEE")))
        .accessibilityValue(Text([today ? L10n.text("Today") : nil, state].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .focused($focusedDate, equals: day)
        .onMoveCommand { direction in
            let offset: Int
            switch direction {
            case .left: offset = -1
            case .right: offset = 1
            case .up: offset = -7
            case .down: offset = 7
            @unknown default: return
            }
            if let date = calendar.date(byAdding: .day, value: offset, to: day) {
                manager.selectDate(date)
                focusedDate = date
            }
        }
        .onKeyPress("t") {
            manager.selectToday()
            focusedDate = manager.selectedDate
            return .handled
        }
    }

    // MARK: - Selected date

    private func agenda(combined: Bool) -> some View {
        let events = manager.selectedDateEvents
        let title = manager.isTodaySelected ? L10n.text("Today") + " · " + format(manager.selectedDate, "MMMd")
            : format(manager.selectedDate, "EEEMMMd")
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                IslandSectionHeading(title: Text(title))
                Spacer(minLength: 0)
                if manager.refreshingSelection {
                    ProgressView().controlSize(.mini).accessibilityLabel(Text("Fetching events…"))
                }
                if manager.selectionLoaded && !events.isEmpty {
                    Text(events.count == 1 ? L10n.text("1 event") : L10n.format("%d events", events.count))
                        .font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
                }
            }
            .frame(minHeight: 24)
            columnScroll(combined) {
                VStack(alignment: .leading, spacing: 4) {
                    if !combined { Color.clear.frame(height: 0).id(AgendaAnchor.start) }
                    if !manager.selectionLoaded {
                        status(L10n.text("Fetching events…"))
                    } else if events.isEmpty {
                        status(L10n.text("No events on this day"))
                    } else {
                        ForEach(events.filter(\.isAllDay) + events.filter { !$0.isAllDay }) { event in
                            CalendarAgendaRow(manager: manager, event: event, revision: manager.selectionRevision,
                                              expanded: $expanded)
                                .id(AgendaAnchor.event(event.id))
                        }
                    }
                }
            }
        }
    }

    private func status(_ message: String) -> some View {
        Text(message).font(IslandTypography.secondary)
            .foregroundStyle(IslandPalette.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Upcoming

    private func upcoming(combined: Bool) -> some View {
        let days = manager.lookaheadDays
        return VStack(alignment: .leading, spacing: 6) {
            IslandSectionHeading(title: Text(days == 1 ? L10n.text("Tomorrow") : L10n.format("Next %d days", days)))
                .frame(minHeight: 24)
            columnScroll(combined) {
                VStack(alignment: .leading, spacing: 8) {
                    if !manager.loaded.contains(.upcoming) {
                        status(L10n.text("Fetching events…"))
                    } else if manager.upcomingWeekEvents.isEmpty {
                        status(days == 1 ? L10n.text("No events tomorrow") : L10n.format("No events in the next %d days", days))
                    } else {
                        ForEach(manager.upcomingWeekEvents, id: \.date) { group in
                            upcomingDay(group.date, events: group.events)
                        }
                    }
                }
            }
        }
    }

    private func upcomingTime(_ event: CalendarEventSnapshot, on date: Date) -> String {
        if event.isAllDay { return L10n.text("All Day") }
        if event.startDate < date { return L10n.text("Continues") }
        return format(event.startDate, "jmm")
    }

    private func upcomingDay(_ date: Date, events: [CalendarEventSnapshot]) -> some View {
        let selected = calendar.isDate(date, inSameDayAs: manager.selectedDate)
        let title = calendar.isDateInTomorrow(date) ? L10n.text("Tomorrow") + " · " + format(date, "Md") : format(date, "EEEMMMd")
        return VStack(alignment: .leading, spacing: 3) {
            Button { manager.selectDate(date) } label: {
                HStack {
                    Text(title).font(IslandTypography.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(IslandTypography.metadata)
                }
                .padding(3).contentShape(Rectangle())
            }
            .buttonStyle(IslandButtonStyle(.row, selected: selected))
            .accessibilityLabel(Text(format(date, "yMMMMdEEEE")))
            .accessibilityAddTraits(selected ? .isSelected : [])
            ForEach(events.prefix(3)) { event in
                Button {
                    guard manager.allows(event, in: .upcoming(date)) else { return }
                    manager.selectDate(date, event: event)
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(Color(cgColor: event.calendar.color)).frame(width: 5, height: 5)
                        Text(upcomingTime(event, on: date))
                            .monospacedDigit().foregroundStyle(IslandPalette.secondary).fixedSize()
                        Text(event.displayTitle).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(IslandTypography.metadata)
                    .frame(minHeight: 20).contentShape(Rectangle())
                }
                .buttonStyle(IslandButtonStyle(.row))
                .accessibilityLabel(Text(event.displayTitle + ", " + event.timeLabel(calendar: calendar)))
            }
            if events.count > 3 {
                Button(L10n.format("%d more", events.count - 3)) { manager.selectDate(date) }
                    .accessibilityLabel(Text(L10n.format("%d more events on %@", events.count - 3, format(date, "yMMMMdEEEE"))))
                    .buttonStyle(IslandButtonStyle())
                    .font(IslandTypography.metadata)
            }
        }
    }
}

private struct CalendarAgendaRow: View {
    @ObservedObject var manager: CalendarManager
    let event: CalendarEventSnapshot
    let revision: UUID
    @Binding var expanded: CalendarEventSnapshot.ID?

    var body: some View {
        let links = CalendarEventLinks(event)
        let open = expanded == event.id
        let active = !event.isAllDay && event.startDate <= manager.clockNow && event.endDate > manager.clockNow
        let ended = event.endDate <= manager.clockNow
        let time = event.timeLabel(calendar: manager.calendar)
        let countdown = active || event == manager.nextEvent ? event.countdown(at: manager.clockNow) : nil
        HStack(alignment: .top, spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(Color(cgColor: event.calendar.color)).frame(width: 3)
            Button {
                guard manager.allows(event, in: .selected(revision)) else { return }
                expanded = open ? nil : event.id
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(event.displayTitle)
                        .font(IslandTypography.secondary).fontWeight(.medium)
                        .foregroundStyle(ended ? IslandPalette.secondary : IslandPalette.primary)
                        .lineLimit(open ? nil : 2)
                    Text([time, countdown].compactMap { $0 }.joined(separator: " · "))
                        .font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
                    if open {
                        Text(CalendarPresentation.formatted(event.startDate, template: "yMMMMdEEEE", timeZone: manager.calendar.timeZone))
                        Text([event.calendar.sourceTitle, event.calendar.title].joined(separator: " · "))
                        if let location = event.location, !location.isEmpty { Text(location) }
                        if let url = links.meeting { Text(url.absoluteString) }
                        if let url = links.webpage { Text(url.absoluteString) }
                    }
                }
                .font(IslandTypography.metadata)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(IslandButtonStyle(.row))
            .accessibilityHint(Text(open ? L10n.text("Collapse event") : L10n.text("Show event details")))
            CalendarEventActions(manager: manager, event: event, scope: .selected(revision), links: links)
        }
        .padding(4)
        .fixedSize(horizontal: false, vertical: true)
        .background(active ? IslandPalette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
