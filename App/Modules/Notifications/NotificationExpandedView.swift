import SwiftUI
import AppKit

struct NotificationExpandedView: View {
    @ObservedObject var manager: NotificationManager
    @EnvironmentObject private var state: AppState
    @Environment(\.islandPresentationState) private var presentation
    @State private var category: NoticeCategory?
    @State private var pendingClear: Set<String> = []
    @State private var reading: Set<String>?
    @State private var headerHeight: CGFloat = 36
    @FocusState private var focused: String?
    @State private var headerFocus: UUID?

    var body: some View {
        if (presentation ?? state.currentState) == .fullExpanded {
            history
        } else if let item = manager.presented {
            NotificationBanner(manager: manager, itemID: item.id, sample: nil, style: .integrated,
                               hover: { _ in }, dismiss: { manager.endBanner() })
                .id(item.id)
        }
    }

    private var history: some View {
        let items = manager.recentNotifications.filter { category == nil || $0.category == category }
        let ids = items.map(\.id)
        let visible = items.filter { reading?.contains($0.id) ?? true }
        let categories = NoticeCategory.allCases.filter { kind in
            manager.recentNotifications.contains { $0.category == kind }
        }
        return GeometryReader { geometry in
            let footerHeight: CGFloat = items.isEmpty && pendingClear.isEmpty ? 0 : 32
            let combined = geometry.size.height < headerHeight + footerHeight + FullExpandedLayout.minimumReadingHeight
            ScrollViewReader { scroll in
                let header = HStack(spacing: 8) {
                    Text(L10n.format("%d records", items.count)).font(IslandTypography.secondary)
                    if categories.count > 1 || category != nil {
                        let options: [NoticeCategory?] = [nil] + categories.map { Optional($0) }
                        IslandMenuButton(label: L10n.text("Source"), title: category?.title ?? L10n.text("All"),
                            module: .notifications, items: options.map { option in
                                IslandMenuItem(title: option?.title ?? L10n.text("All"), isSelected: category == option) {
                                    category = option
                                    pendingClear = []
                                    reading = nil
                                    scroll.scrollTo("feed-top", anchor: .top)
                                }
                            }).fixedSize()
                    }
                    if items.count > visible.count {
                        Button(L10n.format("↑ %d new", items.count - visible.count)) {
                            reading = nil
                            scroll.scrollTo("feed-top", anchor: .top)
                        }
                    }
                    Spacer(minLength: 0)
                    NotificationAlertControls(manager: manager, focusRequest: headerFocus)
                }
                .padding(.bottom, 6)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { headerHeight = $0 }
                VStack(spacing: 0) {
                    if !combined { header }
                    StableScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: 1).id("feed-top")
                            if combined { header }
                            if items.isEmpty {
                                empty.frame(minHeight: max(0, geometry.size.height - headerHeight - footerHeight))
                            }
                            ForEach(visible) { item in
                                NotificationRecord(item: manager.displayNotification(item), manager: manager,
                                    focused: focused == item.id, clear: { remove(item.id, ids: visible.map(\.id)) })
                                    .focused($focused, equals: item.id)
                                    .onKeyPress(.upArrow) { move(-1, item.id, visible); return .handled }
                                    .onKeyPress(.downArrow) { move(1, item.id, visible); return .handled }
                            }
                            if combined && footerHeight > 0 { footer(items) }
                        }
                    }
                    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 4 } action: { _, away in
                        reading = away ? Set(ids) : nil
                    }
                    if !combined && footerHeight > 0 { footer(items) }
                }
                .onChange(of: ids) { _, _ in
                    if visible.isEmpty { reading = nil }
                    pendingClear.formIntersection(ids)
                    if items.isEmpty { category = nil }
                }
                .onChange(of: focused) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
            }
        }
        .buttonStyle(IslandButtonStyle())
        .basicControlSize(.small)
        .islandTransientInteraction(isPresented: Binding(get: { !pendingClear.isEmpty },
            set: { if !$0 { pendingClear = [] } }), module: .notifications)
        .onKeyPress(.escape) {
            guard !pendingClear.isEmpty else { return .ignored }
            pendingClear = []
            return .handled
        }
    }

    private var empty: some View {
        let disabled = NoticeEvent.Kind.allCases.allSatisfy { manager.preferences.delivery(for: $0) == .off }
        return VStack {
            IslandEmptyState(icon: "bell.slash", title: disabled ? Text("Sources disabled") : Text("No Notifications"),
                subtitle: disabled ? nil : Text("NotchX alerts will appear here"), fillsAvailableSpace: false)
            if disabled {
                Button("Manage sources") {
                    SettingsNavigation.shared.selectedPane = .module(.notifications)
                    AppDelegate.showSettingsWindow(fromIsland: state)
                }
            }
        }
    }

    private func move(_ offset: Int, _ id: String, _ rows: [NoticeEvent]) {
        if let index = rows.firstIndex(where: { $0.id == id }), rows.indices.contains(index + offset) {
            focused = rows[index + offset].id
        }
    }

    private func remove(_ id: String, ids: [String]) {
        if let index = ids.firstIndex(of: id), focused == id {
            focused = ids.dropFirst(index + 1).first ?? ids.prefix(index).last
            if focused == nil { headerFocus = UUID() }
        }
        manager.clearNotification(id)
    }

    private func footer(_ items: [NoticeEvent]) -> some View {
        HStack {
            Spacer()
            if pendingClear.isEmpty {
                Button(category.map { L10n.format("Clear %@ records", $0.title) } ?? L10n.text("Clear island records")) {
                    pendingClear = Set(items.map(\.id))
                }
            } else {
                Text(L10n.format("Clear %d records from NotchX only?", pendingClear.count))
                Button("Cancel") { pendingClear = [] }
                Button("Clear", role: .destructive) {
                    manager.clearNotifications(pendingClear)
                    pendingClear = []
                }
            }
        }
        .font(IslandTypography.metadata)
        .frame(minHeight: 32)
    }
}

private struct NotificationRecord: View {
    let item: NoticePreview
    @ObservedObject var manager: NotificationManager
    let focused: Bool
    let clear: () -> Void
    @State private var hovered = false
    @State private var removing = false
    @GestureState private var offset: CGFloat = 0
    @Environment(\.islandMotion) private var motion

    private func open() {
        manager.activateNotification(item.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                NoticeLabel(item: item, size: 30, lines: 1, time: true, banner: false)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: open)
                HStack(spacing: 4) {
                    Button(action: open) { Image(systemName: "arrow.up.right").frame(width: 24, height: 24) }
                        .accessibilityLabel("Open source")
                    Button(action: clear) { Image(systemName: "xmark").frame(width: 24, height: 24) }
                        .accessibilityLabel("Clear this record")
                }
                .buttonStyle(.plain)
                .opacity(hovered || focused ? 1 : 0)
                .allowsHitTesting(hovered || focused)
            }
            if manager.failureID == item.id {
                if let session = item.session {
                    AgentOpenFailure(session: session)
                } else {
                    Text("Source unavailable or request ended").font(IslandTypography.metadata)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(.white.opacity(hovered || focused ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 10))
        .offset(x: motion.reduced ? 0 : offset)
        .background(alignment: offset > 0 ? .leading : .trailing) {
            if offset != 0 {
                Image(systemName: "xmark.circle.fill").opacity(abs(offset) >= 88 ? 1 : 0.5)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .focusable()
        .onKeyPress(.return) { open(); return .handled }
        .onKeyPress(.delete) { clear(); return .handled }
        .contextMenu {
            Button("Open source", action: open)
            Button("Clear this record", action: clear)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: item.title))
        .accessibilityAction(named: "Clear this record", clear)
        .accessibilityActions {
            Button("Open source", action: open)
        }
        .islandLocalGestures()
        .opacity(removing ? 0 : 1)
        .allowsHitTesting(!removing)
        .simultaneousGesture(DragGesture(minimumDistance: 8).updating($offset) { value, offset, _ in
            let delta = value.translation
            if abs(delta.width) > abs(delta.height) { offset = min(128, max(-128, delta.width)) }
        }.onEnded { value in
            let delta = value.translation
            guard !removing, abs(delta.width) > abs(delta.height), abs(delta.width) >= 88 else { return }
            withAnimation(motion.content, completionCriteria: .removed) {
                removing = true
            } completion: { clear() }
        })
    }
}

struct NoticeIcon: View {
    let item: NoticePreview
    let size: CGFloat
    let symbolSize: CGFloat

    var body: some View {
        if let session = item.session {
            AgentBrandIcon(client: session.client ?? MagpiePlugin.Client(session.provider), size: size)
        } else {
            Image(systemName: item.icon)
                .font(.system(size: symbolSize))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

struct NoticeLabel: View {
    let item: NoticePreview
    let size: CGFloat
    let lines: Int
    let time: Bool
    let banner: Bool

    var body: some View {
        HStack(spacing: 9) {
            NoticeIcon(item: item, size: size, symbolSize: size * 0.58)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: item.title).font(.system(size: banner ? 14 : 13, weight: .semibold)).lineLimit(1)
                    if item.title != item.source {
                        Text(verbatim: item.source).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if time {
                        Text(item.timestamp, style: .relative).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.font(IslandTypography.metadata)
                if !item.body.isEmpty && item.body != item.title {
                    Text(verbatim: item.body).font(.system(size: banner ? 13 : 12))
                        .foregroundStyle(.secondary).lineLimit(lines).multilineTextAlignment(.leading)
                }
            }
        }
    }
}

/// Temporary alert actions belong to the feed, including its empty state.
struct NotificationAlertControls: View {
    @ObservedObject var manager: NotificationManager
    var focusRequest: UUID? = nil
    @EnvironmentObject private var state: AppState
    var body: some View {
        TimelineView(.periodic(from: Date(), by: 60)) { _ in
            HStack(spacing: 10) {
                if !state.presentationPreferences[.notification].enabled {
                    Text("Automatic alerts off")
                    Button("Settings") {
                        SettingsNavigation.shared.selectedPane = .module(.notifications)
                        AppDelegate.showSettingsWindow(fromIsland: state)
                    }
                } else {
                    let pauseTitle = manager.alertsArePaused ? L10n.text("Change duration") : L10n.text("Pause alerts")
                    IslandMenuButton(label: pauseTitle, title: pauseTitle, identifier: "notification-pause-alerts",
                        module: .notifications, items: [
                            IslandMenuItem(title: L10n.text("30 minutes")) { manager.pauseAlerts(for: 1800) },
                            IslandMenuItem(title: L10n.text("1 hour")) { manager.pauseAlerts(for: 3600) }
                        ], focusRequest: focusRequest)
                    .islandInputChrome(insetsContent: false)
                    .fixedSize()
                    .help("Pausing stops automatic alerts; allowed items still appear in the feed.")
                    if manager.alertsArePaused {
                        if let until = manager.alertsPausedUntil {
                            Text(L10n.text("Alerts paused until"))
                            if Calendar.current.isDateInTomorrow(until) { Text("Tomorrow") }
                            Text(until, style: .time).monospacedDigit()
                        }
                        Button(L10n.text("Resume alerts")) { manager.pauseAlerts(for: nil) }
                            .buttonStyle(IslandButtonStyle(.secondary))
                            .accessibilityIdentifier("notification-resume-alerts")
                    }
                }
            }
            .font(IslandTypography.secondary)
            .basicControlSize(.small)
        }
    }
}
