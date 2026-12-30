import Foundation
import CoreLocation
import Combine
import MapKit

/// The network boundary stays replaceable without requesting location or contacting MapKit in tests.
protocol WeatherReverseGeocodingRequest: AnyObject {
    func start(completion: @escaping @MainActor (String?) -> Void)
    func cancel()
}

private final class MapKitWeatherReverseGeocodingRequest: WeatherReverseGeocodingRequest {
    private let request: MKReverseGeocodingRequest
    private(set) var region: String?

    init?(_ location: CLLocation) {
        guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
        self.request = request
    }

    func start(completion: @escaping @MainActor (String?) -> Void) {
        request.getMapItems { [weak self] items, _ in
            self?.region = items?.first?.addressRepresentations?.region?.identifier
            completion(items?.first?.addressRepresentations?.cityName)
        }
    }

    func cancel() { request.cancel() }
}

@MainActor
final class WeatherManager: NSObject, ObservableObject {
    static let shared = WeatherManager(session: URLSession(configuration: .ephemeral), scheduler: { .shared })

    enum Section: String {
        case overview = "Overview"
        case week = "7-day forecast"
        case indices = "Lifestyle indices"
    }

    @Published private(set) var section: Section = .overview
    var sections: [Section] {
        var available: [Section] = [.overview]
        if !weather.dailyForecast.isEmpty { available.append(.week) }
        if enhanced && showIndices && !weather.indices.isEmpty { available.append(.indices) }
        return available
    }

    func selectSection(_ target: Section) {
        let selection = sections.contains(target) ? target : .overview
        if section != selection { section = selection }
    }

    @Published var weather = WeatherData() {
        didSet { selectSection(section) }
    }
    @Published private(set) var isLoading = false
    @Published private(set) var hasWeatherData = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var selectedCity: WeatherCity?
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var cityResults: [WeatherCity] = []
    @Published private(set) var isSearchingCities = false
    @Published private(set) var citySearchError: String?
    private let session: URLSession
    private let preferenceStore: UserDefaults
    private let scheduler: @MainActor () -> ModuleRefreshScheduler?
    private var lifecycleGeneration = UUID()
    private var citySearchTask: Task<Void, Never>?
    private var citySearchID = UUID()

    private let locationManager: CLLocationManager
    private let makeReverseGeocodingRequest: (CLLocation) -> WeatherReverseGeocodingRequest?
    private var lastFetchTime: Date?
    private var refreshToken: ModuleRefreshToken?
    private var isEnabled = false
    private var requestGeneration = UUID()
    private var weatherTask: Task<Void, Never>?
    private var airQualityTask: Task<Void, Never>?
    private var geocodingRequest: WeatherReverseGeocodingRequest?

    init(session: URLSession = .shared, preferenceStore: UserDefaults = .standard,
         tokenStore: any WeatherTokenStore = WeatherKeychain.shared,
         scheduler: @escaping @MainActor () -> ModuleRefreshScheduler? = { nil },
         locationManager: CLLocationManager = CLLocationManager(),
         makeReverseGeocodingRequest: @escaping (CLLocation) -> WeatherReverseGeocodingRequest? = { MapKitWeatherReverseGeocodingRequest($0) }) {
        self.session = session
        self.tokenStore = tokenStore
        self.preferenceStore = preferenceStore
        self.scheduler = scheduler
        self.locationManager = locationManager
        self.makeReverseGeocodingRequest = makeReverseGeocodingRequest
        let storedCity = preferenceStore.data(forKey: WeatherCity.defaultsKey).flatMap { try? JSONDecoder().decode(WeatherCity.self, from: $0) }
        _selectedCity = Published(initialValue: storedCity?.isValid == true ? storedCity : nil)
        super.init()
        enhanced = preferenceStore.bool(forKey: "weather.qingchuan.enabled")
        showWarnings = preferenceStore.object(forKey: "weather.qingchuan.warnings") as? Bool ?? true
        showIndices = preferenceStore.object(forKey: "weather.qingchuan.indices") as? Bool ?? true
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
        authorizationStatus = locationManager.authorizationStatus
    }

    // MARK: - Optional Qingchuan service

    @Published private(set) var enhanced = false
    @Published private(set) var showWarnings = true
    @Published private(set) var showIndices = true
    @Published private(set) var checkingToken = false
    @Published private(set) var savedTokenPreview: String?
    @Published var tokenMessage: String?
    @Published private(set) var serviceIssue: Qingchuan.Failure?
    @Published private(set) var matchedCity: WeatherCity?
    @Published private(set) var warnings: [Qingchuan.Warning] = []
    @Published private(set) var warningTime: Date?
    @Published private(set) var warningFailed = false
    private var warningRegistration: ModuleRefreshToken?
    private var warningTask: Task<WeatherCity?, Error>?
    private var lastWarningAttempt: Date?
    private var enhancementTarget: WeatherCity?
    // Keep the last successful fallback across a failed or superseded refresh.
    // Only the current request may contribute supplemental readings.
    private var base: (forecast: WeatherData, updated: Date, generation: UUID)?
    private var currentBase: WeatherData? {
        base?.generation == requestGeneration ? base?.forecast : nil
    }
    private var enhancedForecast: WeatherData?
    private var requestedPoint: CLLocation?
    private let tokenStore: any WeatherTokenStore

    func configure(enabled: Bool, warnings: Bool, indices: Bool) {
        let serviceChanged = enhanced != enabled
        let warningsChanged = showWarnings != warnings
        enhanced = enabled
        showWarnings = warnings
        showIndices = indices
        selectSection(section)
        preferenceStore.set(enabled, forKey: "weather.qingchuan.enabled")
        preferenceStore.set(warnings, forKey: "weather.qingchuan.warnings")
        preferenceStore.set(indices, forKey: "weather.qingchuan.indices")
        if serviceChanged {
            restartService()
        } else if warningsChanged && enhanced {
            resetWarnings()
            updateWarningRegistration()
            if warnings { refreshWarnings() }
        }
    }

    func loadTokenPreview() async {
        guard !checkingToken else { return }
        checkingToken = true
        defer { checkingToken = false }
        tokenMessage = nil
        do {
            savedTokenPreview = try await tokenStore.read().map(Qingchuan.maskedToken)
        } catch {
            savedTokenPreview = nil
            tokenMessage = Qingchuan.Failure.keychain.message
        }
    }

    @discardableResult
    func validateToken(_ input: String? = nil) async -> Bool {
        guard !checkingToken else { return false }
        checkingToken = true
        defer { checkingToken = false }
        tokenMessage = nil
        do {
            let token: String
            if let input {
                token = input.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                guard let saved = try await tokenStore.read() else {
                    savedTokenPreview = nil
                    throw Qingchuan.Failure.credentials
                }
                token = saved
                savedTokenPreview = Qingchuan.maskedToken(token)
            }
            try await Qingchuan.validateToken(token, session: session)
            try Task.checkCancellation()
            if input != nil {
                try await tokenStore.store(token)
                savedTokenPreview = Qingchuan.maskedToken(token)
            }
            tokenMessage = L10n.text("Token verified")
            if enhanced && input != nil { restartService() }
            return true
        } catch {
            tokenMessage = ((error as? Qingchuan.Failure) ?? .unavailable).message
            return false
        }
    }

    func deleteToken() async {
        guard !checkingToken else { return }
        checkingToken = true
        defer { checkingToken = false }
        do {
            try await tokenStore.delete()
            savedTokenPreview = nil
            configure(enabled: false, warnings: showWarnings, indices: showIndices)
            tokenMessage = L10n.text("Token removed")
        } catch {
            tokenMessage = Qingchuan.Failure.keychain.message
        }
    }

    private func restartService() {
        cancelCitySearch()
        cancelFetch()
        resetEnhancement()
        if weather.isEnhanced { restoreBase() }
        lastFetchTime = nil
        updateWarningRegistration()
        refreshIfAuthorized()
    }

    private func restoreBase() {
        weather = base?.forecast ?? WeatherData()
        hasWeatherData = base != nil
        lastUpdated = base?.updated
        lastFetchTime = lastUpdated
    }

    private func resetEnhancement() {
        matchedCity = nil
        enhancementTarget = nil
        resetWarnings()
        serviceIssue = nil
        enhancedForecast = nil
    }

    private func resetWarnings() {
        warningTask?.cancel()
        warningTask = nil
        warnings = []
        warningTime = nil
        warningFailed = false
        lastWarningAttempt = nil
    }

    private func updateWarningRegistration() {
        let old = warningRegistration
        warningRegistration = nil
        let generation = lifecycleGeneration
        let scheduler = scheduler
        Task { @MainActor [weak self] in
            scheduler()?.unregister(old)
            guard let self, self.isEnabled, self.lifecycleGeneration == generation,
                  self.enhanced, self.showWarnings, self.warningRegistration == nil else { return }
            self.warningRegistration = scheduler()?.register(
                id: "weather.warnings", name: "Weather warnings", module: .builtIn(.weather),
                policy: .visibleOnly(600, tolerance: 30)
            ) { [weak self] in
                guard let self, !self.isLoading else { return }
                self.refreshWarnings()
            }
        }
    }

    func warningsCurrent(at now: Date) -> Bool {
        guard enhanced, showWarnings, !warningFailed, let warningTime else { return false }
        return now.timeIntervalSince(warningTime) < 1200 && warningTime.timeIntervalSince(now) < 300
    }

    private func acceptBulletin(_ bulletin: Qingchuan.Bulletin) {
        guard let timestamp = bulletin.timestamp, timestamp.timeIntervalSinceNow < 300,
              timestamp >= (warningTime ?? .distantPast) else {
            warningFailed = true
            return
        }
        warnings = Qingchuan.Warning.ordered(bulletin.warnings)
        warningTime = timestamp
        warningFailed = false
    }

    private func refreshWarnings() {
        guard isEnabled, enhanced, showWarnings, let target = enhancementTarget,
              scheduler()?.isVisible(.builtIn(.weather)) != false else { return }
        if let lastWarningAttempt, Date().timeIntervalSince(lastWarningAttempt) < 300 { return }
        _ = requestWarnings(for: matchedCity ?? target)
    }

    // A foreground refresh can arrive while the warning timer is already fetching this district.
    private func requestWarnings(for city: WeatherCity, token: String? = nil) -> Task<WeatherCity?, Error> {
        if let warningTask { return warningTask }
        lastWarningAttempt = Date()
        let task = Task<WeatherCity?, Error> { @MainActor [weak self, session, tokenStore] in
            defer { if !Task.isCancelled { self?.warningTask = nil } }
            do {
                let credential: String
                if let token { credential = token }
                else if let saved = try await tokenStore.read() { credential = saved }
                else { throw Qingchuan.Failure.credentials }
                try Task.checkCancellation()
                let bulletin = try await Qingchuan.warnings(for: city, session: session, token: credential)
                guard let self, !Task.isCancelled else { return nil }
                let target = bulletin.location.city
                if let previous = self.matchedCity, previous.adcode != target.adcode {
                    self.warningTime = nil
                    self.warnings = []
                }
                self.matchedCity = target
                self.acceptBulletin(bulletin)
                return target
            } catch {
                guard !Task.isCancelled else { return nil }
                self?.warningFailed = true
                let failure = error as? Qingchuan.Failure
                if failure == .credentials || failure == .rateLimit { throw error }
                return nil
            }
        }
        warningTask = task
        return task
    }

    private func loadEnhancement(_ city: WeatherCity) {
        guard scheduler()?.isVisible(.builtIn(.weather)) != false else {
            isLoading = false
            return
        }
        enhancementTarget = city
        let generation = requestGeneration
        let pendingWarnings = warningTask
        weatherTask = Task { @MainActor [weak self, session, tokenStore] in
            do {
                guard let token = try await tokenStore.read() else { throw Qingchuan.Failure.credentials }
                try Task.checkCancellation()
                var target = city
                if self?.showWarnings == true {
                    let lookup = pendingWarnings ?? self?.requestWarnings(for: city, token: token)
                    target = try await lookup?.value ?? city
                    try Task.checkCancellation()
                }
                let report = try await Qingchuan.forecast(for: target, session: session, token: token)
                guard self?.requestGeneration == generation, !Task.isCancelled else { return }
                var snapshot = try report.snapshot(at: Date())
                if report.location.hasDistrict {
                    self?.matchedCity = report.location.city
                } else {
                    self?.matchedCity = nil
                    if let name = self?.baseLocation, !name.isEmpty { snapshot.locationName = name }
                }
                // Show the observation immediately. A failed model request only needs forecast rows.
                self?.enhancedForecast = snapshot
                self?.serviceIssue = nil
                self?.publishForecast(updated: Date())
                let rows = try? await Qingchuan.modelForecast(for: report.location, session: session, token: token)
                guard let self, self.requestGeneration == generation, !Task.isCancelled else { return }
                if let rows, snapshot.supplement(hours: rows.hours, days: rows.days) {
                    self.enhancedForecast = snapshot
                    self.publishForecast()
                }
                if snapshot.needsForecastSupplement {
                    self.fetchBasicForecast()
                } else {
                    self.weatherTask = nil
                    self.isLoading = false
                }
            } catch {
                guard let self, self.requestGeneration == generation, !Task.isCancelled else { return }
                self.serviceIssue = (error as? Qingchuan.Failure) ?? .unavailable
                self.fetchBasicForecast()
            }
        }
    }

    private var fetchedAQI: Int?
    private var fetchedUV: Double?
    private var baseLocation = ""

    private func publishForecast(updated: Date? = nil) {
        guard var next = enhancedForecast ?? currentBase else { return }
        next.aqi = fetchedAQI
        next.uvIndex = fetchedUV
        weather = next
        // Forecast rows can arrive later than the observation they supplement.
        if let updated { lastUpdated = updated }
        lastFetchTime = lastUpdated
        hasWeatherData = true
        errorMessage = nil
    }

    private func cancelFetch() {
        requestGeneration = UUID()
        weatherTask?.cancel()
        airQualityTask?.cancel()
        warningTask?.cancel()
        weatherTask = nil
        airQualityTask = nil
        warningTask = nil
        cancelReverseGeocoding()
        locationManager.stopUpdatingLocation()
        isLoading = false
    }

    // MARK: - Location

    /// Only explicit user actions may request a new permission.
    func requestLocationAndFetch() {
        guard isEnabled else { return }
        lastFetchTime = nil
        if selectedCity != nil { refreshIfAuthorized(); return }
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestAlwaysAuthorization()
        } else if locationManager.authorizationStatus == .denied || locationManager.authorizationStatus == .restricted {
            PermissionsManager.shared.request(.location)
        } else {
            cancelCitySearch()
            refreshIfAuthorized()
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        lifecycleGeneration = UUID()
        updateWarningRegistration()
        if enabled {
            registerRefresh()
            refreshIfAuthorized()
        } else {
            cancelFetch()
            cancelCitySearch()
            section = .overview
            resetWarnings()
            if enhanced { lastFetchTime = nil }
            let token = refreshToken
            refreshToken = nil
            let scheduler = scheduler
            Task { @MainActor in scheduler()?.unregister(token) }
        }
    }

    private func refreshIfAuthorized() {
        guard isEnabled, !isLoading else { return }
        if enhanced && (selectedCity?.countryCode ?? "CN") == "CN" &&
            scheduler()?.isVisible(.builtIn(.weather)) == false { return }
        if let lastFetchTime, Date().timeIntervalSince(lastFetchTime) < 300 { return }
        if let city = selectedCity { fetchWeather(latitude: city.latitude, longitude: city.longitude); return }
        switch locationManager.authorizationStatus {
        case .authorizedAlways:
            isLoading = true
            errorMessage = nil
            locationManager.requestLocation()
        default:
            break
        }
    }

    // MARK: - Fetching

    func fetchWeather(latitude: Double, longitude: Double) {
        guard isEnabled else { return }
        let location = CLLocation(latitude: latitude, longitude: longitude)
        if let previous = requestedPoint, previous.distance(from: location) > 1000 {
            cancelFetch()
            clearForecast()
        }
        guard weatherTask == nil else { return }
        if let lastFetch = lastFetchTime, Date().timeIntervalSince(lastFetch) < 300 {
            isLoading = false
            return
        }

        requestedPoint = location
        isLoading = true
        errorMessage = nil
        requestGeneration = UUID()
        enhancementTarget = nil
        enhancedForecast = nil
        fetchedAQI = nil
        fetchedUV = nil
        baseLocation = selectedCity?.label ?? baseLocation
        airQualityTask?.cancel()
        cancelReverseGeocoding()
        let generation = requestGeneration

        fetchEnvironment(at: location, generation: generation)
        if let city = selectedCity, city.countryCode != nil || city.adcode != nil || !enhanced {
            fetchForecast(for: city)
            return
        }
        // Global weather can load while MapKit resolves the display name. Only the
        // enhanced route needs the region before choosing a weather endpoint.
        if !enhanced { fetchBasicForecast() }
        guard let request = makeReverseGeocodingRequest(location) else {
            if enhanced { fetchBasicForecast() }
            return
        }
        geocodingRequest = request
        request.start { [weak self, weak request] city in
            guard let self, self.requestGeneration == generation, self.isEnabled else { return }
            let region = (request as? MapKitWeatherReverseGeocodingRequest)?.region
            self.geocodingRequest = nil
            if let city, self.selectedCity == nil {
                self.baseLocation = city
                if self.base?.generation == generation { self.base?.forecast.locationName = city }
                if !self.hasWeatherData || (self.currentBase != nil && !self.weather.isEnhanced) {
                    self.weather.locationName = city
                }
            }
            if self.enhanced {
                self.fetchForecast(for: WeatherCity(name: city ?? "", latitude: latitude,
                                                   longitude: longitude, countryCode: region))
            }
        }
    }

    private func fetchForecast(for city: WeatherCity) {
        if enhanced && (city.adcode != nil || city.countryCode == "CN") {
            loadEnhancement(city)
        } else {
            resetEnhancement()
            fetchBasicForecast()
        }
    }

    private func fetchBasicForecast() {
        guard let point = requestedPoint?.coordinate else { return }
        let generation = requestGeneration
        weatherTask = Task { @MainActor [weak self, session] in
            let json = try? await OpenMeteo.forecast(at: point, session: session)
            guard let self, self.requestGeneration == generation, !Task.isCancelled else { return }
            self.isLoading = false
            self.weatherTask = nil
            guard let json, self.parseWeatherResponse(json) else {
                if self.enhancedForecast == nil { self.errorMessage = L10n.text("Weather update failed. Try again.") }
                return
            }
        }
    }

    private func fetchEnvironment(at location: CLLocation, generation: UUID) {
        airQualityTask = Task { @MainActor [weak self, session] in
            guard let readings = try? await OpenMeteo.environment(at: location.coordinate, session: session),
                  let self, self.requestGeneration == generation, !Task.isCancelled else { return }
            self.fetchedAQI = readings.aqi
            self.fetchedUV = readings.uv
            if self.base?.generation == generation {
                self.base?.forecast.aqi = readings.aqi
                self.base?.forecast.uvIndex = readings.uv
            }
            if self.enhancedForecast != nil || self.currentBase != nil {
                self.weather.aqi = readings.aqi
                self.weather.uvIndex = readings.uv
            }
        }
    }

    private func cancelReverseGeocoding() {
        geocodingRequest?.cancel()
        geocodingRequest = nil
    }

    // MARK: - Parsing

    @discardableResult
    func parseWeatherResponse(_ json: [String: Any], now: Date = Date()) -> Bool {
        guard let forecast = OpenMeteo.parseForecast(json, now: now) else { return false }
        if var result = forecast.current {
            result.locationName = baseLocation
            result.aqi = fetchedAQI
            result.uvIndex = fetchedUV
            base = (result, Date(), requestGeneration)
        }
        if var snapshot = enhancedForecast {
            if snapshot.supplement(hours: forecast.rows.hours, days: forecast.rows.days) {
                snapshot.source = .qingchuanWithSupplement
                enhancedForecast = snapshot
            }
        } else if forecast.current == nil {
            return false
        }
        publishForecast(updated: enhancedForecast == nil ? base?.updated : nil)
        return true
    }

    private func clearForecast() {
        weather = WeatherData()
        base = nil
        baseLocation = ""
        fetchedAQI = nil
        fetchedUV = nil
        requestedPoint = nil
        hasWeatherData = false
        lastFetchTime = nil
        lastUpdated = nil
        errorMessage = nil
        resetEnhancement()
    }

    // MARK: - Refresh

    var locationStatusDescription: String {
        if let city = selectedCity { return L10n.format("Manual city: %@", city.label) }
        switch authorizationStatus {
        case .authorizedAlways: return L10n.text("Location access allowed. Using your current location.")
        case .denied, .restricted: return L10n.text("Location access unavailable. Choose a city or open System Settings.")
        default: return L10n.text("Allow location access or choose a city manually.")
        }
    }

    func isStale(at now: Date) -> Bool {
        guard let lastUpdated else { return false }
        return now.timeIntervalSince(min(lastUpdated, weather.observation ?? lastUpdated)) > 3600
    }

    func selectCity(_ city: WeatherCity?) {
        guard city == nil || city?.isValid == true else { return }
        cancelFetch()
        clearForecast()
        cancelCitySearch()
        selectedCity = city
        if let city, let data = try? JSONEncoder().encode(city) { preferenceStore.set(data, forKey: WeatherCity.defaultsKey) }
        else { preferenceStore.removeObject(forKey: WeatherCity.defaultsKey) }
        if isEnabled { requestLocationAndFetch() }
    }

    func cancelCitySearch() {
        citySearchID = UUID()
        citySearchTask?.cancel()
        citySearchTask = nil
        cityResults = []
        citySearchError = nil
        isSearchingCities = false
    }

    func searchCities(_ text: String) {
        cancelCitySearch()
        guard isEnabled else { return }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { citySearchError = L10n.text("Enter at least two characters."); return }
        isSearchingCities = true
        let id = citySearchID
        let includeChina = enhanced
        citySearchTask = Task { @MainActor [weak self, session] in
            async let local: [WeatherCity]? = includeChina ? (try? Qingchuan.cities(query, session: session)) : nil
            let global = try? await OpenMeteo.cities(query, session: session)
            let domestic = await local
            guard let self, self.isEnabled, self.citySearchID == id, !Task.isCancelled else { return }
            var seen = Set<String>()
            self.cityResults = ((domestic ?? []) + (global ?? [])).filter { $0.isValid && seen.insert($0.id).inserted }
            self.isSearchingCities = false
            self.citySearchTask = nil
            if self.cityResults.isEmpty {
                self.citySearchError = global == nil && domestic == nil
                    ? L10n.text("City search failed. Try again.") : L10n.text("No matching cities.")
            }
        }
    }

    private func registerRefresh() {
        let generation = lifecycleGeneration
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled, self.lifecycleGeneration == generation,
                  self.refreshToken == nil, let scheduler = self.scheduler() else { return }
            self.refreshToken = scheduler.register(
                id: "weather.refresh",
                name: "Weather refresh",
                module: .builtIn(.weather),
                policy: .visibleOnly(Constants.weatherRefreshInterval, tolerance: 300),
                enabled: { [weak self] in self?.isEnabled == true }
            ) { [weak self] in
                self?.refreshIfAuthorized()
            }
            if self.enhanced && self.requestedPoint == nil { self.refreshIfAuthorized() }
        }
    }

    deinit {
        warningTask?.cancel()
        let warning = warningRegistration
        weatherTask?.cancel()
        airQualityTask?.cancel()
        citySearchTask?.cancel()
        geocodingRequest?.cancel()
        let token = refreshToken
        let scheduler = scheduler
        Task { @MainActor in
            scheduler()?.unregister(token)
            scheduler()?.unregister(warning)
        }
    }
}

// MARK: - CLLocationManagerDelegate

extension WeatherManager: @preconcurrency CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        guard selectedCity == nil else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways:
            refreshIfAuthorized()
        default:
            cancelFetch()
            clearForecast()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isEnabled, selectedCity == nil, manager.authorizationStatus == .authorizedAlways, let location = locations.last, location.horizontalAccuracy >= 0 else { return }
        manager.stopUpdatingLocation()
        fetchWeather(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard isEnabled, selectedCity == nil, weatherTask == nil else { return }
        isLoading = false
        errorMessage = L10n.text("Location unavailable. Try again.")
    }
}
