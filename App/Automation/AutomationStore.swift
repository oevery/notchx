import Foundation

struct AutomationStore {
    let directory: URL
    private var rules: URL { directory.appendingPathComponent("rules.json") }
    private var previous: URL { directory.appendingPathComponent("rules.previous.json") }
    private var receipt: URL { directory.appendingPathComponent("last-action.json") }

    func load() throws -> AutomationPreferences {
        guard FileManager.default.fileExists(atPath: rules.path) else { return AutomationPreferences() }
        let settings = try JSONDecoder().decode(AutomationPreferences.self, from: Data(contentsOf: rules))
        guard settings.valid else { throw CocoaError(.fileReadCorruptFile) }
        return settings
    }

    func save(_ settings: AutomationPreferences) throws {
        guard settings.valid else { throw CocoaError(.fileWriteInvalidFileName) }
        // Keep the last readable revision. A newer on-disk format must remain
        // untouched even if another instance replaced it after we started.
        if FileManager.default.fileExists(atPath: rules.path) {
            let existing = try load()
            guard existing != settings else { return }
            try write(existing, to: previous)
        }
        try write(settings, to: rules)
    }

    func lastAction() -> AutomationReceipt? {
        guard var action = try? JSONDecoder().decode(AutomationReceipt.self, from: Data(contentsOf: receipt)) else {
            return nil
        }
        if action.result == .pending { action.result = .uncertain }
        return action
    }

    func record(_ action: AutomationReceipt) throws { try write(action, to: receipt) }

    private func write(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
