import SwiftUI

struct WeatherFreshnessView: View {
    @ObservedObject var manager: WeatherManager
    var onlyWhenNeeded = false
    @Environment(\.islandContentActive) private var contentActive
    var body: some View {
        if let updated = manager.lastUpdated {
            if contentActive {
                TimelineView(.periodic(from: Date(), by: 60)) { context in label(updated: updated, now: context.date) }
            } else { label(updated: updated, now: Date()) }
        }
    }
    @ViewBuilder private func label(updated: Date, now: Date) -> some View {
        if !onlyWhenNeeded || manager.isStale(at: now) || manager.errorMessage != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { freshness(updated: updated, now: now) }
                VStack(alignment: .leading, spacing: 2) { freshness(updated: updated, now: now) }
            }
            .font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
            .help(observation)
            .accessibilityHint(observation)
        }
    }

    private var observation: String {
        guard let time = manager.weather.observation else { return "" }
        return L10n.format("Conditions at %@", WeatherData.localTime(time, in: manager.weather.timeZone, template: "MMM d jm"))
    }

    private func localCalendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    @ViewBuilder private func freshness(updated: Date, now: Date) -> some View {
        HStack(spacing: 4) {
            Text("Updated")
            let zone = manager.weather.timeZone
            let calendar = localCalendar(in: zone)
            let template = calendar.isDate(updated, inSameDayAs: now) ? "jm" : "MMM d jm"
            Text(WeatherData.localTime(updated, in: zone, template: template))
        }
        if manager.isStale(at: now) { Text("Outdated forecast").foregroundStyle(.orange) }
    }
}
