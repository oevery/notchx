import SwiftUI

struct CalendarCompactView: View {
    @ObservedObject private var manager = CalendarManager.shared

    var layout: IslandLayout? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let layout {
                CompactSideSlots(centerGapWidth: layout.compactMinimalCenterGapWidth,
                    sideWidth: layout.compactSideSlotWidth,
                    leading: AnyView(Image(systemName: "calendar").accessibilityLabel(Text("Calendar"))),
                    trailing: AnyView(Text(verbatim: manager.featuredCountdown ?? "—")
                        .font(IslandTypography.metadata).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)))
            } else if let event = manager.featuredEvent, let countdown = manager.featuredCountdown {
                Text(event.title ?? L10n.text("Event"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Text(countdown)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.6))
            } else {
                Text("No events")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.5))
            }
        }
        .onAppear { manager.updateClock() }
    }
}
