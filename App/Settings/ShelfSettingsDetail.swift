import SwiftUI

struct ShelfSettingsDetail: View {
    @Binding var expandOnDragApproach: Bool
    @Binding var autoOpenOnDrop: Bool
    @ObservedObject private var shelf = ShelfStore.shared
    var body: some View {
        SettingGroup {
            SettingToggleRow(title: "Expand Shelf early while dragging",
                             description: "Open Shelf when dragged items approach the island, before reaching the screen edge.",
                             isOn: $expandOnDragApproach)
                .accessibilityIdentifier("settings-shelf-drag-approach")
            SettingRowDivider()
            SettingToggleRow(title: "Auto-open Shelf on Drop", isOn: $autoOpenOnDrop)
            SettingRowDivider()
            shelfRetentionRow
        }
    }
    private var shelfRetentionRow: some View {
        SettingPickerRow(title: "Shelf retention", description: "Pinned items are kept", selection: $shelf.retentionDays) {
            ForEach(ShelfRetentionOption.allCases) { option in Text(L10n.text(option.title)).tag(option.rawValue) }
        }
    }
}
