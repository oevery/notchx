import Foundation

/// A metatype identifies the actual manager without constructing its shared
/// instance. Tests replace only invocation, after the production catalog lookup.
@MainActor
protocol NativeModuleManaging: AnyObject {
    static func setNativeModuleEnabled(_ enabled: Bool) -> Bool
}

@MainActor
private protocol SharedNativeModuleManaging: NativeModuleManaging {
    static var shared: Self { get }
    func setEnabled(_ enabled: Bool)
}

extension SharedNativeModuleManaging {
    static func setNativeModuleEnabled(_ enabled: Bool) -> Bool {
        shared.setEnabled(enabled)
        return true
    }
}

extension NowPlayingManager: SharedNativeModuleManaging {}
extension VolumeManager: SharedNativeModuleManaging {}
extension BatteryManager: SharedNativeModuleManaging {}
extension ShelfStore: SharedNativeModuleManaging {}
extension WiFiManager: SharedNativeModuleManaging {}
extension BluetoothManager: SharedNativeModuleManaging {}
extension CalendarManager: SharedNativeModuleManaging {}
extension WeatherManager: SharedNativeModuleManaging {}
extension NotificationManager: SharedNativeModuleManaging {}
extension TeleprompterManager: SharedNativeModuleManaging {}
extension AgentManager: SharedNativeModuleManaging {}
extension ToolsManager: NativeModuleManaging {
    static func setNativeModuleEnabled(_ enabled: Bool) -> Bool {
        shared.setEnabled(enabled)
    }
}

/// Compiled-in manager activation. Device/service side effects are supplied by
/// the host; registry selection and failed-disable recovery stay here.
@MainActor
final class NativeModuleRegistry {
    static let modules = ModuleType.allCases
    /// UI enablement and rule ownership have different lifetimes. A rule using
    /// the Wi-Fi service never implicitly acquires Bluetooth or the island UI.
    private(set) var owners: [ModuleType: Set<Owner>] = [:]
    enum Owner: Hashable {
        case module
        case rule(UUID)
    }
    private var activatedBluetooth = false
    private let updateManager: (any NativeModuleManaging.Type, Bool) -> Bool
    private let bluetoothAllowed: () -> Bool
    private let refreshCalendarAccess: () -> Void

    init(updateManager: ((any NativeModuleManaging.Type, Bool) -> Bool)? = nil,
         bluetoothAllowed: (() -> Bool)? = nil,
         refreshCalendarAccess: (() -> Void)? = nil) {
        self.updateManager = updateManager ?? { $0.setNativeModuleEnabled($1) }
        self.bluetoothAllowed = bluetoothAllowed ?? { PermissionsManager.shared.check(.bluetooth) == true }
        self.refreshCalendarAccess = refreshCalendarAccess ?? { CalendarManager.shared.refreshAccessStatus() }
    }

    func activateEnabledModules(in state: AppState, refreshPermissions: Bool = false,
                                rules: [AutomationRule] = []) {
        state.reconcileEnabledModules()
        var requested: [ModuleType: Set<Owner>] = [:]
        for module in Self.modules where state.isModuleEnabled(module) {
            requested[module] = [.module]
        }
        for rule in rules where rule.enabled {
            if rule.adjustsVolume { requested[.volumeHUD, default: []].insert(.rule(rule.id)) }
            if rule.wifi != nil { requested[.connectivity, default: []].insert(.rule(rule.id)) }
        }
        let wantsBluetooth = state.connectivityEnabled && bluetoothAllowed()
        if activatedBluetooth && !wantsBluetooth {
            _ = updateManager(BluetoothManager.self, false)
            activatedBluetooth = false
        }
        for module in Self.modules where owners[module] != requested[module] {
            let manager = module.definition.manager
            if requested[module] == nil {
                guard updateManager(manager, false) else {
                    state.setModuleEnabled(module, enabled: true)
                    continue
                }
            } else if owners[module] == nil, !updateManager(manager, true) {
                continue
            }
            owners[module] = requested[module]
        }
        if wantsBluetooth && !activatedBluetooth {
            activatedBluetooth = updateManager(BluetoothManager.self, true)
        }
        if state.calendarEnabled && refreshPermissions { refreshCalendarAccess() }
    }

    func shutdown() {
        if activatedBluetooth { _ = updateManager(BluetoothManager.self, false) }
        activatedBluetooth = false
        for module in Self.modules where owners[module] != nil {
            if updateManager(module.definition.manager, false) { owners.removeValue(forKey: module) }
        }
    }
}
