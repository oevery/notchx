import SwiftUI

struct WeatherCompactView: View {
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
                value
            }
        }
    }

    private var icon: some View {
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
