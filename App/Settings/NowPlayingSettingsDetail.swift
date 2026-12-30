import AppKit
import SwiftUI

struct NowPlayingSettingsDetail: View {
    @Binding var compactMusicEnabled: Bool
    @Binding var artworkGlowEnabled: Bool
    @ObservedObject private var nowPlayingManager = NowPlayingManager.shared
    @State private var installedPlayers: Set<String> = []
    @State private var automationGranted: Set<String> = []
    @State private var accessibilityGranted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingSectionLabel(title: "Music display")
            SettingGroup {
                SettingToggleRow(title: "Show music in compact mode", description: "The playback page and Home music card remain available when this is off.", isOn: $compactMusicEnabled)
                SettingRowDivider()
                SettingPickerRow(title: "Keep music after pausing",
                    description: "Only affects compact music. Open pages stay in place; brief loading pauses are filtered automatically.",
                    selection: $nowPlayingManager.pauseRetentionSeconds) {
                        Text("Immediately hide").tag(0)
                        Text("5 seconds").tag(5)
                        Text("15 seconds").tag(15)
                        Text("Always retain paused music").tag(-1)
                    }
                    .disabled(!compactMusicEnabled)
                SettingRowDivider()
                SettingToggleRow(title: "Album artwork glow", description: "Use the cover colors behind album artwork.", isOn: $artworkGlowEnabled)
                SettingRowDivider()
                SettingNote("Track changes update music without switching away from your current page. Fullscreen and animation behavior follow the general settings.")
            }
            SettingSectionLabel(title: "Players and permissions")
            SettingGroup {
                currentPlayerRow
                if isInstalled("com.netease.163music") {
                    SettingRowDivider()
                    netEasePermissionRow
                }
                if isInstalled("com.spotify.client") {
                    SettingRowDivider()
                    automationPermissionRow(title: "Spotify", bundleIdentifier: "com.spotify.client")
                }
                if isInstalled("com.apple.Music") {
                    SettingRowDivider()
                    automationPermissionRow(title: "Music", bundleIdentifier: "com.apple.Music")
                }
                if isInstalled("com.spotify.client") || isInstalled("com.apple.Music") || nowPlayingManager.browserDetectionEnabled {
                    SettingRowDivider()
                    automationPermissionRow(title: "System Events", bundleIdentifier: "com.apple.systemevents", explanation: "Used with player automation to check running apps. Basic system media playback does not require granting every permission here.")
                }
            }
            SettingSectionLabel(title: "Browser media")
            SettingGroup {
                SettingToggleRow(title: "Browser media detection", description: "Adds browser tab detection using automation. Turning this off does not block media reported by macOS.", isOn: $nowPlayingManager.browserDetectionEnabled)
                if nowPlayingManager.browserDetectionEnabled { browserMediaRows }
            }
        }
        .onAppear { refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
    }

    private func isInstalled(_ bundleIdentifier: String) -> Bool {
        installedPlayers.contains(bundleIdentifier)
    }

    private func refreshPermissions() {
        let targets = ["com.netease.163music", "com.spotify.client", "com.apple.Music"] + nowPlayingManager.browserTargets.map(\.id)
        installedPlayers = Set(targets.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
        automationGranted = Set(installedPlayers.union(["com.apple.systemevents"]).filter {
            $0 != "com.netease.163music" && PermissionsManager.hasAutomationAccess(to: $0)
        })
        accessibilityGranted = PermissionsManager.shared.checkAccessibility()
    }

    private var currentPlayerRow: some View {
        SettingContent {
            Text("Current player").font(.headline)
            Text(nowPlayingManager.hasControllableTrack ? nowPlayingManager.sourceName : L10n.text("No active player"))
            if nowPlayingManager.hasControllableTrack {
                SettingSupportingText(L10n.text("Playback controls") + (nowPlayingManager.supportsSeeking ? " · " + L10n.text("Seek") : ""))
                if nowPlayingManager.shuffleMode != nil || nowPlayingManager.repeatMode != nil {
                    SettingSupportingText("Playback modes reported by this player are shown automatically.")
                }
            }
            SettingSupportingText("Controls appear only when the current player provides the required capability. Favorites are currently supported for NetEase Cloud Music.")
        }
    }

    private var netEasePermissionRow: some View {
        let granted = accessibilityGranted
        return SettingPermissionRow(title: "NetEase favorites",
                          description: "Reading and changing favorites requires Accessibility access. Basic playback uses system media controls.", isGranted: granted) {
            Button("Open Settings") {
                SettingsWindowController.shared.beginPermissionRequest()
                PermissionsManager.shared.openAccessibilitySettings()
            }
        }
    }
    @ViewBuilder
    private var browserMediaRows: some View {
        ForEach(nowPlayingManager.browserTargets.filter { isInstalled($0.id) }) { browser in
            SettingRowDivider()
            browserToggleRow(browser)
            if nowPlayingManager.isBrowserAllowed(browser.id) {
                automationPermissionRow(title: browser.displayName, bundleIdentifier: browser.id, explanation: "Browser tab detection requires Automation access and JavaScript from Apple Events in the browser.")
            }
        }
        SettingRowDivider()
        browserDetectionTestRow
    }

    private func automationPermissionRow(title: String, bundleIdentifier: String, explanation: String = "Optional player automation fallback. Open the app before granting access; permission is requested only when you click Grant Access.") -> some View {
        let granted = automationGranted.contains(bundleIdentifier)
        return SettingPermissionRow(title: L10n.format("%@ automation", L10n.text(title)), description: explanation, isGranted: granted) {
            Button("Grant Access") {
                SettingsWindowController.shared.beginPermissionRequest()
                _ = PermissionsManager.requestAutomationAccess(to: bundleIdentifier)
                refreshPermissions()
            }
            Button("Open Settings") {
                SettingsWindowController.shared.beginPermissionRequest()
                nowPlayingManager.openAutomationSettings()
            }
        }
    }

    private func browserToggleRow(_ browser: NowPlayingBrowserTarget) -> some View {
        SettingToggleRow(
            title: browser.displayName,
            description: "Allow NotchX to look for media in this browser.",
            isOn: browserBinding(for: browser.id)
        )
    }

    private var browserDetectionTestRow: some View {
        SettingRow(title: "Detection test", description: browserDetectionMessage) {
            SettingActions {
                Button("Test") { nowPlayingManager.testBrowserDetection() }
                Button("Open Settings") {
                    SettingsWindowController.shared.beginPermissionRequest()
                    nowPlayingManager.openAutomationSettings()
                }
            }
        }
    }

    private func browserBinding(for browserID: String) -> Binding<Bool> {
        Binding(
            get: { nowPlayingManager.isBrowserAllowed(browserID) },
            set: { nowPlayingManager.setBrowser(browserID, allowed: $0) }
        )
    }

    private var browserDetectionMessage: String {
        if !nowPlayingManager.browserDetectionTestMessage.isEmpty {
            return nowPlayingManager.browserDetectionTestMessage
        }
        return L10n.text("Requires Automation permission and JavaScript from Apple Events in the browser.")
    }
}
