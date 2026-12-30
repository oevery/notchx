import Foundation

/// A temporary HUD covers the current selection. Replacing it never makes the
/// outgoing HUD a return target, and disabling the selection removes it underneath.
struct IslandNavigation: Equatable {
    struct HUD: Equatable {
        let module: ActiveModule
        let duration: TimeInterval
    }

    private(set) var selection: ActiveModule?
    private(set) var tab: FullExpandedTab = .home
    private var explicitlySelected = false
    var hud: HUD?

    var active: ActiveModule? { hud?.module ?? selection }
    var explicitSelection: ActiveModule? { explicitlySelected && hud == nil ? selection : nil }

    mutating func select(_ module: ActiveModule?, explicit: Bool) {
        if explicit { hud = nil }
        selection = module
        explicitlySelected = explicit
    }

    mutating func selectTab(_ target: FullExpandedTab) {
        tab = target
        hud = nil
        switch target {
        case .home: explicitlySelected = false
        case .module(let module): select(module, explicit: true)
        }
    }

    mutating func collapse() {
        hud = nil
        select(nil, explicit: false)
    }

    mutating func retainEnabled(_ enabled: Set<ModuleType>) {
        if case .builtIn(let module) = hud?.module, !enabled.contains(module) { hud = nil }
        if case .builtIn(let module) = selection, !enabled.contains(module) { select(nil, explicit: false) }
        if case .module(.builtIn(let module)) = tab, !enabled.contains(module) { tab = .home }
    }
}

extension AppState {
    private var agentActivitySummary: String? {
        if activityFacts.waitingSessionCount > 0 {
            return L10n.format("%d waiting", activityFacts.waitingSessionCount)
        }
        if activityFacts.runningSessionCount > 0 {
            return L10n.format("%d running", activityFacts.runningSessionCount)
        }
        return nil
    }

    func activitySummary(for module: ModuleType) -> String? {
        guard isModuleEnabled(module) else { return nil }
        switch module {
        case .agent: return agentActivitySummary
        case .nowPlaying where activityFacts.playing: return L10n.text("Playing")
        case .tools where isKeepAwakeActive: return ToolsManager.shared.awakeRemainingDescription
        case .teleprompter where TeleprompterManager.shared.isPlaying: return L10n.text("Playing")
        default: return nil
        }
    }

    func handleSurfaceTap() {
        guard canHandleIslandSurfaceGesture, currentState != .fullExpanded else { return }
        if currentState == .expanded, activeBuiltInModule == .notifications,
           let notification = NotificationManager.shared.latestNotification, notification.tapAction != nil {
            NotificationManager.shared.activateNotification(notification)
            return
        }
        activateIslandEntry()
    }

    /// The surface and hover use the displayed activity. Only a visible
    /// information control can opt into opening an idle module directly.
    func activateIslandEntry(tapped module: ModuleType? = nil) {
        guard currentState != .fullExpanded, !cancelledIslandPress, !isKeyboardCleaningActive else { return }
        if let module {
            guard currentState == .compact, compactPresentationModule == .builtIn(module),
                  isModuleEnabled(module) else { return }
        }
        if currentState == .expanded {
            fullyExpand()
            return
        }
        switch compactPresentationModule {
        case .builtIn(.agent):
            AgentManager.shared.showSessionList()
            presentFullExpandedModule(.agent)
        case .builtIn(.nowPlaying): presentNowPlaying()
        case .builtIn(.tools): presentFullExpandedModule(.tools)
        default:
            if module == .calendar { calendarManager.selectToday() }
            if let module { presentFullExpandedModule(module) }
            else { open() }
        }
    }

    func handleHorizontalSwipe(forward: Bool) {
        guard canHandleIslandSurfaceGesture else { return }
        switch currentState {
        case .fullExpanded: cycleModule(forward: forward)
        case .expanded where activeBuiltInModule == .nowPlaying:
            NowPlayingManager.shared.skipTrack(forward: forward)
        default: break
        }
    }
}
