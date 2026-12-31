import AppKit
import SwiftUI

@MainActor
enum AgentBrandAssets {
    private static var images: [String: NSImage] = [:]

    static func image(for client: MagpiePlugin.Client) -> NSImage? {
        guard MagpiePlugin.Client.validID(client.id) else { return nil }
        let key = [client.id, client.inventoryName ?? "", client.icon ?? ""].joined(separator: "\n")
        if let cached = images[key] { return cached }
        let image = bundledIcon(for: client)
            ?? application(for: client).map { NSWorkspace.shared.icon(forFile: $0.path) }
        images[key] = image
        return image
    }

    static func application(for client: MagpiePlugin.Client) -> URL? {
        if let bundleID = client.applicationID {
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        }
        // Magpie also detects CLI clients. Use an app only for an exact local name.
        let name = client.name
        guard !name.isEmpty, !name.contains("/"), !name.contains(":") else { return nil }
        let folders = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        for folder in folders {
            let app = folder.appendingPathComponent(name + ".app", isDirectory: true)
            if Bundle(url: app)?.bundleIdentifier != nil { return app }
        }
        return nil
    }

    static func bundledIcon(for client: MagpiePlugin.Client) -> NSImage? {
        // Magpie returns an icon key, never a path to load or a URL to fetch.
        let candidates = [client.hookEntry?.icon, client.icon, client.id, client.id + "-color"].compactMap { $0 }
        for key in candidates where MagpiePlugin.Client.validID(key) && key != "generic" {
            guard let url = Bundle.main.url(forResource: key, withExtension: "svg", subdirectory: "AgentIcons"),
                  let image = NSImage(contentsOf: url) else { continue }
            image.isTemplate = !key.hasSuffix("-color") && key != "zcode"
            return image
        }
        return nil
    }
}

struct AgentBrandIcon: View {
    let client: MagpiePlugin.Client
    let size: CGFloat

    init(client: MagpiePlugin.Client, size: CGFloat = 22) {
        self.client = client
        self.size = size
    }

    init(provider: String, size: CGFloat = 22) {
        self.init(client: MagpiePlugin.Client(provider), size: size)
    }

    var body: some View {
        Group {
            if let image = AgentBrandAssets.image(for: client) {
                Image(nsImage: image)
                    .renderingMode(image.isTemplate ? .template : .original)
                    .resizable().scaledToFit()
                    .foregroundStyle(.primary)
            } else {
                Image(systemName: ModuleType.agent.iconName).resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct AgentCompactLeadingView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var manager = AgentManager.shared
    var body: some View {
        Button { appState.activateIslandEntry(tapped: .agent) } label: {
            CompactSlot(kind: .brand) { size in
                AgentBrandIcon(provider: manager.provider, size: size)
            }
        }
        .buttonStyle(.plain).help(L10n.text("Open agent activity"))
        .accessibilityLabel(L10n.text("Open agent activity"))
        .accessibilityIdentifier("agent-compact-provider")
    }
}

struct AgentCompactCountView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var manager = AgentManager.shared
    var body: some View {
        let waiting = manager.attentionCount
        let label = waiting > 0 ? L10n.format("%d new alerts", waiting) : L10n.format("%d requests", manager.activity?.requests ?? 0)
        Button { appState.activateIslandEntry(tapped: .agent) } label: {
            if waiting > 0 {
                CompactSlot(kind: .indicator) { _ in
                    Text(verbatim: "! \(min(waiting, 99))").font(IslandTypography.metadata).foregroundStyle(.orange)
                }
            } else {
                CompactSlotCount(count: manager.activity?.requests ?? 0)
            }
        }
        .buttonStyle(.plain).help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier("agent-compact-count")
    }
}

struct AgentCompactView: View {
    @ObservedObject private var manager = AgentManager.shared
    var body: some View {
        HStack {
            AgentCompactLeadingView()
            Text(verbatim: manager.attentionCount > 0 ? L10n.text("New alerts") : L10n.text("Model requests"))
                .font(IslandTypography.metadata).lineLimit(1)
            Spacer(minLength: 8)
            AgentCompactCountView()
        }
    }
}

struct AgentExpandedView: View {
    @ObservedObject private var manager = AgentManager.shared
    var body: some View {
        HStack {
            AgentBrandIcon(provider: manager.provider)
            if let latest = manager.latestAlert ?? manager.recent.first {
                Text(verbatim: latest.detail).lineLimit(1)
                Spacer()
                Text(verbatim: latest.title)
            } else {
                Text(verbatim: manager.gatewayStatus)
            }
        }.font(IslandTypography.secondary)
    }
}

struct AgentFullExpandedView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.islandContentActive) private var active
    @ObservedObject private var manager = AgentManager.shared
    @ObservedObject private var alerts = AgentAlertSettings.shared
    @State private var panelID = UUID()
    @State private var section = AgentManager.Section.activity
    @State private var showAllSessions = false
    @State private var failedRow: AgentActivity.Identity?
    @State private var magpieFailed = false

    var body: some View {
        IslandReadingPage {
            HStack(spacing: 10) {
                IslandSegmentedPicker(title: L10n.text("Agent"), options: [.activity, .usage], selection: $section) {
                    L10n.text($0 == .usage ? "Usage today" : "Activity")
                }
                .fixedSize()
                .accessibilityIdentifier("agent-sections")
                Spacer(minLength: 0)
                if let issue = manager.listening ? alerts.attentionTitle : L10n.text("Event listener unavailable") {
                    Button(action: openSettings) {
                        statusLabel(issue, color: .orange)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(IslandButtonStyle(.quiet)).basicControlSize(.small)
                    .help("Agent settings")
                    .accessibilityIdentifier("agent-alert-issue")
                }
                IslandIconMenu(label: L10n.text("More options"), symbol: "ellipsis", identifier: "agent-menu",
                               module: .agent, items: [
                    IslandMenuItem(title: L10n.text("Open Magpie"), symbol: "arrow.up.right", action: openMagpie),
                    IslandMenuItem(title: L10n.text("Agent settings"), symbol: "gearshape", action: openSettings)
                ])
                .basicControlSize(.small)
            }
            .padding(.bottom, 10)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if magpieFailed { Text("Could not open Magpie.") }
                if section == .usage {
                    if let usage = manager.usage {
                        AgentUsageView(usage: usage, openMagpie: openMagpie)
                    } else if manager.activity != nil {
                        if manager.loadingUsage { ProgressView().controlSize(.small) }
                        else { Text("Usage unavailable") }
                    }
                } else {
                    activity(manager.overview)
                }
                if manager.activity == nil {
                    HStack {
                        Text(verbatim: manager.gatewayStatus)
                        if !manager.checking {
                            Button("Retry") { manager.refreshConnection() }
                                .buttonStyle(IslandButtonStyle(.secondary)).basicControlSize(.small)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .font(IslandTypography.secondary)
            .foregroundStyle(IslandPalette.secondary)
        }
        .onChange(of: active ? section : nil, initial: true) { _, visible in
            manager.setPanel(visible, owner: panelID)
        }
        .onDisappear { manager.setPanel(nil, owner: panelID) }
    }

    private func openSettings() {
        SettingsNavigation.shared.selectedPane = .module(.agent)
        AppDelegate.showSettingsWindow(fromIsland: state)
    }

    private func openMagpie() {
        guard let url = AgentAlertSettings.application else {
            magpieFailed = true
            return
        }
        state.openExternalApplication(at: url, for: .agent, isCurrent: { manager.isEnabled }) {
            magpieFailed = !$0
        }
    }

    @ViewBuilder private func activity(_ overview: AgentActivity) -> some View {
        if !overview.alerts.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label("New alerts", systemImage: "bell.badge.fill")
                    .foregroundStyle(IslandPalette.attention)
                    .font(IslandTypography.secondary)
                ForEach(overview.alerts) { row($0, alert: true) }
            }
        }
        let preview = overview.preview
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                IslandSectionHeading(title: Text("Sessions"))
                if let snapshot = manager.activity {
                    Text(verbatim: L10n.format("%d active requests", snapshot.requests))
                    if snapshot.waiting > 0 {
                        Text(verbatim: L10n.format("%d queued", snapshot.waiting))
                    }
                    if overview.unassociated > 0 && !manager.loadingSessions && !manager.loadingUsage {
                        Text(verbatim: L10n.format("%d unlinked", overview.unassociated))
                            .help("Magpie has not identified a session for these requests.")
                    }
                }
                Spacer(minLength: 0)
                if overview.rows.count > preview.count {
                    Button(showAllSessions ? L10n.text("Show less") : L10n.format("Show all (%d)", overview.rows.count)) {
                        showAllSessions.toggle()
                    }
                    .buttonStyle(IslandButtonStyle(.quiet)).basicControlSize(.small)
                }
            }
            .font(IslandTypography.metadata)
            .frame(minHeight: 24)
            if !overview.rows.isEmpty {
                ForEach(showAllSessions ? overview.rows : preview) { row($0) }
            } else if overview.alerts.isEmpty {
                if manager.loadingSessions || manager.loadingUsage {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 48)
                } else if manager.activity != nil {
                    let waiting = (manager.activity?.requests ?? 0) > 0
                    Text(verbatim: L10n.text(waiting ? "Waiting for session details" : "No recent sessions"))
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
            }
        }
    }

    private func statusLabel(_ title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(verbatim: title).lineLimit(1)
        }
        .font(IslandTypography.metadata)
    }

    @ViewBuilder private func row(_ item: AgentActivity.Row, alert: Bool = false) -> some View {
        let target = item.target
        let title = target.title ?? target.project ?? target.label
        let context = item.context
        let models = item.models.joined(separator: " · ")
        let description = [context, models].filter { !$0.isEmpty }.joined(separator: " · ")
        let label = HStack(spacing: 12) {
            AgentBrandIcon(client: target.client ?? MagpiePlugin.Client(target.provider), size: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(IslandPalette.primary).lineLimit(1).truncationMode(.middle)
                if !description.isEmpty {
                    Text(verbatim: description).font(IslandTypography.secondary)
                        .foregroundStyle(alert ? IslandPalette.attention : IslandPalette.secondary.color(for: appearance))
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            if item.count > 0 {
                let label = item.count == 1 ? L10n.text("Requesting") : L10n.format("%d active requests", item.count)
                statusLabel(label, color: .mint).fixedSize()
            } else if let timestamp = item.timestamp {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let age = context.date.timeIntervalSince(timestamp)
                    Text(verbatim: age < 60 ? L10n.text("Just now") : timestamp.formatted(
                        .relative(presentation: .numeric, unitsStyle: .abbreviated).locale(L10n.locale)))
                        .font(IslandTypography.metadata).monospacedDigit().fixedSize()
                }
            }
            if target.url != nil {
                Image(systemName: "arrow.up.right").font(IslandTypography.metadata)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(IslandPalette.attention.opacity(alert ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())

        if target.url != nil {
            Button {
                let opened = manager.open(item) { AgentNavigator().openSession($0, in: state) }
                failedRow = opened ? nil : item.id
            } label: { label }
            .buttonStyle(IslandButtonStyle(.row))
            .accessibilityHint("Open in ChatGPT")
            .help(item.help)
            if failedRow == item.id { AgentOpenFailure(session: target) }
        } else {
            label.help(item.help)
        }
    }

    @Environment(\.islandAppearance) private var appearance

    nonisolated static func elapsed(_ milliseconds: Int) -> String {
        let ms = max(0, milliseconds)
        if ms < 1_000 { return L10n.format("%d ms", ms) }
        if ms < 10_000 { return L10n.format("%.1f s", Double(ms) / 1_000) }
        let seconds = Int((Double(ms) / 1_000).rounded())
        if seconds < 60 { return L10n.format("%d s", seconds) }
        if seconds < 3600 { return L10n.format("%d min %d s", seconds / 60, seconds % 60) }
        return L10n.format("%d h %d min", seconds / 3600, seconds / 60 % 60)
    }
}

private extension AgentActivity.Row {
    var help: String {
        var lines = [target.title, target.project, target.id].compactMap { $0 }
        for model in details {
            lines.append(model.label)
            if let served = model.served {
                lines.append(L10n.format("Served model · %@", served))
            }
            if model.reusedEffort, let effort = model.effort {
                lines.append(L10n.format("Last confirmed reasoning level for this session and model · %@", effort))
            }
        }
        if let milliseconds { lines.append(L10n.format("Request duration · %@", AgentFullExpandedView.elapsed(milliseconds))) }
        if target.url != nil { lines.append(L10n.text("Open in ChatGPT")) }
        return lines.joined(separator: "\n")
    }
}
