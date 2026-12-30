import SwiftUI

struct BatteryExpandedView: View {
    @ObservedObject private var manager = BatteryManager.shared
    @EnvironmentObject var appState: AppState
    @Environment(\.islandPresentationState) private var presentationState

    var body: some View {
        Group {
            if (presentationState ?? appState.currentState) == .fullExpanded {
                fullExpandedView
            } else {
                defaultExpandedView
            }
        }
    }

    private var defaultExpandedView: some View {
        HStack(spacing: 16) {
            Image(systemName: manager.batteryIconName)
                .font(.system(size: 32))
                .foregroundColor(batteryColor)
                .symbolEffectsRemoved(appState.shouldReduceMotion)
                .symbolEffect(.bounce, value: manager.isCharging)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: manager.levelText)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(.white)

                    Spacer()

                    Text(manager.powerSource)
                        .font(.system(size: 11))
                        .foregroundStyle(IslandPalette.secondary)
                }

                if manager.hasLoadedInitialSnapshot { batteryBar }

                if !manager.timeRemaining.isEmpty {
                    Text(manager.timeRemaining)
                        .font(.system(size: 11))
                        .foregroundStyle(IslandPalette.secondary)
                }
            }
        }
    }

    private var fullExpandedView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: manager.batteryIconName)
                    .font(.system(size: 24))
                    .foregroundColor(batteryColor)
                    .symbolEffectsRemoved(appState.shouldReduceMotion)
                    .symbolEffect(.bounce, value: manager.isCharging)

                Text(verbatim: manager.levelText)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(manager.powerSource)
                        .font(IslandTypography.metadata)
                        .foregroundStyle(IslandPalette.secondary)
                    if !manager.timeRemaining.isEmpty {
                        Text(manager.timeRemaining)
                            .font(IslandTypography.metadata)
                            .foregroundStyle(IslandPalette.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 12)

            if manager.hasLoadedInitialSnapshot { batteryBar }

            Spacer(minLength: 12)

            VStack(alignment: .leading, spacing: 5) {
                if manager.batteryHistory.count >= 2 {
                    BatteryHistorySparkline(samples: manager.batteryHistory)
                } else if manager.hasLoadedInitialSnapshot {
                    Text("Need more samples").font(IslandTypography.metadata)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var batteryBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(.white.opacity(0.15))

                RoundedRectangle(cornerRadius: 4)
                    .fill(batteryColor)
                    .frame(width: geometry.size.width * CGFloat(manager.batteryLevel) / 100)
                    .animation(.easeInOut(duration: 0.5), value: manager.batteryLevel)
            }
        }
        .frame(height: 8)
    }

    private var batteryColor: Color {
        guard manager.hasLoadedInitialSnapshot else { return .secondary }
        if manager.isCharging { return .green }
        if manager.isLowBattery { return manager.batteryLevel <= 10 ? .red : .yellow }
        return .white
    }
}

private struct BatteryHistorySparkline: View {
    let samples: [BatteryHistorySample]

    @State private var hovered: Date?

    var body: some View {
        if let first = samples.first, let last = samples.last, last.timestamp > first.timestamp {
            let sameDay = Calendar.current.isDate(first.timestamp, inSameDayAs: last.timestamp)
            let duration = last.timestamp.timeIntervalSince(first.timestamp)
            HStack {
                IslandSectionHeading(title: Text("Battery Trend"))
                Spacer()
                if let hovered, let sample = samples.first(where: { $0.timestamp == hovered }) {
                    Text(sample.timestamp, style: .time)
                    Text(verbatim: "\(sample.level)%")
                    if sample.charging { Text("Charging") }
                } else {
                    Text(first.timestamp.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened))
                    Text(verbatim: "–")
                    Text(last.timestamp.formatted(date: sameDay ? .omitted : .abbreviated, time: .shortened))
                }
            }.font(IslandTypography.metadata)
            Canvas { context, size in
                func point(_ sample: BatteryHistorySample) -> CGPoint {
                    CGPoint(x: size.width * sample.timestamp.timeIntervalSince(first.timestamp) / duration,
                            y: 3 + (size.height - 6) * (1 - CGFloat(sample.level) / 100))
                }
                var line = Path()
                for (previous, current) in zip(samples, samples.dropFirst()) where !current.startsSegment {
                    let a = point(previous)
                    let b = point(current)
                    if previous.charging {
                        context.fill(Path(CGRect(x: a.x, y: 0, width: b.x - a.x, height: size.height)),
                                     with: .color(.green.opacity(0.16)))
                    }
                    line.move(to: a)
                    line.addLine(to: b)
                }
                context.stroke(line, with: .color(.white.opacity(0.8)), lineWidth: 1.5)
                for sample in samples where sample.startsSegment || sample.timestamp == hovered || sample.id == last.id {
                    let dot = CGRect(origin: point(sample), size: .zero).insetBy(dx: -2.5, dy: -2.5)
                    context.fill(Path(ellipseIn: dot), with: .color(sample.charging ? .green : .white))
                }
            }
            .frame(height: 52)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                GeometryReader { proxy in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                        guard case .active(let point) = phase, proxy.size.width > 0 else { hovered = nil; return }
                        let date = first.timestamp.addingTimeInterval(duration * point.x / proxy.size.width)
                        hovered = samples.min {
                            abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date))
                        }?.timestamp
                    }
                }
            }
            .accessibilityLabel(Text("Battery Trend"))
            .accessibilityValue(Text(verbatim: "\(first.level)% → \(last.level)%"))
        }
    }
}
