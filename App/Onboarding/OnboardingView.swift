import AppKit
import SwiftUI

enum OnboardingLayout {
    static let windowSize = CGSize(width: 680, height: 560)
}

/// The window owns progress across close, minimize and localization changes.
@MainActor
final class OnboardingSession: ObservableObject {
    let reviewing: Bool
    @Published var showMenuIcon: Bool
    @Published var step = 0 {
        didSet { cancelHover() }
    }
    @Published var visible = false {
        didSet { if !visible { cancelHover() } }
    }
    @Published var notched = false
    @Published private(set) var page = DemoPage.compact
    private var pendingHover: Task<Void, Never>?

    func cancelHover() {
        pendingHover?.cancel()
        pendingHover = nil
    }

    func select(_ page: DemoPage) {
        cancelHover()
        self.page = page
    }

    func hover(_ entered: Bool, after delay: Double) {
        cancelHover()
        guard visible, step == 1, delay.isFinite, entered == (page == .compact) else { return }
        pendingHover = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.select(entered ? .home : .compact)
        }
    }

    init(reviewing: Bool, showMenuIcon: Bool) {
        self.reviewing = reviewing
        self.showMenuIcon = showMenuIcon
    }
}

struct OnboardingView: View {
    @ObservedObject var state: AppState
    @ObservedObject var session: OnboardingSession
    let finish: (Bool) -> Void

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Label("NotchX", systemImage: Constants.menuBarIconName).font(.title2.weight(.semibold))
                Spacer()
                LanguagePicker().frame(width: 240)
            }
            Spacer(minLength: 0)
            Group {
                switch session.step {
                case 0:
                    heading("Welcome to NotchX", "See music, battery and other activities at the top of your screen.")
                    IslandDemo(session: session, motion: state.motion, hoverDelay: state.hoverExpandDelay,
                               dismissDelay: state.expandedAutoDismissDelay)
                case 1:
                    heading("Use the island", "Hover to open Home when idle, or click the battery to see its details.")
                    IslandDemo(session: session, motion: state.motion, hoverDelay: state.hoverExpandDelay,
                               dismissDelay: state.expandedAutoDismissDelay)
                default:
                    if session.reviewing {
                        heading("Find NotchX", "Use the menu bar to open Home, jump to a module or manage modules.")
                        SettingGroup {
                            Label("Open Settings with the gear on the island or reopen NotchX from Applications.",
                                  systemImage: "gearshape")
                            Divider().padding(.vertical, 12)
                            Label("Choose which modules to enable and arrange your Home layout in Settings.",
                                  systemImage: "square.grid.2x2")
                        }
                    } else {
                        heading("Make NotchX yours", "NotchX runs in the background after setup.")
                        StartupOptions(showMenuIcon: $session.showMenuIcon)
                    }
                    Label("Grant access in Settings when you need a feature.", systemImage: "hand.raised")
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            Spacer(minLength: 0)
            Divider()
            footer
        }
        .padding(30)
        .frame(width: OnboardingLayout.windowSize.width, height: OnboardingLayout.windowSize.height)
        .notchXLocalized()
    }

    private func heading(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.body).foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if session.step > 0 {
                Button("Back") { session.step -= 1 }.accessibilityIdentifier("setup-back")
            } else if !session.reviewing {
                Button("Start Now") { finish(false) }.accessibilityIdentifier("setup-skip")
            }
            Spacer()
            if session.step < 2 {
                Button("Continue") { session.step += 1 }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("setup-next")
            } else {
                Button(LocalizedStringKey(session.reviewing ? "Open Settings" : "Finish and Open Settings")) { finish(true) }
                    .controlSize(.regular)
                    .accessibilityIdentifier("setup-settings")
                Button(LocalizedStringKey(session.reviewing ? "Done" : "Get Started")) { finish(false) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("setup-start")
            }
        }
        .controlSize(.large)
        .overlay {
            HStack(spacing: 7) {
                ForEach(0..<3) { index in
                    Capsule().fill(index == session.step ? Color.accentColor : Color.secondary.opacity(0.45))
                        .frame(width: index == session.step ? 16 : 7, height: 7)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(L10n.format("Step %d of 3", session.step + 1))
        }
    }
}

private struct StartupOptions: View {
    @Binding var showMenuIcon: Bool
    @ObservedObject private var login = LaunchAtLoginState.shared

    var body: some View {
        SettingGroup {
            SettingToggleRow(title: "Launch at login", isOn: Binding(
                get: { login.isEnabled }, set: { login.setEnabled($0) }), identifier: "setup-login")
            if let message = login.statusMessage {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            SettingRowDivider()
            SettingToggleRow(title: "Show menu bar icon",
                             description: "If hidden, use the gear on the island or reopen NotchX to reach Settings.",
                             isOn: $showMenuIcon, identifier: "setup-menu")
        }
        .multilineTextAlignment(.leading)
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
    }
}
