import Foundation
import Security
import CoreLocation
import LocalAuthentication

protocol WeatherTokenStore: Actor {
    func read() throws -> String?
    func store(_ token: String) throws
    func delete() throws
}

actor WeatherKeychain: WeatherTokenStore {
    static let shared = WeatherKeychain()
    private let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.notchx.weather",
        kSecAttrAccount as String: "qingchuan"
    ]

    func read() throws -> String? {
        var query = item
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { throw Qingchuan.Failure.keychain }
        return token
    }

    func store(_ token: String) throws {
        let value = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging(value) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Qingchuan.Failure.keychain }
    }

    func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Qingchuan.Failure.keychain }
    }
}

enum Qingchuan {
    enum Failure: Error {
        case keychain, credentials, rateLimit, unavailable, region

        var message: String {
            switch self {
            case .keychain: return L10n.text("Could not access the weather token in Keychain.")
            case .credentials: return L10n.text("Check your Qingchuan token.")
            case .rateLimit: return L10n.text("Qingchuan rate limit reached. Try again later.")
            case .region: return L10n.text("No matching Qingchuan district.")
            case .unavailable: return L10n.text("Qingchuan is unavailable.")
            }
        }
    }

    struct District: Decodable {
        let adcode: String?
        let displayName: String
        let latitude: Double
        let longitude: Double
        let timezone: String

        var city: WeatherCity {
            WeatherCity(name: displayName, latitude: latitude, longitude: longitude, countryCode: "CN", adcode: adcode)
        }

        var hasDistrict: Bool {
            guard let adcode else { return false }
            return adcode.count == 6 && adcode.allSatisfy(\.isNumber)
        }

        func matches(_ requested: WeatherCity) -> Bool {
            guard city.isValid else { return false }
            if let code = requested.adcode { return hasDistrict && adcode == code }
            let center = CLLocation(latitude: latitude, longitude: longitude)
            let point = CLLocation(latitude: requested.latitude, longitude: requested.longitude)
            return requested.countryCode == "CN" && center.distance(from: point) <= 50_000
        }
    }

    struct Index: Decodable, Identifiable {
        let id: String
        let name: String
        let level: String
        let advice: String
    }

    struct Warning: Decodable, Identifiable {
        let id: String
        let title: String
        let levelEn: String
        let issuer: String
        let issueTime: String
        let matchScope: String
        let description: String?
        let defenseGuide: String?
        let sourceUrl: String?

        var issued: String {
            guard let date = ISO8601DateFormatter().date(from: issueTime),
                  let zone = TimeZone(identifier: "Asia/Shanghai") else { return issueTime }
            return WeatherData.localTime(date, in: zone, template: "MMM d jm")
        }

        var link: URL? {
            guard let sourceUrl, let url = URL(string: sourceUrl),
                  ["https", "http"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
            return url
        }

        var scope: String {
            switch matchScope {
            case "district": return L10n.text("District")
            case "city": return L10n.text("City")
            case "province": return L10n.text("Province")
            default: return matchScope
            }
        }

        static func ordered(_ entries: [Warning]) -> [Warning] {
            var latest: [String: Warning] = [:]
            for entry in entries {
                if let old = latest[entry.id], old.issueTime > entry.issueTime { continue }
                latest[entry.id] = entry
            }
            let levels = ["red", "orange", "yellow", "blue"]
            let scopes = ["district", "city", "province"]
            return latest.values.sorted {
                let a = levels.firstIndex(of: $0.levelEn) ?? levels.count
                let b = levels.firstIndex(of: $1.levelEn) ?? levels.count
                if a != b { return a < b }
                let lhs = scopes.firstIndex(of: $0.matchScope) ?? scopes.count
                let rhs = scopes.firstIndex(of: $1.matchScope) ?? scopes.count
                if lhs != rhs { return lhs < rhs }
                if $0.issueTime != $1.issueTime { return $0.issueTime > $1.issueTime }
                return $0.id < $1.id
            }
        }
    }

    struct Bulletin: Decodable {
        let location: District
        let warnings: [Warning]
        let updatedAt: String
        let matched: Int?

        var timestamp: Date? {
            let parser = ISO8601DateFormatter()
            if let date = parser.date(from: updatedAt) { return date }
            parser.formatOptions.insert(.withFractionalSeconds)
            return parser.date(from: updatedAt)
        }
    }

    struct Forecast: Decodable {
        struct Hour: Decodable {
            let time: String
            let temp: Double
            let feelsLike: Double?
            let weatherCode: Int
            let isDay: Bool
        }
        struct Current: Decodable {
            let time: String
            let temp: Double
            let feelsLike: Double
            let text: String
            let weatherCode: Int
            let isDay: Bool
            let humidity: Double
            let windSpeed: Double
            let windDir: String
            let windScale: String
            let windDeg: Double?
            let windScaleNum: Int?
        }
        struct Day: Decodable {
            let date: String
            let tempMax: Double
            let tempMin: Double
            let weatherCode: Int
        }
        let location: District
        let now: Current
        let hourly: [Hour]
        let daily: [Day]
        let indices: [Index]?

        func snapshot(at date: Date) throws -> WeatherData {
            guard let zone = TimeZone(identifier: location.timezone), let today = daily.first,
                  (0...100).contains(now.humidity) else { throw Failure.unavailable }
            let parser = WeatherData.parser(zone)
            let dayParser = WeatherData.parser(zone, day: true)
            guard let observation = parser.date(from: now.time),
                  today.date == dayParser.string(from: date),
                  abs(observation.timeIntervalSince(date)) < 7200 else { throw Failure.unavailable }
            var result = WeatherData(temperature: now.temp, temperatureHigh: today.tempMax, temperatureLow: today.tempMin,
                conditionCode: now.weatherCode, conditionIcon: WeatherData.icon(now.weatherCode, daylight: now.isDay),
                locationName: location.displayName, source: .qingchuan, feelsLike: now.feelsLike, humidity: Int(now.humidity.rounded()),
                windSpeed: now.windSpeed * 3.6 / 1.609344, timeZone: zone, observation: observation,
                conditionText: now.text, windDescription: now.windDir + " " + now.windScale,
                windDegrees: now.windDeg, windForce: now.windScaleNum,
                indices: indices ?? [])
            result.hourlyForecast = hourly.prefix(24).compactMap { hour in
                guard let start = parser.date(from: hour.time), start.addingTimeInterval(3600) > date else { return nil }
                return HourlyWeather(id: start, timeZone: zone, temperature: hour.temp,
                    conditionIcon: WeatherData.icon(hour.weatherCode, daylight: hour.isDay), feelsLike: hour.feelsLike)
            }
            result.dailyForecast = daily.prefix(7).compactMap { day in
                guard let id = dayParser.date(from: day.date), day.tempMin <= day.tempMax else { return nil }
                return DailyWeather(id: id, conditionCode: day.weatherCode, low: day.tempMin, high: day.tempMax)
            }
            return result
        }
    }

    static func maskedToken(_ token: String) -> String {
        let prefix = token.hasPrefix("qc_live_") ? "qc_live_" : ""
        let secret = token.dropFirst(prefix.count)
        let mask = String(repeating: "•", count: 12)
        guard secret.count >= 16 else { return mask }
        return prefix + secret.prefix(4) + mask + secret.suffix(4)
    }

    static func validateToken(_ token: String, session: URLSession) async throws {
        let sample = WeatherCity(name: "北京朝阳", latitude: 39.9215, longitude: 116.4864, adcode: "110105")
        _ = try await warnings(for: sample, session: session, token: token)
    }

    static func cities(_ query: String, session: URLSession) async throws -> [WeatherCity] {
        struct Results: Decodable { let cities: [District] }
        let results: Results = try await get("cities", parameters: ["q": query], session: session)
        return results.cities.filter(\.hasDistrict).map(\.city).filter(\.isValid)
    }

    static func forecast(for city: WeatherCity, session: URLSession, token: String) async throws -> Forecast {
        var params = try locationQuery(city)
        params["days"] = "7"
        params["hours"] = "24"
        let result: Forecast = try await get("weather", parameters: params, session: session, token: token)
        guard result.location.matches(city) else { throw Failure.region }
        return result
    }

    static func modelForecast(for location: District, session: URLSession, token: String) async throws
        -> WeatherData.ForecastRows {
        let parameters = [
            "latitude": String(location.latitude), "longitude": String(location.longitude),
            "timezone": location.timezone, "forecast_days": "7",
            "hourly": WeatherData.hourlyFields, "daily": WeatherData.dailyFields
        ]
        let data = try await requestData("forecast", parameters: parameters, session: session, token: token)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let zone = TimeZone(identifier: location.timezone), json["timezone"] as? String == location.timezone,
              let latitude = json["latitude"] as? Double, let longitude = json["longitude"] as? Double,
              CLLocation(latitude: latitude, longitude: longitude).distance(from:
                  CLLocation(latitude: location.latitude, longitude: location.longitude)) <= 50_000,
              let rows = WeatherData.forecastRows(json, in: zone, now: Date()) else { throw Failure.unavailable }
        return rows
    }

    static func warnings(for city: WeatherCity, session: URLSession, token: String) async throws -> Bulletin {
        var params = try locationQuery(city)
        params["include_detail"] = "true"
        let bulletin: Bulletin = try await get("warnings", parameters: params, session: session, token: token)
        guard bulletin.location.hasDistrict, bulletin.location.matches(city) else { throw Failure.region }
        guard (bulletin.matched ?? 0) <= bulletin.warnings.count else {
            throw Failure.unavailable
        }
        return bulletin
    }

    private static func locationQuery(_ city: WeatherCity) throws -> [String: String] {
        if let code = city.adcode { return ["adcode": code] }
        guard city.countryCode == "CN" else { throw Failure.region }
        return ["latitude": String(city.latitude), "longitude": String(city.longitude)]
    }

    private static func get<T: Decodable>(_ path: String, parameters: [String: String],
                                          session: URLSession, token: String? = nil) async throws -> T {
        let data = try await requestData(path, parameters: parameters, session: session, token: token)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    private static func requestData(_ path: String, parameters: [String: String],
                                    session: URLSession, token: String?) async throws -> Data {
        var components = URLComponents(string: "https://meteo.weishenai.cn/api/v1/meteo/" + path)!
        components.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw Failure.unavailable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        if let token {
            guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw Failure.credentials
            }
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 401, 403: throw Failure.credentials
        case 429: throw Failure.rateLimit
        default: throw Failure.unavailable
        }
    }
}
