import SwiftUI
import AppKit

// MARK: - Preference key for measuring text height

private struct TextHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - Scroll-wheel catcher
//
// Transparent NSView that claims hits ONLY for scroll-wheel events.
// Clicks and hovers pass straight through to the buttons layered above it.

struct TeleprompterScrollWheelCatcher: NSViewRepresentable {
    let onScroll: (CGFloat, Bool) -> Void   // (deltaY, hasPreciseScrollingDeltas)

    func makeNSView(context: Context) -> NSView {
        let view = _ScrollWheelNSView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? _ScrollWheelNSView)?.onScroll = onScroll
    }
}

private final class _ScrollWheelNSView: NSView {
    var onScroll: ((CGFloat, Bool) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event.scrollingDeltaY, event.hasPreciseScrollingDeltas)
    }

    /// Consume swipe gestures so Mission Control / Space switching never fires.
    override func swipe(with event: NSEvent) { /* swallow */ }
    override func beginGesture(with event: NSEvent) { /* swallow */ }
    override func endGesture(with event: NSEvent) { /* swallow */ }

    override func wantsScrollEventsForSwipeTracking(on axis: NSEvent.GestureAxis) -> Bool {
        return true
    }

    override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool {
        return true
    }

    /// Claim hits for the whole gesture family — not just `.scrollWheel`.
    /// When the user's scroll reaches a boundary, AppKit starts emitting
    /// `.swipe` / `.beginGesture` / `.endGesture` events as separate types.
    /// If we only claim `.scrollWheel`, those events slip through to the
    /// system gesture recognizer and switch Spaces.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = window?.currentEvent else { return nil }
        switch event.type {
        case .scrollWheel, .swipe, .beginGesture, .endGesture,
             .magnify, .rotate, .smartMagnify, .pressure, .gesture:
            let local = convert(point, from: superview)
            return bounds.contains(local) ? self : nil
        default:
            return nil
        }
    }
}

// MARK: - Scrolling text engine

struct TeleprompterScrollingTextView: View {
    @Environment(\.islandContentActive) private var contentActive
    let containerHeight: CGFloat

    @EnvironmentObject var appState: AppState
    @ObservedObject private var manager: TeleprompterManager
    @State private var offset: CGFloat = 0
    @State private var textHeight: CGFloat = 0
    @State private var scrollTimer: Timer?
    @State private var scrollGeneration = UUID()
    @State private var appliedNudge: CGFloat = 0
    @State private var appliedSeekID: UUID?
    @State private var paragraphTops: [CGFloat] = []

    init(containerHeight: CGFloat, manager: TeleprompterManager? = nil) {
        self.containerHeight = containerHeight
        self.manager = manager ?? .shared
    }

    private var maxOffset: CGFloat {
        textHeight
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width - (manager.showsReadingGuide ? 24 : 0)) * manager.columnWidth
            textBlock(width: width)
                .offset(y: -offset)
                .frame(width: geo.size.width, alignment: .top)
                .onChange(of: manager.seekRequest) { _, _ in applySeek() }
                .onChange(of: textHeight) { _, _ in applySeek() }
                .onAppear { updateParagraphLayout(width: width) }
                .onChange(of: width) { _, _ in updateParagraphLayout(width: width) }
                .onChange(of: manager.fontSize) { _, _ in updateParagraphLayout(width: width) }
                .onChange(of: manager.scriptText) { _, _ in updateParagraphLayout(width: width) }
        }
        .clipped()
        .mask(bottomFade)
        // Constrain hit-testing to the GeometryReader's rect and make the
        // text itself non-interactive. Without this, the scrolled text's
        // layout bounds (huge due to fixedSize + padding) can swallow clicks
        // destined for sibling chrome like the island's lock/settings buttons.
        .contentShape(Rectangle())
        .allowsHitTesting(false)
        .onPreferenceChange(TextHeightKey.self) { textHeight = $0 }
        .onChange(of: manager.isPlaying) { _, playing in
            playing ? startScrolling() : stopScrolling()
        }
        .onChange(of: appState.shouldReduceAnimations) { _, _ in
            guard manager.isPlaying else { return }
            startScrolling()
        }
        .onChange(of: manager.resetToken) { _, _ in
            stopScrolling()
            appliedNudge = manager.scrollNudge
            offset = 0
        }
        .onChange(of: manager.scriptText) { _, _ in
            offset = 0
            appliedNudge = manager.scrollNudge
        }
        .onChange(of: manager.scrollNudge) { _, total in
            guard contentActive else { return }
            let delta = total - appliedNudge
            appliedNudge = total
            offset = max(0, min(maxOffset, offset + delta))
            reportScrollPosition()
        }
        .onChange(of: contentActive) { _, active in
            if active {
                appliedNudge = manager.scrollNudge
                applySeek()
            }
            if active && manager.isPlaying { startScrolling() } else { stopScrolling() }
        }
        .onAppear {
            appliedNudge = manager.scrollNudge
            if manager.isPlaying { startScrolling() }
        }
        .onDisappear {
            stopScrolling()
            manager.captureClassicViewPosition()
        }
    }

    private func textBlock(width: CGFloat) -> some View {
        let frameAlign: Alignment = {
            switch manager.textAlignment {
            case .leading:  return .topLeading
            case .trailing: return .topTrailing
            default:        return .top
            }
        }()

        return Text(manager.wordTrackingDisplayText)
            .font(.system(size: manager.fontSize, weight: .regular))
            .foregroundStyle(IslandPalette.primary)
            .lineSpacing(manager.fontSize * 0.35)
            .multilineTextAlignment(manager.textAlignment)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: frameAlign)
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: TextHeightKey.self, value: g.size.height)
                }
            )
            .padding(.top, containerHeight * manager.readingGuidePosition)
            .padding(.bottom, containerHeight * (1 - manager.readingGuidePosition))
    }

    private var bottomFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.00),
                .init(color: .black.opacity(0.55), location: manager.readingGuidePosition * 0.75),
                .init(color: .black, location: manager.readingGuidePosition),
                .init(color: .black, location: 0.74),
                .init(color: .clear, location: 1.00)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func startScrolling() {
        stopScrolling()
        guard contentActive else { return }
        let generation = scrollGeneration
        let framesPerSecond: Double = appState.shouldReduceAnimations ? 24 : 30
        scrollTimer = Timer(timeInterval: 1.0 / framesPerSecond, repeats: true) { _ in
            Task { @MainActor in
                guard manager.isPlaying, contentActive, scrollGeneration == generation, maxOffset > 0 else { return }
                let delta = CGFloat(manager.scrollSpeed / framesPerSecond)
                let next = min(offset + delta, maxOffset)
                offset = next
                reportScrollPosition()
                if next >= maxOffset { manager.pause() }
            }
        }
        scrollTimer?.tolerance = 0.01
        if let scrollTimer { RunLoop.main.add(scrollTimer, forMode: .common) }
    }

    private func stopScrolling() {
        scrollGeneration = UUID()
        scrollTimer?.invalidate()
        scrollTimer = nil
    }

    private func applySeek() {
        let request = manager.seekRequest
        guard maxOffset > 0, !paragraphTops.isEmpty, manager.paragraphs.count == paragraphTops.count else { return }
        // A newly mounted window joins the live position. Older checkpoints
        // carry only overall progress, so keep that fallback when reflowing.
        let live = appliedSeekID == request.id || (appliedSeekID == nil && manager.isPlaying)
        let paragraph = live ? manager.classicParagraphOffset : request.displayOffset
        let fraction = live ? manager.classicParagraphFraction : request.paragraphFraction
        let progress = live ? manager.classicProgress : request.progress
        let index = manager.paragraphs.firstIndex { $0.id == paragraph }
        if let index, let fraction, progress != 1 {
            let start = paragraphTops[index]
            offset = min(maxOffset, start + paragraphHeight(at: index) * min(1, max(0, fraction)))
        } else if let progress {
            offset = maxOffset * progress
        } else if let index {
            offset = min(maxOffset, paragraphTops[index])
        } else {
            offset = 0
        }
        appliedSeekID = request.id
    }

    private func updateParagraphLayout(width: CGFloat) {
        guard width > 1 else { return }
        let positions = TeleprompterLineLayout.positions(forCharacterOffsets: manager.paragraphs.map(\.id),
            in: manager.wordTrackingDisplayText, width: width, fontSize: manager.fontSize,
            lineSpacing: manager.fontSize * 0.35, alignment: manager.textAlignment)
        paragraphTops = positions.map(\.top)
        applySeek()
    }

    private func paragraphHeight(at index: Int) -> CGFloat {
        let end = index + 1 < paragraphTops.count ? paragraphTops[index + 1] : maxOffset
        return max(1, end - paragraphTops[index])
    }

    private func reportScrollPosition() {
        guard contentActive, maxOffset > 0, appliedSeekID == manager.seekRequest.id,
              paragraphTops.count == manager.paragraphs.count else { return }
        let index = paragraphTops.lastIndex { $0 <= offset }
        manager.reportProgress(offset / maxOffset, paragraphOffset: index.map { manager.paragraphs[$0].id },
                               paragraphFraction: index.map { (offset - paragraphTops[$0]) / paragraphHeight(at: $0) })
    }
}

// MARK: - Compact expanded (408 × 88)

private struct TeleprompterExpandedInner: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var manager: TeleprompterManager

    var body: some View {
        HStack(spacing: 12) {
            Button { appState.fullyExpand() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 24, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("Open Teleprompter"))

            GeometryReader { geo in
                if manager.hasScript {
                    TeleprompterTextSurface(containerHeight: geo.size.height, manager: manager)
                } else {
                    TeleprompterEmptyState(manager: manager, compact: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if manager.hasScript {
                VStack(spacing: 8) {
                    iconButton("arrow.counterclockwise", size: 12) { manager.reset() }
                        .accessibilityLabel(L10n.text("Start Over"))
                    if manager.pendingResumePosition != nil && !manager.isFinished {
                        iconButton("arrow.up.left.and.arrow.down.right", size: 14, bold: true,
                                   annotationID: "teleprompter-show-recovery-control") { manager.play() }
                            .help("Continue Reading")
                            .accessibilityLabel(L10n.text("Continue Reading"))
                    } else if !manager.isFinished {
                        iconButton(
                            manager.isCountingDown ? "xmark" : manager.isPlaying ? "pause.fill" : "play.fill",
                            size: 14, bold: true,
                            annotationID: "teleprompter-play-control"
                        ) { manager.togglePlayPause() }
                        .accessibilityLabel(manager.playbackLabel)
                    }
                }
            }
        }
    }
}

// MARK: - Full expanded (658 × 180)

struct TeleprompterFullExpandedInner: View {
    @Environment(\.islandContentActive) private var contentActive
    @ObservedObject private var manager: TeleprompterManager
    private let editScript: @MainActor () -> Void

    init(manager: TeleprompterManager? = nil, editScript: @escaping @MainActor () -> Void = { TeleprompterScriptEditorWindowController.show() }) {
        self.manager = manager ?? .shared
        self.editScript = editScript
    }

    var body: some View {
        VStack(spacing: 6) {
            TeleprompterToolbar(manager: manager, editScript: editScript)
                .layoutPriority(1)
            GeometryReader { geo in
                ZStack {
                    if manager.hasScript {
                        TeleprompterTextSurface(containerHeight: geo.size.height, manager: manager)
                    } else {
                        TeleprompterEmptyState(manager: manager, editScript: editScript)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("teleprompter-reading-viewport")
            .background {
                GeometryReader { viewport in
                    let controls: CGFloat = viewport.size.width < 480 ? 68 : 38
                    let height = manager.hasScript ? controls + 5.6 * manager.fontSize : 130
                    Color.clear.islandReadingSize(CGSize(width: viewport.size.width, height: height))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if contentActive && manager.hasScript { ReaderKeyboardMonitor(manager: manager) }
        }
    }
}

private struct ReaderKeyboardMonitor: NSViewRepresentable {
    let manager: TeleprompterManager

    final class Monitor: NSView {
        var token: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Monitor {
        let view = Monitor()
        view.token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view] event in
            let handled = MainActor.assumeIsolated {
                guard let window = view?.window as? IslandPanel, event.window === window, window.isKeyWindow,
                      !(window.firstResponder is NSControl) else { return false }
                let modified = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
                guard let action = TeleprompterKeyboardAction.resolve(keyCode: event.keyCode, hasModifiers: modified,
                    isRepeat: event.isARepeat, isEditing: window.firstResponder is NSTextView) else { return false }
                manager.perform(action)
                return true
            }
            return handled ? nil : event
        }
        return view
    }

    func updateNSView(_ view: Monitor, context: Context) {}

    static func dismantleNSView(_ view: Monitor, coordinator: ()) {
        if let token = view.token { NSEvent.removeMonitor(token) }
    }
}

// MARK: - Shared helpers

struct TeleprompterEmptyState: View {
    @ObservedObject private var manager: TeleprompterManager
    @ObservedObject private var sessionStore: TeleprompterSessionStore
    private let compact: Bool
    private let editScript: @MainActor () -> Void

    init(manager: TeleprompterManager, compact: Bool = false,
         editScript: @escaping @MainActor () -> Void = { TeleprompterScriptEditorWindowController.show() }) {
        self.manager = manager
        self.sessionStore = manager.sessionStore
        self.compact = compact
        self.editScript = editScript
    }

    private var hasDraft: Bool {
        !(sessionStore.draft ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        if compact {
            scriptButton.buttonStyle(IslandButtonStyle()).font(IslandTypography.secondary).foregroundStyle(.primary)
        } else {
            VStack(spacing: 8) {
                Text(L10n.text(hasDraft ? "You have a saved draft" : "No script added yet"))
                    .font(.headline)
                    .accessibilityIdentifier("teleprompter-empty-title")
                Text(L10n.text(hasDraft
                               ? "Continue editing, then choose Done to start prompting."
                               : "Add or paste a script to start prompting."))
                    .font(IslandTypography.secondary)
                    .foregroundStyle(IslandPalette.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
                    .accessibilityIdentifier("teleprompter-empty-description")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { emptyActions }.fixedSize()
                    VStack(spacing: 6) { emptyActions }.fixedSize()
                }
                .font(.callout)
                .lineLimit(1)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("teleprompter-empty-state")
        }
    }

    @ViewBuilder
    private var emptyActions: some View {
        scriptButton.buttonStyle(IslandButtonStyle(.primary))
        TeleprompterReadingOptionsButton(manager: manager) {
            Text(L10n.text("Reading settings"))
        }
        .buttonStyle(IslandButtonStyle(.secondary))
        .dataAnnotationID("teleprompter-empty-settings-control")
    }

    private var scriptButton: some View {
        Button(action: editScript) {
            Label(L10n.text(hasDraft ? "Continue editing draft" : "Add script"),
                  systemImage: hasDraft ? "pencil" : "plus.circle")
        }
        .dataAnnotationID("teleprompter-edit-script-button")
    }
}

@ViewBuilder
private func iconButton(
    _ icon: String,
    size: CGFloat,
    bold: Bool = false,
    annotationID: String? = nil,
    action: @escaping () -> Void
) -> some View {
    let button = Button(action: action) {
        Image(systemName: icon)
            .font(.system(size: size, weight: bold ? .bold : .regular))
            .foregroundStyle(bold ? IslandPalette.primary : IslandPalette.secondary)
    }
    .buttonStyle(IslandButtonStyle())
    .hoverPointer()

    if let annotationID {
        button.dataAnnotationID(annotationID)
    } else {
        button
    }
}

private struct TeleprompterTextSurface: View {
    let containerHeight: CGFloat

    @ObservedObject private var manager: TeleprompterManager
    @ObservedObject private var speech: TeleprompterSpeechRecognizer

    init(containerHeight: CGFloat, manager: TeleprompterManager) {
        self.containerHeight = containerHeight
        self.manager = manager
        self.speech = manager.speechRecognizer
    }

    var body: some View {
        if let saved = manager.pendingResumePosition {
            VStack(spacing: 4) {
                if manager.isFinished {
                    Text(L10n.text("Finished")).font(.headline)
                } else if let index = manager.currentParagraphIndex {
                    Text(L10n.format("Last read: paragraph %d of %d · %d%%",
                                     index + 1, manager.paragraphs.count, Int(saved.progress * 100)))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let index = manager.currentParagraphIndex {
                    Text(verbatim: manager.paragraphs[index].title).font(.headline).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if manager.listeningMode == .wordTracking, let error = speech.error, !manager.isCountingDown {
            ScrollView {
                Text(verbatim: error).font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else {
            reader
                .opacity(manager.isCountingDown ? 0.55 : 1)
                .overlay {
                    if let seconds = manager.countdownValue {
                        Text(verbatim: String(seconds))
                            .font(.system(size: min(54, containerHeight * 0.55), weight: .bold, design: .rounded))
                            .monospacedDigit().shadow(radius: 3)
                            .accessibilityIdentifier("teleprompter-countdown")
                    } else if manager.isFinished {
                        Text(L10n.text("Finished")).font(.headline)
                            .padding(6).background(.black.opacity(0.8), in: Capsule())
                    }
                }
        }
    }

    private var reader: some View {
        Group {
            if manager.listeningMode == .wordTracking {
                TeleprompterWordTrackingTextView(containerHeight: containerHeight, manager: manager)
            } else {
                TeleprompterScrollingTextView(containerHeight: containerHeight, manager: manager)
            }
        }
        .overlay {
            TeleprompterScrollWheelCatcher { deltaY, isPrecise in
                manager.nudgeOffset(by: scrollNudge(deltaY: deltaY, isPrecise: isPrecise))
            }
        }
        .overlay(alignment: .top) {
            if manager.showsReadingGuide && !manager.isFinished {
                HStack {
                    Image(systemName: "chevron.right")
                    Spacer()
                    Image(systemName: "chevron.left")
                }
                .font(.caption.bold()).foregroundStyle(.orange)
                .offset(y: containerHeight * manager.readingGuidePosition + manager.fontSize * 0.3)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func scrollNudge(deltaY: CGFloat, isPrecise: Bool) -> CGFloat {
        let pxPerLine = manager.fontSize * 1.4
        // Direction: scroll UP = rewind, scroll DOWN = fast-forward.
        return isPrecise ? -deltaY * 1.2 : -deltaY * pxPerLine
    }
}

struct TeleprompterSpeechStatus: View {
    @ObservedObject private var manager: TeleprompterManager
    @ObservedObject private var speech: TeleprompterSpeechRecognizer

    init(manager: TeleprompterManager) {
        self.manager = manager
        self.speech = manager.speechRecognizer
    }

    var body: some View {
        HStack(spacing: 5) {
            if manager.isPlaying && speech.isListening {
                ProgressView(value: min(1, max(0, Double(speech.inputLevel))))
                    .frame(width: 18).accessibilityHidden(true)
            }
            Text(manager.trackingStatus).font(.caption).lineLimit(1)
        }
        .foregroundStyle(manager.isPlaying && speech.isOffScript ? Color.orange : Color.secondary)
        .accessibilityIdentifier("teleprompter-speech-status")
    }
}

// MARK: - Public entry point

struct TeleprompterExpandedView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.islandPresentationState) private var presentationState
    @ObservedObject private var manager: TeleprompterManager

    init(manager: TeleprompterManager? = nil) { self.manager = manager ?? .shared }

    var body: some View {
        if (presentationState ?? appState.currentState) == .fullExpanded {
            TeleprompterFullExpandedInner(manager: manager)
        } else {
            TeleprompterExpandedInner(manager: manager)
        }
    }
}
