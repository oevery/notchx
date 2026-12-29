import SwiftUI

enum Constants {
    // MARK: - Island Sizes
    static let islandControlHeight: CGFloat = 32
    static let compactSize = CGSize(width: 200, height: 36)
    static let nonNotchCompactSize = CGSize(width: 220, height: 28)
    static let expandedSize = CGSize(width: 408, height: 88)
    static let fullExpandedSize = CGSize(width: 658, height: 180)

    // MARK: - Window
    static let expandedShadowHorizontalPadding: CGFloat = 40
    static let expandedShadowBottomPadding: CGFloat = 40
    static let expandedNotchHeightBoost: CGFloat = 5
    static let compactNotchBottomCornerRadius: CGFloat = 12
    static let compactNotchMinimumWidth: CGFloat = 168
    static let compactNotchMinimumHeight: CGFloat = 32
    static let compactSideWidth: CGFloat = 44
    static let compactSideCurve: CGFloat = 6
    static let compactSlotContentSize: CGFloat = 26
    static let compactSlotBrandSize: CGFloat = 18
    static let compactArtworkCornerRadius: CGFloat = 6
    static let expandedTopInset: CGFloat = 0
    static let compactCornerRadius: CGFloat = 18
    static let expandedCornerRadius: CGFloat = 22
    static let fullExpandedCornerRadius: CGFloat = 40
    static let fullExpandedBottomCornerRadius: CGFloat = 28

    // Domain-specific HUD feedback; shell/page timing belongs to IslandMotion.
    static let progressBar: Animation = .easeInOut(duration: 0.15)
    static let overshootBounce: Animation = .spring(response: 0.36, dampingFraction: 0.68)

    // MARK: - Timing
    static let notificationHoverFullExpandWindow: TimeInterval = 10.0
    static let weatherRefreshInterval: TimeInterval = 1800 // 30 minutes

    // MARK: - Menu Bar
    static let menuBarIconName = "rectangle.on.rectangle.angled"
}

/// Content slots and decorative curves have independent dimensions.
/// totalWidth measures from the real camera edge to the outer shell edge.
struct CompactSideLayout: Equatable {
    let contentWidth = Constants.compactSideWidth
    let cornerInset = Constants.compactSideCurve
    var totalWidth: CGFloat { contentWidth + cornerInset }
    let canvasSize = Constants.compactSlotContentSize
    var brandSize: CGFloat { min(Constants.compactSlotBrandSize, canvasSize) }
}

/// Shared by host sizing, toolbar layout and offscreen presentation validation.
enum FullExpandedLayout {
    static let maximumContentHeight: CGFloat = 420
    static let minimumReadingHeight: CGFloat = 32
    static let toolbarGap: CGFloat = 8
    static let iconTabWidth = Constants.islandControlHeight + 4
    static let shoulderHorizontalPadding: CGFloat = 40
    static let shoulderTopInset: CGFloat = 2
    // Reserve four actions, their gaps and the clearance around the controls.
    static let shoulderControlsWidth = 4 * Constants.islandControlHeight + 3 * toolbarGap + 16
    static func shoulderWidth(contentWidth: CGFloat, notchGap: CGFloat) -> CGFloat {
        max(0, (contentWidth - notchGap) / 2 - shoulderHorizontalPadding)
    }

    static let shelfHeight = ShelfGridLayout.contentHeight + shoulderTopPadding + bottomPadding + moduleBottomPadding
    static let shoulderTopPadding: CGFloat = 4
    static let inlineTopPadding: CGFloat = 12
    static let bottomPadding: CGFloat = 14
    static let moduleBottomPadding: CGFloat = 4
    static let inlineToolbarBottomPadding: CGFloat = 10
    static let inlineToolbarHeight = Constants.islandControlHeight + inlineToolbarBottomPadding
    static let toolbarSpacing: CGFloat = 8
    static var inlineHeightBoost: CGFloat {
        inlineToolbarHeight + toolbarSpacing + inlineTopPadding - shoulderTopPadding
    }
    static func shelfContentHeight(inlineToolbar: Bool, availableHeight: CGFloat?) -> CGFloat {
        let preferred = shelfHeight + (inlineToolbar ? inlineHeightBoost : 0)
        return min(preferred, max(0, availableHeight ?? preferred))
    }
    static func measuredContentHeight(_ measuredHeight: CGFloat, inlineToolbar: Bool, isModule: Bool,
                                      availableHeight: CGFloat?, minimumHeight: CGFloat = Constants.fullExpandedSize.height) -> CGFloat {
        let natural = measuredHeight + shoulderTopPadding + bottomPadding + (isModule ? moduleBottomPadding : 0)
        let preferred = max(minimumHeight, natural) + (inlineToolbar ? inlineHeightBoost : 0)
        return min(preferred, maximumContentHeight, max(0, availableHeight ?? preferred))
    }
}
