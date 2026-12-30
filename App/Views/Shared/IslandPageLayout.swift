import SwiftUI

/// Measure the document and any pinned controls at their final width. Neither
/// the scroll offset nor the interpolated shell frame participates in sizing.
private struct IslandReadingSectionsKey: PreferenceKey {
    static let defaultValue: [CGSize] = []

    static func reduce(value: inout [CGSize], nextValue: () -> [CGSize]) {
        value.append(contentsOf: nextValue())
    }
}

private struct IslandControlRow: PreferenceKey, Equatable {
    static let scrollID = "island-control-row"
    static let documentSpace = "island-control-document"
    static let defaultValue = IslandControlRow(height: 0, focusedTop: nil)

    let height: CGFloat
    let focusedTop: CGFloat?

    static func reduce(value: inout IslandControlRow, nextValue: () -> IslandControlRow) {
        let row = nextValue()
        value = IslandControlRow(height: max(value.height, row.height), focusedTop: row.focusedTop ?? value.focusedTop)
    }
}

extension View {
    /// This row must fit as a unit even when the rest of the controls scroll.
    func islandControlRow(focused: Bool) -> some View {
        background {
            GeometryReader { proxy in
                // The document moves with manual scrolling. Only reflow above the row changes this offset.
                let top = focused ? proxy.frame(in: .named(IslandControlRow.documentSpace)).minY : nil
                Color.clear.preference(key: IslandControlRow.self,
                    value: IslandControlRow(height: ceil(proxy.size.height), focusedTop: top))
            }
        }
        .id(IslandControlRow.scrollID)
    }

    /// For a grid whose ideal size is known even when its columns scroll independently.
    func islandReadingSize(_ size: CGSize) -> some View {
        preference(key: IslandReadingSectionsKey.self, value: [size])
    }

    fileprivate func readingSection() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: IslandReadingSectionsKey.self, value: [proxy.size])
                }
            }
    }
}

struct IslandReadingArea<Content: View>: View {
    var alignment: Alignment = .top
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { viewport in
            StableScrollView(showsIndicators: false) {
                content().readingSection()
                    .frame(minHeight: viewport.size.height, alignment: alignment)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Keep the controls mounted when space runs out. Only the document
/// moves into their scroll view, so a focused editor keeps its identity.
struct IslandReadingPage<Controls: View, Content: View>: View {
    var controlsAtBottom = false
    @ViewBuilder var controls: () -> Controls
    @ViewBuilder var content: () -> Content
    @State private var controlHeight: CGFloat?
    @State private var controlRow = IslandControlRow.defaultValue
    @State private var reservedHeight = FullExpandedLayout.minimumReadingHeight

    var body: some View {
        GeometryReader { page in
            let height = page.size.height
            let minimum = max(FullExpandedLayout.minimumReadingHeight, controlRow.height)
            let available = max(0, height - reservedHeight)
            let combined = available < min(controlHeight ?? minimum, minimum)
            let viewportHeight = combined ? height : min(controlHeight ?? height, available)
            VStack(spacing: 0) {
                if controlsAtBottom && !combined { readingArea }
                ScrollViewReader { scroll in
                    StableScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            if controlsAtBottom && combined { document }
                            controls().readingSection()
                                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { controlHeight = $0 }
                                .onPreferenceChange(IslandControlRow.self) { controlRow = $0 }
                            if !controlsAtBottom && combined { document }
                        }
                        .coordinateSpace(name: IslandControlRow.documentSpace)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: viewportHeight)
                    .onChange(of: controlRow) { _, row in
                        if row.focusedTop != nil { scroll.scrollTo(IslandControlRow.scrollID, anchor: .center) }
                    }
                    .onChange(of: CGSize(width: page.size.width, height: viewportHeight)) { _, _ in
                        if controlRow.focusedTop != nil { scroll.scrollTo(IslandControlRow.scrollID, anchor: .center) }
                    }
                }
                if !controlsAtBottom && !combined { readingArea }
            }
        }
    }

    private var document: some View {
        content().readingSection()
            .onGeometryChange(for: CGFloat.self) {
                min(ceil($0.size.height), FullExpandedLayout.minimumReadingHeight)
            } action: { reservedHeight = $0 }
    }

    private var readingArea: some View {
        StableScrollView(showsIndicators: false) { document }
            .scrollBounceBehavior(.basedOnSize)
    }
}

struct IslandPageLayout: ViewModifier {
    let layout: IslandLayout
    @EnvironmentObject private var viewport: IslandViewport
    @EnvironmentObject private var appState: AppState
    @Environment(\.islandContentActive) private var active

    func body(content: Content) -> some View {
        let size = layout.pageSize
        content
            // Keep the target proposal stable without cancelling local control animations.
            .transaction({ $0.animation = nil }) { page in
                page.frame(width: size.width, height: size.height, alignment: .topLeading)
            }
            .onPreferenceChange(IslandReadingSectionsKey.self) { sections in
                if active { viewport.measureReadingArea(sections, for: layout.selection, in: appState) }
            }
    }
}
