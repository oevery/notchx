import SwiftUI

struct NotificationSettingsDetail: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var notificationManager = NotificationManager.shared
    var body: some View {
        IslandEventSettings(module: .notifications)
        SettingSectionLabel(title: "Banner style")
        SettingGroup {
            HStack {
                ForEach(NoticeStyle.allCases, id: \.self) { style in
                    Button {
                        notificationManager.configure { $0.style = style }
                    } label: {
                        VStack(spacing: 6) {
                            VStack(spacing: style == .integrated ? 0 : 5) {
                                UnevenRoundedRectangle(bottomLeadingRadius: 5, bottomTrailingRadius: 5)
                                    .fill(.black).frame(width: 54, height: 10)
                                HStack(spacing: 5) {
                                    Circle().fill(.blue).frame(width: 14, height: 14)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Capsule().frame(width: 35, height: 3)
                                        Capsule().opacity(0.6).frame(width: 48, height: 2)
                                    }
                                }
                                .foregroundStyle(style == .native ? Color.primary : .white)
                                .frame(width: 96, height: 27)
                                .background(style == .native ? Color.secondary.opacity(0.24) : .black,
                                            in: RoundedRectangle(cornerRadius: style == .floating ? 14 : 7))
                            }.frame(height: 50, alignment: .top)
                            Text(style.title).font(.callout)
                        }
                        .frame(maxWidth: .infinity).padding(6)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(
                            notificationManager.preferences.style == style ? Color.accentColor : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(notificationManager.preferences.style == style ? .isSelected : [])
                }
            }.padding(8)
            SettingToggleRow(title: "Expand preview on hover", isOn: preference(\.expand))
            SettingRow(title: "Test notification") {
                Menu(L10n.text("Show sample")) {
                    Button("Long message") { preview(.calendar, long: true) }
                    ForEach(NoticeEvent.Kind.allCases, id: \.self) { kind in
                        Button(kind.title) { preview(kind) }
                    }
                }.fixedSize()
            }
        }
        SettingSectionLabel(title: "NotchX alerts")
        SettingGroup {
            ForEach(NoticeCategory.allCases, id: \.self) { category in
                SettingDisclosureGroup(title: category.title) {
                    ForEach(NoticeEvent.Kind.allCases.filter { $0.category == category }, id: \.self) { kind in
                        SettingPickerRow(title: kind.title, selection: Binding(
                            get: { notificationManager.preferences.delivery(for: kind) },
                            set: { next in notificationManager.configure { $0.delivery[kind.rawValue] = next } }
                        )) {
                            ForEach(NoticeDelivery.allCases, id: \.self) { delivery in
                                Text(delivery.title).tag(delivery)
                            }
                        }
                    }
                }
            }
        }
        SettingSectionLabel(title: "Privacy and history")
        SettingGroup {
            SettingToggleRow(title: "Show previews", description: "Show event titles and details in banners and history.",
                             isOn: $appState.notificationPreviewsEnabled, identifier: "settings-notification-previews")
            SettingRowDivider()
            SettingNumberRow(title: "Retained items", description: "How many feed items stay available in the island.",
                             value: $appState.notificationMaxRetainedItems, step: 1, range: 1...50, unit: "")
        }
    }

    private func preference(_ key: WritableKeyPath<NoticePreferences, Bool>) -> Binding<Bool> {
        Binding(get: { notificationManager.preferences[keyPath: key] },
                set: { next in notificationManager.configure { $0[keyPath: key] = next } })
    }

    private func preview(_ kind: NoticeEvent.Kind, long: Bool = false) {
        let text = long ? L10n.text("Tomorrow’s meeting has moved to 2 PM. The updated agenda is in your inbox.")
            : L10n.text("Sample notification. No action will run.")
        let item = NoticeEvent(id: "sample", kind: kind, action: .module(.notifications),
                               timestamp: .now, detail: text)
        appState.notificationPanel?.show(manager: notificationManager,
                                         style: notificationManager.preferences.style, sample: item)
    }
}
