import SwiftUI

struct IslandContainerView: View {
    private let shelf: ShelfStore?
    @EnvironmentObject var appState: AppState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Namespace private var artworkNamespace
    @State private var motionOwner = UUID()
    @State private var renderedSurface: SurfaceGeometry?
    @State private var isShelfDropTargeted = false
    @State private var shelfDragEndWorkItem: DispatchWorkItem?

    init(shelf: ShelfStore? = nil) { self.shelf = shelf }

    var body: some View {
        let layout = appState.layout
        let targetSurface = SurfaceGeometry(layout)
        ZStack(alignment: .top) {
            islandSurface(layout: layout, surface: renderedSurface ?? targetSurface)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The island surface is locally dark; native popovers set their own appearance.
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .basicControlSize(.regular)
        .notchXLocalized()
        .environment(\.playbackArtworkNamespace, artworkNamespace)
        .environment(\.playbackArtworkTrackID, appState.nowPlayingEnabled ? NowPlayingManager.shared.presentationTrackID : "")
        .environment(\.islandMotion, appState.motion)
        .environment(\.islandAppearance, appearance)
        .environment(\.islandContentSelection, IslandContentSelection(
            state: layout.currentState, module: layout.currentState == .compact ? layout.compactModule : layout.activeModule,
            tab: layout.tab))
        .onAppear {
            renderedSurface = targetSurface
            Task { @MainActor in appState.settleInitialSurface() }
        }
        .onChange(of: targetSurface) { _, target in transitionSurface(to: target) }
        .onDisappear {
            renderedSurface = nil
            shelfDragEndWorkItem?.cancel()
            shelfDragEndWorkItem = nil
            appState.endShelfDragPresentation(owner: motionOwner)
            appState.removeSurfaceMotion(owner: motionOwner)
        }
        .onChange(of: isShelfDropTargeted) { _, isTargeted in
            handleShelfDropTargetChange(isTargeted)
        }
        .onChange(of: appState.isShelfDragActive) { _, active in
            if !active {
                shelfDragEndWorkItem?.cancel()
                shelfDragEndWorkItem = nil
                isShelfDropTargeted = false
            }
        }
    }

    // MARK: - Surface

    private var appearance: IslandAppearance {
        appState.islandAppearance(reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased)
    }

    private func islandSurface(layout: IslandLayout, surface: SurfaceGeometry) -> some View {
        let islandShape = surface.shape
        let compactInteractionInset = layout.currentState == .compact ? layout.compactSideCornerInset : 0
        return islandContent(layout: layout).frame(width: surface.size.width, height: surface.size.height, alignment: .top)
        .clipShape(islandShape)
        .background { IslandSurfaceBackground(shape: islandShape, appearance: appearance) }
        .background { islandShadow(shape: islandShape) }
        .overlay {
            if appState.shelfEnabled && isShelfDropTargeted {
                islandShape
                    .stroke(Color.accentColor.opacity(0.92), style: StrokeStyle(lineWidth: 3, dash: [10]))
                    .padding(1)
            }
        }
        .contentShape(IslandInteractionShape(surface: islandShape, horizontalInset: compactInteractionInset))
        .modifier(IslandSurfaceSwipeModifier(
            enabled: appState.islandSurfaceSwipeEnabled,
            suppressGesture: !appState.canHandleIslandSurfaceGesture,
            isCompact: appState.currentState == .compact,
            onTrackpad: { handleHorizontalSwipe($0) },
            onDragEnded: { handleSwipe(value: $0) }
        ))
        .onTapGesture {
            handleSurfaceTap()
        }
        .gesture(
            LongPressGesture(minimumDuration: 0.5)
                .onEnded { _ in
                    guard appState.canHandleIslandSurfaceGesture else { return }
                    AppDelegate.showSettingsWindow(fromIsland: appState)
                }
        )
        .onDrop(of: ShelfStore.acceptedDropTypes, isTargeted: $isShelfDropTargeted) { providers in
            guard appState.shelfEnabled else { return false }
            return (shelf ?? .shared).handleDrop(providers: providers) { _ in
                appState.presentShelfAfterDrop()
            }
        }
    }

    @ViewBuilder
    private func islandShadow(shape islandShape: PillShape) -> some View {
        if appState.currentState != .compact {
            ZStack {
                islandShape.fill(.black)
                    .shadow(color: .black.opacity(ambientShadowOpacity), radius: ambientShadowRadius, y: ambientShadowYOffset)
                    .shadow(color: .black.opacity(keyShadowOpacity), radius: keyShadowRadius, y: keyShadowYOffset)
                islandShape.fill(.black).blendMode(.destinationOut)
            }
            .compositingGroup()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    // MARK: - Content

    private func islandContent(layout: IslandLayout) -> some View {
        let showCompact = layout.currentState == .compact
        let compactSize = layout.size(for: .compact)
        return ZStack(alignment: .top) {
            // Keep the final compact geometry anchored at the top. The shell
            // and content crossfade together; corner space belongs to the host.
            CompactView(layout: layout)
                .environment(\.islandContentActive, showCompact)
                .frame(width: compactSize.width, height: compactSize.height)
                .opacity(showCompact ? 1 : 0)
                .accessibilityElement(children: .contain)
                .allowsHitTesting(showCompact)
                .disabled(!showCompact)
                .accessibilityHidden(!showCompact)
                .accessibilityIdentifier("island-compact-row")
                .animation(appState.motion.content, value: showCompact)
                .zIndex(1)
            if !showCompact {
                let state = layout.currentState
                IslandContentScope(state: state) {
                    expandedIslandLayout(for: state, layout: layout)
                }
                .id(state)
                .transition(.opacity.animation(appState.motion.feedback))
            }
        }
    }

    private struct SurfaceGeometry: Equatable {
        let state: IslandState
        let size: CGSize
        let topLeading: CGFloat
        let topTrailing: CGFloat
        let bottomLeading: CGFloat
        let bottomTrailing: CGFloat
        let outward: Bool
        let cutoutWidth: CGFloat
        let cutoutDepth: CGFloat
        let cutoutRadius: CGFloat
        init(_ layout: IslandLayout) {
            state = layout.currentState
            size = layout.currentSize
            topLeading = layout.currentTopLeadingCornerRadius
            topTrailing = layout.currentTopTrailingCornerRadius
            bottomLeading = layout.currentBottomLeadingCornerRadius
            bottomTrailing = layout.currentBottomTrailingCornerRadius
            outward = layout.usesOutwardTopCorners
            cutoutWidth = layout.currentTopCutoutWidth
            cutoutDepth = layout.currentTopCutoutDepth
            cutoutRadius = layout.currentTopCutoutCornerRadius
        }
        var shape: PillShape {
            PillShape(topLeadingRadius: topLeading, topTrailingRadius: topTrailing,
                      bottomLeadingRadius: bottomLeading, bottomTrailingRadius: bottomTrailing, outwardTopCorners: outward,
                      topCutoutWidth: cutoutWidth, topCutoutDepth: cutoutDepth, topCutoutCornerRadius: cutoutRadius)
        }
    }

    private func transitionSurface(to target: SurfaceGeometry) {
        guard let previous = renderedSurface else {
            renderedSurface = target
            Task { @MainActor in appState.settleInitialSurface() }
            return
        }
        guard previous != target else { return }
        let animation = previous.state == target.state ? appState.motion.resize
            : target.state == .compact ? appState.motion.collapse : appState.motion.surface
        let token = appState.beginSurfaceMotion(owner: motionOwner)
        withAnimation(animation, completionCriteria: .removed) {
            renderedSurface = target
        } completion: {
            Task { @MainActor in appState.finishSurfaceMotion(owner: motionOwner, token: token) }
        }
    }

    // MARK: - Appearance

    // Shadows are intentionally disabled in the compact state. The island
    // panel is non-activating and sits in the transparent region around the
    // notch — any non-zero shadow pixel in that transparent region gets
    // captured by the panel's hit test and blocks clicks from reaching apps
    // underneath (see issue #1).
    private var ambientShadowOpacity: Double {
        appState.currentState == .compact ? 0.0 : 0.38
    }

    private var ambientShadowRadius: CGFloat {
        appState.currentState == .compact ? 0 : 8
    }

    private var ambientShadowYOffset: CGFloat {
        appState.currentState == .compact ? 0 : 6
    }

    private var keyShadowOpacity: Double {
        appState.currentState == .compact ? 0.0 : 0.58
    }

    private var keyShadowRadius: CGFloat {
        appState.currentState == .compact ? 0 : 14
    }

    private var keyShadowYOffset: CGFloat {
        appState.currentState == .compact ? 0 : 10
    }

    // MARK: - Expanded Layout

    private func expandedIslandLayout(for state: IslandState, layout: IslandLayout) -> some View {
        let surfaceSize = layout.currentSize
        let shoulderHeight = min(layout.currentContentTopInset, surfaceSize.height)
        let contentWidth = min(layout.currentContentSize.width, surfaceSize.width)
        let contentHeight = max(0, surfaceSize.height - shoulderHeight)

        return VStack(spacing: 0) {
            if layout.hasFullExpandedShoulderBarSpace {
                FullExpandedTopBarView(layout: .shoulder, selectedTab: layout.tab,
                                       contentWidth: contentWidth, notchGap: layout.fullExpandedShoulderGapWidth)
                    .environmentObject(appState)
                    .frame(
                        width: contentWidth,
                        height: shoulderHeight,
                        alignment: .top
                    )
                    .zIndex(1)
            } else {
                Color.clear
                    .frame(height: shoulderHeight)
            }

            currentExpandedContent(for: state, layout: layout)
                .padding(.horizontal, layout.contentHorizontalPadding)
                .padding(.top, layout.contentTopPadding)
                .padding(.bottom, layout.contentBottomPadding)
                .frame(
                    width: contentWidth,
                    height: contentHeight,
                    alignment: .top
                )
                .clipped()

            Spacer(minLength: 0)
        }
        .frame(width: surfaceSize.width, height: surfaceSize.height, alignment: .top)
    }

    @ViewBuilder
    private func currentExpandedContent(for state: IslandState, layout: IslandLayout) -> some View {
        switch state {
        case .compact:
            EmptyView()
        case .expanded:
            ExpandedView(module: layout.activeModule)
                .scaleEffect(layout.expandedContentScale, anchor: .top)
                .padding(.top, layout.expandedContentTopOffset)
        case .fullExpanded:
            FullExpandedView(selectedTab: layout.tab, showsInlineBar: !layout.hasFullExpandedShoulderBarSpace, shelf: shelf)
        }
    }

    // MARK: - Gestures

    private func handleSwipe(value: DragGesture.Value) {
        guard appState.canHandleIslandSurfaceGesture else { return }
        let horizontal = value.translation.width
        let vertical = value.translation.height
        let velocity = sqrt(pow(value.velocity.width, 2) + pow(value.velocity.height, 2))

        guard velocity > 35 || abs(horizontal) > 14 || abs(vertical) > 18 else { return }

        if abs(horizontal) > abs(vertical) {
            if appState.currentState != .compact {
                handleHorizontalSwipe(horizontal > 0 ? .right : .left)
            }
        } else {
            if vertical < 0 {
                if appState.currentState != .fullExpanded {
                    appState.open()
                }
            } else {
                appState.dismiss()
            }
        }
    }

    private func handleHorizontalSwipe(_ direction: SwipeDirection) {
        guard appState.canHandleIslandSurfaceGesture else { return }
        if appState.currentState == .expanded && appState.activeBuiltInModule == .nowPlaying {
            NowPlayingManager.shared.skipTrack(forward: direction == .left)
        } else {
            appState.cycleModule(forward: direction == .left)
        }
    }

    private func handleSurfaceTap() {
        guard appState.canHandleIslandSurfaceGesture else { return }
        if handleNotificationTapIfNeeded() {
            return
        }

        switch appState.currentState {
        case .compact, .expanded:
            if appState.compactPresentationModule == .builtIn(.nowPlaying) {
                appState.presentNowPlaying()
            } else if appState.compactPresentationModule == .builtIn(.tools) {
                appState.presentFullExpandedModule(.tools)
            } else {
                appState.open()
            }
        case .fullExpanded:
            break
        }
    }

    private func handleNotificationTapIfNeeded() -> Bool {
        guard appState.activeBuiltInModule == .notifications,
              let notification = NotificationManager.shared.latestNotification else {
            return false
        }

        if notification.tapAction != nil {
            NotificationManager.shared.activateNotification(notification)
            return true
        }

        if appState.currentState != .fullExpanded {
            appState.setActiveModule(.notifications, userInitiated: true)
            appState.fullyExpand()
            return true
        }

        return false
    }

    // MARK: - Shelf Drop

    private func handleShelfDropTargetChange(_ isTargeted: Bool) {
        guard appState.shelfEnabled else { return }

        if isTargeted {
            shelfDragEndWorkItem?.cancel()
            shelfDragEndWorkItem = nil
            appState.beginShelfDragPresentation(owner: motionOwner)
            return
        }

        let workItem = DispatchWorkItem {
            guard !isShelfDropTargeted else { return }
            appState.endShelfDragPresentation(owner: motionOwner)
            shelfDragEndWorkItem = nil
        }
        shelfDragEndWorkItem?.cancel()
        shelfDragEndWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    }

}

private struct IslandSurfaceSwipeModifier: ViewModifier {
    let enabled: Bool
    let suppressGesture: Bool
    let isCompact: Bool
    let onTrackpad: (SwipeDirection) -> Void
    let onDragEnded: (DragGesture.Value) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .onTrackpadSwipe { direction in
                    guard !isCompact else { return }
                    onTrackpad(direction)
                }
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .onEnded { value in
                            onDragEnded(value)
                        },
                    including: suppressGesture ? .subviews : .all
                )
        } else {
            content
        }
    }
}
