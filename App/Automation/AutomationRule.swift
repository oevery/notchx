import Foundation

struct USBDevice: Codable, Equatable, Identifiable {
    let vendorID: UInt32
    let productID: UInt32
    let locationID: UInt32?
    let name: String?

    var id: String { "\(vendorID):\(productID):\(locationID ?? 0)" }
    var title: String { "\(name.flatMap { $0.isEmpty ? nil : $0 } ?? "USB") · \(id)" }
    var hasIdentity: Bool { vendorID != 0 || productID != 0 }

    static func uniqueDevices(_ devices: [Self]) -> [Self] {
        let groups = Dictionary(grouping: devices, by: \.id)
        return devices.filter { $0.hasIdentity && groups[$0.id]?.count == 1 }
    }
}

struct AutomationRule: Codable, Equatable, Identifiable {
    enum PowerSource: String, Codable, CaseIterable { case ac, battery }
    static let lockMinuteRange = 1...1440

    struct Hours: Codable, Equatable {
        var start: Int
        var end: Int
        var valid: Bool { (0..<1440).contains(start) && (0..<1440).contains(end) && start != end }

        func contains(_ minute: Int) -> Bool {
            guard valid else { return false }
            if start < end { return (start..<end).contains(minute) }
            return minute >= start || minute < end
        }
    }

    var id = UUID()
    var name = ""
    var enabled = true
    var matchAny = false
    var wifi: String?
    var hours: Hours?
    var usb: USBDevice?
    var powerSource: PowerSource?
    var outputUID = ""
    var outputName = ""
    var selectOutput = false
    var volume = 30
    var restoreOnExit = false
    // Existing volume rules decode with no lock action. A lock-only rule has
    // no audio target and must never acquire the audio service.
    var idleLockMinutes: Int?
    var adjustsVolume: Bool { !outputUID.isEmpty }
    var locksScreen: Bool { idleLockMinutes != nil }

    enum Issue: String, Identifiable {
        case name = "Enter a rule name."
        case length = "Use up to 80 characters for the rule name."
        case conditions = "Add at least one condition."
        case ssid = "Use 1–32 UTF-8 bytes for the network name."
        case hours = "Choose different start and end times."
        case usb = "Choose a USB device."
        case action = "Enable at least one action."
        case output = "Choose an output device."
        case volume = "Use a volume from 0 to 100%."
        case minutes = "Enter 1–1440 minutes."
        case selection = "Switching outputs requires USB and all conditions."

        var id: String { rawValue }
        var message: String { L10n.text(rawValue) }
    }

    func conditionIssues(choosingUSB: Bool) -> [Issue] {
        var issues = [Issue]()
        if wifi == nil && hours == nil && usb == nil && powerSource == nil && !choosingUSB {
            issues.append(.conditions)
        }
        if let wifi, !(1...32).contains(wifi.utf8.count) { issues.append(.ssid) }
        if hours?.valid == false { issues.append(.hours) }
        if choosingUSB && usb?.hasIdentity != true { issues.append(.usb) }
        return issues
    }

    func issues(choosingUSB: Bool, volumeEnabled: Bool) -> [Issue] {
        var issues = [Issue]()
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append(.name) }
        else if name.count > 80 { issues.append(.length) }
        issues += conditionIssues(choosingUSB: choosingUSB)
        if !volumeEnabled && !locksScreen { issues.append(.action) }
        if volumeEnabled && !adjustsVolume { issues.append(.output) }
        if adjustsVolume && !(0...100).contains(volume) { issues.append(.volume) }
        if selectOutput && (!adjustsVolume || usb == nil || matchAny) { issues.append(.selection) }
        if let idleLockMinutes, !Self.lockMinuteRange.contains(idleLockMinutes) { issues.append(.minutes) }
        return issues
    }

    var valid: Bool {
        issues(choosingUSB: usb != nil, volumeEnabled: adjustsVolume).isEmpty && (!restoreOnExit || adjustsVolume)
    }
}

struct AutomationPreferences: Codable, Equatable {
    var version = 1
    var enabled = false
    var rules: [AutomationRule] = []

    var activeRules: [AutomationRule] {
        enabled ? rules.filter(\.enabled) : []
    }

    /// Lock-only edits must keep a confirmed volume restoration and any
    /// manual override for the current scene.
    var volumeRules: [AutomationRule] {
        activeRules.filter(\.adjustsVolume).map { rule in
            var volume = rule
            volume.idleLockMinutes = nil
            return volume
        }
    }

    var valid: Bool {
        version == 1 && rules.count <= 48 && rules.allSatisfy(\.valid)
            && Set(rules.map(\.id)).count == rules.count
    }
}

/// Only saved, active rules acquire long-lived native services. A preview
/// samples its conditions once through AutomationInputs.
struct AutomationServiceDemand: Equatable {
    private(set) var networkRules = Set<UUID>()
    private(set) var volumeRules = Set<UUID>()
    private(set) var needsPower = false

    init(rules: [AutomationRule] = []) {
        for rule in rules where rule.enabled {
            if rule.wifi != nil { networkRules.insert(rule.id) }
            if rule.adjustsVolume { volumeRules.insert(rule.id) }
            if rule.powerSource != nil { needsPower = true }
        }
    }
}

/// Keep personally identifying conditions out of the helper. It only needs
/// three-valued comparisons, the local time window and the requested USB IDs.
struct AutomationCondition: Codable, Equatable {
    let id: UUID
    let matchAny: Bool
    let requiresWiFi: Bool
    let wifiMatch: Bool?
    let timeMatch: Bool?
    let usb: USBDevice?
    let powerSource: AutomationRule.PowerSource?
    let idleLockMinutes: Int?

    init(rule: AutomationRule, network: WiFiIdentity, minute: Int, lockPaused: Bool = false) {
        id = rule.id
        matchAny = rule.matchAny
        requiresWiFi = rule.wifi != nil
        wifiMatch = rule.wifi.flatMap { network.matches($0) }
        timeMatch = rule.hours?.contains(minute)
        usb = rule.usb.map {
            USBDevice(vendorID: $0.vendorID, productID: $0.productID, locationID: $0.locationID, name: nil)
        }
        powerSource = rule.powerSource
        idleLockMinutes = lockPaused ? nil : rule.idleLockMinutes
    }
}

struct AutomationInputs: Equatable {
    var rules: [AutomationCondition] = []
    var listUSB = false
    var observePower = false
    var batteryDevices: [String] = []
    var nativeSupply: String?
    var preview: AutomationCondition?
    var comparison: [AutomationCondition] = []
    var needed: Bool { !rules.isEmpty || listUSB || observePower || !batteryDevices.isEmpty || preview != nil }
    var needsIdle: Bool { rules.contains { $0.idleLockMinutes != nil } }
    var needsPower: Bool {
        observePower || (nativeSupply == nil && rules.contains { $0.powerSource != nil })
    }
}

struct AutomationRequest: Encodable {
    static let protocolVersion = 1
    let version = Self.protocolVersion
    let session: UUID
    let revision: Int
    let rules: [AutomationCondition]
    let listUSB: Bool
    let observePower: Bool
    let batteryDevices: [String]
    let nativeSupply: String?
    let preview: AutomationCondition?
    var comparison: [AutomationCondition] = []
    // A single delivery, deliberately outside the state replayed on reconnect.
    var requestLock: UUID?
}

struct AutomationSnapshot: Decodable {
    enum Match: String, Decodable { case matched, unmatched, unknown }

    struct Screen: Decodable, Equatable {
        let idleSeconds: TimeInterval?
        let locked: Bool
        var requested: UUID?
    }

    struct Power: Decodable, Equatable {
        let source: String
        let level: Int
        let charging: Bool
    }
    let version: Int
    let session: UUID
    let revision: Int
    let sequence: Int
    let matched: [UUID]
    let unknown: [UUID]
    let devices: [USBDevice]
    let power: Power?
    var bluetoothAllowed: Bool?
    var levels: [String: Int]?
    var engineVersion: String?
    var preview: Match?
    var details: [String: Match]?
    var comparison: [Match]?
    var screen: Screen?

    func isValid(for inputs: AutomationInputs) -> Bool {
        let ids = Set(inputs.rules.map(\.id))
        let returned = matched + unknown
        guard (preview == nil) == (inputs.preview == nil),
              (power != nil) == inputs.needsPower,
              (screen != nil) == inputs.needsIdle,
              (bluetoothAllowed == nil) == inputs.batteryDevices.isEmpty else { return false }
        if let draft = inputs.preview {
            var expected = Set<String>()
            if draft.requiresWiFi { expected.insert("wifi") }
            if draft.timeMatch != nil { expected.insert("time") }
            if draft.usb != nil { expected.insert("usb") }
            if draft.powerSource != nil { expected.insert("power") }
            guard let details, Set(details.keys) == expected,
                  comparison?.count == inputs.comparison.count else { return false }
        } else if details != nil || comparison != nil { return false }
        if let seconds = screen?.idleSeconds, seconds < 0 || !seconds.isFinite { return false }
        if let power {
            guard ["ac", "battery", "ups", "unknown"].contains(power.source),
                  (-1...100).contains(power.level) else { return false }
        }
        if let levels {
            guard bluetoothAllowed == true,
                  levels.allSatisfy({ inputs.batteryDevices.contains($0.key) && (0...100).contains($0.value) })
            else { return false }
        }
        return version == AutomationRequest.protocolVersion && sequence > 0 && Set(returned).count == returned.count
            && ids.isSuperset(of: returned) && (inputs.listUSB || devices.isEmpty)
    }
}
