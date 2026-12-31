import AppKit
import SwiftUI

/// Only an explicit permission action can request restoration after a TCC restart.
final class SettingsPermissionReturn {
    private let defaults: UserDefaults
    private let key = "settings.permissionReturn"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func begin(pane: SettingsPane, now: Date = Date()) {
        defaults.set(["pane": pane.id, "date": now.timeIntervalSince1970], forKey: key)
    }

    func take(now: Date = Date()) -> SettingsPane? {
        defer { cancel() }
        guard let saved = defaults.dictionary(forKey: key),
              let rawPane = saved["pane"] as? String,
              let timestamp = saved["date"] as? Double,
              (0...600).contains(now.timeIntervalSince1970 - timestamp) else { return nil }
        return SettingsPane(id: rawPane)
    }

    func cancel() { defaults.removeObject(forKey: key) }
}

enum SettingsTarget: Hashable {
    case location, bluetooth, calendarSources, weatherLocation, agentAlerts, engine, rule(UUID)

    var pane: SettingsPane {
        switch self {
        case .location, .bluetooth: .general
        case .calendarSources: .module(.calendar)
        case .weatherLocation: .module(.weather)
        case .agentAlerts: .module(.agent)
        case .engine, .rule: .automation
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    static let shared = SettingsNavigation()
    @Published private var pane: SettingsPane? = .general
    @Published private(set) var request = UUID()
    private(set) var target: SettingsTarget?
    private var editingRule = false
    private var deferred: (pane: SettingsPane?, target: SettingsTarget?)?

    var selectedPane: SettingsPane? {
        get { pane }
        set { select(newValue, target: nil) }
    }

    var calendarSourcesRequest: UUID? { target == .calendarSources ? request : nil }

    private func select(_ pane: SettingsPane?, target: SettingsTarget?) {
        // Changing the pane would destroy the sheet and its unsaved draft.
        if editingRule {
            deferred = (pane, target)
            return
        }
        self.target = target
        if self.pane != pane { self.pane = pane }
        request = UUID()
    }

    func show(_ destination: SettingsTarget) {
        select(destination.pane, target: destination)
    }

    func showCalendar(sources: Bool) {
        select(.module(.calendar), target: sources ? .calendarSources : nil)
    }

    func beginRuleEditing() { editingRule = true }

    func endRuleEditing() {
        editingRule = false
        guard let deferred else { return }
        self.deferred = nil
        select(deferred.pane, target: deferred.target)
    }
}

/// A target may live inside a nested ForEach. Scroll its actual native frame
/// once after layout, including when a disclosure has just expanded.
private struct SettingsAnchor: NSViewRepresentable {
    let request: UUID

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil, SettingsNavigation.shared.request == request else { return }
            view.window?.contentView?.layoutSubtreeIfNeeded()
            view.scrollToVisible(view.bounds.insetBy(dx: 0, dy: -8))
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

private struct SettingsDestination: ViewModifier {
    @ObservedObject private var navigation = SettingsNavigation.shared
    @State private var highlight: UUID?
    let target: SettingsTarget

    func body(content: Content) -> some View {
        content
            .background {
                if let highlight {
                    RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.13))
                        .background(SettingsAnchor(request: highlight).id(highlight))
                        .allowsHitTesting(false)
                }
            }
            .task(id: navigation.request) {
                guard navigation.target == target else { highlight = nil; return }
                highlight = navigation.request
                do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                highlight = nil
            }
    }
}

extension View {
    func settingsDestination(_ target: SettingsTarget) -> some View {
        modifier(SettingsDestination(target: target))
    }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = SettingsWindowController(appState: .shared)
    private let appState: AppState
    private let permissionReturn: SettingsPermissionReturn
    private var awaitingPermissionReturn = false
    private var handoff: (state: AppState, session: IslandPresentationHandoff)?

    init(appState: AppState) {
        self.appState = appState
        permissionReturn = SettingsPermissionReturn(defaults: appState.modulePreferenceStore)
        super.init(window: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(fromIsland appState: AppState? = nil, sourceWindow: NSWindow? = nil) {
        let context = appState.flatMap { IslandWindowContext(sourceWindow: sourceWindow, appState: $0) }
        if let appState {
            if let handoff, handoff.state !== appState {
                handoff.state.finishPresentationHandoff(handoff.session, outcome: .cancelled)
            }
            guard let session = appState.beginPresentationHandoff(.window, replacing: handoff?.session) else { return }
            handoff = (appState, session)
        }
        if window == nil {
            let root = SettingsView().environmentObject(self.appState).notchXLocalized()
            let window = NSWindow(contentViewController: NSHostingController(rootView: root))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 960, height: 680))
            window.minSize = NSSize(width: 800, height: 560)
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.delegate = self
            window.center()
            self.window = window
        }
        window?.title = L10n.text("NotchX Settings")
        if let window { window.minSize = IslandWindowPlacement.minimumFrameSize(for: window, contentMinimum: NSSize(width: 800, height: 560)) }
        if let window, let context {
            let frame = IslandWindowPlacement.frame(size: window.frame.size, savedFrame: window.frame,
                visibleFrame: context.screen.visibleFrame, islandFrame: context.islandFrame,
                minimumSize: window.minSize)
            window.setFrame(frame, display: false)
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func beginPermissionRequest() {
        guard window?.isVisible == true else { return }
        awaitingPermissionReturn = true
        permissionReturn.begin(pane: SettingsNavigation.shared.selectedPane ?? .general)
    }

    func restoreAfterPermissionReturn(isLaunching: Bool = false) {
        guard isLaunching || awaitingPermissionReturn else { return }
        awaitingPermissionReturn = false
        guard let pane = permissionReturn.take() else { return }
        // Keep the existing view tree (including its scroll position) on ordinary returns.
        if isLaunching { SettingsNavigation.shared.selectedPane = pane }
        show()
    }

    func windowWillClose(_ notification: Notification) {
        if let handoff { handoff.state.finishPresentationHandoff(handoff.session, outcome: .cancelled) }
        handoff = nil
        awaitingPermissionReturn = false
        permissionReturn.cancel()
    }
}
