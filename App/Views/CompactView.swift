import SwiftUI

struct CompactView: View {
    @EnvironmentObject var appState: AppState
    let layout: IslandLayout

    var body: some View {
        let module = layout.compactModule
        ZStack {
            if let module, layout.usesWideCompactLayout || !layout.hideSideSlots {
                IslandContentScope(state: .compact, module: module) {
                    Group {
                        if layout.shouldUseMinimalCompactLayout { minimalCompactContent(for: module).padding(.horizontal, layout.compactSideCornerInset) }
                        else { standardCompactContent(for: module) }
                    }
                }
                .id(module)
                .transition(appState.motion.transition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .overlay(alignment: .trailing) {
            if reservesReminderSpace && !appState.pendingIslandEvents.isEmpty {
                PendingIslandEventsMenu().frame(width: Constants.islandControlHeight).padding(.trailing, 4)
            }
        }
        .animation(appState.contentSwapAnimation, value: module)
    }

    private var reservesReminderSpace: Bool {
        guard layout.usesWideCompactLayout else { return false }
        switch layout.compactModule {
        case nil, .builtIn(.battery), .builtIn(.weather), .builtIn(.calendar): return true
        default: return false
        }
    }

    private func horizontalPadding(for module: ActiveModule) -> CGFloat {
        let isNowPlayingActive = module == .builtIn(.nowPlaying)
        let base: CGFloat = isNowPlayingActive ? 4 : 12
        // On non-notch Macs, add padding to keep content within the arch walls.
        if layout.usesWideCompactLayout {
            return base + Constants.compactCornerRadius
        }
        return base
    }

    private func standardCompactContent(for module: ActiveModule) -> some View {
        HStack(spacing: 8) {
            switch module {
            case .builtIn(.nowPlaying):
                NowPlayingCompactView(layout: layout)
            case .builtIn(.volumeHUD):
                SystemHUDCompactView()
            case .builtIn(.battery):
                idleButton(.battery) { BatteryCompactView() }
            case .builtIn(.shelf):
                ShelfCompactView()
            case .builtIn(.connectivity):
                ConnectivityCompactView()
            case .builtIn(.calendar):
                idleButton(.calendar) { CalendarCompactView() }
            case .builtIn(.weather):
                idleButton(.weather) { WeatherCompactView(preferences: appState.weatherPreferences) }
            case .builtIn(.notifications):
                NotificationCompactView()
            case .builtIn(.teleprompter):
                TeleprompterCompactView()
            case .builtIn(.agent):
                AgentCompactView()
            case .builtIn(.tools):
                ToolsCompactView()
            }
        }
        .padding(.horizontal, horizontalPadding(for: module))
        .padding(.horizontal, reservesReminderSpace ? Constants.islandControlHeight / 2 : 0)
    }

    private func idleButton(_ module: ModuleType, @ViewBuilder label: () -> some View) -> some View {
        Button { appState.activateIslandEntry(tapped: module) } label: {
            if module == .calendar { label() }
            else { label().help(L10n.text(module.displayName)) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("compact-open-" + module.rawValue)
    }

    @ViewBuilder
    private func minimalCompactContent(for module: ActiveModule) -> some View {
        switch module {
        case .builtIn(.nowPlaying):
            NowPlayingCompactView(layout: layout)
        case .builtIn(.battery):
            idleButton(.battery) { BatteryCompactView(layout: layout) }
        case .builtIn(.weather):
            idleButton(.weather) { WeatherCompactView(preferences: appState.weatherPreferences, layout: layout) }
        case .builtIn(.calendar):
            idleButton(.calendar) { CalendarCompactView(layout: layout) }
        case .builtIn(.agent):
            CompactSideSlots(centerGapWidth: layout.compactMinimalCenterGapWidth,
                sideWidth: layout.compactSideSlotWidth,
                leading: AnyView(AgentCompactLeadingView()), trailing: AnyView(AgentCompactCountView()))
        case .builtIn(.tools):
            CompactSideSlots(centerGapWidth: layout.compactMinimalCenterGapWidth,
                sideWidth: layout.compactSideSlotWidth,
                leading: AnyView(KeepAwakeCompactIcon()), trailing: AnyView(KeepAwakeCompactCountdown()))
        default:
            standardCompactContent(for: module)
        }
    }
}

/// One geometry contract for the host's camera gap, music, and agent content.
/// A module supplies content only; each side is centered in the host's slot.
private struct CompactSideSlotWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    fileprivate var compactSideSlotWidth: CGFloat? {
        get { self[CompactSideSlotWidthKey.self] }
        set { self[CompactSideSlotWidthKey.self] = newValue }
    }
}

struct CompactSideSlots: View {
    let centerGapWidth: CGFloat
    var sideWidth: CGFloat = Constants.compactSideWidth
    let leading: AnyView
    let trailing: AnyView

    var body: some View {
        HStack(spacing: 0) {
            leading
                .frame(width: sideWidth, alignment: .center)
                .frame(maxHeight: .infinity, alignment: .center)
                .environment(\.compactSideSlotWidth, sideWidth)

            Color.clear
                .frame(width: centerGapWidth)

            trailing
                .frame(width: sideWidth, alignment: .center)
                .frame(maxHeight: .infinity, alignment: .center)
                .environment(\.compactSideSlotWidth, sideWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

/// Shared content canvas and optical inset. Callers receive the display size;
/// brand marks cannot change slot geometry or move their own center.
struct CompactSlot<Content: View>: View {
    @Environment(\.compactSideSlotWidth) private var sideWidth
    enum Kind { case artwork, brand, indicator }
    let kind: Kind
    @ViewBuilder let content: (CGFloat) -> Content

    private var displaySize: CGFloat {
        kind == .brand ? min(Constants.compactSlotBrandSize, canvasSize) : canvasSize
    }
    private let canvasSize = Constants.compactSlotContentSize

    var body: some View {
        content(displaySize)
            .frame(width: displaySize, height: displaySize, alignment: .center)
            .frame(width: canvasSize, height: canvasSize, alignment: .center)
            .frame(width: sideWidth ?? canvasSize, alignment: .center)
            .frame(maxHeight: sideWidth == nil ? nil : .infinity, alignment: .center)
            .contentShape(Rectangle())
    }
}

struct CompactSlotCount: View {
    let count: Int
    var body: some View {
        CompactSlot(kind: .indicator) { _ in
            Text(count > 99 ? "99+" : String(max(0, count)))
                .font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.white)
        }
    }
}
