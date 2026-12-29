import Foundation

/// The catalog describes built-in features without instantiating managers.
enum ModuleType: String, CaseIterable, Identifiable {
    case nowPlaying, volumeHUD, battery, shelf, connectivity, calendar, weather
    case notifications, teleprompter, agent, tools

    struct Definition {
        let name: String
        let symbol: String
        let manager: any NativeModuleManaging.Type
        var settingsTitle: String?
        var settingsSymbol: String?
        var enabledByDefault = true
        var participatesInCycle = true
        var sideSlots = false
        var homePanel: HomePanel?

        init(_ name: String, _ symbol: String, _ manager: any NativeModuleManaging.Type,
             settingsTitle: String? = nil, settingsSymbol: String? = nil,
             enabledByDefault: Bool = true, participatesInCycle: Bool = true,
             sideSlots: Bool = false, homePanel: HomePanel? = nil) {
            self.name = name
            self.symbol = symbol
            self.manager = manager
            self.settingsTitle = settingsTitle
            self.settingsSymbol = settingsSymbol
            self.enabledByDefault = enabledByDefault
            self.participatesInCycle = participatesInCycle
            self.sideSlots = sideSlots
            self.homePanel = homePanel
        }
    }

    var definition: Definition {
        switch self {
        case .nowPlaying:
            return Definition("Now Playing", "music.note", NowPlayingManager.self, sideSlots: true, homePanel: .nowPlaying)
        case .volumeHUD:
            return Definition("Volume", "speaker.wave.2.fill", VolumeManager.self, settingsTitle: "Volume HUD",
                              settingsSymbol: "speaker.wave.2", participatesInCycle: false)
        case .battery:
            return Definition("Battery", "battery.100", BatteryManager.self, participatesInCycle: false)
        case .shelf:
            return Definition("Shelf", "tray.full.fill", ShelfStore.self, settingsSymbol: "tray")
        case .connectivity:
            return Definition("Connectivity", "wifi", WiFiManager.self)
        case .calendar:
            return Definition("Calendar", "calendar", CalendarManager.self, homePanel: .calendar)
        case .weather:
            return Definition("Weather", "cloud.sun.fill", WeatherManager.self, settingsSymbol: "cloud.sun", homePanel: .weather)
        case .notifications:
            return Definition("Notifications", "bell.fill", NotificationManager.self, settingsSymbol: "bell")
        case .teleprompter:
            return Definition("Teleprompter", "scroll", TeleprompterManager.self, settingsSymbol: "text.alignleft", enabledByDefault: false)
        case .agent:
            return Definition("Agent", "terminal", AgentManager.self, enabledByDefault: false, sideSlots: true)
        case .tools:
            return Definition("Tools", "wrench.and.screwdriver", ToolsManager.self, sideSlots: true)
        }
    }

    var id: String { rawValue }
    var displayName: String { definition.name }
    var iconName: String { definition.symbol }
    var title: String { definition.settingsTitle ?? displayName }
    var icon: String { definition.settingsSymbol ?? iconName }
    var enabledKey: String { "module.\(rawValue).enabled" }
}

@MainActor
final class ModuleConfiguration {
    private let defaults: UserDefaults
    private(set) var enabled: Set<ModuleType>
    private(set) var order: [ModuleType]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = Self.readEnabled(defaults)
        order = ModuleOrder.resolve(defaults.string(forKey: ModuleOrder.key) ?? "")
    }

    private static func readEnabled(_ defaults: UserDefaults) -> Set<ModuleType> {
        Set(ModuleType.allCases.filter { module in
            guard defaults.object(forKey: module.enabledKey) != nil else { return module.definition.enabledByDefault }
            return defaults.bool(forKey: module.enabledKey)
        })
    }

    subscript(_ module: ModuleType) -> Bool {
        get { enabled.contains(module) }
        set {
            guard enabled.contains(module) != newValue else { return }
            if newValue { enabled.insert(module) } else { enabled.remove(module) }
            defaults.set(newValue, forKey: module.enabledKey)
        }
    }

    func setOrder(_ modules: [ModuleType]) {
        guard order != modules else { return }
        order = modules
        defaults.set(modules.map(\.rawValue).joined(separator: ","), forKey: ModuleOrder.key)
    }

    func reloadOrder() {
        order = ModuleOrder.resolve(defaults.string(forKey: ModuleOrder.key) ?? "")
    }

    func reloadExternalChanges() -> Set<ModuleType> {
        let updated = Self.readEnabled(defaults)
        let changed = enabled.symmetricDifference(updated)
        enabled = updated
        reloadOrder()
        return changed
    }
}
