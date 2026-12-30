import SwiftUI

/// Rendering receives values and actions; it does not start players or observe global state.
struct HomeMusicPresentation {
    var title: String
    var subtitle: String
    var isPlaying: Bool
    var canControlPlayback: Bool
    var progress: Double?
    var elapsedText: String
    var durationText: String
    var album = ""
    var controlError = ""
    var emptyTitle: String = ""
    var emptySubtitle: String = ""
    var albumArt: NSImage? = nil
    var sourceAppIcon: NSImage? = nil
    var duration: TimeInterval = 0
    var canSeek = false
    var isSeeking = false
    var trackID = ""
    var sourceName = ""
    var canOpenPlayer = false
    var shuffleMode: PlaybackShuffleMode?
    var repeatMode: PlaybackRepeatMode?
    var favoriteContext: String?
    var pendingMode: PlaybackModeCommand?
    var isTransportPending = false
    var canControlTrack = false
    var canChangeMode = false
    var artworkGlowEnabled = true
    var reduceAnimations = false
    var contentAnimation: Animation? = nil
}

extension HomeMusicPresentation {
    @MainActor init(manager: NowPlayingManager, appState: AppState) {
        let artist = manager.artist.isEmpty ? manager.album : manager.artist
        self.init(title: manager.title,
                  subtitle: manager.playbackStatusDescription ?? (artist.isEmpty ? L10n.text("Media") : artist),
                  isPlaying: manager.isPlaying, canControlPlayback: manager.canControlPlayback,
                  progress: manager.progress, elapsedText: manager.formattedElapsedTime,
                  durationText: manager.formattedDuration,
                  album: manager.artist.isEmpty || manager.playbackStatusDescription != nil ? "" : manager.album,
                  controlError: manager.controlError, emptyTitle: manager.emptyTitle,
                  emptySubtitle: manager.emptySubtitle, albumArt: manager.albumArt, sourceAppIcon: manager.sourceAppIcon,
                  duration: manager.duration, canSeek: manager.canSeek, isSeeking: manager.isSeeking,
                  trackID: manager.presentationTrackID, sourceName: manager.sourceName,
                  canOpenPlayer: manager.canOpenCurrentPlayer, shuffleMode: manager.shuffleMode,
                  repeatMode: manager.repeatMode, favoriteContext: manager.favoriteContext,
                  pendingMode: manager.pendingModeCommand,
                  isTransportPending: manager.isTransportPending,
                  canControlTrack: manager.canControlTrack,
                  canChangeMode: manager.canChangePlaybackMode,
                  artworkGlowEnabled: appState.musicArtworkGlowEnabled,
                  reduceAnimations: appState.shouldReduceMotion,
                  contentAnimation: appState.contentSwapAnimation)
    }
}

struct HomeNowPlayingPanel: View {
    @ObservedObject private var manager = NowPlayingManager.shared
    @EnvironmentObject private var appState: AppState
    var isDetailed = false
    let availableWidth: CGFloat

    var body: some View {
        let data = HomeMusicPresentation(manager: manager, appState: appState)
        HomeNowPlayingContent(data: data, isDetailed: isDetailed, availableWidth: availableWidth,
            previousTrack: { interact(manager.previousTrack) }, togglePlayPause: { interact(manager.togglePlayPause) },
            nextTrack: { interact(manager.nextTrack) },
            seek: { manager.seek(to: data.duration * $0, for: data.trackID) },
            openPlayer: { manager.openCurrentPlayer(fromIsland: appState) }, openPlayback: appState.presentNowPlaying,
            toggleShuffle: {
                guard data.trackID == manager.presentationTrackID, data.shuffleMode == manager.shuffleMode else { return }
                interact(manager.toggleShuffle)
            },
            cycleRepeat: {
                guard data.trackID == manager.presentationTrackID, data.repeatMode == manager.repeatMode else { return }
                interact(manager.cycleRepeatMode)
            },
            beginInteraction: { appState.beginCompactControlInteraction() })
    }

    private func interact(_ action: () -> Void) {
        appState.beginCompactControlInteraction()
        action()
    }
}

/// Shared composition for the Home card and the full playback page. Controls
/// stay in place across track changes; only confirmed metadata fades between songs.
struct HomeNowPlayingContent: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let data: HomeMusicPresentation
    var isDetailed = false
    let availableWidth: CGFloat
    var previousTrack: () -> Void = {}
    var togglePlayPause: () -> Void = {}
    var nextTrack: () -> Void = {}
    var seek: (Double) -> Void = { _ in }
    var openPlayer: () -> Void = {}
    var openPlayback: () -> Void = {}
    var toggleShuffle: () -> Void = {}
    var cycleRepeat: () -> Void = {}
    var beginInteraction: () -> Void = {}

    private var trackAnimation: Animation? {
        reduceMotion || data.reduceAnimations ? .easeOut(duration: 0.1) : data.contentAnimation
    }

    private var wide: Bool { availableWidth >= 360 }
    private var artworkSize: CGFloat {
        if !wide { return 64 }
        return isDetailed && availableWidth >= 480 ? 124 : 88
    }
    private var controlsWidth: CGFloat { wide ? availableWidth - artworkSize - 20 : availableWidth }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !isDetailed {
                HomePanelHeading(title: L10n.text("Now Playing"), action: openPlayback)
                    .accessibilityHint(Text("Open playback page"))
            }
            if data.title.isEmpty {
                IslandEmptyState(icon: "music.note.house", title: Text(data.emptyTitle), subtitle: Text(data.emptySubtitle))
            } else {
                if wide {
                    HStack(spacing: 20) {
                        artwork(size: artworkSize)
                        VStack(alignment: .leading, spacing: 8) {
                            metadata.frame(minHeight: isDetailed ? 56 : nil)
                            seekBar
                            controlsRow
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        artwork(size: artworkSize)
                        VStack(alignment: .leading, spacing: 4) {
                            metadata
                            if !isDetailed && availableWidth >= 200 { transport }
                        }
                    }
                    seekBar
                    if isDetailed || availableWidth < 200 { controlsRow }
                }
                if !data.controlError.isEmpty {
                    Text(data.controlError).font(IslandTypography.metadata).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metadata: some View {
        let secondary = (isDetailed || wide) && !data.album.isEmpty
            ? data.subtitle + " · " + data.album : data.subtitle
        return VStack(alignment: .leading, spacing: 2) {
            if isDetailed {
                if wide {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        titleLabel.frame(maxWidth: .infinity, alignment: .leading)
                        source.frame(maxWidth: controlsWidth * 0.4, alignment: .trailing)
                    }
                } else {
                    titleLabel
                    source
                }
            } else {
                Button(action: openPlayback) { titleLabel }
                    .buttonStyle(IslandButtonStyle())
                    .accessibilityHint(Text("Open playback page"))
            }
            Text(secondary)
                .contentTransition(.opacity)
                .font(IslandTypography.secondary).foregroundStyle(IslandPalette.secondary)
                .lineLimit(1).help(secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(trackAnimation, value: data.trackID)
    }

    private var titleLabel: some View {
        Text(data.title)
            .contentTransition(.opacity)
            .font(.system(size: isDetailed ? 16 : 14, weight: .semibold))
            .lineLimit(isDetailed && wide ? 2 : 1)
            .help(data.title)
    }

    @ViewBuilder private var source: some View {
        if !data.sourceName.isEmpty {
            Button(action: openPlayer) {
                HStack(spacing: 4) {
                    if let icon = data.sourceAppIcon {
                        Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                    }
                    Text(data.sourceName).lineLimit(1)
                    if data.canOpenPlayer { Image(systemName: "arrow.up.forward") }
                }
                .font(IslandTypography.secondary)
            }
            .buttonStyle(IslandButtonStyle())
            .disabled(!data.canOpenPlayer)
            .accessibilityLabel(data.canOpenPlayer ? L10n.format("Open %@", data.sourceName) : data.sourceName)
            .help(data.sourceName)
        }
    }

    private func artwork(size: CGFloat) -> some View {
        ZStack {
            Button(action: openPlayer) {
                ZStack(alignment: .bottomTrailing) {
                    AlbumArtView(image: data.albumArt, size: size, glowEnabled: data.artworkGlowEnabled)
                    if !isDetailed, let icon = data.sourceAppIcon {
                        Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .offset(x: 3, y: 3)
                    }
                }
                .frame(width: size, height: size)
                .contentShape(Rectangle())
            }
            .buttonStyle(IslandButtonStyle())
            .disabled(!data.canOpenPlayer)
            .help(L10n.format("Open %@", data.sourceName))
            .accessibilityLabel(L10n.format("Open %@", data.sourceName))
        }
        .frame(width: size, height: size)
    }

    private var seekBar: some View {
        PlaybackSeekBar(progress: data.progress, duration: data.duration, elapsedText: data.elapsedText,
                        durationText: data.durationText, canSeek: data.canSeek, isSeeking: data.isSeeking,
                        trackID: data.trackID, onSeek: seek)
            .frame(minHeight: 36)
    }

    // Equal, reserved side regions keep the transport centered when capabilities change.
    @ViewBuilder private var controlsRow: some View {
        if isDetailed {
            if controlsWidth >= 288 {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        favorite
                        Spacer(minLength: 0)
                        if let mode = data.shuffleMode {
                            modeButton("shuffle", label: shuffleDescription(mode), selected: mode != .off,
                                       pending: data.pendingMode == .shuffle(mode.toggled), action: toggleShuffle)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                    transport
                    HStack(spacing: 6) {
                        if let mode = data.repeatMode {
                            modeButton(mode == .track ? "repeat.1" : "repeat",
                                       label: repeatDescription(mode), selected: mode != .off,
                                       pending: data.pendingMode == .repeatMode(mode.next), action: cycleRepeat)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                }
            } else if controlsWidth >= 210 {
                HStack(spacing: 4) {
                    favorite.frame(maxWidth: .infinity, alignment: .leading)
                    transport
                    modeMenu.frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                transport.frame(maxWidth: .infinity)
                HStack {
                    favorite
                    modeMenu
                }
            }
        } else {
            transport.frame(maxWidth: .infinity)
        }
    }

    private var favorite: some View {
        ZStack {
            if let context = data.favoriteContext {
                PlaybackFavoriteButton(context: context, controlsPending: !data.canControlTrack,
                                       beginInteraction: beginInteraction)
            }
        }
        .frame(width: 32, height: 32)
    }

    private var modeMenu: some View {
        var items: [IslandMenuItem] = []
        if let mode = data.shuffleMode {
            items.append(IslandMenuItem(title: shuffleDescription(mode), symbol: "shuffle",
                                        isSelected: mode != .off, action: toggleShuffle))
        }
        if let mode = data.repeatMode {
            items.append(IslandMenuItem(title: repeatDescription(mode), symbol: mode == .track ? "repeat.1" : "repeat",
                                        isSelected: mode != .off, action: cycleRepeat))
        }
        return ZStack {
            if !items.isEmpty {
                IslandMenuButton(label: L10n.text("Playback controls"),
                                 symbol: data.pendingMode == nil ? "ellipsis" : "hourglass",
                                 module: .nowPlaying, items: items)
                    .disabled(!data.canChangeMode)
            }
        }
        .frame(width: 32, height: 32)
    }

    private func modeButton(_ symbol: String, label: String, selected: Bool, pending: Bool,
                            action: @escaping () -> Void) -> some View {
        let description = pending ? L10n.text("Updating playback mode…") : label
        return Button(action: action) {
            PlaybackOptionIcon(symbol: symbol, selected: selected, status: pending ? "hourglass" : nil)
        }
        .buttonStyle(IslandButtonStyle(.icon))
        .disabled(!data.canChangeMode)
        .help(description)
        .accessibilityLabel(label)
        .accessibilityValue(pending ? description : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var transport: some View {
        HStack(spacing: isDetailed ? 8 : 4) {
            skipButton("backward.fill", label: "Previous track", action: previousTrack)
            PlaybackToggleButton(isPlaying: data.isPlaying, pending: data.isTransportPending,
                                 detailed: isDetailed, action: togglePlayPause)
            skipButton("forward.fill", label: "Next track", action: nextTrack)
        }
        .fixedSize()
        .disabled(!data.canControlPlayback)
    }

    private func skipButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(IslandPalette.primary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle(.icon))
        .help(L10n.text(label))
        .accessibilityLabel(L10n.text(label))
    }

    private func repeatDescription(_ mode: PlaybackRepeatMode) -> String {
        switch mode {
        case .off: return L10n.text("Repeat off — repeat all next")
        case .playlist: return L10n.text("Repeat all — repeat one next")
        case .track: return L10n.text("Repeat one — turn repeat off next")
        }
    }

    private func shuffleDescription(_ mode: PlaybackShuffleMode) -> String {
        switch mode {
        case .off: return L10n.text("Shuffle off — enable shuffle")
        case .albums: return L10n.text("Shuffle albums — disable shuffle")
        case .tracks: return L10n.text("Shuffle tracks — disable shuffle")
        }
    }
}

struct PlaybackOptionIcon: View {
    let symbol: String
    let selected: Bool
    let status: String?

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? IslandPalette.primary : IslandPalette.tertiary)
            .frame(width: 32, height: 32)
            .overlay(alignment: .bottomTrailing) {
                if let status {
                    Image(systemName: status)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(IslandPalette.secondary)
                        .frame(width: 10, height: 10)
                        .padding(1)
                }
            }
            .contentShape(Rectangle())
    }
}

struct PlaybackToggleButton: View {
    @Environment(\.islandMotion) private var motion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPlaying: Bool
    let pending: Bool
    var detailed = false
    let action: () -> Void

    var body: some View {
        let label = L10n.text(isPlaying ? "Pause" : "Play")
        Button(action: action) {
            ZStack {
                if pending {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: detailed ? 22 : 20, weight: .semibold))
                        .foregroundStyle(IslandPalette.primary)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? .easeOut(duration: 0.08) : motion.feedback, value: isPlaying)
                }
            }
            .frame(width: 40, height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle(.icon))
        .help(label)
        .accessibilityLabel(label)
    }
}
