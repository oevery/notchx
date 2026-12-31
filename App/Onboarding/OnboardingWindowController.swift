import AppKit
import SwiftUI

private final class OnboardingWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    let session: OnboardingSession
    var onFinish: ((Bool) -> Void)?
    private var languageObserver: NSObjectProtocol?

    init(state: AppState, reviewing: Bool) {
        session = OnboardingSession(reviewing: reviewing, showMenuIcon: state.showMenuBarIcon)
        window = OnboardingWindow(
            contentRect: NSRect(origin: .zero, size: OnboardingLayout.windowSize),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false
        )
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.contentViewController = NSHostingController(rootView: OnboardingView(
            state: state, session: session,
            finish: { [weak self] openSettings in
                guard let self, let finish = self.onFinish else { return }
                self.onFinish = nil
                if !reviewing && state.showMenuBarIcon != self.session.showMenuIcon {
                    state.showMenuBarIcon = self.session.showMenuIcon
                }
                finish(openSettings)
            }
        ))
        window.center()
        languageObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateTitle() }
        }
    }

    deinit {
        if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) }
    }

    private func updateTitle() {
        window.title = session.reviewing ? L10n.text("User Guide") : L10n.text("NotchX Setup")
    }

    func show() {
        updateTitle()
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        updateScreen()
        session.visible = true
    }

    func close() {
        session.visible = false
        window.orderOut(nil)
    }

    private func updateScreen() {
        session.notched = window.screen.map { ScreenDetector.hasNotch(screen: $0) } ?? false
    }

    func windowDidChangeScreen(_ notification: Notification) { updateScreen() }
    func windowWillClose(_ notification: Notification) { session.visible = false }
    func windowDidMiniaturize(_ notification: Notification) { session.visible = false }
    func windowDidDeminiaturize(_ notification: Notification) { session.visible = true }
}
