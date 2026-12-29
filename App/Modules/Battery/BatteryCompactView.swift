import SwiftUI

struct BatteryCompactView: View {
    @ObservedObject private var manager = BatteryManager.shared
    @EnvironmentObject private var appState: AppState
    @Environment(\.islandContentActive) private var contentActive

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: manager.batteryIconName)
                .font(.system(size: 14))
                .foregroundColor(batteryColor)
                .symbolEffect(.pulse, isActive: manager.isLowBattery && contentActive && !appState.shouldReduceAnimations)

            Text(verbatim: manager.levelText)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundColor(.white)
        }
    }

    private var batteryColor: Color {
        guard manager.hasLoadedInitialSnapshot else { return .secondary }
        if manager.isCharging { return .green }
        if manager.batteryLevel <= 10 { return .red }
        if manager.batteryLevel <= 20 { return .yellow }
        return .white
    }
}
