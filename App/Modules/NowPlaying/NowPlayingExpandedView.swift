import SwiftUI

struct NowPlayingExpandedView: View {
    @ObservedObject private var manager = NowPlayingManager.shared
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var viewport: IslandViewport
    @Environment(\.islandPresentationState) private var presentationState

    var body: some View {
        if (presentationState ?? appState.currentState) == .fullExpanded {
            HomeNowPlayingPanel(isDetailed: true, availableWidth: viewport.layout(for: appState).pageWidth)
        } else {
            let trackID = manager.presentationTrackID
            let duration = manager.duration
            HStack(spacing: 12) {
                NowPlayingSourceButton {
                    AlbumArtView(image: manager.albumArt, size: 56, glowEnabled: appState.musicArtworkGlowEnabled)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Button(action: appState.presentNowPlaying) {
                        Text(manager.title)
                            .contentTransition(.opacity)
                            .animation(appState.contentSwapAnimation, value: manager.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .buttonStyle(IslandButtonStyle())
                    .help(L10n.text("Open playback page"))
                    Text(manager.playbackStatusDescription ?? manager.artist)
                        .contentTransition(.opacity)
                        .animation(appState.contentSwapAnimation, value: manager.artist)
                        .font(.system(size: 11))
                        .foregroundStyle(IslandPalette.secondary)
                        .lineLimit(1)
                    PlaybackSeekBar(progress: manager.progress, duration: manager.duration,
                                    elapsedText: manager.formattedElapsedTime, durationText: manager.formattedDuration,
                                    canSeek: manager.canSeek, isSeeking: manager.isSeeking,
                                    trackID: trackID, showsTimes: false) {
                        manager.seek(to: duration * $0, for: trackID)
                    }
                    if !manager.controlError.isEmpty {
                        Text(manager.controlError).font(IslandTypography.metadata).foregroundStyle(.orange)
                            .lineLimit(1).help(manager.controlError)
                    }
                }
                PlaybackToggleButton(isPlaying: manager.isPlaying, pending: manager.isTransportPending,
                                     action: manager.togglePlayPause)
                    .disabled(!manager.canControlPlayback)
            }
        }
    }
}

struct NowPlayingSourceButton<Label: View>: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var manager = NowPlayingManager.shared
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button {
            appState.beginCompactControlInteraction()
            manager.openCurrentPlayer(fromIsland: appState)
        } label: { label() }
        .buttonStyle(IslandButtonStyle())
        .disabled(!manager.canOpenCurrentPlayer)
        .help(L10n.format("Open %@", manager.sourceName))
        .accessibilityLabel(L10n.format("Open %@", manager.sourceName))
    }
}

/// One native slider for Home, the hover card and the playback page. Dragging
/// owns only a local preview; the manager owns pending and confirmed positions.
struct PlaybackSeekBar: View {
    @EnvironmentObject private var appState: AppState
    let progress: Double?
    let duration: TimeInterval
    let elapsedText: String
    let durationText: String
    let canSeek: Bool
    let isSeeking: Bool
    let trackID: String
    var showsTimes = true
    var onSeek: (Double) -> Void

    @State private var choosingTarget = false
    @State private var draggedProgress: Double?
    @State private var editingTrackID: String?
    @State private var interaction: IslandInteractionToken?
    @Environment(\.islandContentActive) private var contentActive

    var body: some View {
        VStack(spacing: 0) {
            if canSeek {
                if choosingTarget {
                    HStack(spacing: 6) {
                        Text("Jump to…").font(IslandTypography.metadata)
                        slider(at: 0.5)
                        Button { endEditing() } label: { Image(systemName: "xmark") }
                            .buttonStyle(IslandButtonStyle(.icon)).basicControlSize(.small)
                            .accessibilityLabel(Text("Cancel"))
                    }
                } else if let progress {
                    slider(at: progress)
                } else {
                    Button("Jump to…") { choosingTarget = true }
                        .buttonStyle(IslandButtonStyle(.row))
                        .accessibilityHint(Text("Playback position unavailable"))
                }
            } else if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(IslandPalette.secondary)
                    .frame(height: 16)
                    .accessibilityLabel(L10n.text("Playback position"))
                    .accessibilityValue(elapsedText)
            } else if !showsTimes {
                Text(durationText.isEmpty && elapsedText != "—:—" ? elapsedText : L10n.text("Playback position unavailable"))
                    .font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary).lineLimit(1)
            }
            if showsTimes {
                HStack {
                    Text(displayedTime)
                    Spacer(minLength: 4)
                    if isSeeking { Text(L10n.text("Seeking…")) }
                    Spacer(minLength: 4)
                    if !durationText.isEmpty { Text(durationText) }
                }
                .font(IslandTypography.time)
                .foregroundStyle(IslandPalette.secondary)
                .lineLimit(1)
            }
        }
        .onChange(of: trackID) { _, _ in endEditing() }
        .onChange(of: canSeek) { _, enabled in if !enabled { endEditing() } }
        .onChange(of: progress == nil) { _, missing in
            if missing && !choosingTarget { endEditing() }
        }
        .onChange(of: duration) { _, _ in endEditing() }
        .onChange(of: contentActive) { _, active in if !active { endEditing() } }
        .onDisappear { endEditing() }
    }

    private func slider(at position: Double) -> some View {
        Slider(value: Binding(
            get: { draggedProgress ?? position },
            set: { draggedProgress = $0 }
        ), in: 0...1, onEditingChanged: editingChanged)
        .controlSize(.small)
        .tint(Color(white: 0.9))
        .islandLocalGestures()
        .accessibilityLabel(L10n.text(choosingTarget ? "Jump to…" : "Playback position"))
        .accessibilityValue(displayedTime)
    }

    private var displayedTime: String {
        if let draggedProgress { return formattedTime(draggedProgress * duration) }
        if choosingTarget { return formattedTime(duration / 2) }
        return elapsedText
    }

    private func editingChanged(_ editing: Bool) {
        if editing {
            guard contentActive, canSeek, progress != nil || choosingTarget else { return }
            editingTrackID = trackID
            if interaction == nil { interaction = appState.beginControlInteraction(for: .nowPlaying) }
        } else {
            if contentActive, editingTrackID == trackID, canSeek, let draggedProgress {
                onSeek(draggedProgress)
            }
            endEditing()
        }
    }

    private func endEditing() {
        let wasEditing = editingTrackID != nil
        editingTrackID = nil
        choosingTarget = false
        draggedProgress = nil
        if wasEditing {
            if let interaction { appState.endControlInteraction(interaction) }
            interaction = nil
            // The containing surface may receive its gesture-end after the
            // slider. Keep that release from switching pages or dismissing.
            appState.beginCompactControlInteraction(timeout: 0.25)
        }
    }

    private func formattedTime(_ value: TimeInterval) -> String {
        guard value.isFinite else { return "—:—" }
        let seconds = Int(max(0, value))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
