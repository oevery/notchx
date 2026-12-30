import Foundation
import CoreLocation

enum OpenMeteo {
    static func cities(_ query: String, session: URLSession) async throws -> [WeatherCity] {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [URLQueryItem(name: "name", value: query), URLQueryItem(name: "count", value: "8"),
                                 URLQueryItem(name: "language", value: L10n.languageCode == "zh-Hans" ? "zh" : "en")]
        struct Results: Decodable { let results: [WeatherCity]? }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = try await request(components.url!, session: session, timeout: 15)
        return try decoder.decode(Results.self, from: data).results ?? []
    }

    static func forecast(at point: CLLocationCoordinate2D, session: URLSession) async throws -> [String: Any] {
        let url = "https://api.open-meteo.com/v1/forecast?latitude=\(point.latitude)&longitude=\(point.longitude)"
            + "&current=temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code,is_day"
            + "&hourly=\(WeatherData.hourlyFields)&daily=\(WeatherData.dailyFields)"
            + "&wind_speed_unit=mph&timezone=auto&timeformat=unixtime&forecast_days=7"
        return try await json(url, session: session)
    }

    static func environment(at point: CLLocationCoordinate2D, session: URLSession) async throws -> (aqi: Int?, uv: Double?) {
        let url = "https://air-quality-api.open-meteo.com/v1/air-quality?latitude=\(point.latitude)&longitude=\(point.longitude)"
            + "&current=us_aqi&hourly=uv_index&timezone=auto&forecast_days=1"
        let response = try await json(url, session: session)
        let current = response["current"] as? [String: Any]
        let aqi = (current?["us_aqi"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        return (aqi, dailyUV(response, now: Date()))
    }

    private static func request(_ url: URL, session: URLSession, timeout: TimeInterval = 20) async throws -> Data {
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: timeout))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static func json(_ address: String, session: URLSession) async throws -> [String: Any] {
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        let data = try await request(url, session: session)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return json
    }

    private static func dailyUV(_ json: [String: Any], now: Date) -> Double? {
        guard let zone = (json["timezone"] as? String).flatMap(TimeZone.init(identifier:)),
              let hourly = json["hourly"] as? [String: Any], let times = hourly["time"] as? [String],
              let values = hourly["uv_index"] as? [Any] else { return nil }
        let today = WeatherData.parser(zone, day: true).string(from: now) + "T"
        return zip(times, values).compactMap { time, value -> Double? in
            guard time.hasPrefix(today), let uv = value as? Double, (0...100).contains(uv) else { return nil }
            return uv
        }.max()
    }

    static func parseForecast(_ json: [String: Any], now: Date) -> (current: WeatherData?, rows: WeatherData.ForecastRows)? {
        let zone = (json["timezone"] as? String).flatMap(TimeZone.init(identifier:)) ?? .current
        guard let rows = WeatherData.forecastRows(json, in: zone, now: now) else { return nil }
        return (current(json, rows: rows, zone: zone), rows)
    }

    private static func current(_ json: [String: Any], rows: WeatherData.ForecastRows, zone: TimeZone) -> WeatherData? {
        guard let current = json["current"] as? [String: Any],
              let temperature = current["temperature_2m"] as? Double, temperature.isFinite,
              let code = current["weather_code"] as? Int,
              let feelsLike = current["apparent_temperature"] as? Double, feelsLike.isFinite,
              let humidity = current["relative_humidity_2m"] as? Int, (0...100).contains(humidity),
              let wind = current["wind_speed_10m"] as? Double, wind.isFinite,
              let daily = json["daily"] as? [String: Any],
              let high = (daily["temperature_2m_max"] as? [Any])?.first as? Double, high.isFinite,
              let low = (daily["temperature_2m_min"] as? [Any])?.first as? Double, low.isFinite, low <= high else { return nil }
        var result = WeatherData(temperature: temperature, temperatureHigh: high, temperatureLow: low,
            conditionCode: code, conditionIcon: WeatherData.icon(code, daylight: current["is_day"] as? Int != 0),
            hourlyForecast: rows.hours, dailyForecast: rows.days,
            feelsLike: feelsLike, humidity: humidity, windSpeed: wind, timeZone: zone)
        if let seconds = current["time"] as? Double {
            result.observation = Date(timeIntervalSince1970: seconds)
        } else if let time = current["time"] as? String {
            result.observation = WeatherData.parser(zone).date(from: time)
        }
        return result
    }
}
