import AppKit

/// Script-only fallbacks return snapshots on the serial Apple Events queue.
/// The manager chooses when a snapshot may replace the live stream.
enum NowPlayingScriptSource {
    case spotify, music, browser

    static let browserTargets = [
        NowPlayingBrowserTarget(
            id: "com.google.Chrome",
            displayName: "Google Chrome",
            applicationName: "Google Chrome",
            processName: "Google Chrome"
        ),
        NowPlayingBrowserTarget(
            id: "com.google.Chrome.canary",
            displayName: "Google Chrome Canary",
            applicationName: "Google Chrome Canary",
            processName: "Google Chrome Canary"
        )
    ]

    var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .music: return "Apple Music"
        case .browser: return "Browser"
        }
    }

    static func ordered(preferred: String, includeBrowser: Bool) -> [Self] {
        switch preferred {
        case "Apple Music":
            return includeBrowser ? [.music, .spotify, .browser] : [.music, .spotify]
        case "YouTube", "YouTube Music", "SoundCloud", "Spotify Web", "Google Chrome", "Google Chrome Canary":
            return includeBrowser ? [.browser, .spotify, .music] : [.spotify, .music]
        default:
            return includeBrowser ? [.spotify, .music, .browser] : [.spotify, .music]
        }
    }

    func snapshot() -> NowPlayingSnapshot? {
        switch self {
        case .spotify: return Self.spotifySnapshotViaAppleScript()
        case .music: return Self.musicSnapshotViaAppleScript()
        case .browser: return Self.browserSnapshotViaAppleScript()
        }
    }

    static func spotifyArtworkURL() -> String? {
        guard PermissionsManager.hasAutomationAccess(to: "com.spotify.client"),
              isApplicationInstalled(bundleIdentifier: "com.spotify.client") else { return nil }
        return runAppleScript("tell application \"Spotify\" to return artwork url of current track")
    }

    // Browser streams may return NaN or Infinity. Only an actual zero means the start.
    static func seconds(_ field: String) -> TimeInterval? {
        guard let value = TimeInterval(field), value.isFinite, value >= 0,
              value < Double(Int.max) else { return nil }
        return value
    }

    private static func spotifySnapshotViaAppleScript() -> NowPlayingSnapshot? {
        guard PermissionsManager.hasAutomationAccess(to: "com.spotify.client"),
              PermissionsManager.hasAutomationAccess(to: "com.apple.systemevents"),
              isApplicationInstalled(bundleIdentifier: "com.spotify.client") else { return nil }
        let script = """
        tell application "System Events"
            if not (exists process "Spotify") then return "NOT_RUNNING"
        end tell
        tell application "Spotify"
            if player state is playing or player state is paused then
                set playbackState to player state as string
                set trackName to name of current track
                set trackArtist to artist of current track
                set trackAlbum to album of current track
                set trackDuration to duration of current track
                set trackPosition to player position
                set trackURL to ""
                try
                    set trackURL to spotify url of current track
                end try
                return playbackState & "||" & trackName & "||" & trackArtist & "||" & trackAlbum & "||" & (trackDuration / 1000) & "||" & trackPosition & "||" & trackURL
            else
                return "NOT_PLAYING"
            end if
        end tell
        """

        guard let result = runAppleScript(script), result != "NOT_RUNNING", result != "NOT_PLAYING" else {
            return nil
        }

        let parts = result.components(separatedBy: "||")
        guard parts.count >= 7 else { return nil }

        let position = seconds(parts[5])
        let trackURL = parts[6]
        return NowPlayingSnapshot(
            providerID: "spotify",
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            duration: seconds(parts[4]) ?? 0,
            elapsedTime: position ?? 0,
            playbackRate: parts[0] == "playing" ? 1 : 0,
            isPlaying: parts[0] == "playing",
            sourceName: "Spotify",
            bundleIdentifier: "com.spotify.client",
            albumArtist: parts[2],
            artworkURL: nil,
            trackIdentifier: trackURL,
            isLocalFile: trackURL.isEmpty,
            browserTabURL: "",
            capturedAt: Date(),
            hasKnownPosition: position != nil
        )
    }

    private static func musicSnapshotViaAppleScript() -> NowPlayingSnapshot? {
        guard PermissionsManager.hasAutomationAccess(to: "com.apple.Music"),
              PermissionsManager.hasAutomationAccess(to: "com.apple.systemevents"),
              isApplicationInstalled(bundleIdentifier: "com.apple.Music") else { return nil }
        let script = """
        tell application "System Events"
            if not (exists process "Music") then return "NOT_RUNNING"
        end tell
        tell application "Music"
            if player state is playing or player state is paused then
                set playbackState to player state as string
                set trackName to name of current track
                set trackArtist to artist of current track
                set trackAlbum to album of current track
                set trackDuration to duration of current track
                set trackPosition to player position
                set trackAlbumArtist to ""
                try
                    set trackAlbumArtist to album artist of current track
                end try
                set trackPersistentID to ""
                try
                    set trackPersistentID to persistent ID of current track
                end try
                set trackLocation to ""
                try
                    set trackLocation to POSIX path of (location of current track)
                end try
                return playbackState & "||" & trackName & "||" & trackArtist & "||" & trackAlbum & "||" & trackDuration & "||" & trackPosition & "||" & trackAlbumArtist & "||" & trackPersistentID & "||" & trackLocation
            else
                return "NOT_PLAYING"
            end if
        end tell
        """

        guard let result = runAppleScript(script), result != "NOT_RUNNING", result != "NOT_PLAYING" else {
            return nil
        }

        let parts = result.components(separatedBy: "||")
        guard parts.count >= 9 else { return nil }
        let position = seconds(parts[5])

        return NowPlayingSnapshot(
            providerID: "appleMusic",
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            duration: seconds(parts[4]) ?? 0,
            elapsedTime: position ?? 0,
            playbackRate: parts[0] == "playing" ? 1 : 0,
            isPlaying: parts[0] == "playing",
            sourceName: "Apple Music",
            bundleIdentifier: "com.apple.Music",
            albumArtist: parts[6],
            artworkURL: nil,
            trackIdentifier: parts[7],
            isLocalFile: !parts[8].isEmpty,
            browserTabURL: "",
            capturedAt: Date(),
            hasKnownPosition: position != nil
        )
    }

    private static func browserSnapshotViaAppleScript() -> NowPlayingSnapshot? {
        guard SettingsDefaults.NowPlaying.browserDetection.read() else { return nil }

        var pausedSnapshot: NowPlayingSnapshot?
        let allowedBundleIDs = Set(SettingsDefaults.NowPlaying.allowedBrowsers.read())
        let targets = browserTargets.filter { allowedBundleIDs.contains($0.id) }

        for target in targets {
            guard let snapshot = browserSnapshotViaAppleScript(for: target) else {
                continue
            }
            if snapshot.isPlaying {
                return snapshot
            }
            if pausedSnapshot == nil {
                pausedSnapshot = snapshot
            }
        }
        return pausedSnapshot
    }

    private static func browserSnapshotViaAppleScript(for target: NowPlayingBrowserTarget) -> NowPlayingSnapshot? {
        guard PermissionsManager.hasAutomationAccess(to: target.id),
              PermissionsManager.hasAutomationAccess(to: "com.apple.systemevents"),
              isApplicationInstalled(bundleIdentifier: target.id) else { return nil }
        let processName = escapeAppleScriptString(target.processName)
        let applicationName = escapeAppleScriptString(target.applicationName)
        let script = """
        tell application "System Events"
            if not (exists process "\(processName)") then return "NOT_RUNNING"
        end tell
        tell application "\(applicationName)"
            set playingTitle to ""
            set playingURL to ""
            set playingInfo to ""
            set pausedTitle to ""
            set pausedURL to ""
            set pausedInfo to ""
            repeat with w in windows
                repeat with t in tabs of w
                    try
                        set mediaInfo to execute t javascript "
                            (function() {
                                var media = Array.from(document.querySelectorAll('video,audio'));
                                if (!media.length) return 'NO_MEDIA';
                                var active = media.find(function(item) { return !item.paused && !item.ended; });
                                var candidate = active || media.find(function(item) { return !item.ended; }) || media[0];
                                if (!candidate) return 'NO_MEDIA';
                                var metaImage = document.querySelector('meta[property=\"og:image\"], meta[name=\"twitter:image\"], link[rel=\"image_src\"]');
                                var thumbnail = candidate.poster || (metaImage ? (metaImage.content || metaImage.href || '') : '');
                                return (active ? 'PLAYING' : 'PAUSED') + '||' + candidate.currentTime + '||' + candidate.duration + '||' + thumbnail;
                            })();
                        "
                        if mediaInfo starts with "PLAYING||" then
                            set playingTitle to title of t
                            set playingURL to URL of t
                            set playingInfo to mediaInfo
                            exit repeat
                        else if mediaInfo starts with "PAUSED||" then
                            if pausedURL is "" then
                                set pausedTitle to title of t
                                set pausedURL to URL of t
                                set pausedInfo to mediaInfo
                            end if
                        end if
                    end try
                end repeat
                if playingURL is not "" then exit repeat
            end repeat
            if playingURL is not "" then return "PLAYING_TAB||" & playingTitle & "||" & playingURL & "||" & playingInfo
            if pausedURL is not "" then return "PAUSED_TAB||" & pausedTitle & "||" & pausedURL & "||" & pausedInfo
            return "NOT_FOUND"
        end tell
        """

        guard let result = runAppleScript(script), result != "NOT_RUNNING", result != "NOT_FOUND" else {
            return nil
        }

        let parts = result.components(separatedBy: "||")
        guard parts.count >= 5 else { return nil }

        let rawTitle = parts[1]
        let url = parts[2]
        let playbackState = parts[3]
        let artworkURL = parts.count >= 7 ? parts[6] : ""

        let position = seconds(parts[4])
        let mediaDuration = parts.count >= 6 ? seconds(parts[5]) : nil
        let mediaIsPlaying = playbackState == "PLAYING"

        // Parse YouTube title format: "Song Name - Artist - YouTube"
        let parsed = parseYouTubeTitle(rawTitle)
        let chromeSourceName = chromeSourceName(for: url, fallback: target.displayName)

        return NowPlayingSnapshot(
            providerID: "browser",
            title: parsed.title,
            artist: parsed.artist,
            album: "",
            duration: mediaDuration ?? 0,
            elapsedTime: position ?? 0,
            playbackRate: mediaIsPlaying ? 1 : 0,
            isPlaying: mediaIsPlaying,
            sourceName: chromeSourceName,
            bundleIdentifier: target.id,
            albumArtist: "",
            artworkURL: artworkURL.isEmpty ? nil : artworkURL,
            trackIdentifier: url,
            isLocalFile: url.hasPrefix("file://"),
            browserTabURL: url,
            capturedAt: Date(),
            hasKnownPosition: position != nil
        )
    }

    private static func parseYouTubeTitle(_ rawTitle: String) -> (title: String, artist: String) {
        // YouTube titles are typically: "Song Name - Artist - YouTube"
        // or "Song Name - YouTube"
        let cleaned = rawTitle
            .replacingOccurrences(of: " - YouTube Music", with: "")
            .replacingOccurrences(of: " - YouTube", with: "")
            .trimmingCharacters(in: .whitespaces)

        // Try to split on " - " to get artist and title
        let dashParts = cleaned.components(separatedBy: " - ")
        if dashParts.count >= 2 {
            // Could be "Artist - Song" or "Song - Artist"
            // YouTube Music usually does "Song - Artist"
            return (title: dashParts[0].trimmingCharacters(in: .whitespaces),
                    artist: dashParts[1...].joined(separator: " - ").trimmingCharacters(in: .whitespaces))
        }

        return (title: cleaned, artist: "")
    }

    private static func chromeSourceName(for url: String, fallback: String = "Google Chrome") -> String {
        if url.contains("music.youtube.com") { return "YouTube Music" }
        if url.contains("youtube.com") { return "YouTube" }
        if url.contains("soundcloud.com") { return "SoundCloud" }
        if url.contains("spotify.com") { return "Spotify Web" }
        return fallback
    }

    static func runAppleScript(_ source: String) -> String? {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let result = script.executeAndReturnError(&error)
        if let error {
            // Don't log "application not running" errors as they're expected
            let errorNum = error[NSAppleScript.errorNumber] as? Int ?? 0
            if errorNum != -600 && errorNum != -1728 {
                print("[NowPlaying] AppleScript error: \(error)")
            }
            return nil
        }
        return result.stringValue
    }

    static func escapeAppleScriptString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func isApplicationInstalled(bundleIdentifier: String) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }
}
