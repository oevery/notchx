import SwiftUI

/// Compiled-in modules share AppState's persisted enablement switches.
extension ModuleType {
    @MainActor
    func enabledBinding(in appState: AppState) -> Binding<Bool> {
        Binding(
            get: { appState.isModuleEnabled(self) },
            set: { appState.setModuleEnabled(self, enabled: $0) }
        )
    }
}

struct ModuleSettingsView: View {
    @ObservedObject var appState: AppState
    let showDetails: (ModuleType) -> Void

    var body: some View {
        ModuleSettingsContent(appState: appState, showDetails: showDetails)
            .id(ObjectIdentifier(appState))
    }
}

/// The transaction and its undo history belong to one AppState instance.
private struct ModuleSettingsContent: View {
    @ObservedObject var appState: AppState
    @StateObject private var restoreSession: SettingsRestoreSession
    let showDetails: (ModuleType) -> Void

    init(appState: AppState, showDetails: @escaping (ModuleType) -> Void) {
        self.appState = appState
        self.showDetails = showDetails
        _restoreSession = StateObject(wrappedValue: SettingsRestoreSession(appState: appState))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingSupportingText("Turn each module on or off independently. Choose Details to configure it.")
            SettingSupportingText("Drag to reorder modules. Earlier modules appear first in navigation and take priority when several activities are running.")
            SettingGroup {
                ModuleManagementList(appState: appState, showDetails: showDetails)
            }
            SettingGroup {
                SettingRestoreRow(description: SettingsRestoreScope.moduleOrder.description, buttonTitle: "Restore Default Order",
                    undo: restoreSession.canUndo(.moduleOrder) ? { restoreSession.undo(.moduleOrder) } : nil) {
                        restoreSession.restoreGroup(.moduleOrder)
                    }
                    .padding(.leading, 36) // Align restore copy with module titles, past the handles.
            }
        }
        .onChange(of: appState.orderedModules) { _, _ in
            restoreSession.discardUndoIfChanged(.moduleOrder)
        }
        .environmentObject(appState)
    }
}

struct ModuleDetailSettingsView: View {
    @ObservedObject var appState: AppState
    let module: ModuleType

    init(module: ModuleType, appState: AppState) {
        self.appState = appState
        self.module = module
    }

    var body: some View {
        ModuleDetailSettingsContent(module: module, appState: appState)
            .id(module)
            .id(ObjectIdentifier(appState))
    }
}

/// Replacing the owner or module also discards any pending confirmation.
private struct ModuleDetailSettingsContent: View {
    @ObservedObject var appState: AppState
    let module: ModuleType
    @StateObject private var restoreSession: SettingsRestoreSession

    init(module: ModuleType, appState: AppState) {
        self.appState = appState
        self.module = module
        _restoreSession = StateObject(wrappedValue: SettingsRestoreSession(appState: appState))
    }

    private var restoreScope: SettingsRestoreScope { .module(module) }
    @State private var showRestoreConfirmation = false
    @State private var resetGeneration = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingPageHeader(title: L10n.text(module.title)) {
                SettingSwitch(title: "Enable module", isOn: module.enabledBinding(in: appState))
                    .dataAnnotationID(module == .teleprompter ? "teleprompter-module-toggle" : "module-detail-toggle-\(module.rawValue)")
            }
            if appState.isModuleEnabled(module) { ModuleAccessNote(module: module) }
            if appState.isModuleEnabled(module) || module == .agent {
                moduleDetails
            } else {
                SettingGroup {
                    SettingNote("This module is off. Enable it to configure its settings. Your preferences are kept.")
                }
            }
            AutomationUsageNote(module: module, controller: appState.automation)
            if !restoreScope.entries.isEmpty {
                ModuleRestoreDefaultsRow(description: restoreScope.description, action: requestRestore)
            }
        }
        .alert(L10n.format("Restore %@ Settings?", L10n.text(module.title)), isPresented: $showRestoreConfirmation) {
            Button(L10n.text("Cancel"), role: .cancel) { restoreSession.cancelModuleRestore() }
            Button(L10n.text("Restore Module Defaults")) {
                resetGeneration += 1
                restoreSession.confirmModuleRestore()
            }
        } message: {
            Text(restoreScope.description + "\n\n" + L10n.text("Only this module’s preferences will change. Module enablement, other modules, Home layout, and user content are kept. No permissions will be requested."))
        }
        .onChange(of: showRestoreConfirmation) { _, presented in
            if !presented { restoreSession.cancelModuleRestore() }
        }
        .environment(\.settingResetGeneration, resetGeneration)
        .onDisappear { restoreSession.cancelModuleRestore() }
        .environmentObject(appState)
    }

    private func requestRestore() {
        restoreSession.requestModuleRestore(module)
        showRestoreConfirmation = true
    }

    // Agent settings can manage Magpie targets even while the listener is off.
    @ViewBuilder private var moduleDetails: some View {
        switch module {
        case .nowPlaying:
            NowPlayingSettingsDetail(compactMusicEnabled: $appState.compactMusicEnabled,
                                     artworkGlowEnabled: $appState.musicArtworkGlowEnabled)
        case .shelf:
            ShelfSettingsDetail(expandOnDragApproach: $appState.shelfExpandOnDragApproach,
                                autoOpenOnDrop: $appState.shelfAutoOpenOnDrop)
        case .calendar: CalendarSettingsDetail()
        case .weather: WeatherSettingsDetail(preferences: appState.weatherPreferences)
        case .notifications: NotificationSettingsDetail()
        case .teleprompter: TeleprompterSettingsDetail()
        case .agent: AgentSettingsDetail()
        case .tools: ToolsSettingsDetail()
        case .volumeHUD, .battery: IslandEventSettings(module: module)
        case .connectivity: ConnectivitySettingsDetail()
        }
    }
}

/// A shared final row keeps the restore affordance aligned with module controls.
struct ModuleRestoreDefaultsRow: View {
    let description: String
    let action: () -> Void

    var body: some View {
        SettingGroup {
            SettingRestoreRow(description: description, buttonTitle: "Restore Module Defaults…", identifier: "settings-module-restore", action: action)
        }
    }
}

struct ModuleAccessNote: View {
    @ObservedObject private var permissions = PermissionState.shared
    let module: ModuleType

    var body: some View {
        if let granted = permissions.snapshot?.granted {
            switch module {
            case .calendar where !granted.contains(.calendar):
                SettingSupportingText("Full calendar access required")
            case .connectivity where !granted.contains(.bluetooth):
                SettingSupportingText("Bluetooth access required")
            case .connectivity where !granted.contains(.location):
                SettingSupportingText("Location access is needed for Wi-Fi names.")
            case .teleprompter where !granted.isSuperset(of: [.microphone, .speechRecognition]):
                SettingSupportingText("Word tracking needs microphone and speech access.")
            case .tools where !granted.contains(.accessibility):
                SettingSupportingText("Keyboard Cleaning needs Accessibility access.")
            default: EmptyView()
            }
        }
    }
}
