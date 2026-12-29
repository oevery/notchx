import AppKit

/// Immutable inputs shared by surface rendering, animation targets and the panel viewport.
struct IslandLayout {
    let currentState: IslandState
    let screen: IslandScreenGeometry
    let compactIslandWidth: CGFloat
    let compactIslandHeight: CGFloat
    let compactModule: ActiveModule?
    let activeModule: ActiveModule?
    let tab: FullExpandedTab
    let hideSideSlots: Bool
    let agentPanelContentHeight: CGFloat

    private var detail: ModuleType? {
        guard case .module(.builtIn(let module)) = tab else { return nil }
        return module
    }

    var shouldUseMinimalCompactLayout: Bool {
        guard screen.hasNotch, !hideSideSlots, case .builtIn(let module) = compactModule else { return false }
        return module.definition.sideSlots
    }

    var hasFullExpandedShoulderBarSpace: Bool {
        currentState == .fullExpanded && currentContentTopInset > 0 && fullExpandedShoulderGapWidth > 0
    }

    var fullExpandedShoulderGapWidth: CGFloat {
        guard let notch = screen.notch else {
            return 0
        }

        let minimumGap = notch.width + 20
        let maximumGap = max(160, contentSize(for: .fullExpanded).width * 0.42)
        return min(maximumGap, minimumGap)
    }

    var compactMinimalCenterGapWidth: CGFloat {
        screen.notch?.width ?? compactBaseSize.width
    }

    var compactSideSlotWidth: CGFloat { compactSideLayout.contentWidth }
    var compactSideCornerInset: CGFloat {
        shouldUseMinimalCompactLayout && usesOutwardTopCorners ? compactSideLayout.cornerInset : 0
    }

    // MARK: - Size Helpers

    var currentSize: CGSize {
        size(for: currentState)
    }

    var currentContentSize: CGSize {
        contentSize(for: currentState)
    }

    func size(for state: IslandState) -> CGSize {
        let contentSize = self.contentSize(for: state)
        // On non-notch Macs the outward arch insets walls by the top
        // corner radius — widen the surface so the inner wall-to-wall
        // width matches the content frame.
        let archWidthBoost: CGFloat = state == .compact && shouldUseMinimalCompactLayout
            ? compactSideCornerInset * 2
            : usesOutwardTopCorners && !screen.hasNotch
            ? topCornerRadius(for: state) * 2
            : 0
        switch state {
        case .compact:
            return CGSize(
                width: contentSize.width + archWidthBoost,
                height: contentSize.height
            )
        case .expanded, .fullExpanded:
            return CGSize(
                width: contentSize.width + archWidthBoost,
                height: contentSize.height + contentTopInset(for: state)
            )
        }
    }

    /// Whether the compact view has room to show extra info (e.g. song title).
    var usesWideCompactLayout: Bool {
        !screen.hasNotch
    }

    func contentSize(for state: IslandState) -> CGSize {
        switch state {
        case .compact:
            if usesWideCompactLayout {
                return Constants.nonNotchCompactSize
            }
            let baseSize = compactBaseSize
            guard shouldUseMinimalCompactLayout else {
                return baseSize
            }

            return CGSize(
                width: compactMinimalCenterGapWidth + (compactSideSlotWidth * 2),
                height: baseSize.height
            )
        case .expanded:
            return Constants.expandedSize
        case .fullExpanded:
            let base = Constants.fullExpandedSize
            let inlineToolbar = usesOutwardTopCorners && !screen.hasNotch
            let available = screen.frame == .zero ? nil
                : screen.frame.maxY - screen.visibleFrame.minY
                    - contentTopInset(for: state) - Constants.expandedShadowBottomPadding - 12
            switch detail {
            case .agent:
                return CGSize(width: base.width, height: FullExpandedLayout.agentContentHeight(
                    measuredHeight: agentPanelContentHeight, inlineToolbar: inlineToolbar, availableHeight: available))
            case .shelf:
                return CGSize(width: base.width, height: FullExpandedLayout.shelfContentHeight(
                    inlineToolbar: inlineToolbar, availableHeight: available))
            default: break
            }
            // On non-notch Macs the toolbar is inline (no shoulder area),
            // so reserve its 50pt plus the extra 8pt top padding (12 vs 4).
            if inlineToolbar {
                return CGSize(width: base.width, height: base.height + FullExpandedLayout.inlineHeightBoost)
            }
            return base
        }
    }

    var windowSize: CGSize {
        windowSize(for: currentState)
    }

    func windowSize(for state: IslandState) -> CGSize {
        let islandSize = size(for: state)
        switch state {
        case .compact:
            // No extra transparent area may intercept clicks after collapse.
            return islandSize
        case .expanded, .fullExpanded:
            return CGSize(
                width: islandSize.width + (Constants.expandedShadowHorizontalPadding * 2),
                height: islandSize.height + Constants.expandedShadowBottomPadding
            )
        }
    }

    var currentCornerRadius: CGFloat {
        switch currentState {
        case .compact: return currentBottomCornerRadius
        case .expanded: return Constants.expandedCornerRadius
        case .fullExpanded: return Constants.fullExpandedBottomCornerRadius
        }
    }

    var currentTopLeadingCornerRadius: CGFloat {
        if shouldUseSquaredTopCorners {
            return notchedExpandedShoulderRadius
        }
        return currentTopCornerRadius
    }

    var currentTopTrailingCornerRadius: CGFloat {
        if shouldUseSquaredTopCorners {
            return notchedExpandedShoulderRadius
        }
        return currentTopCornerRadius
    }

    var currentBottomLeadingCornerRadius: CGFloat {
        currentBottomCornerRadius
    }

    var currentBottomTrailingCornerRadius: CGFloat {
        currentBottomCornerRadius
    }

    var currentTopCornerRadius: CGFloat {
        switch currentState {
        case .compact:
            if shouldUseMinimalCompactLayout { return compactSideCornerInset }
            return compactIslandMetrics?.bottomCornerRadius ?? Constants.compactCornerRadius
        case .expanded:
            return Constants.expandedCornerRadius
        case .fullExpanded:
            return Constants.fullExpandedCornerRadius
        }
    }

    var currentBottomCornerRadius: CGFloat {
        switch currentState {
        case .compact:
            return compactIslandMetrics?.bottomCornerRadius ?? Constants.compactCornerRadius
        case .expanded:
            return Constants.expandedCornerRadius
        case .fullExpanded:
            return Constants.fullExpandedBottomCornerRadius
        }
    }

    var currentTopCutoutWidth: CGFloat {
        0
    }

    var currentTopCutoutDepth: CGFloat {
        0
    }

    var currentTopCutoutCornerRadius: CGFloat {
        0
    }

    var currentContentTopInset: CGFloat {
        contentTopInset(for: currentState)
    }

    var currentContentFrameHeight: CGFloat {
        currentContentSize.height
    }

    var contentHorizontalPadding: CGFloat {
        switch currentState {
        case .compact:
            return 0
        case .expanded:
            return 26
        case .fullExpanded:
            return 32
        }
    }

    var contentTopPadding: CGFloat {
        switch currentState {
        case .compact:
            return 0
        case .expanded:
            return 8
        case .fullExpanded:
            return hasFullExpandedShoulderBarSpace ? FullExpandedLayout.shoulderTopPadding : FullExpandedLayout.inlineTopPadding
        }
    }

    var contentBottomPadding: CGFloat {
        switch currentState {
        case .compact:
            return 0
        case .expanded:
            return 10
        case .fullExpanded:
            return FullExpandedLayout.bottomPadding
        }
    }

    var expandedContentScale: CGFloat {
        guard currentState == .expanded, shouldUseSquaredTopCorners else {
            return 1
        }
        return 0.95
    }

    var expandedContentTopOffset: CGFloat {
        guard currentState == .expanded, shouldUseSquaredTopCorners else {
            return 0
        }
        return 4
    }

    private var compactBaseSize: CGSize {
        compactIslandMetrics?.size ?? CGSize(
            width: compactIslandWidth,
            height: compactIslandHeight
        )
    }

    private let compactSideLayout = CompactSideLayout()

    private var compactIslandMetrics: ScreenDetector.CompactIslandMetrics? {
        guard let notch = screen.notch else {
            return nil
        }

        return ScreenDetector.compactIslandMetrics(notch: notch,
            requestedSize: CGSize(width: compactIslandWidth, height: compactIslandHeight))
    }

    var usesOutwardTopCorners: Bool {
        true
    }

    private var shouldUseSquaredTopCorners: Bool {
        shouldUseSquaredTopCorners(for: currentState)
    }

    private func contentTopInset(for state: IslandState) -> CGFloat {
        guard shouldUseSquaredTopCorners(for: state), let notch = screen.notch else {
            return 0
        }
        return notch.height + Constants.expandedNotchHeightBoost
    }

    private func topCornerRadius(for state: IslandState) -> CGFloat {
        switch state {
        case .compact:
            let base = compactIslandMetrics?.bottomCornerRadius ?? Constants.compactCornerRadius
            // Clamp to half the compact height (shape does the same internally).
            let height = contentSize(for: .compact).height
            return min(base, height / 2)
        case .expanded:
            return Constants.expandedCornerRadius
        case .fullExpanded:
            return Constants.fullExpandedCornerRadius
        }
    }

    private func shouldUseSquaredTopCorners(for state: IslandState) -> Bool {
        state != .compact && screen.hasNotch
    }

    private var notchedExpandedShoulderRadius: CGFloat {
        guard let notch = screen.notch else {
            return currentTopCornerRadius
        }

        let targetRadius = (notch.height + Constants.expandedNotchHeightBoost) / 2
        return min(currentBottomCornerRadius, max(Constants.compactNotchBottomCornerRadius, targetRadius))
    }
}
