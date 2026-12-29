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
        VStack(alignment: .leading, spacing: 16) {
            SettingSupportingText("Choose where panels appear. Module switches are managed separately in Modules.")
            SettingGroup {
                homeSlotRow(title: "Left slot", slot: .leading)
                SettingRowDivider()
                homeSlotRow(title: "Center slot", slot: .center)
                SettingRowDivider()
                homeSlotRow(title: "Right slot", slot: .trailing)
            }
        }
    }
    private func homeSlotRow(title: String, slot: HomeSlot) -> some View {
        let selection = Binding(
            get: { appState.moduleConfiguration[slot] },
            set: { appState.setHomePanel($0, for: slot) }
        )
        return SettingPickerRow(title: title, selection: selection) {
            ForEach(HomePanel.allCases) { panel in
                Label(L10n.text(panel.title), systemImage: panel.iconName).tag(panel)
            }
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
