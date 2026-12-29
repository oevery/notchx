import AppKit
import AVFoundation
import Speech
import SwiftUI

struct TeleprompterSettingsDetail: View {
    @ObservedObject private var teleprompter = TeleprompterManager.shared
    @ObservedObject private var permissions = PermissionState.shared
    var body: some View {
        SettingGroup {
            SettingPickerRow(title: "Mode", description: teleprompter.listeningMode.description,
                             selection: $teleprompter.listeningMode, segmented: true, identifier: "teleprompter-listening-mode-control") {
                ForEach(TeleprompterListeningMode.allCases) { mode in Text(L10n.text(mode.label)).tag(mode) }
            }
            if teleprompter.listeningMode == .wordTracking {
                SettingRowDivider()
                teleprompterPermissionRow
            }
        }
        SettingSectionLabel(title: "Reading layout")
        SettingGroup {
            SettingSliderRow(title: "Reading column", value: $teleprompter.columnWidth, range: 0.5...1, step: 0.05) {
                L10n.format("%d%%", Int($0 * 100))
            }
            SettingRowDivider()
            SettingToggleRow(title: "Show reading guide", isOn: $teleprompter.showsReadingGuide)
            SettingRowDivider()
            SettingSliderRow(title: "Reading guide position", value: $teleprompter.readingGuidePosition, range: 0.2...0.7, step: 0.05) {
                L10n.format("%d%%", Int($0 * 100))
            }
            SettingRowDivider()
            SettingNumberRow(title: "Countdown", value: .settingInteger($teleprompter.countdownSeconds),
                             step: 1, range: 0...10, unit: "s", identifier: "settings-teleprompter-countdown")
        }
        SettingGroup {
            SettingDisclosureGroup(title: "Keyboard shortcuts") {
                SettingToggleRow(title: "Global prompter shortcuts", isOn: $teleprompter.globalShortcutsEnabled)
                if teleprompter.globalShortcutsEnabled {
                    SettingPickerRow(title: "Shortcut modifiers", selection: $teleprompter.shortcutModifiers) {
                        ForEach(TeleprompterShortcutModifiers.allCases) { Text(verbatim: $0.label).tag($0) }
                    }
                    SettingNote("Use the selected modifiers with P to play/pause, Up/Down to change paragraph, and +/− to change speed. Shortcuts work in other apps while this module is enabled.")
                    if teleprompter.globalShortcutConflict {
                        SettingNote("A shortcut is already in use. Choose different modifiers; no global prompter shortcuts are active.")
                    }
                }
                SettingNote("While the prompter page is active: Space plays or pauses, Esc pauses, +/− changes speed, and Up/Down selects a paragraph. Text editing and modified shortcuts are not intercepted.")
            }
        }
        .task { await permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await permissions.refresh() }
        }
        .onChange(of: teleprompter.listeningMode) { _, _ in
            Task { await permissions.refresh() }
        }
    }
    private var teleprompterPermissionRow: some View {
        let ready = permissions.snapshot?.granted.isSuperset(of: [.microphone, .speechRecognition]) == true

        return SettingPermissionRow(title: "Word Tracking permissions", description: teleprompterPermissionDescription,
                                    isGranted: ready, grantedTitle: "Ready") {
            Button(L10n.text(teleprompterPermissionButtonTitle)) {
                requestTeleprompterPermissions()
            }
        }
        .dataAnnotationID("teleprompter-speech-status")
    }

    private var teleprompterPermissionDescription: String {
        let microphoneStatus = permissions.snapshot?.microphone ?? .notDetermined
        let speechStatus = permissions.snapshot?.speech ?? .notDetermined
        let microphone = microphoneStatus == .authorized
        let speech = speechStatus == .authorized

        if microphoneStatus == .denied || microphoneStatus == .restricted ||
            speechStatus == .denied || speechStatus == .restricted {
            return L10n.text("Access was denied or restricted. Open System Settings to enable Word Tracking.")
        }

        switch (microphone, speech) {
        case (true, true):
            return L10n.text("Microphone and Speech Recognition are ready for Word Tracking.")
        case (false, true):
            return L10n.text("Use Grant Access to enable the microphone for Word Tracking.")
        case (true, false):
            return L10n.text("Use Grant Access to enable Speech Recognition for Word Tracking.")
        case (false, false):
            return L10n.text("Use Grant Access to enable Microphone and Speech Recognition for Word Tracking.")
        }
    }

    private var teleprompterPermissionButtonTitle: String {
        let microphone = permissions.snapshot?.microphone ?? .notDetermined
        let speech = permissions.snapshot?.speech ?? .notDetermined
        if microphone == .denied || microphone == .restricted ||
            speech == .denied || speech == .restricted {
            return L10n.text("Open Settings")
        }
        return L10n.text("Grant Access")
    }

    private func requestTeleprompterPermissions() {
        SettingsWindowController.shared.beginPermissionRequest()
        Task { await permissions.requestWordTrackingAccess() }
    }
}
