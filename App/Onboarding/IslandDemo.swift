import SwiftUI

enum DemoPage {
    case compact, home, music, battery

    var selection: IslandContentSelection {
        switch self {
        case .compact: .compact(.builtIn(.battery))
        case .home: .fullExpanded(.home)
        case .music: .fullExpanded(.module(.builtIn(.nowPlaying)))
        case .battery: .fullExpanded(.module(.builtIn(.battery)))
        }
    }
}

/// Only render sample values. Navigation and timers belong to the setup window.
struct IslandDemo: View {
    @ObservedObject var session: OnboardingSession
    let motion: IslandMotion
    let hoverDelay: Double
    let dismissDelay: Double
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var choosing = false

    private var interactive: Bool { session.step == 1 }
    private var expanded: Bool { interactive && session.page != .compact }
    private var shape: PillShape {
        let radius = expanded ? Constants.fullExpandedBottomCornerRadius : Constants.compactCornerRadius
        return PillShape(topCornerRadius: session.notched ? Constants.compactSideCurve : radius,
                         bottomCornerRadius: session.notched && !expanded ? Constants.compactNotchBottomCornerRadius : radius,
                         outwardTopCorners: session.notched)
    }

    var body: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .top) {
                LinearGradient(colors: [Color.indigo, Color.blue, Color.cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
                HStack(spacing: 10) {
                    Image(systemName: "apple.logo")
                    Spacer()
                    Image(systemName: "wifi")
                    Text(verbatim: "9:41").monospacedDigit()
                }
                .padding(.horizontal, 16).frame(height: 32).foregroundStyle(.white)
                .background(.black.opacity(opaque || contrast == .increased ? 0.7 : 0.25))
                .accessibilityHidden(true)
                surface
                    .padding(.top, session.notched ? 0 : 3)
                    .environment(\.colorScheme, .dark)
            }
            .frame(height: 194)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            if interactive {
                Text("Choose All Modules or swipe across empty space. Move away to collapse.")
                    .foregroundStyle(.secondary)
                Button(LocalizedStringKey(expanded ? "Collapse Example" : "Expand Example")) {
                    select(expanded ? .compact : .home)
                }
                .accessibilityIdentifier("demo-toggle")
            } else {
                Label("Now Playing example · Hover or click to open the current activity.", systemImage: "music.note").foregroundStyle(.secondary)
            }
        }
        .onChange(of: session.visible) { _, visible in if !visible { stop() } }
        .onDisappear { stop() }
    }

    private var surface: some View {
        let size = session.notched ? Constants.compactSize : Constants.nonNotchCompactSize
        let selection = session.page.selection
        let appearance = IslandAppearance(compact: !expanded, reduceTransparency: opaque,
                                          increasedContrast: contrast == .increased)
        return ZStack {
            if expanded { detail }
            else if interactive {
                Button { select(.battery) } label: {
                    HStack {
                        Image(systemName: "battery.75percent").foregroundStyle(.green)
                        Spacer()
                        Text(verbatim: "78%").monospacedDigit()
                    }
                    .frame(maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(DemoBatteryStyle(cancelHover: session.cancelHover))
                .accessibilityLabel(L10n.format("Battery %d%%", 78))
                .accessibilityIdentifier("demo-battery")
            } else {
                HStack {
                    artwork
                    Spacer()
                    Image(systemName: "waveform").font(.title3).foregroundStyle(.mint)
                }
                .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, expanded ? 26 : 14)
        .frame(width: expanded ? 458 : size.width, height: expanded ? 158 : size.height)
        .background { IslandSurfaceBackground(shape: shape, appearance: appearance) }
        .clipShape(shape)
        .contentShape(shape)
        .animation(motion.reduced ? nil : motion.surface, value: expanded)
        .modifier(IslandSurfaceSwipeModifier(
            enabled: interactive, selection: selection,
            canNavigate: { session.visible && expanded && !choosing && session.page.selection == selection },
            onTrackpad: { swipe(forward: $0 == .left) },
            onDragEnded: { value in
                let dx = value.translation.width
                if abs(dx) > 14 && abs(dx) > abs(value.translation.height) { swipe(forward: dx < 0) }
            }))
        .environment(\.islandContentSelection, selection)
        .onHover(perform: hover)
    }

    private var artwork: some View {
        Image(systemName: "music.note").foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(LinearGradient(colors: [.pink, .purple], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: Constants.compactArtworkCornerRadius))
    }

    private var detail: some View {
        VStack(spacing: 14) {
            HStack {
                Button { select(.home) } label: { Label("Home", systemImage: "house") }
                    .accessibilityIdentifier("demo-home").islandLocalGestures()
                Spacer()
                Button { session.cancelHover(); choosing = true } label: { Label("All modules", systemImage: "square.grid.2x2") }
                    .accessibilityIdentifier("demo-modules").islandLocalGestures()
                    .popover(isPresented: $choosing) {
                        VStack(alignment: .leading, spacing: 16) {
                            Button("Now Playing") { select(.music) }
                            Button("Battery") { select(.battery) }
                        }.padding()
                    }
            }
            Group {
                switch session.page {
                case .home:
                    HStack(spacing: 12) {
                        Button { select(.music) } label: { music }
                            .accessibilityIdentifier("demo-music").islandLocalGestures()
                        Button { select(.battery) } label: { battery }
                            .accessibilityIdentifier("demo-power").islandLocalGestures()
                    }
                case .music:
                    music.accessibilityElement(children: .combine).accessibilityIdentifier("demo-track")
                case .battery:
                    battery.accessibilityElement(children: .combine).accessibilityIdentifier("demo-level")
                case .compact: EmptyView()
                }
            }
            .transition(motion.pageTransition)
            .animation(motion.content, value: session.page)
        }
    }

    private var music: some View {
        HStack(spacing: 10) {
            artwork
            VStack(alignment: .leading, spacing: 4) {
                Text("Now Playing").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: "Blue Hour").font(.headline)
            }
            Spacer()
            Image(systemName: "waveform").foregroundStyle(.mint)
        }
        .padding(14).frame(height: 76)
        .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 16))
    }

    private var battery: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Battery")
                Spacer()
                Text(verbatim: "78%").monospacedDigit()
            }
            ProgressView(value: 0.78).tint(.green)
        }
        .padding(14).frame(height: 76)
        .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 16))
    }

    private func swipe(forward: Bool) {
        switch session.page {
        case .home: select(forward ? .music : .battery)
        case .music: select(forward ? .battery : .home)
        case .battery: select(forward ? .home : .music)
        case .compact: break
        }
    }

    private func select(_ page: DemoPage) {
        choosing = false
        session.select(page)
    }

    private func hover(_ entered: Bool) {
        guard !choosing else { return }
        session.hover(entered, after: entered ? hoverDelay : dismissDelay)
    }

    private func stop() {
        session.cancelHover()
        choosing = false
    }
}

private struct DemoBatteryStyle: ButtonStyle {
    let cancelHover: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { cancelHover() }
            }
    }
}
