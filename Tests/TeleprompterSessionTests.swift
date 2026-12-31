import SwiftUI
import XCTest
@testable import NotchX

@MainActor
final class ShortcutRegistrationProbe: TeleprompterShortcutControlling {
    var enabled = false
    var failRegistration = false
    var action: ((TeleprompterKeyboardAction) -> Void)?
    func apply(enabled: Bool, modifiers: TeleprompterShortcutModifiers, action: @escaping (TeleprompterKeyboardAction) -> Void) -> Bool {
        self.enabled = enabled
        self.action = action
        return !enabled || !failRegistration
    }
}

@MainActor
final class TeleprompterSessionTests: XCTestCase {
    func testShortcutPauseRestoresCompactMusicAndItsProgressTimer() throws {
        try withPreferences { preferences in
            let state = AppState(preferenceStore: preferences)
            let viewport = IslandViewport()
            state.teleprompterEnabled = true
            let scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
            let music = try playingTrackFixture(scheduler: scheduler)
            let bridge = ModulePresentationBridge(state: state, music: { music }, calendarAccessDidChange: {})
            let shortcuts = ShortcutRegistrationProbe()
            let manager = TeleprompterManager(preferences: preferences, globalShortcuts: shortcuts, appState: state)
            defer {
                manager.setEnabled(false)
                bridge.stop()
                state.refreshScheduler = nil
                music.setEnabled(false)
                scheduler.shutdown()
            }
            bridge.reconcile()
            state.refreshScheduler = scheduler
            state.refreshEnergyState()
            XCTAssertEqual(scheduler.diagnostics.map(\.id), ["nowPlaying.progress"])
            XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 1)
            manager.globalShortcutsEnabled = true
            manager.setEnabled(true)
            manager.setScript("First paragraph\nSecond paragraph")
            manager.countdownSeconds = 0
            manager.play()
            state.dismiss()
            XCTAssertTrue(manager.isPlaying)
            XCTAssertEqual(viewport.layout(for: state).compactModule, .builtIn(.teleprompter))
            XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 0)
            let action = try XCTUnwrap(shortcuts.action)
            action(.pause)
            XCTAssertFalse(manager.isPlaying)
            XCTAssertEqual(viewport.layout(for: state).compactModule, .builtIn(.nowPlaying))
            XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 1)
            music.setEnabled(false)
            XCTAssertEqual(scheduler.jobCountForTesting, 0)
        }
    }

    func testCountdownDisableRestoreAndParagraphNavigationPreserveUserContent() {
        withPreferences { preferences in
            let state = AppState(preferenceStore: preferences)
            state.setModuleEnabled(.teleprompter, enabled: true)
            var requests = 0
            let speech = TeleprompterSpeechRecognizer(microphoneAccess: { false }, speechAccess: { false },
                requestAccess: { requests += 1 }, makeEngine: { fatalError("This test must never start audio") },
                makeRecognizer: { _ in XCTFail("This test must never start recognition"); return nil })
            let manager = TeleprompterManager(preferences: preferences, globalShortcuts: ShortcutRegistrationProbe(),
                appState: state, speechRecognizer: speech, requestWordTrackingAccess: { requests += 1 })
            defer { manager.setEnabled(false) }
            manager.setScript("Preserve this script")
            manager.play()
            XCTAssertFalse(manager.isPlaying || manager.isCountingDown)
            state.dismiss()
            XCTAssertNotEqual(state.compactPresentationModule, .builtIn(.teleprompter))
            manager.setEnabled(true)
            manager.play(); manager.play()
            XCTAssertEqual(manager.countdownValue, 3)
            manager.pause(); manager.play()
            XCTAssertEqual(manager.countdownValue, 3)
            manager.setScript("Edited during countdown")
            XCTAssertFalse(manager.isPlaying || manager.isCountingDown)
            state.dismiss()
            XCTAssertNotEqual(state.compactPresentationModule, .builtIn(.teleprompter))
            manager.setScript("Preserve this script")
            manager.setEnabled(false)
            manager.play()
            XCTAssertFalse(manager.isPlaying || manager.isCountingDown)
            manager.setEnabled(true)
            manager.play(); manager.pause()
            manager.listeningMode = .wordTracking
            manager.play()
            manager.setEnabled(false)
            XCTAssertFalse(manager.isPlaying || speech.isListening)
            XCTAssertEqual(manager.scriptText, "Preserve this script")
            let beforeRestore = requests
            preferences.set(SettingsDefaults.Teleprompter.listeningMode.value, forKey: SettingsDefaults.Teleprompter.listeningMode.key)
            preferences.set(SettingsDefaults.Teleprompter.scrollSpeed.value, forKey: SettingsDefaults.Teleprompter.scrollSpeed.key)
            preferences.set(SettingsDefaults.Teleprompter.fontSize.value, forKey: SettingsDefaults.Teleprompter.fontSize.key)
            preferences.set(SettingsDefaults.Teleprompter.alignment.value, forKey: SettingsDefaults.Teleprompter.alignment.key)
            preferences.removeObject(forKey: SettingsDefaults.Teleprompter.speechLocaleKey)
            manager.reloadRestoredPreferences()
            XCTAssertEqual(manager.listeningMode, .classic)
            XCTAssertEqual(manager.scrollSpeed, 7)
            XCTAssertEqual(manager.fontSize, 22)
            XCTAssertEqual(manager.textAlignmentIndex, 1)
            XCTAssertEqual(manager.scriptText, "Preserve this script")
            XCTAssertNil(preferences.object(forKey: SettingsDefaults.Teleprompter.speechLocaleKey))
            XCTAssertEqual(requests, beforeRestore)
            manager.play()
            XCTAssertFalse(manager.isPlaying || manager.isCountingDown || speech.isListening)
            manager.setEnabled(true)
            manager.setScript("First paragraph\n\n第二段内容\nFinal paragraph")
            manager.countdownSeconds = 0
            manager.play()
            XCTAssertTrue(manager.isPlaying)
            XCTAssertFalse(manager.isCountingDown)
            manager.reportProgress(0.25)
            XCTAssertEqual(manager.readingProgress, 0.25)
            manager.jumpToParagraph(manager.paragraphs[1].id)
            XCTAssertFalse(manager.isPlaying || speech.isListening)
            XCTAssertEqual(manager.seekRequest.displayOffset, manager.paragraphs[1].id)
            manager.reportProgress(0.99, paragraphOffset: manager.paragraphs[0].id)
            manager.perform(.nextParagraph)
            XCTAssertEqual(manager.seekRequest.displayOffset, manager.paragraphs[1].id)
            manager.perform(.nextParagraph)
            XCTAssertEqual(manager.seekRequest.displayOffset, manager.paragraphs[2].id)
            manager.perform(.previousParagraph)
            XCTAssertEqual(manager.seekRequest.displayOffset, manager.paragraphs[1].id)
            manager.perform(.slower)
            XCTAssertEqual(manager.scrollSpeed, 6)
            manager.countdownSeconds = 2
            manager.play()
            XCTAssertEqual(manager.countdownValue, 2)
            manager.setEnabled(false)
            XCTAssertFalse(manager.isCountingDown)
            state.dismiss()
            XCTAssertNotEqual(state.compactPresentationModule, .builtIn(.teleprompter))
        }
    }
    func testHeldGlobalHotkeyDoesNotRepeatedlyTogglePlayback() {
        var state = TeleprompterShortcutPressState()
        XCTAssertTrue(state.shouldFire(id: 1, pressed: true))
        XCTAssertFalse(state.shouldFire(id: 1, pressed: true))
        XCTAssertTrue(state.shouldFire(id: 2, pressed: true))
        XCTAssertFalse(state.shouldFire(id: 1, pressed: false))
        XCTAssertTrue(state.shouldFire(id: 1, pressed: true))
    }
    private func withPreferences(_ body: (UserDefaults) throws -> Void) rethrows {
        let domain = "app.notchx.tests.prompter.session.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        try body(preferences)
    }

    func testDraftSurvivesReopeningAndNeverOverwritesAppliedScript() {
        withPreferences { preferences in
            preferences.set("Applied", forKey: "teleprompter.script")
            let store = TeleprompterSessionStore(preferences: preferences)
            store.saveDraft("Unsaved 中文 👋")
            let reopened = TeleprompterSessionStore(preferences: preferences)
            XCTAssertEqual(reopened.draft, "Unsaved 中文 👋")
            XCTAssertEqual(preferences.string(forKey: "teleprompter.script"), "Applied")
            reopened.saveDraft("")
            XCTAssertEqual(store.draft, "", "An intentionally empty draft is not the applied script")
            reopened.discardDraft()
            XCTAssertNil(store.draft)
        }
    }

    func testCheckpointRejectsEditedScriptAndInvalidOffsets() {
        withPreferences { preferences in
            let store = TeleprompterSessionStore(preferences: preferences)
            let script = "中文 👋\r\n第二段"
            let position = TeleprompterReadingPosition(script: script, displayOffset: 5, progress: 0.6)
            store.savePosition(position)
            XCTAssertEqual(store.position(for: script), position)
            XCTAssertNil(store.position(for: script + "edited"))
            store.savePosition(.init(script: script, displayOffset: 1000, progress: 0.6))
            XCTAssertNil(store.position(for: script))
        }
    }

    func testManagerRestoresPausedPositionAndKeepsDraftAcrossReset() {
        withPreferences { preferences in
            let script = "First paragraph\n第二段 👋\nFinal"
            preferences.set(script, forKey: "teleprompter.script")
            let store = TeleprompterSessionStore(preferences: preferences)
            store.saveDraft("separate draft")
            let offset = TeleprompterParagraph.parse(script)[1].id
            store.savePosition(.init(script: script, displayOffset: offset, progress: 0.45))
            let manager = TeleprompterManager(preferences: preferences, appState: AppState(preferenceStore: preferences))
            defer { manager.setEnabled(false) }
            XCTAssertNotNil(manager.pendingResumePosition)
            manager.reportProgress(0)
            XCTAssertEqual(store.position(for: script)?.progress, 0.45)
            manager.resumeSavedPosition()
            XCTAssertNil(manager.pendingResumePosition)
            XCTAssertEqual(manager.seekRequest.displayOffset, offset)
            XCTAssertEqual(manager.seekRequest.progress, 0.45)
            XCTAssertFalse(manager.isPlaying)
            XCTAssertFalse(manager.speechRecognizer.isListening)
            XCTAssertFalse(manager.isCountingDown)
            manager.reset()
            XCTAssertNil(store.position(for: script))
            XCTAssertEqual(store.draft, "separate draft")
        }
    }

    func testReadingRecoveryKeepsSelectedParagraphWithoutStartingAudio() {
        withPreferences { preferences in
            preferences.set(TeleprompterListeningMode.wordTracking.rawValue, forKey: SettingsDefaults.Teleprompter.listeningMode.key)
            let manager = TeleprompterManager(preferences: preferences, appState: AppState(preferenceStore: preferences))
            manager.setEnabled(true)
            defer { manager.setEnabled(false) }
            let script = "First paragraph\n第二段 👋\nFinal"
            manager.setScript(script)
            let paragraph = manager.paragraphs[1]
            manager.jumpToParagraph(paragraph.id)
            manager.restartCurrentParagraph()
            XCTAssertEqual(manager.seekRequest.displayOffset, paragraph.id)
            XCTAssertFalse(manager.isPlaying)
            XCTAssertFalse(manager.speechRecognizer.isListening)
            XCTAssertEqual(manager.speechRecognizer.recognizedCharCount, paragraph.id)
            manager.switchToClassicAtCurrentPosition()
            XCTAssertEqual(manager.listeningMode, .classic)
            XCTAssertEqual(manager.seekRequest.displayOffset, paragraph.id)
            XCTAssertFalse(manager.speechRecognizer.isListening)
        }
    }

    func testRemountedReaderConsumesOnlyNewScrollDistance() async throws {
        let domain = "app.notchx.tests.reader.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { preferences.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: preferences)
        let manager = TeleprompterManager(preferences: preferences, appState: state)
        manager.setEnabled(true)
        defer { manager.setEnabled(false) }
        manager.setScript(String(repeating: "Read this line.\n", count: 30))
        let frame = NSRect(x: 0, y: 0, width: 400, height: 160)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func mount() -> NSView {
            let host = NSHostingView(rootView: TeleprompterScrollingTextView(containerHeight: frame.height, manager: manager)
                .environmentObject(state).frame(width: frame.width, height: frame.height))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            return host
        }
        let first = mount()
        await NativeUI.drainMainQueue()
        manager.nudgeOffset(by: 100)
        try await NativeUI.waitFor("initial scroll", in: first) { manager.classicProgress > 0 }
        let initial = manager.classicProgress
        window.contentView = nil
        try await NativeUI.waitFor("capture on exit") { manager.seekRequest.progress == initial }
        let restored = mount()
        await NativeUI.drainMainQueue()
        manager.nudgeOffset(by: 20)
        try await NativeUI.waitFor("new scroll after remount", in: restored) { manager.classicProgress > initial }
        XCTAssertEqual(manager.classicProgress, initial * 1.2, accuracy: 0.002)
        let paragraph = manager.currentParagraphIndex
        let fraction = try XCTUnwrap(manager.classicParagraphFraction)
        manager.fontSize = 36
        manager.columnWidth = 0.65
        restored.layoutSubtreeIfNeeded()
        await NativeUI.drainMainQueue()
        manager.nudgeOffset(by: 1)
        try await NativeUI.waitFor("scroll after reflow", in: restored) {
            manager.classicParagraphFraction != fraction
        }
        XCTAssertEqual(manager.currentParagraphIndex, paragraph)
        XCTAssertEqual(try XCTUnwrap(manager.classicParagraphFraction), fraction, accuracy: 0.04)
        manager.pause()
        let saved = try XCTUnwrap(manager.sessionStore.position(for: manager.scriptText))
        XCTAssertEqual(saved.paragraphFraction, manager.classicParagraphFraction)
    }

    func testClassicPauseCaptureAndManagerReloadKeepReadingFraction() {
        withPreferences { preferences in
            let manager = TeleprompterManager(preferences: preferences, appState: AppState(preferenceStore: preferences))
            manager.setScript("First\nSecond\nThird")
            manager.reportProgress(0.57, paragraphOffset: manager.paragraphs[1].id)
            manager.pause()
            XCTAssertEqual(manager.seekRequest.progress, 0.57)
            manager.captureClassicViewPosition()
            XCTAssertEqual(manager.seekRequest.progress, 0.57)
            // Original checkpoints contained only the paragraph offset and overall progress.
            preferences.set(Data(#"{"displayOffset":6,"progress":0.57}"#.utf8), forKey: "teleprompter.readingPosition")
            let reopened = TeleprompterManager(preferences: preferences, appState: AppState(preferenceStore: preferences))
            XCTAssertEqual(reopened.pendingResumePosition?.progress, 0.57)
            XCTAssertNil(reopened.pendingResumePosition?.paragraphFraction)
            manager.reportProgress(1, paragraphOffset: manager.paragraphs[2].id, paragraphFraction: 1)
            manager.pause()
            let finished = TeleprompterManager(preferences: preferences, appState: AppState(preferenceStore: preferences))
            XCTAssertTrue(finished.isFinished)
            XCTAssertEqual(finished.currentParagraphIndex, 2)
            finished.reset()
            XCTAssertFalse(finished.isFinished || finished.isPlaying || finished.isCountingDown)
            XCTAssertNil(finished.pendingResumePosition)
        }
    }

    func testGlobalShortcutsRespectOptInDisableAndRestoredDefaults() {
        withPreferences { preferences in
            let probe = ShortcutRegistrationProbe()
            let manager = TeleprompterManager(preferences: preferences, globalShortcuts: probe, appState: AppState(preferenceStore: preferences))
            manager.setEnabled(true)
            XCTAssertFalse(probe.enabled)
            manager.globalShortcutsEnabled = true
            XCTAssertTrue(probe.enabled)
            let activeAction = probe.action
            let speed = manager.scrollSpeed
            activeAction?(.faster)
            XCTAssertEqual(manager.scrollSpeed, speed + 1)
            manager.setEnabled(false)
            XCTAssertFalse(probe.enabled)
            activeAction?(.faster)
            XCTAssertEqual(manager.scrollSpeed, speed + 1, "A stale OS callback must be ignored")
            manager.setEnabled(true)
            XCTAssertTrue(probe.enabled)
            preferences.set(false, forKey: SettingsDefaults.Teleprompter.globalShortcuts.key)
            manager.reloadRestoredPreferences()
            XCTAssertFalse(probe.enabled)
            XCTAssertFalse(manager.globalShortcutsEnabled)
            manager.setEnabled(false)
        }
    }

    func testGlobalPlayWithPendingPositionPresentsRecoveryAndRemainsPausedInBothModes() {
        for mode in TeleprompterListeningMode.allCases {
            withPreferences { preferences in
                let script = "First paragraph\nSecond paragraph"
                preferences.set(script, forKey: "teleprompter.script")
                preferences.set(true, forKey: "module.teleprompter.enabled")
                preferences.set(mode.rawValue, forKey: SettingsDefaults.Teleprompter.listeningMode.key)
                TeleprompterSessionStore(preferences: preferences).savePosition(.init(script: script, displayOffset: 16, progress: 0.5))
                let appState = AppState(preferenceStore: preferences)
                let probe = ShortcutRegistrationProbe()
                let manager = TeleprompterManager(preferences: preferences, globalShortcuts: probe, appState: appState)
                manager.setEnabled(true)
                manager.globalShortcutsEnabled = true
                defer {
                    manager.setEnabled(false)
                    appState.cancelAutoDismiss(); appState.cancelFullExpandedDismiss(); appState.endCompactControlInteraction()
                }
                let seek = manager.seekRequest
                probe.action?(.nextParagraph)
                manager.perform(.previousParagraph)
                manager.nudgeOffset(by: 24)
                XCTAssertEqual(manager.seekRequest, seek)
                XCTAssertEqual(manager.scrollNudge, 0)
                probe.action?(.playPause)
                XCTAssertEqual(appState.currentState, .fullExpanded)
                XCTAssertEqual(appState.fullExpandedSelectedTab, .module(.builtIn(.teleprompter)))
                XCTAssertNotNil(manager.pendingResumePosition)
                XCTAssertFalse(manager.isPlaying)
                XCTAssertFalse(manager.isCountingDown)
                XCTAssertFalse(manager.speechRecognizer.isListening)
            }
        }
    }

    func testHotkeyConflictIsReportedAndDisablingClearsIt() {
        withPreferences { preferences in
            let probe = ShortcutRegistrationProbe()
            probe.failRegistration = true
            let manager = TeleprompterManager(preferences: preferences, globalShortcuts: probe, appState: AppState(preferenceStore: preferences))
            manager.setEnabled(true)
            manager.globalShortcutsEnabled = true
            XCTAssertTrue(manager.globalShortcutConflict)
            manager.globalShortcutsEnabled = false
            XCTAssertFalse(manager.globalShortcutConflict)
            XCTAssertFalse(probe.enabled)
            manager.setEnabled(false)
        }
    }
}
