import AppKit
import Combine

struct IslandScreenGeometry: Equatable {
    let frame: NSRect
    let visibleFrame: NSRect
    let notch: NSRect?
    var hasNotch: Bool { notch != nil }

    init(frame: NSRect = .zero, visibleFrame: NSRect? = nil, notch: NSRect? = nil) {
        self.frame = frame
        self.visibleFrame = visibleFrame ?? frame
        self.notch = notch
    }

    @MainActor init(screen: NSScreen) {
        self.init(frame: screen.frame, visibleFrame: screen.visibleFrame, notch: ScreenDetector.notchRect(screen: screen))
    }

    func anchoredFrame(_ size: CGSize) -> NSRect {
        let anchor = notch ?? frame
        return NSRect(x: anchor.midX - size.width / 2, y: anchor.maxY - Constants.expandedTopInset - size.height,
                      width: size.width, height: size.height)
    }
}

/// Each native panel and its SwiftUI tree use this same display and measurement.
/// Navigation and module activity come from the shared host at layout time.
@MainActor
final class IslandViewport: ObservableObject {
    let owner = UUID()
    @Published private(set) var screen: IslandScreenGeometry
    @Published private var readingMeasurement: (selection: IslandContentSelection, size: CGSize)?
    @Published private(set) var isActive = true
    private(set) var activationID = UUID()
    private var hoverFrame: NSRect?
    private(set) var settledSize: CGSize?
    // A different window may finish before SwiftUI receives this window's new target.
    var renderedSize: CGSize?

    init(screen: IslandScreenGeometry = IslandScreenGeometry()) {
        self.screen = screen
    }

    func updateScreen(_ next: IslandScreenGeometry) {
        guard screen != next else { return }
        hoverFrame = nil
        screen = next
    }

    func setActive(_ active: Bool, in state: AppState) {
        guard active != isActive else { return }
        isActive = active
        if !active {
            activationID = UUID()
            hoverFrame = nil
            renderedSize = nil
            readingMeasurement = nil
            state.endShelfDragPresentation(owner: owner)
            state.removeSurfaceMotion(owner: owner)
        }
    }

    func handleShelfDrop(_ providers: [NSItemProvider], into shelf: ShelfStore, in state: AppState) -> Bool {
        guard isActive, state.shelfEnabled else { return false }
        let revision = state.presentationRevision
        let activation = activationID
        return shelf.handleDrop(providers: providers) { [weak self] added in
            guard added > 0, self?.activationID == activation, state.presentationRevision == revision else { return }
            state.presentShelfAfterDrop()
        }
    }

    func measureReadingArea(_ sections: [CGSize], for selection: IslandContentSelection, in state: AppState) {
        guard isActive else { return }
        let current = layout(for: state)
        guard current.selection == selection, current.currentState != .compact else { return }
        // Independent scroll views can finish a width change on different layout passes.
        let width = current.pageWidth
        var height: CGFloat = 0
        for section in sections where section.height != 0 {
            guard section.height > 0, abs(width - section.width) < 1 else { return }
            height += section.height
        }
        guard height.isFinite, height > 0 else { return }
        let next = CGSize(width: width, height: ceil(height))
        if current.readingSize != next { readingMeasurement = (selection, next) }
    }

    func hasPendingLayout(for state: AppState) -> Bool {
        guard isActive, let renderedSize else { return false }
        return renderedSize != layout(for: state).currentSize
    }

    func layout(for state: AppState) -> IslandLayout {
        let onAnotherDisplay = state.currentState == .expanded && state.hudViewportID.map { $0 != owner } == true
        return IslandLayout(currentState: onAnotherDisplay ? .compact : state.currentState, screen: screen,
                     compactIslandWidth: state.compactIslandWidth, compactIslandHeight: state.compactIslandHeight,
                     compactModule: state.compactPresentationModule, activeModule: state.activeModule,
                     tab: state.fullExpandedSelectedTab, hideSideSlots: state.hideSideSlots,
                     readingMeasurement: readingMeasurement)
    }

    /// Keep the old and target hit regions during motion, excluding the unused
    /// portion of the larger backing canvas. A settled frame replaces the union.
    func windowFrame(for layout: IslandLayout, reserving current: CGSize? = nil) -> NSRect {
        let target = screen.anchoredFrame(layout.windowSize)
        guard let current else {
            settledSize = target.size
            hoverFrame = target
            return target
        }
        hoverFrame = hoverFrame?.union(target) ?? target
        let capacity = layout.hostingSize
        return screen.anchoredFrame(CGSize(width: max(current.width, capacity.width),
                                           height: max(current.height, capacity.height)))
    }

    var pointerRegion: IslandPointerRegion? {
        guard isActive, let hoverFrame else { return nil }
        return IslandPointerRegion(frame: hoverFrame, screenFrame: screen.frame, hasNotch: screen.hasNotch)
    }

    func shelfApproachFrame(for layout: IslandLayout, keepingPresentation: Bool) -> NSRect? {
        guard isActive else { return nil }
        let compact = screen.anchoredFrame(layout.windowSize(for: .compact))
        var region = compact.insetBy(dx: -40, dy: -40).offsetBy(dx: 0, dy: -40)
        if keepingPresentation { region = region.union(screen.anchoredFrame(layout.currentSize)) }
        return region.intersection(screen.frame)
    }
}

extension IslandLayout {
    var hostingSize: CGSize {
        let full = windowSize(for: .fullExpanded)
        let expanded = windowSize(for: .expanded)
        let compact = windowSize(for: .compact)
        return CGSize(width: max(compact.width, full.width, expanded.width),
                      height: max(compact.height, full.height, expanded.height))
    }
}
