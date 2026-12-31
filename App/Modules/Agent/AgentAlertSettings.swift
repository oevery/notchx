import AppKit
import Combine

/// Magpie owns the selection. Delivery evidence belongs to this run of the module.
@MainActor
final class AgentAlertSettings: ObservableObject {
    static let shared = AgentAlertSettings {
        guard let folder = pluginFolder else { throw SetupError.missingFiles }
        guard let magpie = application, let executable = Bundle(url: magpie)?.executableURL else {
            throw SetupError.missingApp
        }
        return MagpiePlugin(folder: folder, executable: executable)
    }

    static var application: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.yetone.magpie")
    }

    static var pluginFolder: URL? {
        guard let root = Bundle.main.resourceURL else { return nil }
        let plugin = root.appendingPathComponent("Magpie/" + MagpiePlugin.name, isDirectory: true)
        let files = [".claude-plugin/plugin.json", ".codex-plugin/plugin.json", "hooks/hooks.json", "hooks/codex.json"]
        guard files.allSatisfy({ FileManager.default.isReadableFile(atPath: plugin.appendingPathComponent($0).path) }),
              FileManager.default.isExecutableFile(atPath: plugin.appendingPathComponent("notify.sh").path)
        else { return nil }
        return plugin
    }

    private enum SetupError: Error { case missingFiles, missingApp }
    private let resolve: () throws -> MagpiePlugin
    private enum Refresh { case panel, settings }
    private var refreshRequested: Refresh?
    @Published private(set) var status: MagpiePlugin.Status? {
        didSet {
            guard let status else { return }
            events = events.filter { status.receives($0.key) }
        }
    }
    @Published private var events: [MagpiePlugin.Client: Date] = [:]
    private var unverified: [MagpiePlugin.Client: Date] = [:]
    @Published private var inventory: MagpiePlugin.Inventory?
    var detected: [MagpiePlugin.Client]? { inventory?.clients }
    var inventoryIncomplete: Bool { inventory?.incomplete ?? true }
    @Published private var pending: [MagpiePlugin.Action] = []
    @Published private(set) var busy = false
    @Published private(set) var message: String?

    init(resolve: @escaping () throws -> MagpiePlugin) {
        self.resolve = resolve
    }

    var visibleClients: [MagpiePlugin.Client] {
        guard let status else { return [] }
        // Preserve Magpie's order and allow deselection even after a client disappears.
        let local = (detected ?? []).filter { $0.hookEntry != nil || status.selected.contains($0.id) }
        let missing = status.selected.subtracting(local.map(\.id)).filter(MagpiePlugin.Client.validID)
        return local + missing.sorted().map { MagpiePlugin.Client($0) }
    }

    enum Delivery: Equatable {
        case inactive, unavailable, configured, waiting, connected(Date)
    }

    func delivery(for client: MagpiePlugin.Client) -> Delivery {
        guard let status, status.state == .ready, status.selected.contains(client.rawValue) else { return .inactive }
        guard status.receiving.contains(client.rawValue) else { return .unavailable }
        if let date = events[client] { return .connected(date) }
        // Portable events shared by several clients cannot prove which client sent one.
        guard AgentHookEnvelope.Source(rawValue: client.id) != nil else { return .configured }
        return .waiting
    }

    var attentionTitle: String? {
        guard let status, !status.selected.isEmpty else { return nil }
        if status.state == .incomplete { return L10n.text("Check alert plugin") }
        if let client = visibleClients.first(where: { delivery(for: $0) == .unavailable }) {
            return L10n.format("Check %@ configuration", client.name)
        }
        return nil
    }

    func observeEvent(_ event: AgentHookEnvelope) {
        guard event.source != .auto else { return }
        let client = MagpiePlugin.Client(event.source.rawValue)
        if !busy, status == nil || status?.receives(client) == true {
            events[client] = max(events[client] ?? .distantPast, event.sentAt)
            return
        }
        // An external selection can take effect while an older CLI read is in flight.
        unverified[client] = max(unverified[client] ?? .distantPast, event.sentAt)
        if refreshRequested == nil { refreshRequested = .panel }
        start()
    }

    func resetDelivery() {
        events.removeAll()
        unverified.removeAll()
    }

    func refreshForPanel() {
        guard !busy else { return }
        refreshRequested = .panel
        start()
    }

    func refresh() {
        refreshRequested = .settings
        start()
    }

    func enqueue(_ action: MagpiePlugin.Action) {
        guard let status else { return }
        if case .select(let client, let enabled) = action {
            guard status.canSelect, !isPending(client), !managingPlugin else { return }
            if enabled, client.hookEntry == nil || detected?.contains(client) != true { return }
        } else if busy {
            return
        }
        pending.append(action)
        start()
    }

    var managingPlugin: Bool {
        switch pending.first {
        case .select, nil: false
        case .remove, .enable, .repair: true
        }
    }

    func isPending(_ client: MagpiePlugin.Client) -> Bool {
        pending.contains(.select(client, true)) || pending.contains(.select(client, false))
    }

    var checking: Bool { busy && pending.isEmpty }

    private func apply(_ action: MagpiePlugin.Action, using plugin: MagpiePlugin) async {
        guard let status else { return }
        do {
            self.status = try await plugin.apply(action, from: status)
        } catch {
            // A command can fail after Magpie has already changed the registration.
            self.status = try? await plugin.status()
            if case MagpiePlugin.Failure.changed = error {
                message = L10n.text("The plugin changed in Magpie. Check the current selection and try again.")
            } else if case .select(let client, _) = action {
                message = L10n.format("Could not confirm the change for %@. Check that Magpie detects this client.", client.name)
            } else {
                message = L10n.text("Could not verify the plugin. Check Magpie Library, then refresh.")
            }
        }
    }

    private func start() {
        guard !busy else { return }
        busy = true
        if refreshRequested != .panel { message = nil }
        Task {
            defer { busy = false }
            do {
                let plugin = try resolve()
                while refreshRequested != nil || !pending.isEmpty {
                    if let action = pending.first {
                        await apply(action, using: plugin)
                        pending.removeFirst()
                        if status == nil { pending.removeAll() }
                    } else if let refresh = refreshRequested {
                        refreshRequested = nil
                        status = try await plugin.status()
                        if refreshRequested == nil, let status, !unverified.isEmpty {
                            events.merge(unverified.filter { status.receives($0.key) }, uniquingKeysWith: max)
                            unverified.removeAll()
                        }
                        if refresh == .settings {
                            inventory = try? await plugin.detectedClients(previous: detected ?? [])
                        }
                    }
                }
            } catch {
                status = nil
                unverified.removeAll()
                pending.removeAll()
                refreshRequested = nil
                switch error {
                case SetupError.missingFiles: message = L10n.text("Plugin files are missing. Reinstall NotchX.")
                case SetupError.missingApp: message = L10n.text("Install Magpie to manage agent alerts.")
                default: message = L10n.text("Could not verify the plugin. Check Magpie Library, then refresh.")
                }
            }
        }
    }
}
