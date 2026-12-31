import SwiftUI
import AppKit

struct ConnectivityExpandedView: View {
    @ObservedObject private var bluetooth = BluetoothManager.shared
    @ObservedObject private var wifi = WiFiManager.shared

    @EnvironmentObject var appState: AppState
    @Environment(\.islandContentActive) private var contentActive
    @State private var batteryOwner = UUID()
    @Environment(\.islandPresentationState) private var presentationState

    var body: some View {
        Group {
            if (presentationState ?? appState.currentState) == .fullExpanded {
                IslandReadingPage {
                    networkSummary.padding(.bottom, 8)
                } content: {
                    devices
                }
            } else {
                primaryStatus
            }
        }
        .onChange(of: contentActive && appState.connectivityEnabled && (presentationState ?? appState.currentState) == .fullExpanded,
                  initial: true) { _, active in
            bluetooth.setBatteryView(active, owner: batteryOwner)
        }
        .onDisappear { bluetooth.setBatteryView(false, owner: batteryOwner) }
        .contextMenu {
            Button(L10n.text("Bluetooth Settings")) { openBluetoothSettings() }
            Button(L10n.text("Wi-Fi Settings")) { openWiFiSettings() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: (presentationState ?? appState.currentState) == .fullExpanded ? .topLeading : .center)
    }

    @ObservedObject private var audio = VolumeManager.shared

    private var networkSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Wi-Fi", systemImage: wifi.signalIconName)
                VStack(alignment: .leading, spacing: 2) {
                    switch wifi.identity {
                    case .network(let name):
                        Text(name).lineLimit(1).truncationMode(.middle).help(name)
                    case .hidden:
                        Text("Connected · Network name unavailable")
                    case .disconnected:
                        Text("Not connected")
                    case .unavailable:
                        Text("Wi-Fi unavailable")
                    }
                    if wifi.isConnected {
                        Text(wifi.signalDescription).font(IslandTypography.metadata)
                            .foregroundStyle(IslandPalette.secondary)
                            .help(wifi.signalStrength == 0 ? wifi.signalDescription : "\(wifi.signalStrength) dBm")
                    }
                }
                Spacer()
                if wifi.identity == .hidden {
                    Button("Location access") {
                        SettingsNavigation.shared.show(.location)
                        AppDelegate.showSettingsWindow(fromIsland: appState)
                    }
                }
                Button("Wi-Fi Settings") { openWiFiSettings() }
            }
            IslandDivider()
            HStack {
                Label("Bluetooth", systemImage: "antenna.radiowaves.left.and.right")
                if PermissionsManager.shared.checkBluetooth() {
                    Text(L10n.format("%d Bluetooth devices connected", bluetooth.connectedDevices.count))
                        .foregroundStyle(IslandPalette.secondary)
                } else {
                    Text("Bluetooth access required").foregroundStyle(IslandPalette.secondary)
                }
                Spacer()
                Button("Bluetooth Settings") { openBluetoothSettings() }
            }
        }
        .font(IslandTypography.secondary)
        .buttonStyle(IslandButtonStyle(.secondary))
        .basicControlSize(.small)
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(bluetooth.connectedDevices) { device in
                HStack(spacing: 8) {
                    Image(systemName: device.deviceType.iconName).frame(width: 20)
                    Text(device.name).lineLimit(2).truncationMode(.middle).help(device.name)
                    if audio.outputDevices.contains(where: {
                        $0.id == audio.selectedOutputDeviceID && $0.uid.lowercased()
                            .replacingOccurrences(of: ":", with: "-").hasPrefix(device.addressKey + "-")
                    }) {
                        Text("Audio output").font(IslandTypography.metadata)
                    }
                    Spacer()
                    DeviceBatteryStatus(device: device, session: appState.automation.session).fixedSize()
                    let ignored = appState.presentationPreferences[ignoringBluetooth: device.id]
                    let action = ignored ? L10n.text("Resume connection alerts") : L10n.text("Ignore connection alerts")
                    Button {
                        appState.presentationPreferences[ignoringBluetooth: device.id].toggle()
                    } label: {
                        Image(systemName: ignored ? "bell.slash.fill" : "bell")
                    }
                    .buttonStyle(IslandButtonStyle(.secondary))
                    .disabled(!device.hasAddress)
                    .help(action)
                    .accessibilityLabel(Text("\(action) · \(device.name)"))
                }
            }
        }.font(IslandTypography.secondary)
    }

    private func openBluetoothSettings() {
        if PermissionsManager.shared.checkBluetooth(),
           let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            appState.openExternalURL(url, for: .connectivity)
        } else {
            SettingsNavigation.shared.show(.bluetooth)
            AppDelegate.showSettingsWindow(fromIsland: appState)
        }
    }

    private func openWiFiSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension") { appState.openExternalURL(url, for: .connectivity) }
    }

    @ViewBuilder
    private var primaryStatus: some View {
        if let device = bluetooth.lastConnectedDevice {
            statusRow(
                icon: device.deviceType.iconName,
                status: "Connected",
                statusColor: .green,
                title: device.name,
                detail: device.batteryLevel.map { L10n.format("Battery %d%%", $0) }
            )
        } else if let disconnectedName = bluetooth.lastDisconnectedDeviceName {
            statusRow(
                icon: "link.badge.plus",
                status: "Disconnected",
                statusColor: .red,
                title: disconnectedName,
                detail: L10n.text("Bluetooth device")
            )
        } else if wifi.isConnected {
            statusRow(
                icon: wifi.signalIconName,
                status: "Wi-Fi Connected",
                statusColor: .blue,
                title: wifi.ssid ?? L10n.text("Wi-Fi network"),
                detail: wifi.signalDescription
            )
        } else {
            statusRow(
                icon: "wifi.slash",
                status: "Offline",
                statusColor: .white.opacity(0.45),
                title: L10n.text("No active connection"),
                detail: bluetooth.connectedDevices.isEmpty ? L10n.text("Wi-Fi and Bluetooth are idle") : L10n.format("%d Bluetooth devices connected", bluetooth.connectedDevices.count)
            )
        }
    }

    private func statusRow(
        icon: String,
        status: String,
        statusColor: Color,
        title: String,
        detail: String?
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 28))
                .foregroundColor(.white)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text(status))
                    .font(IslandTypography.metadata)
                    .foregroundColor(statusColor)

                Text(title)
                    .font(IslandTypography.heading)
                    .foregroundStyle(IslandPalette.primary)
                    .lineLimit(1)

                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(IslandTypography.metadata)
                        .foregroundStyle(IslandPalette.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()
        }
    }
}

private struct DeviceBatteryStatus: View {
    let device: BluetoothDeviceInfo
    @ObservedObject var session: AutomationSession

    var body: some View {
        if session.status == .starting || session.status == .syncing {
            Text("Reading battery…").foregroundStyle(IslandPalette.secondary)
        } else if session.status == .ready, let level = device.batteryLevel {
            HStack(spacing: 6) {
                ProgressView(value: Double(level), total: 100)
                    .progressViewStyle(.linear).frame(width: 54)
                    .tint(level <= 20 ? .orange : .green)
                    .accessibilityHidden(true)
                Text(L10n.format("Battery %d%%", level)).monospacedDigit()
            }
        } else {
            Text("Battery unavailable")
                .foregroundStyle(IslandPalette.secondary)
        }
    }
}
