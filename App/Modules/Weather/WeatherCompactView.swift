import SwiftUI

struct WeatherCompactView: View {
    @Environment(\.islandContentActive) private var contentActive
    @ObservedObject private var manager = WeatherManager.shared
    @ObservedObject var preferences: WeatherPreferences

    var layout: IslandLayout? = nil

    var body: some View {
        if let layout {
            CompactSideSlots(centerGapWidth: layout.compactMinimalCenterGapWidth,
                sideWidth: layout.compactSideSlotWidth, leading: AnyView(icon),
                trailing: AnyView(value.lineLimit(1).minimumScaleFactor(0.8)))
        } else {
            HStack(spacing: 6) {
                icon
                ViewThatFits(in: .horizontal) {
                    if manager.hasWeatherData {
                        HStack(spacing: 5) {
                            value
                            let apparent = preferences.temperatureUnit.formatted(manager.weather.feelsLike, showsUnit: false)
                            Text(L10n.format("Feels like %@", apparent))
                                .font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
                        }.fixedSize()
                    }
                    value
                }
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if contentActive, let warning = manager.warnings.first {
            TimelineView(.periodic(from: Date(), by: 60)) { context in
                if manager.warningsCurrent(at: context.date) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12)).foregroundStyle(warning.tint)
                        .accessibilityLabel(Text(verbatim: warning.title))
                } else { conditionIcon }
            }
        } else { conditionIcon }
    }

    private var conditionIcon: some View {
        Image(systemName: manager.hasWeatherData ? manager.weather.conditionIcon : "cloud")
            .font(.system(size: 12))
            .foregroundColor(.white)
    }

    private var value: some View {
        Text(manager.hasWeatherData ? preferences.temperatureUnit.formatted(manager.weather.temperature) : "—")
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.white)
    }

}
