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
            return Definition("Battery", "battery.100", BatteryManager.self, participatesInCycle: false, sideSlots: true)
        case .shelf:
            return Definition("Shelf", "tray.full.fill", ShelfStore.self, settingsSymbol: "tray")
        case .connectivity:
            return Definition("Connectivity", "wifi", WiFiManager.self)
        case .calendar:
            return Definition("Calendar", "calendar", CalendarManager.self, sideSlots: true, homePanel: .calendar)
        case .weather:
            return Definition("Weather", "cloud.sun.fill", WeatherManager.self, settingsSymbol: "cloud.sun", sideSlots: true, homePanel: .weather)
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

enum HomeSlot: String, CaseIterable {
    case leading = "home.leadingPanel"
    case center = "home.centerPanel"
    case trailing = "home.trailingPanel"

    var defaultPanel: HomePanel {
        switch self {
        case .leading: return .nowPlaying
        case .center: return .calendar
        case .trailing: return .weather
        }
    }
}

struct HomeLayout {
    enum SlotState: Equatable {
        case empty, disabled, duplicate, visible
    }

    let panels: [HomePanel]
    let states: [HomeSlot: SlotState]

    enum EmptyReason {
        case unconfigured, disabled, mixed

        var title: String {
            switch self {
            case .unconfigured: return L10n.text("Home is not configured")
            case .disabled: return L10n.text("Home panels are disabled")
            case .mixed: return L10n.text("No panels to show")
            }
        }
    }

    var emptyReason: EmptyReason? {
        guard panels.isEmpty else { return nil }
        guard states.values.contains(.disabled) else { return .unconfigured }
        return states.values.contains(.empty) ? .mixed : .disabled
    }
}

@MainActor
final class ModuleConfiguration {
    private let defaults: UserDefaults
    private(set) var enabled: Set<ModuleType>
    private(set) var order: [ModuleType]
    private(set) var slots: [HomeSlot: HomePanel]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = Self.readEnabled(defaults)
        order = ModuleOrder.resolve(defaults.string(forKey: ModuleOrder.key) ?? "")
        slots = Self.readSlots(defaults)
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

    private static func readSlots(_ defaults: UserDefaults) -> [HomeSlot: HomePanel] {
        Dictionary(uniqueKeysWithValues: HomeSlot.allCases.map { slot in
            let choice = defaults.string(forKey: slot.rawValue).flatMap(HomePanel.init(rawValue:))
            return (slot, choice ?? slot.defaultPanel)
        })
    }

    subscript(_ slot: HomeSlot) -> HomePanel {
        get { slots[slot] ?? slot.defaultPanel }
        set {
            guard self[slot] != newValue else { return }
            slots[slot] = newValue
            defaults.set(newValue.rawValue, forKey: slot.rawValue)
        }
    }

    var homeLayout: HomeLayout {
        var panels: [HomePanel] = []
        var states: [HomeSlot: HomeLayout.SlotState] = [:]
        for slot in HomeSlot.allCases {
            let panel = self[slot]
            if let module = panel.module {
                if !enabled.contains(module) {
                    states[slot] = .disabled
                } else if panels.contains(panel) {
                    states[slot] = .duplicate
                } else {
                    panels.append(panel)
                    states[slot] = .visible
                }
            } else {
                states[slot] = .empty
            }
        }
        return HomeLayout(panels: panels, states: states)
    }

    var homePanels: [HomePanel] { homeLayout.panels }

    func setOrder(_ modules: [ModuleType]) {
        guard order != modules else { return }
        order = modules
        defaults.set(modules.map(\.rawValue).joined(separator: ","), forKey: ModuleOrder.key)
    }

    func reloadOrder() {
        order = ModuleOrder.resolve(defaults.string(forKey: ModuleOrder.key) ?? "")
    }

    func reloadExternalChanges(canChange: ((ModuleType, Bool) -> Bool)? = nil) -> Set<ModuleType> {
        let previous = enabled
        let requested = Self.readEnabled(defaults)
        for module in previous.symmetricDifference(requested) {
            let next = requested.contains(module)
            if canChange?(module, next) == false {
                defaults.set(previous.contains(module), forKey: module.enabledKey)
            } else if next {
                enabled.insert(module)
            } else {
                enabled.remove(module)
            }
        }
        reloadOrder()
        slots = Self.readSlots(defaults)
        return previous.symmetricDifference(enabled)
    }
}
