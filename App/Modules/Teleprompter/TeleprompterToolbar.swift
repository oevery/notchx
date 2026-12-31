import SwiftUI

struct TeleprompterToolbar: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var manager: TeleprompterManager
    @ObservedObject private var speech: TeleprompterSpeechRecognizer
    @ObservedObject private var store: TeleprompterSessionStore
    let editScript: @MainActor () -> Void

    init(manager: TeleprompterManager, editScript: @escaping @MainActor () -> Void) {
        self.manager = manager
        self.speech = manager.speechRecognizer
        self.store = manager.sessionStore
        self.editScript = editScript
    }

    var body: some View {
        if manager.hasScript {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    playback
                    Spacer(minLength: 4)
                    readingControls
                    Spacer(minLength: 4)
                    documentControls
                }
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        playback
                        Spacer(minLength: 4)
                        documentControls
                    }
                    HStack(spacing: 6) {
                        readingControls
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .font(.callout)
            .basicControlSize(.small)
            .buttonStyle(IslandButtonStyle(.secondary))
            .lineLimit(1)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("teleprompter-toolbar")
        }
    }

    @ViewBuilder
    private var playback: some View {
        if manager.isFinished {
            Button(L10n.text("Start Over")) { manager.reset() }
                .buttonStyle(IslandButtonStyle(.primary))
                .dataAnnotationID("teleprompter-start-over-control")
        } else if manager.pendingResumePosition != nil {
            Button(L10n.text("Restore position")) { manager.resumeSavedPosition() }
                .buttonStyle(IslandButtonStyle(.primary))
                .dataAnnotationID("teleprompter-resume-control")
            Button(L10n.text("Start Over")) { manager.reset() }
                .dataAnnotationID("teleprompter-start-over-control")
        } else {
            Button { manager.reset() } label: {
                Image(systemName: "arrow.counterclockwise").frame(width: 24, height: 28)
            }
            .buttonStyle(.plain)
            .help("Start Over")
            .accessibilityLabel(L10n.text("Start Over"))
            .dataAnnotationID("teleprompter-reset-control")

            Button { manager.togglePlayPause() } label: {
                Image(systemName: manager.isCountingDown ? "xmark.circle.fill" :
                        manager.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 26, weight: .bold))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(manager.playbackLabel)
            .help(manager.playbackLabel)
            .dataAnnotationID("teleprompter-play-control")
        }
    }

    @ViewBuilder
    private var readingControls: some View {
        if manager.pendingResumePosition == nil && !manager.isFinished {
            if manager.listeningMode == .classic {
                HStack(spacing: 4) {
                    Button { manager.perform(.slower) } label: { Image(systemName: "minus") }
                        .disabled(manager.scrollSpeed <= 1)
                        .accessibilityLabel(L10n.text("Slower"))
                        .accessibilityIdentifier("teleprompter-slower")
                    Text(manager.speedDescription)
                        .monospacedDigit().font(.caption).frame(minWidth: 58)
                    Button { manager.perform(.faster) } label: { Image(systemName: "plus") }
                        .disabled(manager.scrollSpeed >= 30)
                        .accessibilityLabel(L10n.text("Faster"))
                        .accessibilityIdentifier("teleprompter-faster")
                }
            } else if speech.error != nil && !manager.isCountingDown {
                Button(L10n.text("Retry")) { manager.play() }
                if speech.needsPermission {
                    Button(L10n.text("Open Settings")) { openPrompterSettings(appState) }
                } else {
                    Button(L10n.text("Reread")) { manager.restartCurrentParagraph() }
                }
                Button(L10n.text("Use constant speed")) { manager.switchToClassicAtCurrentPosition() }
            } else {
                TeleprompterSpeechStatus(manager: manager)
                if speech.isOffScript && manager.isPlaying {
                    Button(L10n.text("Reread")) { manager.restartCurrentParagraph() }
                }
            }
        }
        if speech.error == nil || manager.isCountingDown || manager.listeningMode == .classic {
            paragraphMenu
            let progress = manager.pendingResumePosition?.progress ?? manager.readingProgress
            Text(L10n.format("%d%%", Int(progress * 100)))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .accessibilityLabel(L10n.format("Progress %d%%", Int(progress * 100)))
                .accessibilityIdentifier("teleprompter-progress")
        }
    }

    private var paragraphMenu: some View {
        let current = manager.currentParagraphIndex
        let title = L10n.format("%d/%d", (current ?? 0) + 1, manager.paragraphs.count)
        return IslandMenuButton(label: L10n.text("Go to paragraph"), title: title,
            symbol: "list.bullet", module: .teleprompter,
            items: manager.paragraphs.enumerated().map { index, paragraph in
                IslandMenuItem(title: "\(index + 1). \(paragraph.title)", isSelected: index == current) {
                    manager.jumpToParagraph(paragraph.id)
                }
            })
            .islandInputChrome(insetsContent: false)
            .fixedSize()
            .disabled(manager.paragraphs.isEmpty || manager.pendingResumePosition != nil)
            .help("Go to paragraph")
            .dataAnnotationID("teleprompter-paragraph-control")
    }

    @ViewBuilder
    private var documentControls: some View {
        let hasDraft = store.draft != nil
        let title = L10n.text(hasDraft ? "Continue editing draft" : "Edit")
        Button(action: editScript) {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: "pencil").fixedSize()
                Image(systemName: hasDraft ? "square.and.pencil" : "pencil")
            }
            .frame(minWidth: 36)
        }
        .help(title)
        .accessibilityLabel(title)
        .dataAnnotationID("teleprompter-edit-script-button")

        TeleprompterReadingOptionsButton(manager: manager) {
            Image(systemName: "ellipsis").frame(width: 20)
        }
        .accessibilityLabel(L10n.text("Reading settings"))
        .help("Reading settings")
        .dataAnnotationID("teleprompter-more-control")
    }
}

@MainActor
private func openPrompterSettings(_ state: AppState) {
    SettingsNavigation.shared.selectedPane = .module(.teleprompter)
    AppDelegate.showSettingsWindow(fromIsland: state)
}

/// Both empty and reading states use the same native presentation lifecycle.
struct TeleprompterReadingOptionsButton<LabelContent: View>: View {
    @Environment(\.islandContentActive) private var contentActive
    @ObservedObject var manager: TeleprompterManager
    @ViewBuilder let label: () -> LabelContent
    @State private var showsOptions = false

    var body: some View {
        Button {
            guard contentActive else { return }
            manager.pause()
            showsOptions.toggle()
        } label: { label() }
        .popover(isPresented: $showsOptions) {
            TeleprompterReadingOptions(manager: manager) { showsOptions = false }
                .modifier(IslandNativePopoverSurface())
        }
        .islandTransientInteraction(isPresented: $showsOptions, module: .teleprompter)
    }
}

struct TeleprompterReadingOptions: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var speech: TeleprompterSpeechRecognizer
    @ObservedObject var manager: TeleprompterManager
    let inEditor: Bool
    let dismiss: () -> Void
    @State private var alignmentSelection: Int
    @State private var modeSelection: TeleprompterListeningMode

    init(manager: TeleprompterManager, inEditor: Bool = false, dismiss: @escaping () -> Void) {
        self.manager = manager
        self.inEditor = inEditor
        self.dismiss = dismiss
        self.speech = manager.speechRecognizer
        _alignmentSelection = State(initialValue: manager.textAlignmentIndex)
        _modeSelection = State(initialValue: manager.listeningMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("Reading settings")).font(.headline)
                .accessibilityIdentifier("teleprompter-reading-options-title")
            Picker(L10n.text("Reading mode"), selection: $modeSelection) {
                ForEach(TeleprompterListeningMode.allCases) { mode in Text(mode.label).tag(mode) }
            }
            .pickerStyle(.segmented)
            .disabled(manager.pendingResumePosition != nil)
            .onChange(of: modeSelection) { _, mode in manager.selectReadingMode(mode) }
            .onChange(of: manager.listeningMode) { _, mode in modeSelection = mode }
            if !inEditor {
                Stepper(value: $manager.fontSize, in: 12...40, step: 2) {
                    HStack {
                        Text(L10n.text("Font size"))
                        Spacer()
                        Text(L10n.format("%d pt", Int(manager.fontSize))).monospacedDigit()
                    }
                }
                .accessibilityIdentifier("teleprompter-font-size-control")
                Picker(L10n.text("Alignment"), selection: $alignmentSelection) {
                    Label(L10n.text("Left"), systemImage: "text.alignleft").tag(0)
                    Label(L10n.text("Center"), systemImage: "text.aligncenter").tag(1)
                    Label(L10n.text("Right"), systemImage: "text.alignright").tag(2)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("teleprompter-alignment-control")
                // The native segmented picker can update its binding while
                // reconciling views. Commit through the selection event instead
                // of publishing manager changes inside that reconciliation.
                .onChange(of: alignmentSelection) { _, value in
                    if manager.textAlignmentIndex != value { manager.textAlignmentIndex = value }
                }
                .onChange(of: manager.textAlignmentIndex) { _, value in alignmentSelection = value }
            }
            if manager.listeningMode == .classic {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.text("Scroll speed"))
                        Spacer()
                        Text(manager.speedDescription).monospacedDigit()
                    }
                    Slider(value: $manager.scrollSpeed, in: 1...30, step: 0.5)
                        .accessibilityLabel(L10n.text("Scroll speed"))
                        .accessibilityIdentifier("teleprompter-scroll-speed-control")
                        .islandLocalGestures()
                }
            }
            if !inEditor, manager.hasScript, manager.listeningMode == .wordTracking, manager.pendingResumePosition == nil {
                Divider()
                if !speech.lastSpokenText.isEmpty {
                    Text(L10n.format("Heard: %@ · %@", String(speech.lastSpokenText.suffix(36)), speech.matchConfidenceLabel))
                        .font(.caption).lineLimit(2)
                }
                Text(L10n.text("Reading recovery")).font(.headline)
                Button(L10n.text("Restart Current Paragraph")) { manager.restartCurrentParagraph(); dismiss() }
                    .accessibilityIdentifier("teleprompter-restart-paragraph-control")
                Button(L10n.text("Switch to Constant Speed")) { manager.switchToClassicAtCurrentPosition(); dismiss() }
                    .accessibilityIdentifier("teleprompter-classic-recovery-control")
            }
            if !inEditor && manager.globalShortcutConflict {
                Text(L10n.text("A shortcut is already in use. Choose different modifiers; no global prompter shortcuts are active."))
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                Button(L10n.text("Open Settings")) {
                    dismiss()
                    openPrompterSettings(appState)
                }
            }
        }
        .font(.callout)
        .basicControlSize(.small)
        .padding(16)
        .frame(width: 312)
    }
}
