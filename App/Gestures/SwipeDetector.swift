import AppKit
import SwiftUI

struct SwipeDetector: ViewModifier {
    let onSwipe: (SwipeDirection) -> Void
    var minimumDistance: CGFloat = 20
    var velocityThreshold: CGFloat = 100

    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: minimumDistance)
                .onEnded { value in
                    let horizontal = value.translation.width
                    let vertical = value.translation.height
                    let velocity = sqrt(
                        pow(value.velocity.width, 2) + pow(value.velocity.height, 2)
                    )

                    guard velocity > velocityThreshold else { return }

                    if abs(horizontal) > abs(vertical) {
                        onSwipe(horizontal > 0 ? .right : .left)
                    } else {
                        onSwipe(vertical > 0 ? .down : .up)
                    }
                }
        )
    }
}

extension View {
    func onSwipe(
        minimumDistance: CGFloat = 20,
        velocityThreshold: CGFloat = 100,
        perform action: @escaping (SwipeDirection) -> Void
    ) -> some View {
        modifier(SwipeDetector(
            onSwipe: action,
            minimumDistance: minimumDistance,
            velocityThreshold: velocityThreshold
        ))
    }

    func islandLocalGestures(_ enabled: Bool = true) -> some View {
        background(IslandLocalGestureArea(enabled: enabled))
    }
}

/// Only active controls report their hit areas, in their own window's surface.
private struct IslandLocalGestureArea: View {
    @Environment(\.islandContentActive) private var active
    @Environment(\.islandContentSelection) private var selection
    let enabled: Bool

    var body: some View {
        if enabled, active, selection != nil {
            GeometryReader { proxy in
                Color.clear.preference(key: IslandGestureRegions.self,
                                       value: [proxy.frame(in: .named(IslandGestureRegions.space))])
            }
            .allowsHitTesting(false)
        }
    }
}

/// A window-local snapshot for input only. Updating control frames must
/// not invalidate the SwiftUI layout that reported them.
final class IslandGestureRegions: PreferenceKey {
    var frames: [CGRect] = []

    static let space = "island-gesture-surface"
    static let defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }

    func ownsSurface(at point: CGPoint) -> Bool {
        !frames.contains { $0.contains(point) }
    }
}

// MARK: - Trackpad Two-Finger Swipe

struct TrackpadSwipeOverlay: NSViewRepresentable {
    let regions: IslandGestureRegions
    let frames: [CGRect]
    let selection: IslandContentSelection
    let canNavigate: () -> Bool
    let onSwipe: (SwipeDirection) -> Void

    func makeNSView(context: Context) -> TrackpadSwipeView { TrackpadSwipeView() }

    func updateNSView(_ view: TrackpadSwipeView, context: Context) {
        regions.frames = frames
        view.configure(self)
    }
}

final class TrackpadSwipeView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var input: TrackpadSwipeOverlay?
    private var scroll = IslandScrollGesture()
    private var generation = 0

    func configure(_ next: TrackpadSwipeOverlay) {
        if let input, next.selection != input.selection || !next.canNavigate() {
            generation += 1
            scroll.cancel()
        }
        input = next
    }

    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handleScroll(event)
                return event
            }
        } else if window == nil {
            removeMonitor()
        }
    }

    private func handleScroll(_ event: NSEvent) {
        guard let window, event.window == window,
              event.hasPreciseScrollingDeltas else { return }

        guard let input else { return }
        if event.phase.contains(.cancelled) { generation += 1 }
        let direction = scroll.consume(phase: event.phase, momentum: event.momentumPhase,
                                       timestamp: event.timestamp, dx: event.scrollingDeltaX,
                                       dy: event.scrollingDeltaY, canNavigate: input.canNavigate()) {
            let point = convert(event.locationInWindow, from: nil)
            return bounds.contains(point) && input.regions.ownsSurface(at: point)
        }
        guard let direction else { return }
        let ticket = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, self.generation == ticket, input.canNavigate() else { return }
            input.onSwipe(direction)
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        generation += 1
        scroll = IslandScrollGesture()
    }

    deinit {
        removeMonitor()
    }
}

/// A phased scroll keeps its owner through pauses and scroll boundaries.
/// Only devices without phases need a timeout to identify a new gesture.
struct IslandScrollGesture {
    private var lastTime: TimeInterval?
    private var ownsScroll = false
    private var horizontal = false
    private var displacement: CGFloat = 0
    private var travelX: CGFloat = 0
    private var travelY: CGFloat = 0

    mutating func cancel() { ownsScroll = false }

    mutating func consume(phase: NSEvent.Phase, momentum: NSEvent.Phase, timestamp: TimeInterval,
                          dx: CGFloat, dy: CGFloat, canNavigate: Bool,
                          startsOnSurface: () -> Bool) -> SwipeDirection? {
        guard momentum.isEmpty else { return nil }
        if phase.contains(.cancelled) || phase.contains(.ended) {
            cancel()
            return nil
        }
        let startsWithoutPhase = phase.isEmpty && (lastTime.map { timestamp - $0 > 0.35 } ?? true)
        if phase.contains(.began) || startsWithoutPhase {
            self = IslandScrollGesture()
            ownsScroll = canNavigate && startsOnSurface()
        }
        lastTime = timestamp
        if !canNavigate { cancel() }
        guard ownsScroll else { return nil }

        displacement += dx
        travelX += abs(dx)
        travelY += abs(dy)
        if !horizontal {
            if travelY >= 16, travelY > travelX * 1.35 {
                cancel()
                return nil
            }
            horizontal = travelX >= 12 && travelX > travelY * 1.25
        }
        guard horizontal, abs(displacement) >= 22 else { return nil }
        cancel()
        return displacement < 0 ? .left : .right
    }
}
