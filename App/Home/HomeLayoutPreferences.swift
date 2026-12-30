import SwiftUI

enum HomePanel: String, CaseIterable, Identifiable {
    case none
    case nowPlaying
    case calendar
    case weather

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Empty"
        case .nowPlaying: return "Now Playing"
        case .calendar: return "Calendar"
        case .weather: return "Weather"
        }
    }

    var iconName: String {
        switch self {
        case .none: return "minus.circle"
        case .nowPlaying: return "music.note"
        case .calendar: return "calendar"
        case .weather: return "cloud.sun.fill"
        }
    }

    var module: ModuleType? {
        guard self != .none else { return nil }
        return ModuleType.allCases.first { $0.definition.homePanel == self }
    }
}

struct HomeLayoutSettingsView: View {
    @EnvironmentObject var appState: AppState
    var body: some View {
        let layout = appState.moduleConfiguration.homeLayout
        VStack(alignment: .leading, spacing: 16) {
            HomeLayoutPreview(layout: layout)
            SettingSupportingText("Choose where panels appear. Module switches are managed separately in Modules.")
            SettingGroup {
                homeSlotRow(title: "Left slot", slot: .leading, layout: layout)
                SettingRowDivider()
                homeSlotRow(title: "Center slot", slot: .center, layout: layout)
                SettingRowDivider()
                homeSlotRow(title: "Right slot", slot: .trailing, layout: layout)
            }
            Button {
                SettingsNavigation.shared.selectedPane = .modules
            } label: {
                Label("Module management", systemImage: "square.grid.2x2")
            }
        }
    }

    private func homeSlotRow(title: String, slot: HomeSlot, layout: HomeLayout) -> some View {
        let selection = Binding(
            get: { appState.moduleConfiguration[slot] },
            set: { appState.setHomePanel($0, for: slot) }
        )
        let reason: String?
        switch layout.states[slot] {
        case .disabled: reason = L10n.text("This module is disabled.")
        case .duplicate: reason = L10n.text("Already shown in an earlier slot.")
        default: reason = nil
        }
        return SettingPickerRow(title: title, description: reason, selection: selection) {
            ForEach(HomePanel.allCases) { panel in
                Label(L10n.text(panel.title), systemImage: panel.iconName).tag(panel)
            }
        }
    }
}

/// The settings preview only needs the resolved order and sample text.
private struct HomeLayoutPreview: View {
    let layout: HomeLayout

    var body: some View {
        GeometryReader { proxy in
            if let reason = layout.emptyReason {
                Text(reason.title).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let columns = HomeColumns(panels: layout.panels, availableWidth: proxy.size.width)
                HStack(spacing: HomeColumns.spacing) {
                    ForEach(layout.panels) { panel in
                        if panel != layout.panels.first { Divider().overlay(.white.opacity(0.2)) }
                        VStack(alignment: .leading, spacing: 10) {
                            Label(L10n.text(panel.title), systemImage: panel.iconName).font(.headline)
                            sample(panel).font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .frame(width: columns.width(for: panel), alignment: .leading)
                    }
                }
            }
        }
        .frame(height: 62)
        .padding(16)
        .foregroundStyle(.white)
        .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
        .accessibilityLabel(Text("Home preview"))
    }

    @ViewBuilder private func sample(_ panel: HomePanel) -> some View {
        switch panel {
        case .nowPlaying: Text("Sample track")
        case .calendar: Text("10:00 · Team meeting")
        case .weather: Label { Text(verbatim: "18°") } icon: { Image(systemName: "sun.max.fill") }
        case .none: EmptyView()
        }
    }
}

enum AnimationLevel: String, CaseIterable, Identifiable {
    case full
    case subtle
    case reduced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .full: return "Full"
        case .subtle: return "Subtle"
        case .reduced: return "Reduced"
        }
    }

    var bounceLimit: Double {
        switch self {
        case .full: return 0.5
        case .subtle: return 0.08
        case .reduced: return 0
        }
    }
}
