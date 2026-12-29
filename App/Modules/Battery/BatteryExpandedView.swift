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
            ZStack {
                Image(systemName: manager.batteryIconName)
                    .font(.system(size: 32))
                    .foregroundColor(batteryColor)
                    .symbolEffectsRemoved(appState.shouldReduceMotion)
                    .symbolEffect(.bounce, value: manager.isCharging)

                if manager.isCharging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 14))
                        .foregroundColor(.yellow)
                        .offset(y: -1)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: manager.levelText)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(.white)

                    Spacer()

                    Text(L10n.text(manager.powerSource))
                        .font(.system(size: 11))
                        .foregroundStyle(IslandPalette.secondary)
                }

                batteryBar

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
                ZStack {
                    Image(systemName: manager.batteryIconName)
                        .font(.system(size: 24))
                        .foregroundColor(batteryColor)
                        .symbolEffectsRemoved(appState.shouldReduceMotion)
                        .symbolEffect(.bounce, value: manager.isCharging)

                    if manager.isCharging {
                        Image(systemName: "bolt.fill")
                            .font(IslandTypography.metadata)
                            .foregroundColor(.yellow)
                    }
                }

                Text(verbatim: manager.levelText)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(.white)

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(L10n.text(manager.powerSource))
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

            batteryBar

            Spacer(minLength: 12)

            VStack(alignment: .leading, spacing: 5) {
                IslandSectionHeading(title: Text("Battery Trend"))

                BatteryHistorySparkline(samples: manager.batteryHistory)
                    .frame(height: 52)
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
        if manager.batteryLevel <= 10 { return .red }
        if manager.batteryLevel <= 20 { return .yellow }
        return .white
    }
}

private struct BatteryHistorySparkline: View {
    let samples: [BatteryHistorySample]

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(.white.opacity(0.08))

                if samples.count >= 2 {
                    areaPath(in: proxy.size)
                        .fill(
                            LinearGradient(
                                colors: [Color.green.opacity(0.22), Color.green.opacity(0.04)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    linePath(in: proxy.size)
                        .stroke(Color.green.opacity(0.85), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))

                    Circle()
                        .fill(Color.green)
                        .frame(width: 4, height: 4)
                        .position(lastPoint(in: proxy.size))
                } else {
                    Text("Need more samples")
                        .font(IslandTypography.metadata)
                        .foregroundStyle(IslandPalette.tertiary)
                }
            }
        }
    }

    private func linePath(in size: CGSize) -> Path {
        Path { path in
            for (index, sample) in samples.enumerated() {
                let point = point(for: sample, at: index, in: size)
                if index == 0 {
                    path.move(to: point)
                } else {
                    path.addLine(to: point)
                }
            }
        }
    }

    private func areaPath(in size: CGSize) -> Path {
        Path { path in
            guard !samples.isEmpty else { return }

            let first = point(for: samples[0], at: 0, in: size)
            path.move(to: CGPoint(x: first.x, y: size.height))

            for (index, sample) in samples.enumerated() {
                path.addLine(to: point(for: sample, at: index, in: size))
            }

            let last = point(for: samples[samples.count - 1], at: samples.count - 1, in: size)
            path.addLine(to: CGPoint(x: last.x, y: size.height))
            path.closeSubpath()
        }
    }

    private func lastPoint(in size: CGSize) -> CGPoint {
        guard let last = samples.last else { return .zero }
        return point(for: last, at: samples.count - 1, in: size)
    }

    private func point(for sample: BatteryHistorySample, at index: Int, in size: CGSize) -> CGPoint {
        let x: CGFloat
        if samples.count <= 1 {
            x = 0
        } else {
            x = size.width * CGFloat(index) / CGFloat(samples.count - 1)
        }
        let normalized = max(0, min(1, CGFloat(sample.level) / 100))
        let y = size.height - (size.height * normalized)
        return CGPoint(x: x, y: y)
    }
}
