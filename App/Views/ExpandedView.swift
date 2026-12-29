import SwiftUI

struct ExpandedView: View {
    @EnvironmentObject var appState: AppState
    let module: ActiveModule?

    var body: some View {
        ZStack(alignment: .top) {
            if let module {
                IslandContentScope(state: .expanded, module: module) {
                    ModuleContent(module: module, full: false)
                        .padding(.horizontal, module == .builtIn(.nowPlaying) ? 4 : 8)
                }
                .id(module)
                .transition(appState.motion.transition)
            } else {
                // Default expanded view - show quick summary
                HStack(spacing: 16) {
                    ModuleSummaryItem(icon: "battery.100", label: Text("Battery"))
                    ModuleSummaryItem(icon: "music.note", label: Text("Music"))
                    ModuleSummaryItem(icon: "calendar", label: Text("Calendar"))
                    ModuleSummaryItem(icon: "tray.full.fill", label: Text("Shelf"))
                }
                .padding(.horizontal, 8)
            }
        }
        .animation(appState.contentSwapAnimation, value: module)
        .padding(.vertical, 2)
        .overlay(alignment: .bottomTrailing) { PendingIslandEventsMenu().padding(2) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct ModuleSummaryItem: View {
    let icon: String
    let label: Text

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 18))
            label
                .font(.system(size: 9, weight: .medium))
        }
        .foregroundStyle(IslandPalette.secondary)
    }
}

/// The two expanded surfaces share a single typed router.
struct ModuleContent: View {
    let module: ActiveModule
    let full: Bool
    var shelf: ShelfStore? = nil
    @EnvironmentObject private var appState: AppState

    @ViewBuilder var body: some View {
        switch module {
        case .builtIn(.volumeHUD):
            SystemHUDExpandedView()
        case .builtIn(.battery):
            BatteryExpandedView()
        case .builtIn(.shelf):
            if full { ShelfFullExpandedView(shelf: shelf) } else { ShelfExpandedView() }
        case .builtIn(.calendar):
            CalendarExpandedView()
        case .builtIn(.weather):
            WeatherExpandedView(preferences: appState.weatherPreferences)
        case .builtIn(.notifications):
            NotificationExpandedView()
        case .builtIn(.teleprompter):
            TeleprompterExpandedView()
        case .builtIn(.agent):
            if full { AgentFullExpandedView() } else { AgentExpandedView() }
        case .builtIn(.tools):
            ToolsView()
        case .builtIn(.nowPlaying):
            NowPlayingExpandedView()
        case .builtIn(.connectivity):
            ConnectivityExpandedView()
        }
    }
}
