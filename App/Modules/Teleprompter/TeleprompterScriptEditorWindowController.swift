import AppKit
import Speech
import SwiftUI
import Combine

@MainActor
final class TeleprompterScriptEditorWindowController: NSWindowController, NSWindowDelegate {
    static let shared = TeleprompterScriptEditorWindowController(manager: .shared, appState: .shared)
    private let manager: TeleprompterManager
    private let appState: AppState
    private let preferences: UserDefaults
    private let frameKey = "teleprompter.editor.frame"
    private var editingSession: IslandPresentationHandoff?
    private var returnToReadingOnClose = false
    private var sessionObservation: AnyCancellable?

    init(manager: TeleprompterManager, appState: AppState, preferences: UserDefaults = .standard) {
        self.manager = manager
        self.appState = appState
        self.preferences = preferences
        super.init(window: nil)
        sessionObservation = appState.$presentationHandoffs.sink { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let session = self.editingSession,
                      !self.appState.isPresentationHandoffActive(session) else { return }
                self.close()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func show() { shared.showEditor(sourceWindow: NSApp.currentEvent?.window) }

    func showEditor(sourceWindow: NSWindow? = nil, activateApplication: Bool = true) {
        guard appState.teleprompterEnabled else { return }
        manager.pause()
        // Capture the source before every activation, including window reuse.
        guard let context = IslandWindowContext(sourceWindow: sourceWindow, appState: appState),
              let session = appState.beginPresentationHandoff(.window, for: .teleprompter,
                  returnsToSource: true, replacing: editingSession) else { return }
        editingSession = session
        returnToReadingOnClose = false
        let savedFrame = window?.frame ?? preferences.string(forKey: frameKey).map(NSRectFromString)
        if window == nil {
            let rootView = TeleprompterScriptEditorView(manager: manager, clearDraft: { [weak self] draft in
                self?.replaceDraft(draft, with: "")
            }) { [weak self] text in
                self?.applyScriptAndClose(text)
            }.notchXLocalized()
            let window = NSWindow(contentViewController: NSHostingController(rootView: rootView))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.setContentSize(NSSize(width: 560, height: 460))
            window.minSize = NSSize(width: 400, height: 340)
            window.isReleasedWhenClosed = false
            window.delegate = self
            self.window = window
        }
        guard let window else { return }
        window.title = L10n.text("Teleprompter Script")
        let minimum = IslandWindowPlacement.minimumFrameSize(for: window)
        let frame = IslandWindowPlacement.frame(size: window.frame.size, savedFrame: savedFrame,
            visibleFrame: context.screen.visibleFrame, islandFrame: context.islandFrame, minimumSize: minimum)
        window.minSize = minimum
        window.setFrame(frame, display: false)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if activateApplication { NSApp.activate(ignoringOtherApps: true) }
    }

    private func replaceDraft(_ draft: Binding<String>, with text: String) {
        guard let window else { return }
        let previous = draft.wrappedValue
        (window.firstResponder as? NSTextView)?.breakUndoCoalescing()
        if let undo = window.undoManager {
            undo.beginUndoGrouping()
            undo.registerUndo(withTarget: self) { controller in
                controller.replaceDraft(draft, with: previous)
            }
            undo.setActionName(L10n.text("Clear draft text"))
            undo.endUndoGrouping()
        }
        draft.wrappedValue = text
    }

    private func applyScriptAndClose(_ text: String) {
        guard let session = editingSession, appState.isPresentationHandoffActive(session),
              appState.teleprompterEnabled else { close(); return }
        manager.pause()
        manager.setScript(text)
        manager.sessionStore.discardDraft()
        returnToReadingOnClose = true
        close()
    }

    func windowWillClose(_ notification: Notification) {
        if let window { preferences.set(NSStringFromRect(window.frame), forKey: frameKey) }
        let session = editingSession
        editingSession = nil
        if let session { appState.finishPresentationHandoff(session, outcome: returnToReadingOnClose ? .completed : .cancelled) }
        returnToReadingOnClose = false
        window = nil
    }
}

// MARK: - Editor view

struct TeleprompterScriptEditorView: View {
    @ObservedObject private var manager: TeleprompterManager
    private let clearDraft: (Binding<String>) -> Void
    private let applyScript: (String) -> Void
    @State private var draftText: String
    @State private var confirmDiscard = false
    @State private var confirmClear = false
    @State private var showsOptions = false
    @FocusState private var focused: Bool

    init(manager: TeleprompterManager, clearDraft: @escaping (Binding<String>) -> Void, applyScript: @escaping (String) -> Void) {
        self.clearDraft = clearDraft
        self.manager = manager
        self.applyScript = applyScript
        _draftText = State(initialValue: manager.sessionStore.draft ?? manager.scriptText)
    }

    private var isEmpty: Bool {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var draft: Binding<String> {
        Binding(get: { draftText }, set: { text in
            draftText = text
            if text == manager.scriptText { manager.sessionStore.discardDraft() }
            else { manager.sessionStore.saveDraft(text) }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Stepper(value: $manager.fontSize, in: 12...40, step: 2) {
                    Text(L10n.format("%d pt", Int(manager.fontSize))).monospacedDigit()
                }
                .accessibilityLabel(L10n.text("Font size"))
                .fixedSize()
                Picker(L10n.text("Alignment"), selection: $manager.textAlignmentIndex) {
                    Label(L10n.text("Left"), systemImage: "text.alignleft").tag(0)
                    Label(L10n.text("Center"), systemImage: "text.aligncenter").tag(1)
                    Label(L10n.text("Right"), systemImage: "text.alignright").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden().labelStyle(.iconOnly).frame(width: 108)
                Spacer(minLength: 0)
                Button { showsOptions.toggle() } label: {
                    Label(L10n.text("Reading settings"), systemImage: "slider.horizontal.3")
                }
                .labelStyle(.iconOnly)
                .help("Reading settings")
                .popover(isPresented: $showsOptions) {
                    TeleprompterReadingOptions(manager: manager, inEditor: true) { showsOptions = false }
                }
                Button(L10n.text("Done")) {
                    if isEmpty && manager.hasScript { confirmClear = true }
                    else { applyScript(draftText) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .dataAnnotationID("teleprompter-editor-done-control")
                .confirmationDialog(L10n.text("Clear the current script and reading position?"),
                                    isPresented: $confirmClear, titleVisibility: .visible) {
                    Button(L10n.text("Clear script"), role: .destructive) { applyScript("") }
                }
            }
            .padding(12)
            .accessibilityElement(children: .contain)
            .dataAnnotationID("teleprompter-style-controls")
            Divider()
            TextEditor(text: draft)
                .stableNativeScrollLayout()
                .focused($focused)
                .font(.system(size: manager.fontSize))
                .multilineTextAlignment(manager.textAlignment)
                .lineSpacing(manager.fontSize * 0.35)
                .padding(12)
                .background(Color(nsColor: .textBackgroundColor))
            Divider()
            HStack(spacing: 8) {
                Text(L10n.format("%d characters · %d paragraphs", draftText.count,
                                 TeleprompterParagraph.parse(draftText).count))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if draftText != manager.scriptText {
                    Text(L10n.text("Draft saved")).foregroundStyle(.secondary)
                    Button(L10n.text("Discard Draft")) { confirmDiscard = true }
                        .confirmationDialog(L10n.text("Discard saved draft?"), isPresented: $confirmDiscard,
                                            titleVisibility: .visible) {
                            Button(L10n.text("Discard Draft"), role: .destructive) {
                                draft.wrappedValue = manager.scriptText
                            }
                        }
                }
                Button { clearDraft(draft) } label: {
                    Label(L10n.text("Clear draft text"), systemImage: "trash")
                }
                .labelStyle(.iconOnly).help("Clear draft text")
                .disabled(isEmpty)
                .accessibilityIdentifier("teleprompter-clear-draft")
            }
            .controlSize(.small)
            .font(.caption)
            .padding(12)
        }
        .onAppear { focused = true }
    }
}
