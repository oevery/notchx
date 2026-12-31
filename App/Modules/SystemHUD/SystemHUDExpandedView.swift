import SwiftUI
import AppKit

struct SystemHUDExpandedView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.islandPresentationState) private var presentationState
    @ObservedObject private var volumeManager = VolumeManager.shared

    @Environment(\.islandContentActive) private var contentActive
    @ObservedObject private var media: MediaAppVolumeManager
    @State private var mediaOwner = UUID()
    @State private var overshootScale: CGFloat = 1.0

    init(media: MediaAppVolumeManager? = nil) {
        self.media = media ?? .shared
    }

    var body: some View {
        Group {
            if appState.activeBuiltInModule == .volumeHUD && (presentationState ?? appState.currentState) == .fullExpanded {
                fullExpandedVolumeView
            } else {
                defaultHUDView
            }
        }
        .onChange(of: volumeManager.volume) { _, newValue in
            if volumeManager.volumeAvailable && (newValue <= 0 || newValue >= 1.0) {
                triggerOvershoot()
            }
        }
    }

    private var defaultHUDView: some View {
        HStack(spacing: 12) {
            speaker
            VStack(spacing: 6) {
                HStack {
                    Text(volumeManager.outputDisplayName).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    percentage
                }
                systemSlider
            }
        }
    }

    private var speaker: some View {
        Image(systemName: volumeManager.volumeIconName)
            .font(.system(size: 18, weight: .semibold))
            .scaleEffect(appState.shouldReduceMotion ? 1 : overshootScale)
            .frame(width: 24)
    }

    private var percentage: some View {
        Text(verbatim: volumeManager.volumeText)
            .font(IslandTypography.time)
            .frame(minWidth: 40, alignment: .trailing)
    }

    @ViewBuilder private var systemSlider: some View {
        if volumeManager.volumeAvailable {
            let output = volumeManager.selectedOutputDeviceID
            SliderBar(value: Binding(get: { volumeManager.volume }, set: { value in
                guard output == volumeManager.selectedOutputDeviceID else { return }
                volumeManager.setVolume(value)
            }))
            .id(output)
            .disabled(!volumeManager.canSetVolume)
        } else {
            Text("Volume unavailable").font(IslandTypography.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var fullExpandedVolumeView: some View {
        IslandReadingPage {
            outputControls.padding(.bottom, 10)
        } content: {
            volumeDetails
        }
        .onAppear { volumeManager.refreshOutputDevices() }
        .onChange(of: contentActive && appState.volumeHUDEnabled, initial: true) { _, active in
            media.setVisible(active, owner: mediaOwner)
        }
        .onDisappear { media.setVisible(false, owner: mediaOwner) }
    }

    private var outputControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                let devices = volumeManager.outputDevices
                let selected = devices.firstIndex { $0.id == volumeManager.selectedOutputDeviceID }
                IslandMenuButton(label: L10n.text("Output device"), title: volumeManager.outputDisplayName,
                    identifier: "volume-output-device", module: .volumeHUD,
                    items: devices.map { device in
                        IslandMenuItem(title: device.name, symbol: device.icon) { volumeManager.selectOutputDevice(device) }
                    }, selectedIndex: selected, limitToAvailableWidth: true)
                    .islandInputChrome(insetsContent: false)
                    .help(volumeManager.outputDisplayName)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(volumeManager.isMuted ? L10n.text("Unmute") : L10n.text("Mute")) { volumeManager.toggleMute() }
                    .disabled(!volumeManager.canMute || !volumeManager.muteAvailable)
                    .buttonStyle(IslandButtonStyle(.secondary))
                    .fixedSize()
                    .accessibilityIdentifier("volume-mute")
            }
            .basicControlSize(.small)
            HStack(spacing: 10) {
                speaker
                systemSlider
                percentage
            }
            if !volumeManager.canSetVolume || !volumeManager.volumeAvailable {
                HStack {
                    if !volumeManager.canSetVolume {
                        Text("This output device does not support system volume control.")
                    }
                    Button("Sound Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                            appState.openExternalURL(url, for: .volumeHUD)
                        }
                    }.buttonStyle(IslandButtonStyle(.secondary))
                }.font(IslandTypography.metadata)
            }
            if let error = volumeManager.controlError {
                IslandStatusLabel(title: Text(verbatim: error), icon: "exclamationmark.triangle", needsAttention: true)
            }
        }
    }

    private var volumeDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            IslandDivider()
            HStack {
                IslandSectionHeading(title: Text("Media Apps"))
                Image(systemName: "info.circle")
                    .help(L10n.text("Media app sliders support selected players and browser media only. They are not a system-wide app mixer."))
            }
            if media.mediaAppVolumes.isEmpty {
                Text("No supported media apps are currently playing.")
                    .font(.system(size: 11))
                    .foregroundStyle(IslandPalette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(displayedApps) { app in
                    MediaAppVolumeRow(app: app, editing: { active in
                        dragOrder = active ? media.mediaAppVolumes.map(\.id) : []
                    }) { newValue in
                        media.setMediaAppVolume(appID: app.id, volume: newValue)
                    }
                    if media.failedAppIDs.contains(app.id) {
                        IslandStatusLabel(title: Text(L10n.format("Could not adjust %@ volume.", app.appName)),
                                          icon: "exclamationmark.triangle", needsAttention: true)
                    }
                }
            }
        }
    }

    @State private var dragOrder: [String] = []

    private var displayedApps: [MediaAppVolume] {
        guard !dragOrder.isEmpty else { return media.mediaAppVolumes }
        return dragOrder.compactMap { id in media.mediaAppVolumes.first { $0.id == id } }
    }

    private func triggerOvershoot() {
        guard !appState.shouldReduceMotion else { return }
        withAnimation(Constants.overshootBounce) {
            overshootScale = 1.15
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation(Constants.overshootBounce) {
                overshootScale = 1.0
            }
        }
    }
}

private struct MediaAppVolumeRow: View {
    let app: MediaAppVolume
    let editing: (Bool) -> Void
    let onChange: (Float) -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let appIcon = appIconImage {
                Image(nsImage: appIcon).resizable().frame(width: 16, height: 16)
            } else {
                Image(systemName: app.iconName).frame(width: 16)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Text(app.appName).frame(width: 104, alignment: .leading)
                    status
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.appName).lineLimit(1).truncationMode(.middle)
                    status
                }
            }.help(app.appName)
            SliderBar(value: Binding(get: { app.volume }, set: onChange), label: app.appName, editingChanged: editing)
                .frame(minWidth: 80)
            Text("\(Int(app.volume * 100))%")
                .font(IslandTypography.time).frame(width: 40, alignment: .trailing)
        }.font(IslandTypography.secondary)
    }

    private var status: some View {
        Text(app.statusText)
            .foregroundStyle(app.isPlaying ? AnyShapeStyle(Color.green) : AnyShapeStyle(IslandPalette.secondary))
            .fixedSize()
    }

    private var appIconImage: NSImage? {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: appURL.path)
    }
}

// MARK: - Slider Bar

struct SliderBar: View {
    @EnvironmentObject private var appState: AppState
    @Binding var value: Float
    var label = L10n.text("Volume")
    var editingChanged: (Bool) -> Void = { _ in }
    @State private var interaction: IslandInteractionToken?
    @Environment(\.islandContentActive) private var contentActive

    var body: some View {
        Slider(value: $value, in: 0...1) { editing in
            if editing {
                guard interaction == nil else { return }
                editingChanged(true)
                interaction = appState.beginControlInteraction(for: .volumeHUD)
            } else { endDragging() }
        }
        .accessibilityLabel(Text(verbatim: label))
        .islandLocalGestures()
        .onChange(of: contentActive) { _, active in if !active { endDragging() } }
        .onDisappear { endDragging() }
    }

    private func endDragging() {
        guard let interaction else { return }
        self.interaction = nil
        editingChanged(false)
        appState.endControlInteraction(interaction)
    }
}
