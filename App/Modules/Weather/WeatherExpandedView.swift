import SwiftUI

struct WeatherExpandedView: View {
    @ObservedObject var manager = WeatherManager.shared
    @ObservedObject var preferences: WeatherPreferences
    @EnvironmentObject private var appState: AppState
    @Environment(\.islandPresentationState) private var presentationState
    @Environment(\.islandContentActive) private var contentActive
    @State private var readingWarnings = false
    @Environment(\.islandMotion) private var motion

    private var weather: WeatherData { manager.weather }
    private var unit: TemperatureUnit { preferences.temperatureUnit }
    private func temp(_ value: Double) -> String { unit.formatted(value, showsUnit: false) }

    var body: some View {
        Group {
            if (presentationState ?? appState.currentState) == .fullExpanded {
                if contentActive {
                    TimelineView(.periodic(from: Date(), by: 60)) { context in page(at: context.date) }
                } else {
                    page(at: Date())
                }
            } else if manager.hasWeatherData {
                conditions
            } else {
                header
            }
        }
        .basicControlSize(.small)
        .font(IslandTypography.secondary)
        .onChange(of: manager.warnings.isEmpty) { _, empty in if empty { readingWarnings = false } }
        .onChange(of: manager.selectedCity) { _, _ in readingWarnings = false }
        .onDisappear {
            if appState.currentState != .fullExpanded || appState.fullExpandedSelectedTab != .module(.builtIn(.weather)) {
                manager.selectSection(.overview)
            }
        }
    }

    private func page(at now: Date) -> some View {
        ScrollViewReader { scroll in
            IslandReadingPage {
                VStack(alignment: .leading, spacing: 8) {
                    header
                    if !readingWarnings {
                        advisory(at: now)
                        if manager.hasWeatherData && manager.sections.count > 1 {
                            IslandSegmentedPicker(title: L10n.text("Weather"), options: manager.sections,
                                                  selection: Binding(get: { manager.section }, set: manager.selectSection)) {
                                L10n.text($0.rawValue)
                            }
                            .accessibilityIdentifier("weather-sections")
                        }
                    }
                }
                .padding(.bottom, 8)
                .islandControlRow(focused: false)
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    if readingWarnings {
                        warningDetails(at: now)
                    } else if manager.hasWeatherData {
                        section(at: now)
                            .animation(motion.content, value: manager.section)
                        IslandDivider()
                        attribution(at: now)
                    }
                }.id("weather-top")
            }
            .onChange(of: manager.section) { _, _ in scroll.scrollTo("weather-top", anchor: .top) }
            .onChange(of: readingWarnings) { _, _ in scroll.scrollTo("weather-top", anchor: .top) }
        }
    }

    private func attribution(at now: Date) -> some View {
        let local = weather.isEnhanced || manager.warningTime != nil
        let environment = weather.aqi != nil || weather.uvIndex != nil
        let global = environment || weather.usesBasicForecast
        return HStack(spacing: 4) {
            if local {
                sourceLink(L10n.text("Qingchuan"), url: WeatherData.qingchuanURL)
            }
            if local && global { Text(verbatim: "·") }
            if environment {
                sourceLink("CAMS", url: WeatherData.camsURL)
                Text(verbatim: "/")
            }
            if global {
                sourceLink("Open-Meteo", url: WeatherData.openMeteoURL)
            }
            Spacer(minLength: 0)
            if manager.warnings.isEmpty && manager.warningsCurrent(at: now), let time = manager.warningTime {
                let status = warningUpdate(time)
                Text("No active warnings")
                    .help(status).accessibilityValue(status)
            }
        }
        .font(IslandTypography.metadata)
        .foregroundStyle(IslandPalette.secondary)
    }

    private func sourceLink(_ title: String, url: URL) -> some View {
        Button { appState.openExternalURL(url, for: .weather) } label: {
            Text(verbatim: title).font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
                .padding(.horizontal, 2).frame(minHeight: 20)
        }
        .buttonStyle(IslandButtonStyle(.row))
        .accessibilityAddTraits(.isLink)
        .hoverPointer().help(url.absoluteString)
    }

    @ViewBuilder private func section(at now: Date) -> some View {
        switch manager.section {
        case .overview:
            VStack(alignment: .leading, spacing: 10) {
                WeatherHours(weather: weather, unit: unit, now: now)
                IslandDivider()
                metrics
            }
        case .week:
            WeatherWeek(weather: weather, unit: unit, now: now)
        case .indices:
            WeatherIndices(weather: weather, now: now)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if readingWarnings {
                    Button { readingWarnings = false } label: { Label("Weather", systemImage: "chevron.left") }
                        .buttonStyle(IslandButtonStyle(.secondary))
                }
                let name = weather.locationName.isEmpty
                    ? (manager.matchedCity?.label ?? manager.selectedCity?.label ?? L10n.text("Current location"))
                    : weather.locationName
                Button {
                    SettingsNavigation.shared.selectedPane = .module(.weather)
                    AppDelegate.showSettingsWindow(fromIsland: appState)
                } label: {
                    Label(WeatherData.shortLocation(name), systemImage: manager.selectedCity == nil ? "location.fill" : "mappin")
                        .font(IslandTypography.heading).lineLimit(1)
                        .padding(.horizontal, 6).frame(minHeight: 24)
                }
                .buttonStyle(IslandButtonStyle(.row))
                .accessibilityLabel(name).accessibilityHint(Text("Weather settings"))
                .help(name).hoverPointer()
                Spacer(minLength: 0)
                WeatherFreshnessView(manager: manager)
                if manager.isLoading {
                    ProgressView().controlSize(.small).frame(width: 24, height: 24)
                } else {
                    Button { manager.requestLocationAndFetch() } label: {
                        if !needsLocation && !needsRetry {
                            Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .semibold))
                        } else {
                            Text(refreshTitle).padding(.horizontal, 5)
                        }
                    }
                    .buttonStyle(IslandButtonStyle(.icon))
                    .accessibilityIdentifier("weather-refresh")
                    .accessibilityLabel(refreshTitle).help(refreshTitle)
                }
            }
            if !readingWarnings {
                if manager.hasWeatherData {
                    conditions
                } else if manager.isLoading {
                    Text("Fetching weather")
                } else if manager.errorMessage == nil {
                    Text(manager.locationStatusDescription)
                }
                if let error = manager.errorMessage {
                    IslandStatusLabel(title: Text(verbatim: error), icon: "exclamationmark.triangle", needsAttention: true)
                }
            }
            if let issue = manager.serviceIssue {
                let fallback = manager.hasWeatherData && !weather.isEnhanced
                Text(verbatim: fallback ? issue.message + " " + L10n.text("Using basic weather") : issue.message)
                    .font(IslandTypography.metadata).foregroundStyle(.orange)
            }
        }
    }

    private var needsLocation: Bool {
        manager.selectedCity == nil && manager.authorizationStatus != .authorizedAlways
    }

    private var needsRetry: Bool {
        manager.errorMessage != nil || manager.warningFailed || manager.serviceIssue != nil
    }

    private var refreshTitle: String {
        if needsLocation {
            return manager.authorizationStatus == .notDetermined ? L10n.text("Grant Access") : L10n.text("Open Settings")
        }
        return needsRetry ? L10n.text("Retry") : L10n.text("Refresh")
    }

    private var conditions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                readings
                Spacer(minLength: 0)
                sky
                WeatherTemperatureRange(weather: weather, unit: unit)
            }
            VStack(alignment: .leading, spacing: 6) {
                readings
                HStack {
                    sky
                    Spacer()
                    WeatherTemperatureRange(weather: weather, unit: unit)
                }
            }
        }
    }

    private var readings: some View {
        HStack(spacing: 14) {
            Image(systemName: weather.conditionIcon).font(.system(size: 32))
                .symbolRenderingMode(.multicolor).accessibilityHidden(true)
            reading("Air temperature", value: weather.temperature, size: 30, emphasized: true)
            reading("Feels like", value: weather.feelsLike, size: 25, emphasized: weather.emphasizeApparentTemperature)
        }.fixedSize()
    }

    private func reading(_ label: String, value: Double, size: CGFloat, emphasized: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(L10n.text(label)).font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
            Text(temp(value)).font(.system(size: size, weight: emphasized ? .semibold : .medium, design: .rounded))
                .foregroundStyle(emphasized ? IslandPalette.primary : IslandPalette.label)
        }
        .help(unit.formatted(value, precise: true))
        .accessibilityElement(children: .combine)
    }

    private var sky: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(weather.condition).font(IslandTypography.heading)
            if let wind = weather.windSummary {
                Text(verbatim: wind).font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
            }
        }
    }

    @ViewBuilder private func advisory(at now: Date) -> some View {
        if !manager.warnings.isEmpty {
            IslandDisclosureButton(action: { readingWarnings = true }) {
                HStack {
                    WeatherAlertSummary(manager: manager, now: now)
                    Spacer()
                    if let first = manager.warnings.first, manager.warningsCurrent(at: now) {
                        Text(verbatim: first.scope + " · " + first.issued)
                            .font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
                    }
                }
            }
        } else if manager.warningFailed || (manager.warningTime != nil && !manager.warningsCurrent(at: now)) {
            warningStatus(at: now)
        } else if manager.hasWeatherData && !manager.isStale(at: now), let hint = weather.outlook(at: now, unit: unit) {
            Label(hint, systemImage: "clock").foregroundStyle(IslandPalette.secondary)
        }
    }

    private var metrics: some View {
        let column = GridItem(.flexible(minimum: 116), spacing: 8, alignment: .leading)
        return ViewThatFits(in: .horizontal) {
            metricGrid(columns: Array(repeating: column, count: 4))
            metricGrid(columns: [column, column])
        }
    }

    private typealias Metric = (text: String, tint: Color?)

    private func metricGrid(columns: [GridItem]) -> some View {
        let aqi = airQuality
        let uv = ultraviolet
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            metric("aqi.medium", "US AQI", aqi.text, tint: aqi.tint)
            metric("humidity.fill", "Humidity", "\(weather.humidity)%")
            metric("wind", "Wind", preferences.windUnit.formatted(milesPerHour: weather.windSpeed))
            metric("sun.max.fill", "Today's max UV", uv.text, tint: uv.tint)
        }
    }

    private var airQuality: Metric {
        guard let value = weather.aqi else { return ("—", nil) }
        let level: (String, Color?) = switch value {
        case 301...: ("Hazardous", .pink)
        case 201...: ("Very Poor", .purple.mix(with: .white, by: 0.5))
        case 151...: ("Unhealthy", .red.mix(with: .white, by: 0.35))
        case 101...: ("Unhealthy*", .orange)
        case 51...: ("Moderate", .yellow)
        default: ("Good", nil)
        }
        return ("\(value) \(L10n.text(level.0))", level.1)
    }

    private var ultraviolet: Metric {
        guard let value = weather.uvIndex else { return ("—", nil) }
        let level: (String, Color?) = switch value {
        case 11...: ("Extreme", .purple.mix(with: .white, by: 0.5))
        case 8...: ("Very High", .red.mix(with: .white, by: 0.35))
        case 6...: ("High", .orange)
        case 3...: ("Mod", .yellow)
        default: ("Low", nil)
        }
        return ("\(Int(value)) \(L10n.text(level.0))", level.1)
    }

    private func metric(_ icon: String, _ title: String, _ value: String, tint: Color? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(IslandPalette.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text(title)).font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
                Text(value).fontWeight(.medium).foregroundStyle(tint ?? .primary)
            }
        }.accessibilityElement(children: .combine)
    }

    private func warningUpdate(_ time: Date) -> String {
        let zone = TimeZone(identifier: "Asia/Shanghai") ?? weather.timeZone
        return L10n.format("Warnings updated %@", WeatherData.localTime(time, in: zone, template: "MMM d jm"))
    }

    @ViewBuilder private func warningStatus(at now: Date) -> some View {
        if manager.enhanced && manager.showWarnings && (manager.warningTime != nil || manager.warningFailed) {
            HStack {
                if !manager.warningsCurrent(at: now) {
                    Text("Warnings unverified").foregroundStyle(.orange)
                } else if manager.warnings.isEmpty {
                    Text("No active warnings")
                } else {
                    Text("Weather warnings")
                }
                if let time = manager.warningTime {
                    Text(warningUpdate(time))
                }
            }.font(IslandTypography.metadata)
        }
    }

    private func warningDetails(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            warningStatus(at: now)
            ForEach(manager.warnings) { entry in
                IslandDivider()
                Label(entry.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(entry.tint)
                Text(verbatim: [entry.scope, entry.issuer, entry.issued].joined(separator: " · "))
                    .foregroundStyle(IslandPalette.secondary)
                if let body = entry.description { Text(verbatim: body) }
                if let guide = entry.defenseGuide, !guide.isEmpty {
                    Text("Safety guidance").fontWeight(.semibold)
                    Text(verbatim: guide)
                }
                if let url = entry.link {
                    Button("View original") { appState.openExternalURL(url, for: .weather) }
                        .buttonStyle(IslandButtonStyle(.secondary))
                }
            }
        }
    }

}

extension Qingchuan.Warning {
    var tint: Color {
        switch levelEn {
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        default: return .cyan
        }
    }
}

struct WeatherAlertSummary: View {
    @ObservedObject var manager: WeatherManager
    let now: Date

    var body: some View {
        if let first = manager.warnings.first {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                if manager.warningsCurrent(at: now) {
                    Text(verbatim: first.title).lineLimit(2)
                    if manager.warnings.count > 1 { Text(verbatim: "+\(manager.warnings.count - 1)") }
                } else {
                    Text("Warnings unverified")
                }
            }
            .foregroundStyle(manager.warningsCurrent(at: now) ? first.tint : .orange)
            .font(IslandTypography.secondary)
            .accessibilityElement(children: .combine)
        }
    }
}
