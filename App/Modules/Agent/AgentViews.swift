import SwiftUI

struct AgentSettingsDetail: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var manager = AgentManager.shared
    @ObservedObject private var alerts = AgentAlertSettings.shared
    @ObservedObject private var notifications = NotificationManager.shared
    @State private var removal: MagpiePlugin.Status?
    @State private var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingSectionLabel(title: "Magpie")
            SettingGroup {
                SettingRow(title: "Local gateway", description: manager.isEnabled ? manager.gatewayStatus : nil) {
                    if manager.isEnabled && !manager.checking && manager.activity == nil {
                        Button("Retry") { manager.refreshConnection() }
                            .accessibilityIdentifier("agent-check-connection")
                    }
                    Button {
                        guard let app = AgentAlertSettings.application, NSWorkspace.shared.open(app) else {
                            feedback = L10n.text("Could not open Magpie.")
                            return
                        }
                        feedback = nil
                    } label: {
                        Label("Open Magpie", systemImage: "arrow.up.right.square").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless).help("Open Magpie")
                }
            }

            HStack {
                SettingSectionLabel(title: "Agent alerts")
                if alerts.checking || alerts.managingPlugin { ProgressView().controlSize(.small) }
                Button { alerts.refresh() } label: {
                    Label("Refresh", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .disabled(alerts.busy)
                .help("Refresh")
            }
            SettingGroup {
                if let status = alerts.status {
                    let visible = alerts.visibleClients
                    ForEach(visible) { client in
                        if client != visible.first { SettingRowDivider() }
                        clientRow(client, status: status)
                    }
                    if visible.isEmpty && alerts.busy {
                        SettingNote("Checking Magpie Library…")
                    } else if MagpiePlugin.HookCatalog.bundled == nil {
                        SettingNote("Plugin files are missing. Reinstall NotchX.")
                    } else if alerts.inventoryIncomplete && !alerts.busy {
                        SettingNote("Could not read the full list of local agents from Magpie. Refresh to try again.")
                    } else if visible.isEmpty && !alerts.busy {
                        SettingNote("Magpie found no local agents that support alerts. Refresh after installing one.")
                    }
                } else if alerts.busy {
                    SettingNote("Checking Magpie Library…")
                }
                if let message = alerts.message { SettingNote(message, localizesText: false) }
            }
            .settingsDestination(.agentAlerts)
            if !manager.isEnabled {
                SettingSupportingText("Enable the Agent module to receive alerts.")
            }

            SettingGroup {
                if manager.isEnabled {
                    SettingRow(title: "Alert delivery", description: delivery) {
                        Button {
                            SettingsNavigation.shared.selectedPane = .module(.notifications)
                        } label: {
                            HStack {
                                Text("Notification settings")
                                Image(systemName: "chevron.right").font(.caption)
                            }
                        }
                        .buttonStyle(.link)
                    }
                    SettingRowDivider()
                }
                SettingRow(title: "Alert plugin") {
                    if let status = alerts.status { pluginState(status) }
                    pluginMenu
                }
                if let status = alerts.status {
                    switch status.state {
                    case .incomplete: SettingNote("Repair clears this plugin’s selection. Choose agents again after repair.")
                    case .disabled: SettingNote("Enabling the plugin restores alerts for the selected agents.")
                    case .differentSource: SettingNote("A plugin with the same name has another source. Check Magpie Library.")
                    default: EmptyView()
                    }
                }
                if let feedback { SettingNote(feedback, localizesText: false) }
            }
        }
        .onAppear { alerts.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            feedback = nil
            alerts.refresh()
        }
        .confirmationDialog("Remove the alert plugin from Magpie?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { original in
            Button("Remove plugin", role: .destructive) {
                if alerts.status == original { alerts.enqueue(.remove) } else { alerts.refresh() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Magpie will remove this plugin and its hooks from all agents.")
        }
    }

    private var delivery: String {
        guard state.notificationsEnabled else { return L10n.text("Notifications are off") }
        let delivery = notifications.preferences.delivery(for: .approval)
        if delivery == .automatic {
            if notifications.alertsArePaused { return L10n.text("Alerts paused") }
            if !state.presentationPreferences[.notification].enabled { return L10n.text("Automatic alerts off") }
        }
        return L10n.format("Permission requests · %@", delivery.title)
    }

    @ViewBuilder private func pluginState(_ status: MagpiePlugin.Status) -> some View {
        switch status.state {
        case .missing:
            Text("Not enabled").foregroundStyle(.secondary)
        case .incomplete:
            Text("Missing hooks").foregroundStyle(.orange)
            Button("Repair plugin") { alerts.enqueue(.repair) }
                .accessibilityIdentifier("agent-repair-plugin")
                .disabled(alerts.busy)
        case .disabled:
            Button("Enable plugin") { alerts.enqueue(.enable) }
                .disabled(alerts.busy)
        case .differentSource:
            Text("Plugin conflict").foregroundStyle(.orange)
        case .ready:
            if manager.isEnabled && !manager.listening {
                Text("Event listener unavailable").foregroundStyle(.orange)
                Button("Retry") { manager.refreshConnection() }
            } else if status.selected.isEmpty || !manager.isEnabled {
                Text("Installed").foregroundStyle(.secondary)
            } else if status.receiving.isEmpty {
                Text("Unavailable").foregroundStyle(.orange)
            } else {
                Text("Configured").foregroundStyle(.secondary)
            }
        }
    }

    private var pluginMenu: some View {
        Menu {
            Button("Check plugin status") { feedback = nil; alerts.refresh() }
            Button("Show in Finder") {
                guard let folder = AgentAlertSettings.pluginFolder else {
                    feedback = L10n.text("Plugin files are missing. Reinstall NotchX.")
                    return
                }
                feedback = NSWorkspace.shared.open(folder.deletingLastPathComponent())
                    ? nil : L10n.text("Could not open Finder. Choose Copy Path in the plugin menu.")
            }
            .accessibilityIdentifier("agent-reveal-plugin")
            Button("Copy Path") {
                guard let folder = AgentAlertSettings.pluginFolder else {
                    feedback = L10n.text("Plugin files are missing. Reinstall NotchX.")
                    return
                }
                NSPasteboard.general.clearContents()
                feedback = NSPasteboard.general.setString(folder.path, forType: .string)
                    ? L10n.text("Copied") : L10n.text("Could not copy the path.")
            }
            if let status = alerts.status, status.installed {
                Divider()
                Button("Remove plugin…", role: .destructive) { removal = status }
            }
        } label: {
            Label("More options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(alerts.busy).help("More options")
    }

    private func clientRow(_ client: MagpiePlugin.Client, status: MagpiePlugin.Status) -> some View {
        SettingContent {
            HStack(spacing: 12) {
                AgentBrandIcon(client: manager.usage?.client(for: client.id) ?? client, size: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: client.settingsName)
                    SettingSupportingText(verbatim: client.capabilities)
                    deliveryStatus(client).font(SettingTypography.supporting)
                }
                Spacer(minLength: 8)
                if alerts.isPending(client) { ProgressView().controlSize(.small) }
                SettingSwitch(title: client.settingsName, isOn: Binding(
                    get: { alerts.status?.selected.contains(client.rawValue) == true },
                    set: { alerts.enqueue(.select(client, $0)) }
                ), localizesTitle: false)
                .disabled(!status.canSelect || alerts.managingPlugin || alerts.isPending(client))
                .accessibilityIdentifier("agent-alert-" + client.rawValue)
                .accessibilityHint(Text(verbatim: client.capabilities))
            }
        }
    }

    @ViewBuilder private func deliveryStatus(_ client: MagpiePlugin.Client) -> some View {
        switch alerts.delivery(for: client) {
        case .inactive:
            EmptyView()
        case .unavailable:
            Label("Selected, but Magpie reports no compatible hooks.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.secondary, .red)
        case .configured:
            Text("Configured").foregroundStyle(.secondary)
        case .waiting:
            if manager.listening {
                HStack(spacing: 10) {
                    Text("Waiting for first event").foregroundStyle(.secondary)
                    AgentTrustGuide(client: client)
                }
            }
        case .connected(let date):
            if manager.listening {
                HStack(spacing: 10) {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary, .green)
                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                        Text(verbatim: L10n.format("Last event %@", date.formatted(
                            .relative(presentation: .numeric).locale(L10n.locale))))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct AgentTrustGuide: View {
    let client: MagpiePlugin.Client
    @State private var presented = false

    var body: some View {
        Button("Trust guide") { presented = true }
            .buttonStyle(.link)
            .accessibilityIdentifier("agent-trust-" + client.rawValue)
            .popover(isPresented: $presented) {
                VStack(alignment: .leading, spacing: 8) {
                    if client == .codex {
                        Text("Codex Hooks").font(.headline)
                        Text(verbatim: L10n.format("In Hooks, find PermissionRequest. Verify that the command uses %@/notify.sh, then review and trust the four hooks from this plugin.", MagpiePlugin.name))
                    } else {
                        Text(verbatim: L10n.format("Verify alerts in %@", client.name)).font(.headline)
                        Text(verbatim: L10n.format("Review the hooks from %@ in the client. Approve them if prompted.", MagpiePlugin.name))
                    }
                    if client == .claude {
                        Text("This row shows Connected when Claude Code sends a permission request or a client notification.")
                    } else {
                        Text("Start a new session and send a message. This row shows Connected when the first event arrives.")
                    }
                }
                .font(.body).frame(width: 280, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true).padding(16)
            }
    }
}

private extension MagpiePlugin.Client {
    var capabilities: String {
        switch self {
        case .codex: L10n.text("Permission requests, turn completion and interruption. Open the original session.")
        case .claude: L10n.text("Permission requests, client notifications and turn completion")
        default:
            hookEntry == nil
                ? L10n.text("Selected in Magpie. Turn off to remove this target.")
                : L10n.text("Prompt submission and turn completion")
        }
    }
}

struct AgentOpenFailure: View {
    let session: AgentSession
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Open the original app and check this session.")
            if let id = session.id {
                Text(verbatim: id).textSelection(.enabled)
            }
        }
        .font(IslandTypography.metadata)
        .foregroundStyle(IslandPalette.secondary)
    }
}
