import SwiftUI

struct BatteryCompactView: View {
    @ObservedObject private var manager = BatteryManager.shared
    @EnvironmentObject private var appState: AppState
    @Environment(\.islandContentActive) private var contentActive

    var layout: IslandLayout? = nil

    var body: some View {
        if let layout {
            CompactSideSlots(centerGapWidth: layout.compactMinimalCenterGapWidth,
                sideWidth: layout.compactSideSlotWidth, leading: AnyView(icon),
                trailing: AnyView(value.lineLimit(1).minimumScaleFactor(0.8)))
        } else {
            HStack(spacing: 6) {
                icon
                value
            }
        }
    }

    private var icon: some View {
        Image(systemName: manager.batteryIconName)
            .font(.system(size: 14))
            .foregroundColor(batteryColor)
            .symbolEffect(.pulse, isActive: manager.isLowBattery && contentActive && !appState.shouldReduceMotion)
    }

    private var value: some View {
        Text(verbatim: manager.levelText)
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundColor(.white)
    }

    private var batteryColor: Color {
        guard manager.hasLoadedInitialSnapshot else { return .secondary }
        if manager.isCharging { return .green }
        if manager.batteryLevel <= 10 { return .red }
        if manager.batteryLevel <= 20 { return .yellow }
        return .white
    }
}
