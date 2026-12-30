import SwiftUI

struct WeatherTemperatureRange: View {
    let weather: WeatherData
    let unit: TemperatureUnit
    var compact = false

    var body: some View {
        HStack(spacing: 10) {
            reading(weather.temperatureLow, symbol: "arrow.down", tint: .cyan)
            reading(weather.temperatureHigh, symbol: "arrow.up", tint: .orange)
        }
        .font(compact ? IslandTypography.secondary : .system(size: 13, weight: .medium))
        .monospacedDigit().fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(range(precise: false))
        .help(range(precise: true))
    }

    private func reading(_ value: Double, symbol: String, tint: Color) -> some View {
        HStack(spacing: compact ? 2 : 6) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(unit.formatted(value, showsUnit: false))
        }.foregroundStyle(compact ? AnyShapeStyle(IslandPalette.primary) : AnyShapeStyle(tint))
    }

    private func range(precise: Bool) -> String {
        L10n.format("Low %@ · High %@", unit.formatted(weather.temperatureLow, showsUnit: precise, precise: precise),
                    unit.formatted(weather.temperatureHigh, showsUnit: precise, precise: precise))
    }
}

private struct PrecipitationChance: View {
    let probability: Int?
    var hourly = false

    var body: some View {
        if let probability {
            if hourly || probability > 0 {
                HStack(spacing: 2) {
                    if hourly { Image(systemName: "drop.fill").font(.system(size: 8)) }
                    Text(verbatim: "\(probability)%")
                }
                .foregroundStyle(.cyan)
                .opacity(probability == 0 ? 0 : 1)
            }
        } else {
            Text(verbatim: "—").foregroundStyle(IslandPalette.tertiary)
        }
    }
}

struct WeatherHours: View {
    @State private var hasMoreHours = false
    let weather: WeatherData
    let unit: TemperatureUnit
    let now: Date

    var body: some View {
        let hours = weather.hourlyForecast.filter { $0.id.addingTimeInterval(3600) > now }
        let showRain = hours.contains { $0.precipitationProbability != 0 }
        if !hours.isEmpty {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Air temperature")
                    Text("Feels like")
                    if showRain { Text("Precipitation") }
                }
                .foregroundStyle(IslandPalette.secondary).fixedSize()
                .padding(.bottom, 5).accessibilityHidden(true)
                StableScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(hours) { hour in
                            column(hour, showRain: showRain)
                        }
                    }
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.visibleRect.maxX < geometry.contentSize.width - 1
                } action: { _, more in hasMoreHours = more }
                .mask {
                    HStack(spacing: 0) {
                        Rectangle()
                        if hasMoreHours {
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 16)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(IslandTypography.metadata).monospacedDigit()
        }
    }

    private func column(_ hour: HourlyWeather, showRain: Bool) -> some View {
        let time = hour.formattedHour(at: now)
        let temperature = unit.formatted(hour.temperature, showsUnit: false)
        let apparent = hour.feelsLike.map { unit.formatted($0, showsUnit: false) } ?? "—"
        let rain = hour.precipitationProbability.map { L10n.format("Precipitation chance %d%%", $0) }
        let detail = [WeatherData.localTime(hour.id, in: hour.timeZone, template: "MMM d jm"),
                      unit.formatted(hour.temperature, precise: true),
                      L10n.format("Feels like %@", hour.feelsLike.map { unit.formatted($0, precise: true) } ?? "—"),
                      rain ?? L10n.text("Precipitation unavailable")].joined(separator: " · ")
        return VStack(spacing: 5) {
            Text(time).foregroundStyle(IslandPalette.secondary)
            Image(systemName: hour.conditionIcon).font(.system(size: 15))
                .symbolRenderingMode(.multicolor).frame(height: 18)
            Text(temperature).fontWeight(.semibold)
            Text(apparent).foregroundStyle(IslandPalette.secondary)
            if showRain {
                PrecipitationChance(probability: hour.precipitationProbability, hourly: true)
            }
        }
        .frame(minWidth: 52).padding(.vertical, 5)
        .background(hour.isCurrent(at: now) ? IslandPalette.selected : .clear, in: BasicControlSize.small.islandShape)
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(time).accessibilityValue(detail)
    }
}

struct WeatherWeek: View {
    let weather: WeatherData
    let unit: TemperatureUnit
    let now: Date

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = weather.timeZone
        return calendar
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            table(wide: true)
            table(wide: false)
        }.accessibilityIdentifier("weather-week")
    }

    private func table(wide: Bool) -> some View {
        let days = weather.dailyForecast
        let minimum = days.map(\.low).min() ?? 0
        let maximum = days.map(\.high).max() ?? 0
        return Grid(alignment: .leading, horizontalSpacing: wide ? 14 : 6, verticalSpacing: 7) {
            GridRow {
                Text("Date")
                Text("Weather")
                Text("Air temperature")
                if wide {
                    Color.clear.frame(width: 1, height: 1)
                    Color.clear.frame(width: 1, height: 1)
                }
                Text("Feels like")
            }.font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
            ForEach(days) { day in
                let today = calendar.isDate(day.id, inSameDayAs: now)
                let date = WeatherData.localTime(day.id, in: weather.timeZone, template: "Md")
                let condition = WeatherCondition.name(for: day.conditionCode)
                GridRow {
                    HStack(spacing: 6) {
                        Text(dayName(day.id)).fontWeight(today ? .semibold : .regular)
                        if wide { Text(date).font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary) }
                    }
                    HStack(spacing: 5) {
                        Image(systemName: WeatherData.icon(day.conditionCode))
                            .symbolRenderingMode(.multicolor).frame(width: 17).accessibilityHidden(true)
                        if wide { Text(condition) }
                        PrecipitationChance(probability: day.precipitationProbability)
                            .font(IslandTypography.metadata)
                    }
                    .fixedSize()
                    .help(condition)
                    if wide {
                        Text(temp(day.low)).foregroundStyle(.cyan).gridColumnAlignment(.trailing)
                            .help(unit.formatted(day.low, precise: true))
                        rangeBar(day, minimum: minimum, maximum: maximum, today: today)
                        Text(temp(day.high)).foregroundStyle(.orange)
                            .help(unit.formatted(day.high, precise: true))
                    } else {
                        interval(day.low...day.high)
                    }
                    if let range = day.apparentRange {
                        interval(range)
                    } else {
                        Text(verbatim: "—").foregroundStyle(IslandPalette.tertiary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([date, dayName(day.id), condition,
                    day.precipitationProbability.map { L10n.format("Precipitation chance %d%%", $0) } ?? L10n.text("Precipitation unavailable"),
                    L10n.format("Low %@ · High %@", temp(day.low), temp(day.high)),
                    L10n.format("Feels like %@", day.apparentRange.map { rangeText($0) } ?? "—")
                ].joined(separator: " · "))
            }
        }
        .monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dayName(_ date: Date) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return L10n.text("Today") }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) { return L10n.text("Tomorrow") }
        return WeatherData.localTime(date, in: weather.timeZone, template: "EEE")
    }

    private func temp(_ value: Double) -> String { unit.formatted(value, showsUnit: false) }

    private func rangeText(_ range: ClosedRange<Double>) -> String {
        temp(range.lowerBound) + " – " + temp(range.upperBound)
    }

    private func interval(_ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 4) {
            Text(temp(range.lowerBound)).foregroundStyle(.cyan)
            Text(verbatim: "–").foregroundStyle(IslandPalette.tertiary)
            Text(temp(range.upperBound)).foregroundStyle(.orange)
        }
        .help(L10n.format("Low %@ · High %@", unit.formatted(range.lowerBound, precise: true),
                          unit.formatted(range.upperBound, precise: true)))
    }

    private func rangeBar(_ day: DailyWeather, minimum: Double, maximum: Double, today: Bool) -> some View {
        GeometryReader { geometry in
            let span = maximum - minimum
            let width = max(0, geometry.size.width - 6)
            let start = span > 0 ? width * (day.low - minimum) / span : width / 2
            let end = span > 0 ? width * (day.high - minimum) / span : width / 2
            ZStack(alignment: .leading) {
                Capsule().fill(IslandPalette.separator).frame(height: 4)
                Capsule().fill(LinearGradient(colors: [.cyan, .orange], startPoint: .leading, endPoint: .trailing))
                    .frame(width: end - start + 6, height: 5).offset(x: start)
                if today && (day.low...day.high).contains(weather.temperature) {
                    let marker = span > 0 ? width * (weather.temperature - minimum) / span : width / 2
                    Circle().fill(.white).frame(width: 6, height: 6).offset(x: marker)
                }
            }.frame(height: geometry.size.height)
        }
        .frame(minWidth: 70, maxWidth: .infinity, minHeight: 10, maxHeight: 10)
        .accessibilityHidden(true)
    }
}

struct WeatherIndices: View {
    let weather: WeatherData
    let now: Date

    var body: some View {
        let important = priorities
        let indices = weather.indices.sorted {
            (important.firstIndex(of: $0.id) ?? important.count) < (important.firstIndex(of: $1.id) ?? important.count)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 16, alignment: .topLeading)],
                  alignment: .leading, spacing: 14) {
            ForEach(indices) { item in
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: symbol(for: item.id)).frame(width: 16).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.name + " · " + item.level).font(IslandTypography.heading)
                        Text(verbatim: item.advice).foregroundStyle(IslandPalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.name + " · " + item.level)
                .accessibilityValue(item.advice)
                .accessibilityIdentifier("weather-index-" + item.id)
            }
        }.accessibilityIdentifier("weather-indices")
    }

    private var priorities: [String] {
        var ids: [String] = []
        if weather.nextSixHours(at: now).contains(where: \.precipitationLikely) {
            ids.append("umbrella")
        }
        if weather.poorAirQuality { ids.append("sport") }
        if weather.emphasizeApparentTemperature { ids.append("dressing") }
        if weather.highUV { ids.append("uv") }
        return ids
    }

    private func symbol(for id: String) -> String {
        switch id {
        case "dressing": "tshirt"
        case "umbrella": "umbrella"
        case "sport": "figure.run"
        case "car_wash": "car"
        case "uv": "sun.max"
        default: "info.circle"
        }
    }
}
