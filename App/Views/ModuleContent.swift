import SwiftUI

/// The two expanded surfaces share a single typed router.
struct ModuleContent: View {
    let module: ActiveModule
    let full: Bool
    var shelf: ShelfStore? = nil
    @EnvironmentObject private var appState: AppState

    @ViewBuilder var body: some View {
        switch module {
        case .builtIn(.volumeHUD):
            scrollSummary { SystemHUDExpandedView(media: appState.mediaAppVolumeManager) }
        case .builtIn(.battery):
            IslandReadingArea(alignment: full ? .top : .center) { BatteryExpandedView() }
        case .builtIn(.shelf):
            if full { ShelfFullExpandedView(shelf: shelf) }
            else { IslandReadingArea(alignment: .center) { ShelfExpandedView() } }
        case .builtIn(.calendar):
            scrollSummary { CalendarExpandedView(manager: appState.calendarManager) }
        case .builtIn(.weather):
            scrollSummary {
                WeatherExpandedView(manager: appState.weatherManager, preferences: appState.weatherPreferences)
            }
        case .builtIn(.notifications):
            scrollSummary { NotificationExpandedView(manager: appState.notificationFeed ?? .shared) }
        case .builtIn(.teleprompter):
            TeleprompterExpandedView()
        case .builtIn(.agent):
            if full { AgentFullExpandedView() }
            else { IslandReadingArea(alignment: .center) { AgentExpandedView() } }
        case .builtIn(.tools):
            if appState.isKeyboardCleaningActive {
                ToolsView()
            } else {
                IslandReadingArea(alignment: full ? .top : .center) { ToolsView() }
            }
        case .builtIn(.nowPlaying):
            IslandReadingArea(alignment: .center) { NowPlayingExpandedView() }
        case .builtIn(.connectivity):
            scrollSummary { ConnectivityExpandedView() }
        }
    }

    /// These detail pages own their scrolling and pinned controls.
    @ViewBuilder
    private func scrollSummary<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        if full { content() }
        else { IslandReadingArea(alignment: .center, content: content) }
    }
}
