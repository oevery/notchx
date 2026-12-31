import AppKit
import SwiftUI

// Keep the mouse-down owner even when the pointer leaves the panel before release.
private final class NotificationPanel: NSPanel {
    private(set) var pressed = false
    var pressChanged: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            pressed = true
            pressChanged?()
        }
        super.sendEvent(event)
        if event.type == .leftMouseUp {
            pressed = false
            pressChanged?()
        }
    }
}

@MainActor
final class NotificationPanelController {
    private unowned let state: AppState
    private let target: () -> IslandPanel?
    private weak var anchor: IslandPanel?
    private var window: NotificationPanel?
    private weak var manager: NotificationManager?
    private var generation = UUID()
    private var spacing: CGFloat = 12
    private var duration: TimeInterval = 0
    private var expiry: Task<Void, Never>?
    private var expiryID = UUID()
    private var hovering = false
    private var welcoming = false
    private var pointerEngaged: Bool { hovering || window?.pressed == true }
    var interacting: Bool { !welcoming && pointerEngaged }
    var visible: Bool { window != nil }
    var targetViewportID: UUID? { target()?.viewport.owner }

    init(state: AppState, target: @escaping () -> IslandPanel?) {
        self.state = state
        self.target = target
    }

    func show(manager: NotificationManager, style: NoticeStyle, duration: TimeInterval? = nil, sample: NoticeEvent? = nil) {
        guard let panel = target(), let item = sample ?? manager.presented else {
            if sample == nil { manager.releasePresentation() }
            return
        }
        if sample != nil { manager.endBanner() }
        self.manager = sample == nil ? manager : nil
        generation = UUID()
        let current = generation
        welcoming = false
        self.duration = duration ?? state.presentationPreferences[.notification].duration
        let view = NotificationBanner(manager: manager, itemID: item.id, sample: sample, style: style,
            hover: { [weak self] inside in
                guard let self, self.generation == current else { return }
                hovering = inside
                schedule()
            }, dismiss: { [weak self] in
                if self?.generation == current { self?.close() }
            })
            .environmentObject(state)
            .environment(\.locale, L10n.locale)
            .environment(\.islandMotion, state.motion)
        present(view, below: panel, integrated: style == .integrated)
    }

    private var canWelcome: Bool {
        guard state.hasVisibleIsland, state.canFloatNotification, state.pendingIslandEvents.isEmpty else { return false }
        guard let module = state.compactPresentationModule else { return true }
        return module == state.presentationPreferences.idleContent.module.map(ActiveModule.builtIn)
    }

    func dismissWelcomeIfBusy() {
        if welcoming && !canWelcome { close() }
    }

    func showWelcome() {
        guard canWelcome, !visible, let panel = target() else { return }
        welcoming = true
        duration = 3
        let current = generation
        let hint = Button { [weak self] in
            guard let self, current == self.generation, self.canWelcome else { return }
            self.close()
            self.state.presentHome()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: Constants.menuBarIconName).font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text("NotchX is ready").font(.headline)
                    Text("Hover over the island or click here to open Home.").font(.callout)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("first-run-home")
        .environment(\.colorScheme, .dark)
        .environment(\.locale, L10n.locale)
        .onHover { [weak self] inside in
            guard let self, current == self.generation else { return }
            self.hovering = inside
            self.schedule()
        }
        present(hint, below: panel, integrated: false)
    }

    private func present<Content: View>(_ view: Content, below panel: IslandPanel, integrated: Bool) {
        anchor = panel
        spacing = integrated ? 0 : 12
        let window = self.window ?? NotificationPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        self.window = window
        window.pressChanged = { [weak self] in self?.schedule() }
        window.level = .statusBar
        applyVisibilityPreferences()
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hidesOnDeactivate = false
        window.hasShadow = !integrated
        window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = true
        window.animationBehavior = .none
        let host = FirstMouseHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        hovering = false
        window.contentView = host
        position()
        window.orderFrontRegardless()
        schedule()
    }

    func applyVisibilityPreferences() {
        guard let window, let anchor else { return }
        window.collectionBehavior = anchor.collectionBehavior
        window.sharingType = state.showInScreenRecordings ? .readOnly : .none
    }

    func checkAnchor() {
        guard visible else { return }
        guard let anchor, anchor.viewport.isActive, anchor.isVisible else { close(); return }
        position()
    }

    func position() {
        guard let window, let host = window.contentView, let anchor else { return }
        let screen = anchor.viewport.screen
        let island = screen.anchoredFrame(anchor.viewport.layout(for: state).windowSize)
        let size = host.fittingSize
        let rect = NSRect(x: island.midX - size.width / 2, y: island.minY - size.height - spacing,
                          width: size.width, height: size.height)
        if window.frame != rect.integral { window.setFrame(rect.integral, display: true) }
    }

    private func schedule() {
        expiry?.cancel()
        expiryID = UUID()
        window?.alphaValue = 1
        guard !pointerEngaged else { return }
        let delay = duration
        let current = expiryID
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let panel = window else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = self.state.motion.contentDuration
                panel.animator().alphaValue = 0
            } completionHandler: { [weak self, weak panel] in
                Task { @MainActor in
                    guard let self, self.window === panel else { return }
                    guard self.expiryID == current else { return }
                    self.close()
                }
            }
        }
    }

    func close() {
        welcoming = false
        generation = UUID()
        expiry?.cancel()
        expiry = nil
        hovering = false
        window?.pressChanged = nil
        window?.orderOut(nil)
        manager?.releasePresentation()
        manager = nil
        window = nil
        anchor = nil
    }
}

struct NotificationBanner: View {
    @ObservedObject var manager: NotificationManager
    let itemID: String
    let sample: NoticeEvent?
    let style: NoticeStyle
    let hover: (Bool) -> Void
    let dismiss: () -> Void
    @EnvironmentObject private var state: AppState
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.islandMotion) private var motion
    @State private var inside = false
    @State private var appeared = false
    @GestureState private var drag: CGFloat = 0

    var body: some View {
        if let raw = sample ?? manager.recentNotifications.first(where: { $0.id == itemID }) {
            let item = manager.displayNotification(raw)
            let native = style == .native
            let integrated = style == .integrated && sample == nil
            let expanded = inside && manager.preferences.expand
            let urgent = item.urgent
            // The island already tracks hover for its integrated HUD. Floating
            // panels and settings samples own their own tracking areas.
            let showsDismiss = urgent || (integrated ? state.isHovering : inside)
            let width: CGFloat = switch style {
            case .integrated: 408
            case .native: 390
            case .floating: urgent || item.body.count > 48 ? 412 : 358
            }
            HStack(spacing: 10) {
                Button {
                    if sample == nil {
                        guard manager.presented?.id == item.id else { return }
                        manager.activateNotification(item.id)
                    } else {
                        dismiss()
                    }
                } label: {
                    HStack(spacing: 10) {
                        NoticeLabel(item: item, size: integrated ? 32 : 38, lines: expanded ? 5 : 2,
                                    time: native, banner: true)
                        if urgent { Text("View").font(.callout.weight(.medium)) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("notification-banner-primary")
                Button(action: dismiss) {
                    Image(systemName: "xmark").frame(width: 26, height: 26)
                        .background(.primary.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss banner")
                .accessibilityIdentifier("notification-banner-dismiss")
                .opacity(showsDismiss ? 1 : 0)
                .allowsHitTesting(showsDismiss)
            }
            .padding(.horizontal, integrated ? 0 : 14)
            .padding(.vertical, integrated ? 0 : 12)
            .frame(width: integrated ? nil : width)
            .frame(minHeight: integrated ? 44 : 66)
            .background {
                if style == .integrated && sample != nil {
                    UnevenRoundedRectangle(bottomLeadingRadius: 24, bottomTrailingRadius: 24).fill(.black)
                } else if !integrated {
                    let shape = RoundedRectangle(cornerRadius: native ? 20 : (expanded || item.body.count > 48 ? 25 : 34))
                    if solid || contrast == .increased { shape.fill(Color.black) }
                    else if native { shape.fill(.regularMaterial) }
                    else { shape.fill(Color(white: 0.098).opacity(0.97)) }
                }
            }
            .environment(\.colorScheme, native && !solid && contrast != .increased ? stateScheme : .dark)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                if !integrated { DispatchQueue.main.async { state.notificationPanel?.position() } }
            }
            .offset(x: motion.reduced ? 0 : drag, y: appeared || motion.reduced ? 0 : -6)
            .opacity(appeared ? 1 : 0)
            .onAppear { withAnimation(motion.surface) { appeared = true } }
            .onHover { value in
                inside = value
                hover(value || drag != 0)
            }
            .onChange(of: drag != 0) { _, dragging in hover(inside || dragging) }
            .simultaneousGesture(DragGesture(minimumDistance: 8).updating($drag) { value, offset, _ in
                if abs(value.translation.width) > abs(value.translation.height) { offset = value.translation.width }
            }.onEnded { value in
                if abs(value.translation.width) >= 88 && abs(value.translation.width) > abs(value.translation.height) { dismiss() }
            })
            .islandLocalGestures()
        }
    }

    @Environment(\.colorScheme) private var stateScheme
}
