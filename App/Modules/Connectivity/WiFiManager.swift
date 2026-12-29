import Foundation
import CoreWLAN
import Combine

enum WiFiIdentity: Equatable {
    case unavailable, disconnected, hidden, network(String)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.unavailable, .unavailable), (.disconnected, .disconnected), (.hidden, .hidden): return true
        case let (.network(one), .network(two)): return one.utf8.elementsEqual(two.utf8)
        default: return false
        }
    }

    func matches(_ expected: String) -> Bool? {
        switch self {
        case .unavailable, .hidden: return nil
        case .disconnected: return false
        case .network(let actual): return actual.utf8.elementsEqual(expected.utf8)
        }
    }
}

@MainActor
final class WiFiManager: ObservableObject {
    static let shared = WiFiManager()

    @Published private(set) var identity: WiFiIdentity = .unavailable
    @Published private(set) var signalStrength: Int = 0
    var ssid: String? {
        if case .network(let name) = identity { return name }
        return nil
    }
    var isConnected: Bool { ssid != nil || identity == .hidden }

    private let client = CWWiFiClient.shared()
    private var refreshToken: ModuleRefreshToken?
    private var isEnabled = false
    private var signalRequested = false
    private var monitoringAvailable = false
    private var refreshPolicy: ModuleRefreshPolicy?

    private init() {}

    // MARK: - Monitoring

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled {
            updateWiFiInfo()
            client.delegate = self
            do {
                try client.startMonitoringEvent(with: .ssidDidChange)
                try client.startMonitoringEvent(with: .linkDidChange)
                monitoringAvailable = true
            } catch {
                monitoringAvailable = false
            }
        } else {
            try? client.stopMonitoringAllEvents()
            client.delegate = nil
            ModuleRefreshScheduler.shared.unregister(refreshToken)
            refreshToken = nil
            refreshPolicy = nil
            signalRequested = false
            monitoringAvailable = false
            identity = .unavailable
            signalStrength = 0
        }
    }

    static func refreshPolicy(module: Bool, automation: Bool, monitoring: Bool) -> ModuleRefreshPolicy? {
        if automation && !monitoring { return .interval(30, tolerance: 5) }
        return module ? .visibleOnly(30, tolerance: 10) : nil
    }

    func configureDemand(module: Bool, automation: Bool) {
        guard isEnabled else { return }
        if signalRequested != module {
            signalRequested = module
            updateWiFiInfo()
        }
        let next = Self.refreshPolicy(module: module, automation: automation, monitoring: monitoringAvailable)
        guard refreshPolicy != next else { return }
        ModuleRefreshScheduler.shared.unregister(refreshToken)
        refreshToken = nil
        refreshPolicy = next
        guard let next else { return }
        refreshToken = ModuleRefreshScheduler.shared.register(
            id: "connectivity.wifi",
            name: "Wi-Fi fallback refresh",
            module: .builtIn(.connectivity),
            policy: next,
            enabled: { [weak self] in self?.isEnabled == true }
        ) { [weak self] in
            self?.updateWiFiInfo()
        }
    }

    // MARK: - Updates

    func updateWiFiInfo() {
        guard isEnabled else { return }
        let next = readIdentity()
        if identity != next { identity = next }
        let strength = signalRequested && isConnected ? client.interface()?.rssiValue() ?? 0 : 0
        if signalStrength != strength { signalStrength = strength }
    }

    func readIdentity() -> WiFiIdentity {
        // The explicit rule preview also samples once with all live consumers off.
        guard let interface = client.interface() else { return .unavailable }
        guard interface.powerOn() else { return .disconnected }
        if let ssid = interface.ssid(), !ssid.isEmpty { return .network(ssid) }
        // A redacted SSID must not fire an "exit network" operation.
        return interface.activePHYMode().rawValue != 0 ? .hidden : .disconnected
    }

    // MARK: - Helpers

    var signalIconName: String {
        if !isConnected { return "wifi.slash" }
        let rssi = signalStrength
        if rssi == 0 { return "wifi" }
        if rssi > -50 { return "wifi" }
        if rssi > -60 { return "wifi" }
        if rssi > -70 { return "wifi" }
        return "wifi.exclamationmark"
    }

    var signalDescription: String {
        guard isConnected else { return L10n.text("Not connected") }
        let rssi = signalStrength
        if rssi == 0 { return L10n.text("Signal unavailable") }
        if rssi > -50 { return L10n.text("Excellent signal") }
        if rssi > -60 { return L10n.text("Strong signal") }
        if rssi > -70 { return L10n.text("Fair signal") }
        return L10n.text("Weak signal")
    }

    deinit {
        try? client.stopMonitoringAllEvents()
        client.delegate = nil
        let token = refreshToken
        Task { @MainActor in
            ModuleRefreshScheduler.shared.unregister(token)
        }
    }
}

extension WiFiManager: CWEventDelegate {
    nonisolated func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor [weak self] in self?.updateWiFiInfo() }
    }

    nonisolated func linkDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor [weak self] in self?.updateWiFiInfo() }
    }
}
