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

    var hasValidConditions: Bool {
        guard hours?.valid != false, wifi?.isEmpty != true, (wifi?.utf8.count ?? 0) <= 32,
              usb?.hasIdentity != false else { return false }
        return wifi != nil || hours != nil || usb != nil || powerSource != nil
    }

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name.count <= 80 && !outputUID.isEmpty && (0...100).contains(volume)
            && (!selectOutput || (usb != nil && !matchAny)) && hasValidConditions
    }
}

struct AutomationPreferences: Codable, Equatable {
    var version = 1
    var enabled = false
    var rules: [AutomationRule] = []

    var activeRules: [AutomationRule] {
        enabled ? rules.filter(\.enabled) : []
    }

    var valid: Bool {
        version == 1 && rules.count <= 48 && rules.allSatisfy(\.valid)
            && Set(rules.map(\.id)).count == rules.count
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

    init(rule: AutomationRule, network: WiFiIdentity, minute: Int) {
        id = rule.id
        matchAny = rule.matchAny
        requiresWiFi = rule.wifi != nil
        wifiMatch = rule.wifi.flatMap { network.matches($0) }
        timeMatch = rule.hours?.contains(minute)
        usb = rule.usb.map {
            USBDevice(vendorID: $0.vendorID, productID: $0.productID, locationID: $0.locationID, name: nil)
        }
        powerSource = rule.powerSource
    }
}

struct AutomationInputs: Equatable {
    var rules: [AutomationCondition] = []
    var listUSB = false
    var observePower = false
    var batteryDevices: [String] = []
    var nativeSupply: String?
    var preview: AutomationCondition?
    var needed: Bool { !rules.isEmpty || listUSB || observePower || !batteryDevices.isEmpty || preview != nil }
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
}

struct AutomationSnapshot: Decodable {
    enum Match: String, Decodable { case matched, unmatched, unknown }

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

    func isValid(for inputs: AutomationInputs) -> Bool {
        let ids = Set(inputs.rules.map(\.id))
        let returned = matched + unknown
        guard (preview == nil) == (inputs.preview == nil),
              (power != nil) == inputs.needsPower,
              (bluetoothAllowed == nil) == inputs.batteryDevices.isEmpty else { return false }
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
