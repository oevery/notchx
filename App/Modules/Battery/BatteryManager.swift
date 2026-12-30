import Foundation
import IOKit.ps
import Combine

struct BatteryHistorySample: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let level: Int
    let charging: Bool
    let startsSegment: Bool

    func hasGap(until next: Date, interval: TimeInterval) -> Bool {
        next.timeIntervalSince(timestamp) > interval * 2
    }
}

@MainActor
final class BatteryManager: ObservableObject {
    static let shared = BatteryManager()
    var lowBatteryThreshold: () -> Int = { 20 }
    var onPowerEvent: ((IslandEventKind) -> Void)?
    var onBatteryPower: (() -> Void)?

    @Published private(set) var batteryLevel: Int = 0
    var levelText: String { hasLoadedInitialSnapshot ? "\(batteryLevel)%" : "—" }
    @Published var isCharging: Bool = false
    @Published var isPluggedIn: Bool = false
    @Published var timeRemaining: String = ""
    var powerSource: String {
        if let snapshot = previousPowerSnapshot { return snapshot.status }
        switch supply {
        case "ac": return L10n.text("AC power · Battery unavailable")
        case "ups": return L10n.text("UPS · Battery unavailable")
        default: return L10n.text("Battery unavailable")
        }
    }
    var isLowBattery: Bool { hasLoadedInitialSnapshot && !isPluggedIn && batteryLevel <= lowBatteryThreshold() }
    @Published private(set) var supply = "unknown"
    @Published var batteryHistory: [BatteryHistorySample] = []

    private var runLoopSource: CFRunLoopSource?
    @Published private(set) var hasLoadedInitialSnapshot = false
    private var previousPowerSnapshot: BatteryPowerSnapshot?
    private var isEnabled = false
    private var lifecycleGeneration = UUID()
    private var historyRefreshToken: ModuleRefreshToken?
    private let historySampleInterval: TimeInterval = 300
    private let maxHistorySamples = 72

    private init() {}

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        lifecycleGeneration = UUID()
        if enabled {
            hasLoadedInitialSnapshot = false
            previousPowerSnapshot = nil
            updateBatteryInfo()
            startMonitoring()
            startHistorySampling()
        } else {
            onPowerEvent = nil
            onBatteryPower = nil
            lowBatteryThreshold = { 20 }
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            }
            runLoopSource = nil
            ModuleRefreshScheduler.shared.unregister(historyRefreshToken)
            supply = "unknown"
            historyRefreshToken = nil
        }
    }

    private func startMonitoring() {
        let context = Unmanaged.passUnretained(self).toOpaque()

        runLoopSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let manager = Unmanaged<BatteryManager>.fromOpaque(context).takeUnretainedValue()
            let generation = manager.lifecycleGeneration
            DispatchQueue.main.async {
                guard manager.isEnabled, manager.lifecycleGeneration == generation else { return }
                manager.updateBatteryInfo()
            }
        }, context)?.takeRetainedValue()

        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    private func startHistorySampling() {
        historyRefreshToken = ModuleRefreshScheduler.shared.register(
            id: "battery.history",
            name: "Battery history sample",
            module: .builtIn(.battery),
            policy: .interval(historySampleInterval, tolerance: 60),
            enabled: { [weak self] in self?.isEnabled == true }
        ) { [weak self] in
            self?.updateBatteryInfo()
        }
    }

    func updateBatteryInfo() {
        guard isEnabled else { return }
        let wasPluggedIn = isPluggedIn

        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            supply = "unknown"
            clearReading()
            return
        }
        let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
        switch source {
        case "AC Power": supply = "ac"
        case "Battery Power": supply = "battery"
        case "UPS Power": supply = "ups"
        default: supply = "unknown"
        }
        guard let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              let info = sources.compactMap({ IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue() as? [String: Any] })
                .first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }),
              let level = info[kIOPSCurrentCapacityKey] as? Int, (0...100).contains(level)
        else { clearReading(); return }

        let current = BatteryPowerSnapshot(level: level,
                                           charging: info[kIOPSIsChargingKey] as? Bool ?? false,
                                           pluggedIn: info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        batteryLevel = current.level
        isCharging = current.charging
        isPluggedIn = current.pluggedIn
        let event = current.event(after: previousPowerSnapshot, lowThreshold: lowBatteryThreshold())
        previousPowerSnapshot = current

        if !isPluggedIn, let timeToEmpty = info[kIOPSTimeToEmptyKey] as? Int, timeToEmpty > 0 {
            let hours = timeToEmpty / 60
            let minutes = timeToEmpty % 60
            timeRemaining = hours > 0 ? L10n.format("%dh %dm remaining", hours, minutes) : L10n.format("%dm remaining", minutes)
        } else if isCharging, let timeToFull = info[kIOPSTimeToFullChargeKey] as? Int, timeToFull > 0 {
            let hours = timeToFull / 60
            let minutes = timeToFull % 60
            timeRemaining = hours > 0 ? L10n.format("%dh %dm until full", hours, minutes) : L10n.format("%dm until full", minutes)
        } else {
            timeRemaining = isCharging ? L10n.text("Calculating...") : ""
        }

        let startsSegment = !hasLoadedInitialSnapshot
        hasLoadedInitialSnapshot = true
        appendHistorySample(startsSegment: startsSegment)
        if let event { onPowerEvent?(event) }
        if !startsSegment, wasPluggedIn, !isPluggedIn { onBatteryPower?() }
    }

    private func appendHistorySample(startsSegment: Bool = false) {
        guard isEnabled, hasLoadedInitialSnapshot else { return }
        let now = Date()
        if let last = batteryHistory.last, now <= last.timestamp { batteryHistory.removeAll() }
        let interval = ModuleRefreshScheduler.shared.scheduledInterval(for: historyRefreshToken) ?? historySampleInterval
        let last = batteryHistory.last
        if let last, !startsSegment, now.timeIntervalSince(last.timestamp) < historySampleInterval,
           last.level == batteryLevel, last.charging == isCharging { return }
        let gap = last?.hasGap(until: now, interval: interval) ?? true
        batteryHistory.append(BatteryHistorySample(timestamp: now, level: batteryLevel,
            charging: isCharging, startsSegment: startsSegment || gap))
        if batteryHistory.count > maxHistorySamples {
            batteryHistory.removeFirst(batteryHistory.count - maxHistorySamples)
        }
    }

    private func clearReading() {
        hasLoadedInitialSnapshot = false
        previousPowerSnapshot = nil
        batteryLevel = 0
        isCharging = false
        isPluggedIn = false
        timeRemaining = ""
    }

    var batteryIconName: String {
        guard hasLoadedInitialSnapshot else { return "battery.0" }
        if isCharging {
            return "battery.100.bolt"
        }
        switch batteryLevel {
        case 0..<10: return "battery.0"
        case 10..<25: return "battery.25"
        case 25..<50: return "battery.50"
        case 50..<75: return "battery.75"
        default: return "battery.100"
        }
    }

    deinit {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        let historyToken = historyRefreshToken
        Task { @MainActor in
            ModuleRefreshScheduler.shared.unregister(historyToken)
        }
    }
}
