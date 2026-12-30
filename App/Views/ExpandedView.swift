import SwiftUI

struct ExpandedView: View {
    @EnvironmentObject var appState: AppState
    let layout: IslandLayout
    private var module: ActiveModule? { layout.activeModule }

    var body: some View {
        ZStack(alignment: .top) {
            if let module {
                IslandContentScope(state: .expanded, module: module) {
                    ModuleContent(module: module, full: false)
                        .modifier(IslandPageLayout(layout: layout))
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
        .overlay(alignment: .bottomTrailing) { PendingIslandEventsMenu().basicControlSize(.small).padding(2) }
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
                .font(IslandTypography.metadata)
        }
        .foregroundStyle(IslandPalette.secondary)
    }
}
