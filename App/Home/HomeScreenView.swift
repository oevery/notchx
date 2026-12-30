import SwiftUI

struct HomeColumns {
    static let spacing: CGFloat = 10
    let panels: [HomePanel]
    let availableWidth: CGFloat

    private var usable: CGFloat {
        max(0, availableWidth - CGFloat(max(0, panels.count - 1)) * (2 * Self.spacing + 1))
    }

    private var minimum: CGFloat { panels.reduce(0) { $0 + $1.minimumWidth } }
    var stacked: Bool { panels.count > 1 && usable < minimum }

    func width(for panel: HomePanel) -> CGFloat {
        if panels.count == 2 {
            guard panels.contains(.weather) else {
                let music = stacked ? usable / 2 : max(usable / 2, HomePanel.nowPlaying.minimumWidth)
                return panel == .nowPlaying ? music : usable - music
            }
            let other = minimum - HomePanel.weather.minimumWidth
            let weather = stacked ? usable * 0.4 : min(usable * 0.4, usable - other)
            return panel == .weather ? weather : usable - weather
        }
        return usable * panel.minimumWidth / max(1, minimum)
    }
}

extension HomePanel {
    var minimumWidth: CGFloat {
        switch self {
        case .nowPlaying: 228
        case .calendar: 186
        case .weather: 138
        case .none: 0
        }
    }
}

struct HomeScreenView: View {
    let panels: [HomePanel]
    let weatherPreferences: WeatherPreferences
    let availableWidth: CGFloat
    @EnvironmentObject private var appState: AppState

    var body: some View {
        let columns = HomeColumns(panels: panels, availableWidth: availableWidth)
        let vertical = columns.stacked
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                              : AnyLayout(HStackLayout(alignment: .top, spacing: HomeColumns.spacing))
        Group {
            if panels.isEmpty, let reason = appState.moduleConfiguration.homeLayout.emptyReason {
                emptyState(reason)
            } else {
                layout {
                    ForEach(panels) { panel in
                        if panel != panels.first {
                            if vertical { IslandDivider() }
                            else { Rectangle().fill(IslandPalette.separator).frame(width: 1).padding(.vertical, 4) }
                        }
                        let width = vertical ? availableWidth : columns.width(for: panel)
                        panelView(for: panel, width: width)
                            .frame(width: width, alignment: .topLeading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func emptyState(_ reason: HomeLayout.EmptyReason) -> some View {
        VStack(spacing: 12) {
            IslandEmptyState(icon: "square.grid.2x2", title: Text(reason.title))
            HStack {
                if reason != .disabled {
                    Button("Configure Home") { openSettings(.home) }
                }
                if reason != .unconfigured {
                    Button("Module management") { openSettings(.modules) }
                }
            }
            .buttonStyle(IslandButtonStyle(.secondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openSettings(_ pane: SettingsPane) {
        SettingsNavigation.shared.selectedPane = pane
        AppDelegate.showSettingsWindow(fromIsland: appState)
    }

    @ViewBuilder
    private func panelView(for panel: HomePanel, width: CGFloat) -> some View {
        switch panel {
        case .none: EmptyView()
        case .nowPlaying: HomeNowPlayingPanel(availableWidth: width)
        case .calendar: HomeCalendarPanel(wide: width >= 390)
        case .weather: HomeWeatherPanel(preferences: weatherPreferences, wide: width >= 360)
        }
    }
}

struct HomePanelHeading: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(IslandTypography.heading).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(IslandTypography.metadata)
                    .foregroundStyle(IslandPalette.secondary).accessibilityHidden(true)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle(.row))
    }
}

private struct HomeCalendarPanel: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.islandContentActive) private var active
    @ObservedObject private var manager = CalendarManager.shared
    let wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let today = CalendarPresentation.formatted(manager.clockNow, template: "MMMd")
            HomePanelHeading(title: L10n.text("Today") + " · " + today) {
                manager.selectToday()
                appState.presentFullExpandedModule(.calendar)
            }
            .accessibilityHint(Text("Show today’s events"))
            if let issue = manager.issue {
                CalendarAccessView(issue: issue)
            } else if let message = manager.todayMessage {
                Text(message).font(IslandTypography.secondary).foregroundStyle(IslandPalette.secondary)
                if manager.loaded.contains(.today), let group = manager.upcomingWeekEvents.first,
                   let event = group.events.first {
                    Button {
                        guard manager.allows(event, in: .upcoming(group.date)) else { return }
                        manager.selectDate(group.date, event: event)
                        appState.presentFullExpandedModule(.calendar)
                    } label: {
                        let date = manager.calendar.isDateInTomorrow(group.date) ? L10n.text("Tomorrow")
                            : CalendarPresentation.formatted(group.date, template: "MMMd")
                        Text([date, event.timeLabel(calendar: manager.calendar), event.displayTitle].joined(separator: " · "))
                            .font(IslandTypography.secondary).lineLimit(2)
                    }
                    .buttonStyle(IslandButtonStyle(.row))
                }
            } else {
                ForEach(manager.summaryEvents) { event in
                    eventRow(event, primary: event == manager.featuredEvent)
                }
            }
        }
        .onChange(of: active, initial: true) { _, visible in
            if visible { manager.refreshVisibleContent() }
        }
    }

    private func eventRow(_ event: CalendarEventSnapshot, primary: Bool) -> some View {
        HStack(spacing: 5) {
            Button {
                guard manager.allows(event, in: .today) else { return }
                manager.selectDate(manager.clockNow, event: event)
                appState.presentFullExpandedModule(.calendar)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Circle().fill(Color(cgColor: event.calendar.color)).frame(width: 6, height: 6)
                    let layout = wide ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                                      : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                    layout {
                        Text(event.displayTitle)
                            .font(primary ? IslandTypography.heading : IslandTypography.secondary)
                            .lineLimit(primary ? 2 : 1).help(event.displayTitle)
                        if wide { Spacer(minLength: 0) }
                        let countdown = primary || event == manager.nextEvent ? event.countdown(at: manager.clockNow) : nil
                        Text([event.timeLabel(calendar: manager.calendar), countdown].compactMap { $0 }.joined(separator: " · "))
                            .monospacedDigit().font(IslandTypography.metadata)
                            .foregroundStyle(IslandPalette.secondary).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(IslandButtonStyle(.row))
            CalendarEventActions(manager: manager, event: event, scope: .today, links: CalendarEventLinks(event))
        }
    }
}

private struct HomeWeatherPanel: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var manager = WeatherManager.shared
    @ObservedObject var preferences: WeatherPreferences
    let wide: Bool

    private func temperature(_ celsius: Double) -> String {
        preferences.temperatureUnit.formatted(celsius, showsUnit: false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HomePanelHeading(title: L10n.text("Weather")) {
                appState.presentFullExpandedModule(.weather)
            }
            if manager.hasWeatherData {
                let layout = wide ? AnyLayout(HStackLayout(spacing: 24))
                                  : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                layout {
                    conditions
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            extreme(L10n.text("High"), value: manager.weather.temperatureHigh, symbol: "arrow.up", tint: .orange)
                            extreme(L10n.text("Low"), value: manager.weather.temperatureLow, symbol: "arrow.down", tint: .cyan)
                        }
                        WeatherFreshnessView(manager: manager)
                    }
                }
                if let error = manager.errorMessage {
                    Text(error).font(IslandTypography.metadata).foregroundStyle(.orange)
                }
            } else {
                IslandEmptyState(
                    icon: "cloud.sun",
                    title: manager.isLoading ? Text("Fetching weather") : Text("Weather unavailable"),
                    subtitle: Text(weatherStatus)
                )
            }
        }
    }

    private var weatherStatus: String {
        if let city = manager.selectedCity {
            return [city.label, manager.errorMessage].compactMap { $0 }.joined(separator: " · ")
        }
        if manager.isLoading { return L10n.text("Getting your local conditions.") }
        return manager.errorMessage ?? L10n.text("Allow location access to fetch local weather.")
    }

    private var conditions: some View {
        let weather = manager.weather
        let description = [weather.locationName, weather.condition].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: weather.conditionIcon).font(.system(size: 22)).symbolRenderingMode(.multicolor)
                    .accessibilityHidden(true)
                Text(temperature(weather.temperature)).font(.system(size: 24, weight: .semibold))
            }
            Text(description).font(IslandTypography.secondary).lineLimit(2).help(description)
        }
    }

    private func extreme(_ title: String, value: Double, symbol: String, tint: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(temperature(value))
        }
        .font(IslandTypography.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(temperature(value))
    }
}
