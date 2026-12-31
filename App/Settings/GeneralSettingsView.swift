import AppKit
import SwiftUI

struct GeneralSettingsView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var launchAtLogin = LaunchAtLoginState.shared
    @State private var screenOptions: [ScreenDetector.ScreenOption] = ScreenDetector.availableScreenOptions()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {

            SettingSectionLabel(title: "Basics")
            SettingGroup {
                SettingRow(title: "Language") {
                    SettingChoiceField {
                        LanguagePicker().pickerStyle(.menu).accessibilityLabel(L10n.text("Language"))
                    }
                }
                SettingRowDivider()
                SettingToggleRow(title: "Launch at login", isOn: Binding(
                    get: { launchAtLogin.isEnabled }, set: { launchAtLogin.setEnabled($0) }))
                if let error = launchAtLogin.statusMessage {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
                SettingRowDivider()
                SettingToggleRow(title: "Show menu bar icon", isOn: $appState.showMenuBarIcon)
                SettingRowDivider()
                SettingToggleRow(
                    title: "Allow Command+Q to quit",
                    description: "Turn this off to prevent accidental quits while interacting with the notch.",
                    isOn: $appState.allowQuitHotkey
                )
            }

            // Display
            SettingSectionLabel(title: "Display")
            SettingGroup {
                SettingPickerRow(title: "Show island on", description: displayDescription,
                                 selection: $appState.displayIdentifier) {
                    if !appState.displayIdentifier.isEmpty, !screenOptions.contains(where: { $0.id == appState.displayIdentifier }) {
                        Text("Saved display (disconnected)").tag(appState.displayIdentifier)
                    }
                    ForEach(screenOptions) { option in
                        Text(option.id.isEmpty || option.id == ScreenDetector.allDisplaysIdentifier
                             ? L10n.text(option.name) : option.name).tag(option.id)
                    }
                }
                SettingRowDivider()
                SettingToggleRow(
                    title: "Show in screenshots and screen recordings",
                    description: "Turn off to exclude the island from supported captures. Some capture apps may ignore this setting.",
                    isOn: $appState.showInScreenRecordings
                )
                SettingRowDivider()
                SettingToggleRow(title: "Show on all Spaces", isOn: $appState.showOnAllSpaces)
                if appState.hasNotchedTarget {
                    SettingRowDivider()
                    SettingToggleRow(title: "Hide side slots", description: "Only affects displays with a notch.", isOn: $appState.hideSideSlots,
                                     identifier: "settings-hide-side-slots")
                }
                SettingRowDivider()
                SettingToggleRow(title: "Hide on fullscreen", isOn: $appState.hideOnFullscreen)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                screenOptions = ScreenDetector.availableScreenOptions()
            }

            SettingSectionLabel(title: "Interaction")
            SettingGroup {
                SettingPickerRow(title: "Idle island content", selection: $appState.presentationPreferences.idleContent) {
                    ForEach(IslandIdleContent.allCases) { item in Text(L10n.text(item.title)).tag(item) }
                }
                SettingNote("Used when no activity is running. A disabled module leaves the island empty.")
                SettingNote("Turning off automatic events keeps the module available in Home and its detail page. Busy activities are not interrupted.")
                SettingRowDivider()
                SettingSliderNumberRow(title: "Expanded collapse delay", description: "How long expanded content stays visible",
                    value: $appState.expandedAutoDismissDelay, range: 0.1...10, commonRange: 0.1...3, unit: "s", identifier: "settings-collapse-delay")
                SettingRowDivider()
                SettingSliderNumberRow(title: "Hover expand delay", description: "How long to hover before opening the island",
                    value: $appState.hoverExpandDelay, range: 0...1.5, commonRange: 0...1, unit: "s", identifier: "settings-hover-delay")
                SettingRowDivider()
                SettingToggleRow(title: "Island surface swipes", isOn: $appState.islandSurfaceSwipeEnabled)
                SettingRowDivider()
                SettingPickerRow(title: "Notch haptic intensity", description: "Feedback strength when entering the notch",
                                 selection: $appState.notchHapticIntensity) {
                    ForEach(NotchHapticIntensity.allCases) { intensity in
                        Text(L10n.text(intensity.title)).tag(intensity.rawValue)
                    }
                }
            }

            // Power
            SettingSectionLabel(title: "Power")
            SettingGroup {
                SettingPickerRow(title: "Power mode", description: appState.energyMode.description, selection: energyModeBinding) {
                    ForEach(EnergyMode.allCases) { mode in
                        Text(L10n.text(mode.title)).tag(mode)
                    }
                }

                SettingRowDivider()
                SettingToggleRow(
                    title: "Low Power suggestions",
                    description: "Offer Low Power mode when the Mac switches to battery or refresh work stays busy.",
                    isOn: lowPowerSuggestionBinding
                )
            }

            // Permissions
            SettingSectionLabel(title: "Permissions")
            SettingGroup {
                if AppCodeSigning.hasUnstableIdentity {
                    SettingContent {
                        SettingSupportingText("This build uses an ad-hoc or unsigned identity. macOS may require permission again after rebuilding. Configure a development signing certificate to keep the app identity stable.")
                    }
                    SettingRowDivider()
                }
                SharedPermissionRow(permission: .accessibility,
                    title: "Accessibility",
                    description: "Gesture detection and system events")
                SettingRowDivider()
                SharedPermissionRow(permission: .calendar,
                    title: "Calendar",
                    description: "Show upcoming events in the island")
                SettingRowDivider()
                SharedPermissionRow(permission: .location,
                    title: "Location",
                    description: "Local weather and Wi-Fi names for Connectivity and automation. You can also choose a city manually.")
                    .settingsDestination(.location)
                SettingRowDivider()
                SharedPermissionRow(permission: .bluetooth,
                    title: "Bluetooth",
                    description: "Connected device notifications and battery levels")
                    .settingsDestination(.bluetooth)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onAppear { launchAtLogin.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }

    private var displayDescription: String {
        let names = NSScreen.screens.filter { screen in
            appState.displayTargets.contains { $0.frame == screen.frame }
        }.map(\.localizedName)
        let current = names.joined(separator: ", ")
        let saved = appState.displayIdentifier
        if !saved.isEmpty && !screenOptions.contains(where: { $0.id == saved }) {
            return current.isEmpty ? L10n.text("Saved display (disconnected)") :
                L10n.format("Saved display disconnected. Temporarily showing on %@.", current)
        }
        return current.isEmpty ? L10n.text("Pick a specific display or let NotchX choose") :
            L10n.format("Currently showing on %@", current)
    }

    private var energyModeBinding: Binding<EnergyMode> {
        Binding(
            get: { appState.energyMode },
            set: { appState.energyMode = $0 }
        )
    }

    private var lowPowerSuggestionBinding: Binding<Bool> {
        Binding(
            get: { !appState.lowPowerSuggestionDoNotAskAgain },
            set: { appState.lowPowerSuggestionDoNotAskAgain = !$0 }
        )
    }
}

struct SharedPermissionRow: View {
    @ObservedObject private var permissions = PermissionState.shared
    let permission: PermissionType
    let title: String
    let description: String

    var body: some View {
        SettingPermissionRow(title: title, description: description,
                             isGranted: permissions.snapshot?.granted.contains(permission) == true) {
            if permissions.requesting.contains(permission) {
                Text("Waiting for confirmation…")
            } else if let snapshot = permissions.snapshot {
                switch snapshot.access[permission] ?? .unknown {
                case .restricted:
                    Text("Access restricted by system policy")
                case .unknown:
                    Button("Check again") { Task { await permissions.refresh() } }
                case .settings:
                    Button("Open System Settings") {
                        SettingsWindowController.shared.beginPermissionRequest()
                        let manager = PermissionsManager.shared
                        switch permission {
                        case .accessibility: manager.openAccessibilitySettings()
                        case .calendar: manager.openCalendarSettings()
                        case .location: manager.openLocationSettings()
                        case .bluetooth: manager.openBluetoothSettings()
                        default: break
                        }
                    }
                case .limited, .ask:
                    if snapshot.access[permission] == .limited {
                        Text("Write-only access")
                    }
                    Button("Grant Access") {
                        SettingsWindowController.shared.beginPermissionRequest()
                        Task { await permissions.request(permission) }
                    }
                }
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(Text("Checking access"))
            }
        }
    }
}
