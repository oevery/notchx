import AppKit
import SwiftUI
import Combine

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Container that keeps the hosting view centered horizontally and
/// pinned to the top, regardless of the container/window size.
/// Unlike autoresizingMask, this handles the 0-margin edge case correctly.
private final class CenteringContainerView: NSView {
    override func layout() {
        super.layout()
        guard let hostingView = subviews.first else { return }
        // Avoid invalidating a hosting view again during an unchanged layout pass.
        // AppKit coords: y=0 at bottom. Pin hosting view top to container top.
        let origin = NSPoint(
            x: (bounds.width - hostingView.frame.width) / 2,
            y: bounds.height - hostingView.frame.height
        )
        if hostingView.frame.origin != origin {
            hostingView.setFrameOrigin(origin)
        }
    }
}

/// Only changes to these inputs can require AppKit window work.
struct IslandWindowPreferences: Equatable {
    let display: String
    let allSpaces: Bool
    let screenRecordings: Bool
    let hideOnFullscreen: Bool
    let shelfDrag: Bool
    let compactSize: CGSize
    let hideSideSlots: Bool

    @MainActor init(_ state: AppState) {
        display = state.displayIdentifier
        allSpaces = state.showOnAllSpaces
        screenRecordings = state.showInScreenRecordings
        hideOnFullscreen = state.hideOnFullscreen
        shelfDrag = state.shelfEnabled && state.shelfExpandOnDragApproach
        compactSize = CGSize(width: state.compactIslandWidth, height: state.compactIslandHeight)
        hideSideSlots = state.hideSideSlots
    }
}

@MainActor
final class IslandWindowController {
    private lazy var notices = NotificationPanelController(state: appState) { [weak self] in
        guard let self else { return nil }
        let visible = inputPanels
        let location = pointerSource().location
        return visible.first { $0.viewport.screen.frame.contains(location) } ?? visible.first
    }
    private var panels: [String: IslandPanel] = [:]
    /// Screens currently hidden because a fullscreen app is covering them.
    private var hiddenForFullscreen: Set<String> = []
    private let appState: AppState
    private let shelf: ShelfStore?
    private var screenObserver: Any?
    private var activeSpaceObserver: Any?
    private var fullscreenPollTimer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var isShowing = false
    private var shelfDragMonitor: ShelfDragApproachMonitor?
    private let pointerSource: () -> IslandPointerSnapshot
    private let panelIsOnActiveSpace: @MainActor (NSWindow) -> Bool
    private var lastPointerSample: IslandPointerSnapshot?
    private var localPointerMonitor: Any?
    private var globalPointerMonitor: Any?
    private var pointerTimer: Timer?
    private var pendingPointerSample: DispatchWorkItem?

    convenience init() {
        self.init(appState: .shared)
    }

    init(appState: AppState, shelf: ShelfStore? = nil,
         pointerSource: @escaping () -> IslandPointerSnapshot = { .live },
         panelIsOnActiveSpace: @escaping @MainActor (NSWindow) -> Bool = { $0.isOnActiveSpace }) {
        self.appState = appState
        self.shelf = shelf
        self.pointerSource = pointerSource
        self.panelIsOnActiveSpace = panelIsOnActiveSpace
    }

    /// The actual AppKit windows, also used to verify viewport behavior.
    var windows: [IslandPanel] { Array(panels.values) }

    func showIsland() {
        guard !isShowing else { return }
        isShowing = true
        appState.notificationPanel = notices
        setupDidChangeStateHook()
        syncPanels()

        observeScreenChanges()
        observeSettingsChanges()
        observeCompactLayoutChanges()
        observeFullscreenChanges()
    }

    func hideIsland() {
        isShowing = false
        notices.close()
        appState.notificationPanel = nil
        shelfDragMonitor?.stop()
        appState.cancelShelfDragPresentation()
        for panel in panels.values {
            panel.viewport.setActive(false, in: appState)
            panel.orderOut(nil)
        }
        stopPointerMonitoring()
        stopObserving()
        appState.suppressDismissScheduling = false
        appState.didChangeState = nil
        appState.surfaceMotionBegan = nil
        appState.surfaceMotionSettled = nil
    }

    // MARK: - Panel lifecycle

    private func syncPanels() {
        guard isShowing else { return }
        let targets = targetScreens()
        let targetIDs = Set(targets.compactMap { ScreenDetector.displayIDString(for: $0) })

        for (id, panel) in panels where !targetIDs.contains(id) {
            panels.removeValue(forKey: id)
            hiddenForFullscreen.remove(id)
            panel.viewport.setActive(false, in: appState)
            panel.orderOut(nil)
            panel.contentView = nil
        }

        for screen in targets {
            guard let id = ScreenDetector.displayIDString(for: screen) else { continue }
            let geometry = IslandScreenGeometry(screen: screen)
            let panel = panels[id] ?? makePanel(geometry: geometry)
            panels[id] = panel
            panel.viewport.updateScreen(geometry)
            panel.setVisibleInScreenRecordings(appState.showInScreenRecordings)
            panel.setVisibleOnAllSpaces(appState.showOnAllSpaces)
            applyFrame(to: panel, reserving: needsReservedViewport || panel.viewport.hasPendingLayout(for: appState))
            if !hiddenForFullscreen.contains(id) { panel.orderFrontRegardless() }
        }
        appState.updateDisplayTargets(targets.map { IslandScreenGeometry(screen: $0) })
        notices.applyVisibilityPreferences()
        updateFullscreenVisibility()
    }

    // MARK: - Central pointer input

    private var inputPanels: [IslandPanel] {
        guard isShowing else { return [] }
        return panels.values.filter { $0.viewport.isActive && $0.isVisible && panelIsOnActiveSpace($0) }
    }

    func pointerRegions() -> [IslandPointerRegion] {
        inputPanels.compactMap { $0.viewport.pointerRegion }
    }

    private func updatePointerMonitoring() {
        guard !pointerRegions().isEmpty else { stopPointerMonitoring(); return }
        updateShelfDragMonitoring()
        appState.pointerSamplingRequested = { [weak self] in self?.requestPointerSample() }
        appState.pointerMovementResetRequested = { [weak self] in
            guard let self else { return }
            // Movement before the outgoing click must not rearm the resulting
            // collapse when that event's deferred sample is finally delivered.
            self.lastPointerSample = self.pointerSource()
        }
        if localPointerMonitor == nil {
            let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged]
            globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                MainActor.assumeIsolated { self?.receivePointerEvent(event.type) }
            }
            localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                if event.type == .leftMouseDown, let self,
                   self.inputPanels.contains(where: { $0 === event.window }) {
                    // Cancel before deferred pointer sampling and native button tracking.
                    if let owner = self.appState.hudViewportID, let panel = event.window as? IslandPanel,
                       owner != panel.viewport.owner {
                        self.appState.notificationFeed?.endBanner()
                    }
                    self.appState.beginIslandPress()
                }
                self?.receivePointerEvent(event.type)
                return event
            }
        }
        // Sample outside AppKit/SwiftUI layout and native event dispatch.
        requestPointerSample()
    }

    private func receivePointerEvent(_ type: NSEvent.EventType) {
        // Preserve drag boundaries even when multiple moves are coalesced.
        if type == .leftMouseDown || type == .leftMouseUp { shelfDragMonitor?.handleMouseEvent(type) }
        requestPointerSample()
    }

    private func requestPointerSample() {
        guard isShowing, pendingPointerSample == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingPointerSample = nil
            self.samplePointer()
        }
        pendingPointerSample = work
        DispatchQueue.main.async(execute: work)
    }

    /// Also callable after geometry/visibility changes and by deterministic
    /// input-boundary tests; physical input is read exactly once per sample.
    func samplePointer() {
        let regions = pointerRegions()
        guard !regions.isEmpty else { stopPointerMonitoring(); return }
        let sample = pointerSource()
        let moved = lastPointerSample.map { $0.location != sample.location } ?? false
        lastPointerSample = sample
        appState.setIslandVisible(true)
        shelfDragMonitor?.poll(snapshot: sample)
        let hit = IslandPointerRegion.hit(at: sample.location, regions: regions, keepingHover: appState.isHovering)
        if let owner = appState.hudViewportID, let hit, !sample.leftButtonDown,
           !inputPanels.contains(where: { $0.viewport.owner == owner && $0.viewport.screen.frame == hit.screenFrame }) {
            appState.notificationFeed?.endBanner()
        }
        appState.handlePointerSample(hovering: hit != nil, moved: moved, leftButtonDown: sample.leftButtonDown,
                                     overNotch: hit?.hasNotch == true)
        let interval = sample.pressedButtons != 0 || appState.isSurfaceMotionActive ? 0.05 : (hit != nil ? 0.25 : 0.5)
        if pointerTimer?.timeInterval != interval {
            pointerTimer?.invalidate()
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.samplePointer() }
            }
            timer.tolerance = interval * 0.2
            pointerTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func stopPointerMonitoring() {
        pendingPointerSample?.cancel()
        pendingPointerSample = nil
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
        if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
        localPointerMonitor = nil
        globalPointerMonitor = nil
        pointerTimer?.invalidate()
        pointerTimer = nil
        lastPointerSample = nil
        shelfDragMonitor?.stop()
        appState.cancelShelfDragPresentation()
        appState.pointerSamplingRequested = nil
        appState.pointerMovementResetRequested = nil
        appState.setIslandVisible(false)
    }

    private func updateShelfDragMonitoring() {
        guard isShowing, appState.shelfEnabled, appState.shelfExpandOnDragApproach else {
            shelfDragMonitor?.stop()
            return
        }
        if shelfDragMonitor == nil {
            shelfDragMonitor = ShelfDragApproachMonitor(appState: appState) { [weak self] keepingPresentation in
                self?.shelfDragApproachFrames(keepingPresentation: keepingPresentation) ?? []
            }
        }
        shelfDragMonitor?.start()
    }

    func shelfDragApproachFrames(keepingPresentation: Bool) -> [NSRect] {
        inputPanels.compactMap { panel in
            let layout = panel.viewport.layout(for: appState)
            return panel.viewport.shelfApproachFrame(for: layout, keepingPresentation: keepingPresentation)
        }
    }

    private func makePanel(geometry: IslandScreenGeometry) -> IslandPanel {
        let panel = IslandPanel(geometry: geometry)
        let maxSize = panel.viewport.layout(for: appState).hostingSize
        let hostingView = FirstMouseHostingView(
            rootView: IslandContainerView(viewport: panel.viewport, shelf: shelf)
                .environmentObject(appState)
                .notchXLocalized()
        )
        // AppKit owns this frame. Intrinsic/minimum sizing must not move the
        // panel or center a larger SwiftUI surface above its viewport.
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(x: 0, y: 0, width: maxSize.width, height: maxSize.height)
        hostingView.autoresizingMask = [] // Capacity and top anchoring are managed below.

        let containerView = CenteringContainerView()
        containerView.addSubview(hostingView)
        panel.contentView = containerView

        return panel
    }

    /// The set of screens the island should currently be visible on,
    /// derived from the user's display setting.
    private func targetScreens() -> [NSScreen] {
        let id = appState.displayIdentifier

        if id == ScreenDetector.allDisplaysIdentifier {
            return NSScreen.screens
        }

        if !id.isEmpty, let chosen = ScreenDetector.screen(withIDString: id) {
            return [chosen]
        }

        // Automatic: cursor screen → primary → first connected.
        let fallback = ScreenDetector.activeScreen
            ?? ScreenDetector.primaryScreen
            ?? NSScreen.screens.first
        return fallback.map { [$0] } ?? []
    }

    // MARK: - Positioning

    private func applyFrame(to panel: IslandPanel, reserving: Bool = false) {
        let layout = panel.viewport.layout(for: appState)
        if let hosting = panel.contentView?.subviews.first {
            let maximum = layout.hostingSize
            let capacity = CGSize(width: max(hosting.frame.width, maximum.width),
                                  height: max(hosting.frame.height, maximum.height))
            if hosting.frame.size != capacity { hosting.setFrameSize(capacity) }
        }
        let frame = panel.viewport.windowFrame(for: layout, reserving: reserving ? panel.frame.size : nil)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        // Growing the hosting capacity also needs repositioning when the
        // native viewport itself has not changed. Keep both top edges aligned.
        panel.contentView?.needsLayout = true
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    private var needsReservedViewport: Bool { appState.isSurfaceMotionActive || appState.suppressDismissScheduling }

    // MARK: - Surface motion

    private func setupDidChangeStateHook() {
        // Reserve the viewport synchronously, before SwiftUI starts drawing an
        // expanded surface. A reversal must never crop the animation in flight.
        appState.didChangeState = { [weak self] _, _ in self?.prepareSurfaceMotion() }
        appState.surfaceMotionBegan = { [weak self] in self?.prepareSurfaceMotion() }
        appState.surfaceMotionSettled = { [weak self] in self?.finishSurfaceMotion() }
    }

    private func prepareSurfaceMotion() {
        guard isShowing else { return }
        let moving = panels.values.filter { panel in
            let viewport = panel.viewport
            guard viewport.isActive else { return false }
            return viewport.settledSize != viewport.layout(for: appState).windowSize
        }
        // A reversal can return to the settled frame before SwiftUI draws an
        // intermediate state. In that case there will be no completion callback.
        guard !moving.isEmpty || appState.isSurfaceMotionActive else {
            if appState.suppressDismissScheduling { finishSurfaceMotion() }
            return
        }
        appState.suppressDismissScheduling = true
        appState.cancelAutoDismiss()
        appState.cancelFullExpandedDismiss()
        for panel in moving { applyFrame(to: panel, reserving: true) }
    }

    private func finishSurfaceMotion() {
        guard isShowing, !appState.isSurfaceMotionActive,
              !panels.values.contains(where: { $0.viewport.hasPendingLayout(for: appState) }) else { return }
        appState.suppressDismissScheduling = false
        for panel in panels.values where panel.viewport.isActive {
            applyFrame(to: panel)
            panel.contentView?.subviews.forEach { $0.updateTrackingAreas() }
        }
        requestPointerSample()
    }

    // MARK: - Compact layout changes

    private func observeCompactLayoutChanges() {
        appState.$compactPresentationModule
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateCompactFrameIfNeeded()
            }
            .store(in: &cancellables)
        appState.$isKeyboardCleaningActive
            .removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateFullscreenVisibility() }
            .store(in: &cancellables)
    }

    private func updateCompactFrameIfNeeded() {
        guard appState.currentState == .compact else { return }
        // Media notifications can arrive during collapse. Only the surface's
        // completion callback is allowed to shrink this viewport.
        prepareSurfaceMotion()
    }

    // MARK: - Screen & Settings

    private func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncPanels()
            }
        }
    }

    private func observeSettingsChanges() {
        var previous = IslandWindowPreferences(appState)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: appState.modulePreferenceStore)
            .debounce(for: .milliseconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, isShowing else { return }
                let next = IslandWindowPreferences(appState)
                guard previous != next else { return }
                defer { previous = next }
                if previous.display != next.display {
                    syncPanels()
                    return
                }
                if previous.allSpaces != next.allSpaces {
                    for panel in panels.values { panel.setVisibleOnAllSpaces(next.allSpaces) }
                }
                if previous.screenRecordings != next.screenRecordings {
                    for panel in panels.values { panel.setVisibleInScreenRecordings(next.screenRecordings) }
                }
                if previous.screenRecordings != next.screenRecordings || previous.allSpaces != next.allSpaces {
                    notices.applyVisibilityPreferences()
                }
                if previous.shelfDrag != next.shelfDrag { updateShelfDragMonitoring() }
                if previous.compactSize != next.compactSize || previous.hideSideSlots != next.hideSideSlots {
                    updateCompactFrameIfNeeded()
                }
                if previous.hideOnFullscreen != next.hideOnFullscreen { updateFullscreenVisibility() }
            }
            .store(in: &cancellables)
    }

    // MARK: - Fullscreen hiding
    //
    // When the user opts in via Settings we hide each panel individually
    // while a non-NotchX window exactly covers its screen (the classic
    // signature of a native macOS fullscreen app). Each screen is evaluated
    // independently so an external monitor running fullscreen video doesn't
    // pull down the island on the MacBook's built-in display.

    private func observeFullscreenChanges() {
        // activeSpaceDidChange fires when the user enters/exits fullscreen
        // (each fullscreen app gets its own space) or switches spaces.
        activeSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateFullscreenVisibility()
            }
        }

        // Low-frequency safety net: some fullscreen transitions (e.g. the
        // native video player going fullscreen in-place) don't always fire
        // a space change notification, so re-check every 2s while the
        // controller is alive. The check is cheap (CGWindowListCopyWindowInfo
        // with bounds only) and only runs as long as the app is up.
        fullscreenPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateFullscreenVisibility()
            }
        }
    }

    private func updateFullscreenVisibility() {
        guard isShowing else { return }
        let shouldConsider = appState.hideOnFullscreen && !appState.isKeyboardCleaningActive
        let windowBounds = shouldConsider ? Self.normalWindowBounds() : []

        for (id, panel) in panels {
            guard let display = CGDirectDisplayID(id) else { continue }

            let wasHidden = hiddenForFullscreen.contains(id)
            let fullscreen = shouldConsider && Self.isFullscreenWindowPresent(on: CGDisplayBounds(display), windows: windowBounds)

            if fullscreen && !wasHidden {
                hiddenForFullscreen.insert(id)
                panel.orderOut(nil)
            } else if !fullscreen && wasHidden {
                hiddenForFullscreen.remove(id)
                panel.orderFrontRegardless()
            }
            let active = !fullscreen && panel.isVisible && panelIsOnActiveSpace(panel)
            if active != panel.viewport.isActive {
                panel.viewport.setActive(active, in: appState)
                if active { applyFrame(to: panel, reserving: needsReservedViewport) }
            }
        }
        if let owner = appState.hudViewportID, !inputPanels.contains(where: { $0.viewport.owner == owner }) {
            appState.notificationFeed?.endBanner()
        }
        notices.checkAnchor()
        if appState.suppressDismissScheduling { finishSurfaceMotion() }
        updatePointerMonitoring()
    }

    private static func normalWindowBounds() -> [CGRect] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let ourPID = Int(ProcessInfo.processInfo.processIdentifier)
        return info.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? Int != ourPID,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any] else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
    }

    // Both rectangles use the global Core Graphics origin at the main display's top left.
    static func isFullscreenWindowPresent(on display: CGRect, windows: [CGRect]) -> Bool {
        windows.contains { window in
            abs(window.minX - display.minX) < 1.5 && abs(window.minY - display.minY) < 1.5
                && abs(window.width - display.width) < 1.5 && abs(window.height - display.height) < 1.5
        }
    }

    private func stopObserving() {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        screenObserver = nil
        if let observer = activeSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        activeSpaceObserver = nil
        fullscreenPollTimer?.invalidate()
        fullscreenPollTimer = nil
        cancellables.removeAll()
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let activeSpaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(activeSpaceObserver) }
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
        if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
        pendingPointerSample?.cancel()
        pointerTimer?.invalidate()
        fullscreenPollTimer?.invalidate()
    }
}
