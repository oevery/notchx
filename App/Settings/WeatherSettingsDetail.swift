import CoreLocation
import SwiftUI

struct WeatherSettingsDetail: View {
    @ObservedObject private var manager = WeatherManager.shared
    @ObservedObject var preferences: WeatherPreferences
    @State private var cityQuery = ""
    @State private var choosingCity = false
    var body: some View {
        SettingSectionLabel(title: "Location")
        SettingGroup {
            SettingPickerRow(title: "Location mode", selection: manualLocation) {
                Text("Current location").tag(false)
                Text("Selected city").tag(true)
            }
            if manualLocation.wrappedValue {
                SettingRowDivider()
                SettingContent {
                    if let city = manager.selectedCity { Text(city.label).font(.headline) }
                    SettingSearchField(title: "Search for a city", query: $cityQuery, isSearching: manager.isSearchingCities) {
                        manager.searchCities(cityQuery)
                    }
                    if manager.isSearchingCities { ProgressView().controlSize(.small) }
                    if let error = manager.citySearchError { SettingSupportingText(verbatim: error) }
                    ForEach(manager.cityResults) { city in
                        Button(city.label) { manager.selectCity(city) }.buttonStyle(.borderless)
                    }
                }
            } else {
                SettingNote(manager.locationStatusDescription, localizesText: false)
                if manager.authorizationStatus != .authorizedAlways {
                    SettingActionRow(title: "Location access",
                        buttonTitle: manager.authorizationStatus == .notDetermined ? "Grant Access" : "Open Settings") {
                            SettingsWindowController.shared.beginPermissionRequest()
                            if manager.authorizationStatus == .notDetermined { manager.requestLocationAndFetch() }
                            else { PermissionsManager.shared.openLocationSettings() }
                        }
                }
            }
        }
        .settingsDestination(.weatherLocation)
        .onDisappear { manager.cancelCitySearch() }
        enhancementSettings
        SettingSectionLabel(title: "Units")
        SettingGroup {
            SettingPickerRow(title: "Temperature Unit", selection: $preferences.temperatureUnit, segmented: true) {
                Text("°C").tag(TemperatureUnit.celsius)
                Text("°F").tag(TemperatureUnit.fahrenheit)
            }
            SettingRowDivider()
            SettingPickerRow(title: "Wind speed unit", selection: $preferences.windUnit) {
                ForEach(WeatherWindUnit.allCases) { Text($0.title).tag($0) }
            }
        }
        SettingGroup {
            SettingDisclosureGroup(title: "Weather data sources") {
                SettingContent {
                    Link("Qingchuan", destination: WeatherData.qingchuanURL)
                    SettingSupportingText("Local forecasts, weather warnings and lifestyle indices for supported locations in China.")
                    Link("Open-Meteo", destination: WeatherData.openMeteoURL)
                    SettingSupportingText("Global and fallback forecasts, air quality and UV index.")
                    HStack {
                        Link("CAMS", destination: WeatherData.camsURL)
                        Link("CC BY 4.0", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                    }.font(.caption)
                }
            }
        }
    }

    @ViewBuilder private var enhancementSettings: some View {
        SettingSectionLabel(title: "China weather")
        SettingGroup {
            SettingToggleRow(title: "Qingchuan weather", description: "Uses a personal token and shares city searches and supported locations with Qingchuan.",
                isOn: Binding(get: { manager.enhanced }, set: {
                    manager.configure(enabled: $0, warnings: manager.showWarnings, indices: manager.showIndices)
                }))
            SettingRowDivider()
            SettingContent {
                WeatherTokenControls(manager: manager)
                HStack {
                    Link("Get a token", destination: URL(string: "https://meteo.weishenai.cn/#api-ai")!)
                    if manager.checkingToken { ProgressView().controlSize(.small) }
                    if let status = manager.tokenMessage { SettingSupportingText(verbatim: status) }
                }
                if manager.enhanced {
                    if let issue = manager.serviceIssue { SettingSupportingText(verbatim: issue.message) }
                    if let region = manager.matchedCity {
                        SettingSupportingText(verbatim: L10n.format("Matched district: %@", region.label))
                    }
                }
            }
            if manager.enhanced {
                SettingRowDivider()
                SettingToggleRow(title: "Weather warnings", isOn: Binding(get: { manager.showWarnings }, set: {
                    manager.configure(enabled: true, warnings: $0, indices: manager.showIndices)
                }))
                SettingRowDivider()
                SettingToggleRow(title: "Lifestyle indices", isOn: Binding(get: { manager.showIndices }, set: {
                    manager.configure(enabled: true, warnings: manager.showWarnings, indices: $0)
                }))
            }
        }
    }

    private var manualLocation: Binding<Bool> {
        Binding(get: { manager.selectedCity != nil || choosingCity }, set: { manual in
            choosingCity = manual
            if !manual { manager.cancelCitySearch(); manager.selectCity(nil) }
        })
    }
}

struct WeatherTokenControls: View {
    @ObservedObject var manager: WeatherManager
    @State private var draft = ""
    @State private var replacing = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let preview = manager.savedTokenPreview {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        savedToken(preview)
                        Spacer(minLength: 8)
                        tokenActions
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        savedToken(preview)
                        tokenActions
                    }
                }
            }
            if manager.savedTokenPreview == nil || replacing {
                HStack(spacing: 8) {
                    SecureField("API token", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .focused($editing)
                        .onAppear { editing = replacing }
                        .onSubmit(save)
                    Button("Verify and save", action: save).disabled(emptyDraft)
                    if replacing {
                        Button("Cancel") {
                            manager.tokenMessage = nil
                            reset()
                        }
                    }
                }
            }
        }
        .buttonStyle(.bordered)
        .disabled(manager.checkingToken)
        .task { await manager.loadTokenPreview() }
        .onDisappear(perform: reset)
    }

    private func savedToken(_ preview: String) -> some View {
        HStack {
            Text("API token")
            Text(verbatim: preview).monospaced()
        }
        .fixedSize()
    }

    @ViewBuilder private var tokenActions: some View {
        if !replacing {
            HStack {
                Button("Verify") { Task { await manager.validateToken() } }
                Button("Replace token") {
                    manager.tokenMessage = nil
                    replacing = true
                }
                Button("Delete token", role: .destructive) { Task { await manager.deleteToken() } }
            }
            .fixedSize()
        }
    }

    private var emptyDraft: Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        guard !emptyDraft, !manager.checkingToken else { return }
        let input = draft
        draft = ""
        Task {
            if await manager.validateToken(input) { reset() }
        }
    }

    private func reset() {
        draft = ""
        replacing = false
    }
}
