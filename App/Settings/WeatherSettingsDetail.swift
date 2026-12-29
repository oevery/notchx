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
        .onDisappear { manager.cancelCitySearch() }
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
    }

    private var manualLocation: Binding<Bool> {
        Binding(get: { manager.selectedCity != nil || choosingCity }, set: { manual in
            choosingCity = manual
            if !manual { manager.cancelCitySearch(); manager.selectCity(nil) }
        })
    }
}
