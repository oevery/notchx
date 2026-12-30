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

final class VolumeWorkSession: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var queued: [String: (id: UUID, value: Float)] = [:]

    // Only the first value schedules work. The serial queue takes the latest value when ready.
    func enqueue(_ value: Float, for appID: String, id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        return queued.updateValue((id, value), forKey: appID) == nil
    }

    func takeWrite(for appID: String) -> (id: UUID, value: Float)? {
        lock.lock()
        defer { lock.unlock() }
        return queued.removeValue(forKey: appID)
    }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled
    }
    func cancel() {
        lock.lock()
        cancelled = true
        queued.removeAll()
        lock.unlock()
    }
}

/// Application-specific Apple Events run only while a live details page owns them.
@MainActor
final class MediaAppVolumeManager: ObservableObject {
    static let shared = MediaAppVolumeManager()
    @Published private(set) var mediaAppVolumes: [MediaAppVolume] = []
    @Published private(set) var failedAppIDs: Set<String> = []
    private var pendingWrites: [String: UUID] = [:]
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
        failedAppIDs.removeAll()
        pendingWrites.removeAll()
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
                self.failedAppIDs.formIntersection(sorted.map(\.id))
                self.mediaAppVolumes = sorted.map { app in
                    guard self.pendingWrites[app.id] != nil else { return app }
                    return self.mediaAppVolumes.first { $0.id == app.id } ?? app
                }
            }
        }
    }

    func setMediaAppVolume(appID: String, volume: Float) {
        guard isEnabled, volume.isFinite else { return }
        let clamped = max(0, min(1, volume))

        guard let index = mediaAppVolumes.firstIndex(where: { $0.id == appID }) else { return }
        let app = mediaAppVolumes[index]
        let write = UUID()
        pendingWrites[appID] = write
        mediaAppVolumes[index].volume = clamped
        failedAppIDs.remove(appID)
        let session = mediaWorkSession
        guard session.enqueue(clamped, for: appID, id: write) else { return }
        appleScriptQueue.async { [weak self] in
            guard let self, let target = session.takeWrite(for: appID) else { return }
            let success = self.writeVolume(target.value, for: app, session: session)
            DispatchQueue.main.async {
                guard session.isActive, self.pendingWrites[appID] == target.id else { return }
                self.pendingWrites[appID] = nil
                if !success { self.failedAppIDs.insert(appID) }
                self.refreshMediaAppVolumes()
            }
        }
    }

    nonisolated private func writeVolume(_ volume: Float, for app: MediaAppVolume, session: VolumeWorkSession) -> Bool {
        let process = app.id == "apple-music" ? "Music" : app.appName
        guard canControl(app.bundleIdentifier, process: process), session.isActive else { return false }
        switch app.id {
        case "spotify", "apple-music": return runAppleScript(musicVolumeScript(player: process, volume: volume)) == "OK"
        case "chrome": return runAppleScript(chromeVolumeScript(volume)) == "OK"
        default: return false
        }
    }

    nonisolated private func canControl(_ bundle: String, process: String) -> Bool {
        hasAutomationAccess(bundle) && hasAutomationAccess("com.apple.systemevents") &&
            isApplicationInstalled(bundleIdentifier: bundle) &&
            isApplicationRunning(bundleIdentifier: bundle, processName: process)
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
        guard canControl(bundleIdentifier, process: processName) else { return nil }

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

        guard let percent = Float(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)), percent.isFinite else { return nil }
        let volumeValue = percent / 100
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

    nonisolated private func musicVolumeScript(player: String, volume: Float) -> String {
        let target = Int((volume * 100).rounded())
        return """
        tell application "System Events"
            if not (exists process "\(player)") then return "NOT_RUNNING"
        end tell
        tell application "\(player)"
            set sound volume to \(target)
            if sound volume is \(target) then return "OK"
        end tell
        """
    }

    nonisolated private func fetchChromeMediaVolume(session: VolumeWorkSession) -> MediaAppVolume? {
        guard canControl("com.google.Chrome", process: "Google Chrome") else { return nil }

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
                        set mediaInfo to execute t javascript "(function(){var media=document.querySelectorAll('video,audio');if(!media.length){return 'NO_MEDIA';}var playing=false;var highest=0;for(var i=0;i<media.length;i++){var m=media[i];if(!m.paused&&!m.ended){playing=true;}var v=m.muted?0:m.volume;if(v>highest){highest=v;}}return (playing?'PLAYING':'PAUSED')+'||'+Math.round(highest*100);})();"
                        if mediaInfo is not "NO_MEDIA" then
                            set AppleScript's text item delimiters to "||"
                            set valuesList to text items of mediaInfo
                            if (count of valuesList) is greater than or equal to 2 then
                                set stateText to item 1 of valuesList
                                set volumeText to item 2 of valuesList
                                if stateText is "PLAYING" then set hasPlaying to true
                                set parsedVolume to (volumeText as integer)
                                set foundMedia to true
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
            return (maxVolume as string) & "||" & stateResult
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

        guard let percent = Float(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)), percent.isFinite else { return nil }
        let volumeValue = percent / 100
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

    nonisolated private func chromeVolumeScript(_ volume: Float) -> String {
        let normalized = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), volume)
        return """
        tell application "System Events"
            if not (exists process "Google Chrome") then return "NOT_RUNNING"
        end tell
        set updated to false
        tell application "Google Chrome"
            repeat with w in windows
                repeat with t in tabs of w
                    try
                        set changed to execute t javascript "(function(){var media=document.querySelectorAll('video,audio');for(var i=0;i<media.length;i++){media[i].muted=false;media[i].volume=\(normalized);}return media.length;})();"
                        if changed > 0 then set updated to true
                    end try
                end repeat
            end repeat
        end tell
        if updated then return "OK"
        """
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
