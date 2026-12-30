import Foundation

struct DailyWeather: Identifiable {
    let id: Date
    let conditionCode: Int
    let low: Double
    let high: Double
    var apparentRange: ClosedRange<Double>?
    var precipitationProbability: Int?
}

struct HourlyWeather: Identifiable {
    let id: Date
    let timeZone: TimeZone
    let temperature: Double
    let conditionIcon: String
    var precipitationProbability: Int?
    var feelsLike: Double?

    var precipitationLikely: Bool { (precipitationProbability ?? 0) >= 50 }

    func isCurrent(at now: Date) -> Bool {
        id <= now && now < id.addingTimeInterval(3600)
    }

    func formattedHour(at now: Date, locale: Locale = L10n.locale) -> String {
        if isCurrent(at: now) { return L10n.text("Now") }
        return WeatherData.localTime(id, in: timeZone, template: "j", locale: locale)
    }
}

struct WeatherData {
    static let openMeteoURL = URL(string: "https://open-meteo.com/")!
    static let camsURL = URL(string: "https://atmosphere.copernicus.eu/")!
    static let qingchuanURL = URL(string: "https://meteo.weishenai.cn/")!
    static let hourlyFields = "temperature_2m,apparent_temperature,weather_code,is_day,precipitation_probability"
    static let dailyFields = "temperature_2m_max,temperature_2m_min,apparent_temperature_min,apparent_temperature_max,precipitation_probability_max,weather_code"

    var temperature: Double = 0
    var temperatureHigh: Double = 0
    var temperatureLow: Double = 0
    var conditionCode = 0
    var condition: String {
        if L10n.languageCode == "zh-Hans", let conditionText { return conditionText }
        return WeatherCondition.name(for: conditionCode)
    }
    var conditionIcon = "sun.max.fill"
    var locationName = ""
    var hourlyForecast: [HourlyWeather] = []
    var dailyForecast: [DailyWeather] = []
    enum Source { case openMeteo, qingchuan, qingchuanWithSupplement }
    var source: Source = .openMeteo
    var isEnhanced: Bool { source != .openMeteo }
    var usesBasicForecast: Bool { source != .qingchuan }
    var feelsLike: Double = 0
    var humidity = 0
    var windSpeed: Double = 0
    var uvIndex: Double?
    var aqi: Int?
    var timeZone = TimeZone.current
    var observation: Date?
    var conditionText: String?
    var windDescription: String?
    var windDegrees: Double?
    var windForce: Int?
    var windSummary: String? {
        guard L10n.languageCode == "en", let windDegrees, (0...360).contains(windDegrees),
              let windForce else { return windDescription }
        let directions = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let direction = directions[Int((windDegrees / 45).rounded()) % directions.count]
        return L10n.format("%@ · Force %d", direction, windForce)
    }
    var indices: [Qingchuan.Index] = []

    static func shortLocation(_ full: String) -> String {
        let parts = full.components(separatedBy: " · ")
        guard parts.count >= 2 else { return full }
        let city = parts[parts.count - 2]
        let district = parts[parts.count - 1]
        let shortCity = city.hasSuffix("市") && city.count > 2 ? String(city.dropLast()) : city
        return shortCity == district ? district : shortCity + " · " + district
    }

    static func localTime(_ date: Date, in zone: TimeZone, template: String, locale: Locale = L10n.locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = zone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    static func parser(_ zone: TimeZone, day: Bool = false) -> DateFormatter {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = zone
        parser.dateFormat = day ? "yyyy-MM-dd" : "yyyy-MM-dd'T'HH:mm"
        return parser
    }

    static func icon(_ code: Int, daylight: Bool = true) -> String {
        switch code {
        case 0: return daylight ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return daylight ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51, 53, 55: return "cloud.drizzle.fill"
        case 61, 63, 65: return "cloud.rain.fill"
        case 56, 57, 66, 67: return "cloud.sleet.fill"
        case 71, 73, 75, 77, 85, 86: return "cloud.snow.fill"
        case 80, 81, 82: return "cloud.heavyrain.fill"
        case 95, 96, 99: return "cloud.bolt.fill"
        default: return "cloud"
        }
    }

    func nextSixHours(at now: Date) -> [HourlyWeather] {
        hourlyForecast.filter { $0.id.addingTimeInterval(3600) > now && $0.id < now.addingTimeInterval(6 * 3600) }
    }

    var emphasizeApparentTemperature: Bool { abs(feelsLike - temperature) >= 3 }
    var poorAirQuality: Bool { (aqi ?? 0) > 100 }
    var highUV: Bool { (uvIndex ?? 0) >= 6 }

    func outlook(at now: Date, unit: TemperatureUnit = .celsius) -> String? {
        let upcoming = nextSixHours(at: now)
        if let first = upcoming.firstIndex(where: \.precipitationLikely) {
            var until = upcoming[first].id
            for hour in upcoming[first...] {
                guard hour.id == until, hour.precipitationLikely else { break }
                until = hour.id.addingTimeInterval(3600)
            }
            let start = Self.localTime(upcoming[first].id, in: timeZone, template: "jm")
            let end = Self.localTime(until, in: timeZone, template: "jm")
            return L10n.format("Precipitation likely %@–%@ · Bring an umbrella", start, end)
        }
        if poorAirQuality, let aqi { return L10n.format("Poor air quality · US AQI %d", aqi) }
        let delta = feelsLike - temperature
        if abs(delta) >= 5 {
            let difference = unit.formattedDifference(delta)
            return delta < 0 ? L10n.format("Feels %@ colder", difference) : L10n.format("Feels %@ warmer", difference)
        }
        if let last = upcoming.last, abs(last.temperature - temperature) >= 5 {
            let hour = Self.localTime(last.id, in: timeZone, template: "jm")
            return last.temperature < temperature ? L10n.format("Much cooler by %@", hour) : L10n.format("Much warmer by %@", hour)
        }
        if highUV, let uvIndex {
            return L10n.format("High UV today · Peak %d", Int(uvIndex))
        }
        if upcoming.count >= 3, upcoming[0].id <= now, upcoming[2].id.timeIntervalSince(upcoming[0].id) == 7200,
           upcoming.prefix(3).allSatisfy({ ($0.precipitationProbability ?? 100) <= 20 }) {
            return L10n.text("Low chance of precipitation over the next few hours")
        }
        return nil
    }

    typealias ForecastRows = (hours: [HourlyWeather], days: [DailyWeather])

    // Both forecast endpoints use parallel arrays. Keep the original indices across nulls.
    static func forecastRows(_ json: [String: Any], in zone: TimeZone, now: Date)
        -> ForecastRows? {
        let hourly = json["hourly"] as? [String: Any] ?? [:]
        let daily = json["daily"] as? [String: Any] ?? [:]
        let parser = parser(zone)
        func date(_ value: Any) -> Date? {
            if let seconds = value as? Double { return Date(timeIntervalSince1970: seconds) }
            return (value as? String).flatMap(parser.date(from:))
        }
        func reading(_ values: [Any], _ index: Int) -> Double? {
            guard values.indices.contains(index), let value = values[index] as? Double, value.isFinite else { return nil }
            return value
        }
        func probability(_ values: [Any], _ index: Int) -> Int? {
            guard values.indices.contains(index), let value = values[index] as? Int, (0...100).contains(value) else { return nil }
            return value
        }
        let times = hourly["time"] as? [Any] ?? []
        let temperatures = hourly["temperature_2m"] as? [Any] ?? []
        let codes = hourly["weather_code"] as? [Any] ?? []
        let days = hourly["is_day"] as? [Int] ?? []
        let rain = hourly["precipitation_probability"] as? [Any] ?? []
        let apparent = hourly["apparent_temperature"] as? [Any] ?? []
        var hours: [HourlyWeather] = []
        let hourCount = min(times.count, temperatures.count, codes.count)
        for i in 0..<hourCount {
            guard let start = date(times[i]), start.addingTimeInterval(3600) > now else { continue }
            if start >= now.addingTimeInterval(24 * 3600) { break }
            guard let temperature = temperatures[i] as? Double, temperature.isFinite, let code = codes[i] as? Int else { continue }
            // Precipitation is reported at the end of the interval.
            let next = i + 1
            let aligned = times.indices.contains(next) && date(times[next]) == start.addingTimeInterval(3600)
            hours.append(HourlyWeather(id: start, timeZone: zone, temperature: temperature,
                conditionIcon: icon(code, daylight: !days.indices.contains(i) || days[i] != 0),
                precipitationProbability: aligned ? probability(rain, next) : nil, feelsLike: reading(apparent, i)))
            if hours.count == 24 { break }
        }
        var forecasts: [DailyWeather] = []
        let highs = daily["temperature_2m_max"] as? [Any] ?? []
        let lows = daily["temperature_2m_min"] as? [Any] ?? []
        let dayParser = Self.parser(zone, day: true)
        let dates = daily["time"] as? [Any] ?? []
        let dayCodes = daily["weather_code"] as? [Any] ?? []
        let apparentLows = daily["apparent_temperature_min"] as? [Any] ?? []
        let apparentHighs = daily["apparent_temperature_max"] as? [Any] ?? []
        let dailyRain = daily["precipitation_probability_max"] as? [Any] ?? []
        for i in 0..<min(7, dates.count, dayCodes.count, highs.count, lows.count) {
            let day = (dates[i] as? String).flatMap(dayParser.date(from:)) ?? date(dates[i])
            guard let day, let code = dayCodes[i] as? Int,
                  let low = reading(lows, i), let high = reading(highs, i), low <= high else { continue }
            var forecast = DailyWeather(id: day, conditionCode: code, low: low, high: high)
            if let min = reading(apparentLows, i), let max = reading(apparentHighs, i), min <= max {
                forecast.apparentRange = min...max
            }
            forecast.precipitationProbability = probability(dailyRain, i)
            forecasts.append(forecast)
        }
        guard hourCount > 0 || !forecasts.isEmpty else { return nil }
        return (hours, forecasts)
    }

    var needsForecastSupplement: Bool {
        hourlyForecast.count < 24 || dailyForecast.count < 7 ||
            hourlyForecast.contains { $0.feelsLike == nil || $0.precipitationProbability == nil } ||
            dailyForecast.contains { $0.apparentRange == nil || $0.precipitationProbability == nil }
    }

    // Fill gaps by timestamp. Each temperature and its apparent value stay together.
    mutating func supplement(hours: [HourlyWeather], days: [DailyWeather]) -> Bool {
        var changed = false
        for hour in hours {
            guard let index = hourlyForecast.firstIndex(where: { $0.id == hour.id }) else {
                if hourlyForecast.count < 24 {
                    hourlyForecast.append(hour)
                    changed = true
                }
                continue
            }
            let previous = hourlyForecast[index]
            if previous.feelsLike == nil, hour.feelsLike != nil {
                hourlyForecast[index] = hour
                hourlyForecast[index].precipitationProbability = previous.precipitationProbability ?? hour.precipitationProbability
                changed = true
            } else if previous.precipitationProbability == nil, let rain = hour.precipitationProbability {
                hourlyForecast[index].precipitationProbability = rain
                changed = true
            }
        }
        hourlyForecast.sort { $0.id < $1.id }
        let sameStart = dailyForecast.isEmpty || dailyForecast.first?.id == days.first?.id
        for day in days {
            guard let index = dailyForecast.firstIndex(where: { $0.id == day.id }) else {
                if sameStart && dailyForecast.count < 7 {
                    dailyForecast.append(day)
                    changed = true
                }
                continue
            }
            let previous = dailyForecast[index]
            if previous.apparentRange == nil, day.apparentRange != nil {
                dailyForecast[index] = day
                dailyForecast[index].precipitationProbability = previous.precipitationProbability ?? day.precipitationProbability
                changed = true
            } else if previous.precipitationProbability == nil, let rain = day.precipitationProbability {
                dailyForecast[index].precipitationProbability = rain
                changed = true
            }
        }
        dailyForecast.sort { $0.id < $1.id }
        return changed
    }
}
