import SwiftUI

struct WeatherFreshnessView: View {
    @ObservedObject var manager: WeatherManager
    @Environment(\.islandContentActive) private var contentActive
    var body: some View {
        if let updated = manager.lastUpdated {
            if contentActive {
                TimelineView(.periodic(from: Date(), by: 60)) { context in label(updated: updated, now: context.date) }
            } else { label(updated: updated, now: Date()) }
        }
    }
    private func label(updated: Date, now: Date) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { freshness(updated: updated, now: now) }
            VStack(alignment: .leading, spacing: 2) { freshness(updated: updated, now: now) }
        }
        .font(IslandTypography.metadata).foregroundStyle(IslandPalette.secondary)
    }

    @ViewBuilder private func freshness(updated: Date, now: Date) -> some View {
        HStack(spacing: 4) {
            Text("Updated")
            Text(updated, style: .time)
        }
        if manager.isStale(at: now) { Text("Outdated forecast").foregroundStyle(.orange) }
    }
}
