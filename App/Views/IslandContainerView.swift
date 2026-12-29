import SwiftUI

struct IslandContainerView: View {
    private let shelf: ShelfStore?
    @EnvironmentObject var appState: AppState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Namespace private var artworkNamespace
    @ObservedObject private var viewport: IslandViewport
    @State private var renderedSurface: SurfaceGeometry?
    @State private var isShelfDropTargeted = false
    @State private var shelfDragEndWorkItem: DispatchWorkItem?

    init(viewport: IslandViewport, shelf: ShelfStore? = nil) {
        self.viewport = viewport
        self.shelf = shelf
    }

    var body: some View {
        let layout = viewport.layout(for: appState)
        let targetSurface = SurfaceGeometry(layout)
        ZStack(alignment: .top) {
            if viewport.isActive {
                islandSurface(layout: layout, surface: renderedSurface ?? targetSurface)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The island surface is locally dark; native popovers set their own appearance.
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .basicControlSize(.regular)
        .environmentObject(viewport)
        .notchXLocalized()
        .environment(\.playbackArtworkNamespace, artworkNamespace)
        .environment(\.playbackArtworkTrackID, appState.playbackArtworkTrackID)
        .environment(\.islandMotion, appState.motion)
        .environment(\.islandAppearance, appearance)
        .environment(\.islandContentSelection, layout.selection)
        .onAppear {
            viewport.renderedSize = targetSurface.size
            renderedSurface = targetSurface
            Task { @MainActor in appState.settleInitialSurface() }
        }
        .onChange(of: targetSurface) { _, target in
            if viewport.isActive { transitionSurface(to: target) }
        }
        .onChange(of: viewport.isActive) { _, active in
            viewport.renderedSize = active ? targetSurface.size : nil
            renderedSurface = active ? targetSurface : nil
            if !active { resetDropTarget() }
        }
        .onDisappear {
            viewport.renderedSize = nil
            renderedSurface = nil
            resetDropTarget()
            appState.endShelfDragPresentation(owner: viewport.owner)
            appState.removeSurfaceMotion(owner: viewport.owner)
        }
        .onChange(of: isShelfDropTargeted) { _, isTargeted in
            handleShelfDropTargetChange(isTargeted)
        }
        .onChange(of: appState.isShelfDragActive) { _, active in
            if !active { resetDropTarget() }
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
            selection: layout.selection,
            canNavigate: {
                viewport.isActive && appState.canHandleIslandSurfaceGesture
                    && viewport.layout(for: appState).selection == layout.selection
            },
            onTrackpad: { appState.handleHorizontalSwipe(forward: $0 == .left) },
            onDragEnded: { handleSwipe(value: $0) }
        ))
        .onTapGesture(perform: appState.handleSurfaceTap)
        .gesture(
            LongPressGesture(minimumDuration: 0.5)
                .onEnded { _ in
                    guard appState.canHandleIslandSurfaceGesture else { return }
                    AppDelegate.showSettingsWindow(fromIsland: appState)
                }
        )
        .onDrop(of: ShelfStore.acceptedDropTypes, isTargeted: $isShelfDropTargeted) { providers in
            viewport.handleShelfDrop(providers, into: shelf ?? .shared, in: appState)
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
        let shape: PillShape

        init(_ layout: IslandLayout) {
            state = layout.currentState
            size = layout.currentSize
            shape = PillShape(topCornerRadius: layout.currentTopCornerRadius,
                              bottomCornerRadius: layout.currentBottomCornerRadius,
                              outwardTopCorners: true)
        }
    }

    private func transitionSurface(to target: SurfaceGeometry) {
        viewport.renderedSize = target.size
        guard let previous = renderedSurface else {
            renderedSurface = target
            Task { @MainActor in appState.settleInitialSurface() }
            return
        }
        guard previous != target else { return }
        let animation = previous.state == target.state ? appState.motion.resize
            : target.state == .compact ? appState.motion.collapse : appState.motion.surface
        let token = appState.beginSurfaceMotion(owner: viewport.owner)
        withAnimation(appState.motion.reduced ? nil : animation, completionCriteria: .removed) {
            renderedSurface = target
        } completion: {
            Task { @MainActor in appState.finishSurfaceMotion(owner: viewport.owner, token: token) }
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
        let shoulderHeight = layout.currentContentTopInset
        let contentWidth = layout.currentContentSize.width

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
                    height: layout.currentContentSize.height,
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
            ExpandedView(layout: layout)
        case .fullExpanded:
            FullExpandedView(layout: layout, shelf: shelf)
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
            appState.handleHorizontalSwipe(forward: horizontal < 0)
        } else if vertical < 0 {
            appState.activateIslandEntry()
        } else {
            appState.dismiss()
        }
    }

    // MARK: - Shelf Drop

    private func resetDropTarget() {
        shelfDragEndWorkItem?.cancel()
        shelfDragEndWorkItem = nil
        isShelfDropTargeted = false
    }

    private func handleShelfDropTargetChange(_ isTargeted: Bool) {
        guard viewport.isActive, appState.shelfEnabled else { return }

        if isTargeted {
            shelfDragEndWorkItem?.cancel()
            shelfDragEndWorkItem = nil
            appState.beginShelfDragPresentation(owner: viewport.owner)
            return
        }

        let workItem = DispatchWorkItem {
            guard !isShelfDropTargeted else { return }
            appState.endShelfDragPresentation(owner: viewport.owner)
            shelfDragEndWorkItem = nil
        }
        shelfDragEndWorkItem?.cancel()
        shelfDragEndWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    }

}

private struct IslandSurfaceSwipeModifier: ViewModifier {
    let enabled: Bool
    let selection: IslandContentSelection
    let canNavigate: () -> Bool
    @State private var regions = IslandGestureRegions()
    // GestureState may reset before onEnded. Keep the owner through dispatch
    // and use SwiftUI's reset only to clean up a cancelled gesture.
    @GestureState private var dragging = false
    @State private var dragOwner: DragOwner?

    private enum DragOwner {
        case local
        case surface(IslandContentSelection)
    }

    let onTrackpad: (SwipeDirection) -> Void
    let onDragEnded: (DragGesture.Value) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .coordinateSpace(name: IslandGestureRegions.space)
                .overlayPreferenceValue(IslandGestureRegions.self) { frames in
                    TrackpadSwipeOverlay(regions: regions, frames: frames, selection: selection,
                                         canNavigate: canNavigate, onSwipe: onTrackpad)
                        .allowsHitTesting(false)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .updating($dragging) { _, active, _ in active = true }
                        .onChanged { value in
                            if !canNavigate() {
                                dragOwner = .local
                            } else if dragOwner == nil {
                                let available = regions.ownsSurface(at: value.startLocation)
                                dragOwner = available ? .surface(selection) : .local
                            }
                        }
                        .onEnded { value in
                            defer { dragOwner = nil }
                            guard canNavigate(), case .surface(let start) = dragOwner, start == selection else { return }
                            onDragEnded(value)
                        }
                )
                .onChange(of: dragging) { _, active in
                    if !active { dragOwner = nil }
                }
        } else {
            content
        }
    }
}
