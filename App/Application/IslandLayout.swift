import AppKit

/// Only the visible route identifies a measurement. Home may retain a previous
/// module in navigation, and a temporary HUD may cover any selected tab.
enum IslandContentSelection: Equatable {
    case compact(ActiveModule?)
    case expanded(ActiveModule?)
    case fullExpanded(FullExpandedTab)
}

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
    let readingMeasurement: (selection: IslandContentSelection, size: CGSize)?

    var readingSize: CGSize? {
        guard let readingMeasurement, readingMeasurement.selection == selection,
              readingMeasurement.size.width == pageWidth else { return nil }
        return readingMeasurement.size
    }

    var selection: IslandContentSelection {
        switch currentState {
        case .compact: .compact(compactModule)
        case .expanded: .expanded(activeModule)
        case .fullExpanded: .fullExpanded(tab)
        }
    }

    private var detail: ModuleType? {
        guard case .module(.builtIn(let module)) = tab else { return nil }
        return module
    }

    var shouldUseMinimalCompactLayout: Bool {
        guard screen.hasNotch, !hideSideSlots, case .builtIn(let module) = compactModule else { return false }
        return module.definition.sideSlots
    }

    var hasFullExpandedShoulderBarSpace: Bool {
        currentState == .fullExpanded && fitsShoulderBar
    }

    private var fitsShoulderBar: Bool {
        guard let notch = screen.notch else { return false }
        let side = FullExpandedLayout.shoulderWidth(contentWidth: fullWidth, notchGap: fullExpandedShoulderGapWidth)
        return side >= FullExpandedLayout.shoulderControlsWidth
            && notch.height + Constants.expandedNotchHeightBoost >= Constants.islandControlHeight + FullExpandedLayout.shoulderTopInset
    }

    var fullExpandedShoulderGapWidth: CGFloat {
        guard let notch = screen.notch else { return 0 }
        return notch.width + 20
    }

    private var summaryWidth: CGFloat {
        availableWidth(for: .expanded, preferred: Constants.expandedSize.width)
    }

    private var fullWidth: CGFloat {
        availableWidth(for: .fullExpanded, preferred: Constants.fullExpandedSize.width)
    }

    private func availableWidth(for state: IslandState, preferred: CGFloat) -> CGFloat {
        guard !screen.frame.isEmpty else { return preferred }
        let center = (screen.notch ?? screen.frame).midX
        let halfWidth = min(center - screen.visibleFrame.minX, screen.visibleFrame.maxX - center)
        let arch = screen.hasNotch ? 0 : topCornerRadius(for: state)
        return min(preferred, max(0, 2 * (halfWidth - Constants.expandedShadowHorizontalPadding - arch)))
    }

    private func availableHeight(for state: IslandState) -> CGFloat? {
        guard !screen.frame.isEmpty else { return nil }
        let top = screen.anchoredFrame(.zero).maxY
        return max(0, top - screen.visibleFrame.minY - contentTopInset(for: state)
                   - Constants.expandedShadowBottomPadding - 12)
    }

    var compactMinimalCenterGapWidth: CGFloat {
        screen.notch?.width ?? compactBaseSize.width
    }

    var compactSideSlotWidth: CGFloat { compactSideLayout.contentWidth }
    var compactSideCornerInset: CGFloat {
        shouldUseMinimalCompactLayout ? compactSideLayout.cornerInset : 0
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
        let archWidthBoost: CGFloat
        if screen.hasNotch {
            archWidthBoost = state == .compact ? compactSideCornerInset * 2 : 0
        } else {
            archWidthBoost = topCornerRadius(for: state) * 2
        }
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
            let measured = currentState == state ? readingSize?.height ?? 0 : 0
            let preferred = max(Constants.expandedSize.height, measured + Self.summaryTopPadding + Self.summaryBottomPadding)
            return CGSize(width: summaryWidth,
                          height: min(preferred, Constants.fullExpandedSize.height, availableHeight(for: state) ?? preferred))
        case .fullExpanded:
            let inline = !fitsShoulderBar
            let available = availableHeight(for: state)
            let measured = currentState == state ? readingSize?.height : nil
            let height: CGFloat
            switch detail {
            case .agent:
                height = FullExpandedLayout.measuredContentHeight(max(100, measured ?? 220),
                    inlineToolbar: inline, isModule: true, availableHeight: available, minimumHeight: 0)
            case .shelf:
                height = FullExpandedLayout.shelfContentHeight(inlineToolbar: inline, availableHeight: available)
            default:
                height = FullExpandedLayout.measuredContentHeight(measured ?? 0, inlineToolbar: inline,
                    isModule: detail != nil, availableHeight: available)
            }
            return CGSize(width: fullWidth, height: height)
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

    var currentTopCornerRadius: CGFloat {
        if currentState != .compact, let notch = screen.notch {
            let shoulder = (notch.height + Constants.expandedNotchHeightBoost) / 2
            return min(currentBottomCornerRadius, max(Constants.compactNotchBottomCornerRadius, shoulder))
        }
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

    var currentContentTopInset: CGFloat {
        contentTopInset(for: currentState)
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
            return Self.summaryTopPadding
        case .fullExpanded:
            return hasFullExpandedShoulderBarSpace ? FullExpandedLayout.shoulderTopPadding : FullExpandedLayout.inlineTopPadding
        }
    }

    var contentBottomPadding: CGFloat {
        switch currentState {
        case .compact:
            return 0
        case .expanded:
            return Self.summaryBottomPadding
        case .fullExpanded:
            return FullExpandedLayout.bottomPadding
        }
    }

    private static let summaryTopPadding: CGFloat = 8
    private static let summaryBottomPadding: CGFloat = 10

    var pageWidth: CGFloat {
        let width: CGFloat
        let inset: CGFloat
        switch currentState {
        case .compact:
            return currentContentSize.width
        case .expanded:
            width = summaryWidth
            inset = activeModule == .builtIn(.nowPlaying) ? 4 : 8
        case .fullExpanded:
            width = fullWidth
            switch detail {
            case nil: inset = 0
            case .nowPlaying: inset = 4
            default: inset = 8
            }
        }
        return max(0, width - 2 * (contentHorizontalPadding + inset))
    }

    /// Destination proposed to the page, independent of the animated shell.
    var pageSize: CGSize {
        if currentState == .compact { return currentContentSize }
        let inline = currentState == .fullExpanded && !hasFullExpandedShoulderBarSpace
        let toolbar = inline ? FullExpandedLayout.inlineToolbarHeight + FullExpandedLayout.toolbarSpacing : 0
        let bottom = currentState == .fullExpanded && detail != nil ? FullExpandedLayout.moduleBottomPadding : 0
        let height = currentContentSize.height - contentTopPadding - contentBottomPadding - toolbar - bottom
        return CGSize(width: pageWidth, height: max(0, height))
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

    private func contentTopInset(for state: IslandState) -> CGFloat {
        guard state != .compact, let notch = screen.notch else { return 0 }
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
}
