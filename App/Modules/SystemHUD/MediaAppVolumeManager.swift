import AppKit
import Combine
import Foundation

struct MediaAppVolume: Identifiable, Equatable {
    let id: String
    let appName: String
    let bundleIdentifier: String
    let iconName: String
    var volume: Float
    var isPlaying: Bool

    var statusText: String {
        isPlaying ? L10n.text("Playing") : L10n.text("Paused")
    }
}

private final class VolumeWorkSession: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled
    }
    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// Application-specific Apple Events run only while a live details page owns them.
@MainActor
final class MediaAppVolumeManager: ObservableObject {
    static let shared = MediaAppVolumeManager()
    @Published private(set) var mediaAppVolumes: [MediaAppVolume] = []
    private var owners: Set<UUID> = []
    private var isEnabled: Bool { !owners.isEmpty }
    private var lifecycleGeneration = UUID()
    private var mediaWorkSession = VolumeWorkSession()
    private var mediaRefreshToken: ModuleRefreshToken?
    private var mediaRefreshID: UUID?
    private let appleScriptQueue = DispatchQueue(label: "app.notchx.applescript", qos: .utility)
    private let scheduler: ModuleRefreshScheduler
    private let hasAutomationAccess: @Sendable (String) -> Bool

    init(scheduler: ModuleRefreshScheduler? = nil,
         hasAutomationAccess: @escaping @Sendable (String) -> Bool = { PermissionsManager.hasAutomationAccess(to: $0) }) {
        self.scheduler = scheduler ?? .shared
        self.hasAutomationAccess = hasAutomationAccess
    }

    func setVisible(_ visible: Bool, owner: UUID) {
        if visible {
            guard owners.insert(owner).inserted, owners.count == 1 else { return }
            mediaWorkSession = VolumeWorkSession()
            startMediaMonitoring()
            refreshMediaAppVolumes()
        } else {
            guard owners.remove(owner) != nil, owners.isEmpty else { return }
            stop()
        }
    }

    func stop() {
        owners.removeAll()
        lifecycleGeneration = UUID()
        mediaWorkSession.cancel()
        mediaRefreshID = nil
        mediaAppVolumes = []
        scheduler.unregister(mediaRefreshToken)
        mediaRefreshToken = nil
    }

    private func startMediaMonitoring() {
        mediaRefreshToken = scheduler.register(
            id: "volume.mediaApps",
            name: "Media app volume refresh",
            module: .builtIn(.volumeHUD),
            policy: .visibleOnly(8, tolerance: 2),
            enabled: { [weak self] in self?.isEnabled == true }
        ) { [weak self] in
            self?.refreshMediaAppVolumes()
        }
    }

    // MARK: - Media App Volume

    func refreshMediaAppVolumes() {
        guard isEnabled, mediaRefreshID == nil else { return }
        let refreshID = UUID()
        mediaRefreshID = refreshID
        let generation = lifecycleGeneration
        let session = mediaWorkSession
        appleScriptQueue.async { [weak self] in
            guard let self, session.isActive else { return }
            var apps: [MediaAppVolume] = []
            if let spotify = self.fetchMusicAppVolume(
                appID: "spotify",
                appName: "Spotify",
                bundleIdentifier: "com.spotify.client",
                processName: "Spotify",
                scriptAppName: "Spotify",
                iconName: "music.note.list",
                session: session
            ) {
                apps.append(spotify)
            }
            if let music = self.fetchMusicAppVolume(
                appID: "apple-music",
                appName: "Apple Music",
                bundleIdentifier: "com.apple.Music",
                processName: "Music",
                scriptAppName: "Music",
                iconName: "music.note",
                session: session
            ) {
                apps.append(music)
            }
            if let chrome = self.fetchChromeMediaVolume(session: session) {
                apps.append(chrome)
            }

            let sorted = apps.sorted { lhs, rhs in
                if lhs.isPlaying != rhs.isPlaying {
                    return lhs.isPlaying && !rhs.isPlaying
                }
                return lhs.appName < rhs.appName
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, self.isEnabled, self.lifecycleGeneration == generation else { return }
                guard self.mediaRefreshID == refreshID else { return }
                self.mediaRefreshID = nil
                self.mediaAppVolumes = sorted
            }
        }
    }

    func setMediaAppVolume(appID: String, volume: Float) {
        guard isEnabled, volume.isFinite else { return }
        let clamped = max(0, min(1, volume))

        if let index = mediaAppVolumes.firstIndex(where: { $0.id == appID }) {
            mediaAppVolumes[index].volume = clamped
        }

        switch appID {
        case "spotify":
            setMusicAppVolume(
                bundleIdentifier: "com.spotify.client",
                processName: "Spotify",
                scriptAppName: "Spotify",
                volume: clamped
            )
        case "apple-music":
            setMusicAppVolume(
                bundleIdentifier: "com.apple.Music",
                processName: "Music",
                scriptAppName: "Music",
                volume: clamped
            )
        case "chrome":
            setChromeMediaVolume(clamped)
        default:
            break
        }
    }

    nonisolated private func fetchMusicAppVolume(
        appID: String,
        appName: String,
        bundleIdentifier: String,
        processName: String,
        scriptAppName: String,
        iconName: String,
        session: VolumeWorkSession
    ) -> MediaAppVolume? {
        guard hasAutomationAccess(bundleIdentifier),
              hasAutomationAccess("com.apple.systemevents"),
              isApplicationInstalled(bundleIdentifier: bundleIdentifier),
              isApplicationRunning(bundleIdentifier: bundleIdentifier, processName: processName) else {
            return nil
        }

        let script = """
        tell application "System Events"
            if not (exists process "\(processName)") then return "NOT_RUNNING"
        end tell
        tell application "\(scriptAppName)"
            set stateText to (player state as string)
            set vol to sound volume
            return (vol as string) & "||" & stateText
        end tell
        """

        guard session.isActive, let result = runAppleScript(script), result != "NOT_RUNNING" else { return nil }
        let parts = result.components(separatedBy: "||")
        guard parts.count >= 2 else { return nil }

        let volumeValue = (Float(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) / 100.0
        let state = parts[1].lowercased()
        let isPlaying = state.contains("play")

        return MediaAppVolume(
            id: appID,
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            iconName: iconName,
            volume: max(0, min(1, volumeValue)),
            isPlaying: isPlaying
        )
    }

    private func setMusicAppVolume(bundleIdentifier: String, processName: String, scriptAppName: String, volume: Float) {
        guard hasAutomationAccess(bundleIdentifier),
              hasAutomationAccess("com.apple.systemevents"),
              isApplicationInstalled(bundleIdentifier: bundleIdentifier),
              isApplicationRunning(bundleIdentifier: bundleIdentifier, processName: processName) else {
            return
        }

        let target = Int((max(0, min(1, volume)) * 100).rounded())
        let script = """
        tell application "System Events"
            if not (exists process "\(processName)") then return
        end tell
        tell application "\(scriptAppName)"
            set sound volume to \(target)
        end tell
        """
        let session = mediaWorkSession
        appleScriptQueue.async { [weak self] in
            guard session.isActive else { return }
            _ = self?.runAppleScript(script)
        }
    }

    nonisolated private func fetchChromeMediaVolume(session: VolumeWorkSession) -> MediaAppVolume? {
        guard hasAutomationAccess("com.google.Chrome"),
              hasAutomationAccess("com.apple.systemevents"),
              isApplicationInstalled(bundleIdentifier: "com.google.Chrome"),
              isApplicationRunning(bundleIdentifier: "com.google.Chrome", processName: "Google Chrome") else {
            return nil
        }

        let script = """
        tell application "System Events"
            if not (exists process "Google Chrome") then return "NOT_RUNNING"
        end tell
        tell application "Google Chrome"
            set foundMedia to false
            set maxVolume to 0
            set hasPlaying to false
            repeat with w in windows
                repeat with t in tabs of w
                    try
                        set mediaInfo to execute t javascript "(function(){var media=document.querySelectorAll('video,audio');if(!media.length){return 'NO_MEDIA';}var playing=false;var highest=0;for(var i=0;i<media.length;i++){var m=media[i];if(!m.paused&&!m.ended){playing=true;}var v=m.muted?0:m.volume;if(v>highest){highest=v;}}return (playing?'PLAYING':'PAUSED')+'||'+highest;})();"
                        if mediaInfo is not "NO_MEDIA" then
                            set foundMedia to true
                            set AppleScript's text item delimiters to "||"
                            set valuesList to text items of mediaInfo
                            if (count of valuesList) is greater than or equal to 2 then
                                set stateText to item 1 of valuesList
                                set volumeText to item 2 of valuesList
                                if stateText is "PLAYING" then set hasPlaying to true
                                set parsedVolume to (volumeText as real)
                                if parsedVolume > maxVolume then
                                    set maxVolume to parsedVolume
                                end if
                            end if
                            set AppleScript's text item delimiters to ""
                        end if
                    end try
                end repeat
            end repeat
            if not foundMedia then return "NO_MEDIA"
            set stateResult to "PAUSED"
            if hasPlaying then set stateResult to "PLAYING"
            return ((maxVolume * 100) as string) & "||" & stateResult
        end tell
        """

        guard session.isActive, let result = runAppleScript(script),
              result != "NOT_RUNNING",
              result != "NO_MEDIA"
        else {
            return nil
        }

        let parts = result.components(separatedBy: "||")
        guard parts.count >= 2 else { return nil }

        let volumeValue = (Float(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) / 100.0
        let isPlaying = parts[1].uppercased().contains("PLAYING")

        return MediaAppVolume(
            id: "chrome",
            appName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            iconName: "globe",
            volume: max(0, min(1, volumeValue)),
            isPlaying: isPlaying
        )
    }

    private func setChromeMediaVolume(_ volume: Float) {
        guard hasAutomationAccess("com.google.Chrome"),
              hasAutomationAccess("com.apple.systemevents"),
              isApplicationInstalled(bundleIdentifier: "com.google.Chrome"),
              isApplicationRunning(bundleIdentifier: "com.google.Chrome", processName: "Google Chrome") else {
            return
        }

        let normalized = String(format: "%.3f", max(0, min(1, volume)))
        let script = """
        tell application "System Events"
            if not (exists process "Google Chrome") then return
        end tell
        tell application "Google Chrome"
            repeat with w in windows
                repeat with t in tabs of w
                    try
                        execute t javascript "(function(){var media=document.querySelectorAll('video,audio');for(var i=0;i<media.length;i++){media[i].muted=false;media[i].volume=\(normalized);}})();"
                    end try
                end repeat
            end repeat
        end tell
        """
        let session = mediaWorkSession
        appleScriptQueue.async { [weak self] in
            guard session.isActive else { return }
            _ = self?.runAppleScript(script)
        }
    }

    nonisolated private func runAppleScript(_ source: String) -> String? {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let result = script.executeAndReturnError(&error)
        if error != nil {
            return nil
        }
        return result.stringValue
    }

    // MARK: - Helpers

    nonisolated private func isApplicationInstalled(bundleIdentifier: String) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    nonisolated private func isApplicationRunning(bundleIdentifier: String, processName: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            guard !app.isTerminated else { return false }
            return app.bundleIdentifier == bundleIdentifier || app.localizedName == processName
        }
    }

    deinit {
        mediaWorkSession.cancel()
        let token = mediaRefreshToken
        Task { @MainActor [scheduler] in
            scheduler.unregister(token)
        }
    }
}
