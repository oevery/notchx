import SwiftUI

struct CalendarCompactView: View {
    @ObservedObject private var manager = CalendarManager.shared
    @Environment(\.islandContentActive) private var active
    var layout: IslandLayout? = nil

    var body: some View {
        Group {
            if let layout {
                CompactSideSlots(centerGapWidth: layout.compactMinimalCenterGapWidth,
                    sideWidth: layout.compactSideSlotWidth,
                    leading: AnyView(Image(systemName: "calendar")),
                    trailing: AnyView(shortStatus.font(IslandTypography.metadata)
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)))
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                    if let message = manager.todayMessage {
                        Text(message)
                    } else if let event = manager.featuredEvent {
                        Text(event.displayTitle)
                        Text(event.countdown(at: manager.clockNow) ?? L10n.text("All Day"))
                            .foregroundStyle(IslandPalette.secondary).monospacedDigit().fixedSize()
                    }
                }
                .font(IslandTypography.metadata).lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibleStatus))
        .help(accessibleStatus)
        .onChange(of: active, initial: true) { _, visible in
            if visible { manager.refreshVisibleContent() }
        }
    }

    @ViewBuilder private var shortStatus: some View {
        if let issue = manager.issue {
            Image(systemName: issue.symbol)
        } else if !manager.loaded.contains(.today) {
            Image(systemName: "ellipsis")
        } else if let event = manager.featuredEvent {
            Text(event.countdown(at: manager.clockNow, compact: true) ?? L10n.text("All Day"))
        } else if manager.todayEvents.isEmpty {
            Text(CalendarPresentation.formatted(manager.clockNow, template: "Md"))
        } else {
            Image(systemName: "checkmark")
        }
    }

    private var accessibleStatus: String {
        let event = manager.featuredEvent
        return [L10n.text("Calendar"), manager.todayMessage, event?.displayTitle,
                event?.countdown(at: manager.clockNow), event?.timeLabel(calendar: manager.calendar)]
            .compactMap { $0 }.joined(separator: ", ")
    }
}
