import SwiftUI

struct CalendarExpandedView: View {
    @ObservedObject private var manager = CalendarManager.shared
    @EnvironmentObject var appState: AppState
    @Environment(\.islandPresentationState) private var presentationState

    private var calendar: Calendar { manager.calendar }
    @State private var reminderHeight = BasicControlSize.small.islandHeight
    private let reminderSpacing: CGFloat = 6

    var body: some View {
        Group {
            if (presentationState ?? appState.currentState) == .fullExpanded {
                GeometryReader { page in
                    let reserved = manager.reminderEvent == nil ? 0 : reminderHeight + reminderSpacing
                    let metrics = calendarGridMetrics(for: page.size.height - reserved)
                    if metrics.scrollsTogether {
                        StableScrollView(showsIndicators: false) { fullExpandedCalendar(metrics) }
                    } else {
                        fullExpandedCalendar(metrics)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: reminderSpacing) {
                    reminderRow
                    mediumExpandedSummary
                }
            }
        }
        .onAppear { manager.updateClock() }
    }

    @ViewBuilder private var reminderRow: some View {
        if let reminder = manager.reminderEvent {
            HStack {
                Text(reminder.title ?? L10n.text("Meeting reminder")).font(IslandTypography.secondary).lineLimit(1)
                Spacer()
                Button(L10n.text("Snooze up to 5 min")) { manager.snoozeReminder() }
                Button(L10n.text("Ignore this reminder")) { manager.ignoreReminder() }
            }
            .buttonStyle(IslandButtonStyle(.secondary))
            .basicControlSize(.small)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { reminderHeight = $0 }
        }
    }

    // MARK: - Medium Expanded (Previous Behavior)

    private var mediumExpandedSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(headerDate)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Text(manager.todayEvents.count == 1 ? L10n.text("1 event") : L10n.format("%d events", manager.todayEvents.count))
                    .font(.system(size: 11))
                    .foregroundStyle(IslandPalette.secondary)
            }

            Group {
                if let event = manager.featuredEvent {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color(cgColor: event.calendar.color))
                            .frame(width: 8, height: 8)

                        Text(event.title ?? "")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Spacer()

                        if let countdown = manager.featuredCountdown {
                            Text(countdown)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(IslandPalette.secondary)
                        }

                        if let url = manager.joinURL(for: event) {
                            Button(action: { appState.openExternalURL(url, for: .calendar) }) {
                                Text("Join")
                                    .font(IslandTypography.metadata)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.blue)
                                    .cornerRadius(4)
                            }
                            .buttonStyle(IslandButtonStyle())
                        }
                    }
                } else {
                    Text("No more events today")
                        .font(.system(size: 12))
                        .foregroundStyle(IslandPalette.secondary)
                }
            }
        }
    }

    // MARK: - Full Expanded (Calendar Grid + Events + Upcoming)

    private func fullExpandedCalendar(_ metrics: CalendarGridMetrics) -> some View {
        VStack(alignment: .leading, spacing: reminderSpacing) {
            reminderRow
            HStack(alignment: .top, spacing: 0) {
                calendarGridPanel(metrics)
                panelDivider
                eventsPanel(scrollsTogether: metrics.scrollsTogether)
                    .padding(.horizontal, 12)
                panelDivider
                upcomingPanel(scrollsTogether: metrics.scrollsTogether)
                    .padding(.leading, 12)
            }
        }
    }

    private var panelDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(width: 1)
            .padding(.vertical, 4)
    }

    // MARK: - Calendar Grid (Left)

    @ViewBuilder
    private func panelRows<Rows: View>(scrollsTogether: Bool, @ViewBuilder rows: () -> Rows) -> some View {
        if scrollsTogether {
            rows()
        } else {
            StableScrollView(showsIndicators: false) { rows() }
                .islandLocalGestures()
                .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func calendarGridPanel(_ metrics: CalendarGridMetrics) -> some View {
        VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
            HStack(spacing: 6) {
                monthButton(icon: "chevron.left") {
                    manager.showPreviousMonth()
                }

                Text(monthTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)

                Spacer(minLength: 4)

                if !isCurrentMonthVisible {
                    Button("Today") {
                        manager.resetDisplayedMonthToCurrent()
                        manager.selectDate(Date())
                    }
                    .buttonStyle(IslandButtonStyle())
                    .font(IslandTypography.metadata)
                    .foregroundStyle(IslandPalette.label)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.1))
                    .clipShape(Capsule())
                }

                monthButton(icon: "chevron.right") {
                    manager.showNextMonth()
                }
            }
            .frame(height: metrics.headerHeight)

            LazyVGrid(columns: dayColumns, spacing: metrics.gridSpacing) {
                ForEach(Array(orderedWeekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(IslandTypography.metadata)
                        .foregroundStyle(IslandPalette.secondary)
                        .frame(maxWidth: .infinity, minHeight: metrics.weekdayHeight)
                }
            }

            panelRows(scrollsTogether: metrics.scrollsTogether) {
                LazyVGrid(columns: dayColumns, spacing: metrics.gridSpacing) {
                    ForEach(Array(gridDays.enumerated()), id: \.offset) { _, day in
                        if let date = day {
                            dayCell(for: date, height: metrics.dayCellHeight)
                        } else {
                            Color.clear
                                .frame(height: metrics.dayCellHeight)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Events Panel (Right)

    private func eventsPanel(scrollsTogether: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                IslandSectionHeading(title: Text(selectedDateTitle))

                Spacer()

                Text(eventCountLabel)
                    .font(IslandTypography.metadata)
                    .foregroundStyle(IslandPalette.tertiary)
            }
            .padding(.bottom, 8)

            if manager.selectedDateEvents.isEmpty {
                Spacer()
                Text("No events")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IslandPalette.tertiary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                panelRows(scrollsTogether: scrollsTogether) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(manager.selectedDateEvents.enumerated()), id: \.offset) { _, event in
                            calendarEventRow(event)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Upcoming Panel (Right)

    private func upcomingPanel(scrollsTogether: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            IslandSectionHeading(title: Text("Upcoming"))
                .padding(.bottom, 8)

            if manager.upcomingWeekEvents.isEmpty {
                Spacer()
                Text("Nothing this week")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IslandPalette.tertiary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                panelRows(scrollsTogether: scrollsTogether) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(manager.upcomingWeekEvents.enumerated()), id: \.offset) { _, group in
                            upcomingDaySection(date: group.date, events: group.events)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func upcomingDaySection(date: Date, events: [CalendarEventSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(upcomingDayLabel(for: date))
                .font(IslandTypography.metadata)
                .foregroundStyle(IslandPalette.secondary)

            ForEach(Array(events.prefix(3).enumerated()), id: \.offset) { _, event in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color(cgColor: event.calendar.color))
                        .frame(width: 2, height: 14)

                    Text(event.title ?? L10n.text("Untitled"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(IslandPalette.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 0)

                    if event.isAllDay {
                        Text("All Day")
                            .font(IslandTypography.metadata)
                            .foregroundStyle(IslandPalette.tertiary)
                    } else {
                        Text(CalendarPresentation.formatted(event.startDate, template: "jmm"))
                            .font(IslandTypography.metadata)
                            .foregroundStyle(IslandPalette.tertiary)
                    }
                }
            }

            if events.count > 3 {
                Text("+\(events.count - 3) more")
                    .font(IslandTypography.metadata)
                    .foregroundStyle(IslandPalette.tertiary)
                    .padding(.leading, 8)
            }
        }
    }

    private func upcomingDayLabel(for date: Date) -> String {
        if calendar.isDateInTomorrow(date) {
            return L10n.text("Tomorrow")
        }
        return Self.upcomingDayFormatter.string(from: date)
    }

    private func calendarEventRow(_ event: CalendarEventSnapshot) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color(cgColor: event.calendar.color))
                .frame(width: 3, height: 28)
                .padding(.top, 4)

            VStack(alignment: .leading, spacing: 2) {
                Text(event.title ?? L10n.text("Untitled"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(IslandPalette.label)
                    .lineLimit(1)

                if event.isAllDay {
                    Text("All Day")
                        .font(IslandTypography.metadata)
                        .foregroundStyle(IslandPalette.tertiary)
                } else {
                    Text(CalendarPresentation.timeRange(start: event.startDate, end: event.endDate))
                        .font(IslandTypography.metadata)
                        .foregroundStyle(IslandPalette.tertiary)
                }

                if let location = event.location, !location.isEmpty {
                    Text(location)
                        .font(IslandTypography.metadata)
                        .foregroundStyle(IslandPalette.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                if let url = manager.joinURL(for: event) {
                    Button { appState.openExternalURL(url, for: .calendar) } label: {
                        eventActionIcon("video.fill")
                    }
                    .buttonStyle(IslandButtonStyle())
                    .help("Open meeting link")

                    Button { copy(url: url) } label: {
                        eventActionIcon("doc.on.doc")
                    }
                    .buttonStyle(IslandButtonStyle())
                    .help("Copy meeting link")
                }

                Button { manager.hideCalendar(for: event) } label: {
                    eventActionIcon("eye.slash")
                }
                .buttonStyle(IslandButtonStyle())
                .help("Hide this calendar")
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(isEventActive(event) ? 0.06 : 0))
        )
    }

    private func isEventActive(_ event: CalendarEventSnapshot) -> Bool {
        let now = Date()
        return !event.isAllDay && event.startDate <= now && event.endDate > now
    }

    private func eventActionIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(IslandTypography.metadata)
            .foregroundStyle(IslandPalette.label)
            .frame(width: 24, height: 24)
            .background(Color.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func copy(url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    // MARK: - Day Cell

    private func dayCell(for date: Date, height: CGFloat) -> some View {
        let dayNumber = calendar.component(.day, from: date)
        let isToday = calendar.isDateInToday(date)
        let isSelected = calendar.isDate(date, inSameDayAs: manager.selectedDate)
        let isInDisplayedMonth = calendar.isDate(date, equalTo: manager.displayedMonthStart, toGranularity: .month)
        let hasEvents = manager.hasEvents(on: date)
        let indicatorSize = height >= 18 ? CGFloat(4) : CGFloat(3)
        let contentSpacing = height >= 18 ? CGFloat(2) : CGFloat(1)

        return Button {
            manager.selectDate(date)
        } label: {
            VStack(spacing: contentSpacing) {
                Text("\(dayNumber)")
                    .font(.system(size: 11, weight: isToday || isSelected ? .semibold : .regular))
                    .foregroundColor(dayForeground(isInDisplayedMonth: isInDisplayedMonth, isToday: isToday, isSelected: isSelected))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Circle()
                    .fill(hasEvents && isInDisplayedMonth ? Color.white.opacity(0.4) : Color.clear)
                    .frame(width: indicatorSize, height: indicatorSize)
            }
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(dayCellBackground(isToday: isToday, isSelected: isSelected))
            )
        }
        .buttonStyle(IslandButtonStyle())
    }

    private func dayForeground(isInDisplayedMonth: Bool, isToday: Bool, isSelected: Bool) -> Color {
        if !isInDisplayedMonth {
            return .white.opacity(0.25)
        }
        if isSelected || isToday {
            return .white
        }
        return .white.opacity(0.9)
    }

    private func dayCellBackground(isToday: Bool, isSelected: Bool) -> Color {
        if isSelected {
            return Color.blue.opacity(0.4)
        }
        if isToday {
            return Color.white.opacity(0.12)
        }
        return .clear
    }

    private func monthButton(icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(IslandTypography.metadata)
                .foregroundStyle(IslandPalette.primary)
                .frame(width: 20, height: 20)
                .background(Color.white.opacity(0.08))
                .clipShape(Circle())
        }
        .buttonStyle(IslandButtonStyle())
    }

    // MARK: - Helpers

    private var selectedDateTitle: String {
        if calendar.isDateInToday(manager.selectedDate) {
            return L10n.text("Today")
        }
        if calendar.isDateInYesterday(manager.selectedDate) {
            return L10n.text("Yesterday")
        }
        if calendar.isDateInTomorrow(manager.selectedDate) {
            return L10n.text("Tomorrow")
        }
        return Self.selectedDateFormatter.string(from: manager.selectedDate)
    }

    private var eventCountLabel: String {
        let count = manager.selectedDateEvents.count
        if count == 0 { return "" }
        return count == 1 ? L10n.text("1 event") : L10n.format("%d events", count)
    }

    private var monthTitle: String {
        Self.monthTitleFormatter.string(from: manager.displayedMonthStart)
    }

    private var isCurrentMonthVisible: Bool {
        calendar.isDate(manager.displayedMonthStart, equalTo: Date(), toGranularity: .month)
    }

    private var orderedWeekdaySymbols: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let firstIndex = max(0, calendar.firstWeekday - 1)
        return Array(symbols[firstIndex...] + symbols[..<firstIndex])
    }

    private var gridDays: [Date?] {
        guard let monthInterval = calendar.dateInterval(of: .month, for: manager.displayedMonthStart),
              let dayCount = calendar.range(of: .day, in: .month, for: monthInterval.start)?.count else {
            return []
        }

        let firstWeekdayOfMonth = calendar.component(.weekday, from: monthInterval.start)
        let leadingPadding = (firstWeekdayOfMonth - calendar.firstWeekday + 7) % 7

        var days: [Date?] = Array(repeating: nil, count: leadingPadding)
        for offset in 0..<dayCount {
            if let date = calendar.date(byAdding: .day, value: offset, to: monthInterval.start) {
                days.append(date)
            }
        }

        while days.count % 7 != 0 {
            days.append(nil)
        }
        return days
    }

    private var dayColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 0), spacing: 3), count: 7)
    }

    private var calendarRowCount: Int {
        max(1, gridDays.count / 7)
    }

    private func calendarGridMetrics(for availableHeight: CGFloat) -> CalendarGridMetrics {
        let headerHeight: CGFloat = 22
        let weekdayHeight: CGFloat = 12
        let sectionSpacing: CGFloat = 5
        let gridSpacing: CGFloat = 3
        let verticalPadding: CGFloat = 2
        let rowCount = CGFloat(calendarRowCount)
        let totalSpacing = (sectionSpacing * 2) + (gridSpacing * max(0, rowCount - 1))
        let usableHeight = max(0, availableHeight - headerHeight - weekdayHeight - totalSpacing - verticalPadding)
        let dayCellHeight = max(14, floor(usableHeight / rowCount))

        return CalendarGridMetrics(
            headerHeight: headerHeight,
            weekdayHeight: weekdayHeight,
            sectionSpacing: sectionSpacing,
            gridSpacing: gridSpacing,
            dayCellHeight: dayCellHeight,
            scrollsTogether: availableHeight < headerHeight + weekdayHeight + 2 * sectionSpacing + FullExpandedLayout.minimumReadingHeight
        )
    }

    private var headerDate: String {
        CalendarPresentation.formatted(Date(), template: "EEEE MMMM d")
    }

    private static var monthTitleFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return formatter
    }

    private static var selectedDateFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.setLocalizedDateFormatFromTemplate("EEE, d MMM")
        return formatter
    }

    private static var upcomingDayFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.setLocalizedDateFormatFromTemplate("EEEE, d MMM")
        return formatter
    }
}

private struct CalendarGridMetrics {
    let headerHeight: CGFloat
    let weekdayHeight: CGFloat
    let sectionSpacing: CGFloat
    let gridSpacing: CGFloat
    let dayCellHeight: CGFloat
    let scrollsTogether: Bool
}
