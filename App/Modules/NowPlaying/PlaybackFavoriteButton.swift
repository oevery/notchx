import SwiftUI

struct PlaybackFavoriteButton: View {
    let context: String
    var controlsPending = false
    var beginInteraction: () -> Void = {}
    var openSystemSettings: () -> Bool = { PermissionsManager.shared.openAccessibilitySettings() }
    @EnvironmentObject private var appState: AppState
    @Environment(\.islandContentActive) private var contentActive
    @StateObject var controller = PlaybackFavoriteController()
    @State private var settingsOpenFailed = false

    private var state: PlaybackFavoriteState {
        guard controller.context == context else { return .unknown }
        if controller.needsPermission { return settingsOpenFailed ? .settingsFailed : .locked }
        if controller.isPending { return .updating }
        if controller.error { return .failed }
        guard let liked = controller.state else { return .unknown }
        return liked ? .liked : .unliked
    }

    var body: some View {
        let displayed = state
        Button {
            guard contentActive, !controlsPending, state == displayed else { return }
            beginInteraction()
            if controller.needsPermission {
                settingsOpenFailed = !appState.performExternalAction(for: .nowPlaying, action: openSystemSettings)
            } else {
                controller.toggle(context: context)
            }
        } label: {
            displayed.icon
        }
        .buttonStyle(IslandButtonStyle(.icon))
        .disabled(controlsPending || !displayed.canActivate)
        .help(displayed.label)
        .accessibilityLabel(displayed.label)
        .accessibilityValue(displayed.value)
        .task(id: contentActive ? context : nil) {
            settingsOpenFailed = false
            guard contentActive else { controller.reset(context: nil); return }
            controller.reset(context: context)
            await controller.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
                await controller.refresh()
            }
        }
        .onChange(of: controller.needsPermission) { _, _ in settingsOpenFailed = false }
        .onChange(of: context) { _, newContext in
            if controller.context != newContext { controller.reset(context: newContext) }
        }
        .onChange(of: contentActive) { _, active in
            if !active { controller.reset(context: nil) }
        }
        .onChange(of: controlsPending) { _, pending in
            if pending { controller.cancelOperation() }
        }
        .onDisappear { controller.reset(context: nil) }
    }
}

enum PlaybackFavoriteState {
    case unknown, locked, settingsFailed, liked, unliked, updating, failed

    var canActivate: Bool { self == .locked || self == .settingsFailed || self == .liked || self == .unliked }

    var label: String {
        switch self {
        case .unknown: L10n.text("Favorite state unavailable")
        case .locked: L10n.text("Enable Accessibility for NotchX to use favorites")
        case .settingsFailed: L10n.text("Could not open System Settings.") + " " + L10n.text("Retry")
        case .liked: L10n.text("Remove from favorites")
        case .unliked: L10n.text("Add to favorites")
        case .updating: L10n.text("Updating favorite…")
        case .failed: L10n.text("Could not confirm favorite. Try again shortly.")
        }
    }

    var value: String {
        switch self {
        case .liked: L10n.text("Liked")
        case .unliked: L10n.text("Not liked")
        default: L10n.text("Unknown")
        }
    }

    private var status: String? {
        switch self {
        case .locked: "lock.fill"
        case .failed, .settingsFailed: "exclamationmark"
        case .updating: "hourglass"
        default: nil
        }
    }

    var icon: some View {
        PlaybackOptionIcon(symbol: self == .liked ? "heart.fill" : "heart", selected: self == .liked, status: status)
    }
}
