import AppKit
import QuickLookThumbnailing
import SwiftUI

struct ShelfCompactView: View {
    @ObservedObject private var shelf = ShelfStore.shared

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: shelf.isEmpty ? "tray" : "tray.full.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))

            if let latest = latestItem {
                Text(latest.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            } else {
                Text("Shelf")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
            }

            if !shelf.isEmpty {
                Text("\(shelf.visibleItems.count)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.12))
                    )
            }
        }
    }

    private var latestItem: ShelfItem? {
        shelf.visibleItems.max { $0.addedAt < $1.addedAt }
    }
}

struct ShelfExpandedView: View {
    @ObservedObject private var shelf = ShelfStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Shelf", systemImage: "tray.full.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)

                if !shelf.removingItemIDs.isEmpty { ProgressView().controlSize(.small) }
                if !shelf.removalFailures.isEmpty {
                    Label(L10n.format("%d failed", shelf.removalFailures.count), systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.yellow)
                }

                Text(shelf.isEmpty ? L10n.text("Drop files, links, images, or text") : L10n.format("%d saved", shelf.visibleItems.count))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(IslandPalette.secondary)
            }

            if shelf.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(IslandPalette.secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Drop onto the island")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("Pin items to keep them from expiring.")
                            .font(.system(size: 11))
                            .foregroundStyle(IslandPalette.secondary)
                    }
                }
            } else {
                StableScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(previewItems) { item in
                            ExpandedShelfChip(item: item)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var previewItems: [ShelfItem] {
        Array(shelf.visibleItems.sorted { $0.addedAt > $1.addedAt }.prefix(4))
    }
}

struct ShelfFullExpandedView: View {
    @EnvironmentObject private var viewport: IslandViewport
    @ObservedObject private var shelf: ShelfStore
    @EnvironmentObject private var appState: AppState
    @State private var searchText = ""
    @Environment(\.islandContentActive) private var contentActive
    @State private var selection = ShelfSelection()
    @State private var keyMonitor: Any?
    @State private var gridColumns = 1
    @State private var scrollTarget: UUID?
    @State private var hiddenAdditions: Set<UUID> = []
    @State private var hoveredItem: UUID?
    @State private var showingResults = false
    @State private var clearRequest: ShelfClearRequest?
    @FocusState private var searchFocused: Bool

    init(shelf: ShelfStore? = nil) {
        _shelf = ObservedObject(wrappedValue: shelf ?? .shared)
    }

    var body: some View {
        GeometryReader { page in
            let layout = ShelfGridLayout(height: page.size.height, minimumGridHeight: FullExpandedLayout.minimumReadingHeight)
            VStack(alignment: .leading, spacing: ShelfGridLayout.feedbackSpacing * layout.spacingScale) {
                HStack(spacing: 12) {
                    AirDropDropPane(shelf: shelf, selectedItems: selectedItems)
                        .frame(width: 124)
                    TrayDropPane(
                        layout: layout,
                        items: filteredItems,
                        allItems: orderedItems,
                        selectedItems: selectedItems,
                        scrollTarget: $scrollTarget,
                        hoveredItem: $hoveredItem,
                        clearRequest: $clearRequest,
                        feedback: feedback,
                        searchText: $searchText,
                        selection: $selection,
                        searchFocused: $searchFocused,
                        gridColumns: $gridColumns,
                        shelf: shelf
                    )
                }
                .frame(maxHeight: .infinity)
                if !layout.scrollsControls { feedback }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(appState.motion.content, value: shelf.pendingRemoval?.itemIDs)
        .islandTransientInteraction(isPresented: Binding(get: { searchFocused }, set: { searchFocused = $0 }), module: .shelf)
        .islandTransientInteraction(isPresented: Binding(get: { clearRequest != nil }, set: { if !$0 { clearRequest = nil } }), module: .shelf)
        .onChange(of: contentActive && viewport.isActive && appState.shelfEnabled, initial: true) { _, active in
            if active { installKeyMonitor() } else { stopInput() }
        }
        .onChange(of: filteredItems.map(\.id)) { _, ids in selection.reconcile(ids) }
        .onChange(of: shelf.visibleItems.map(\.id)) { previous, current in
            let added = Set(current).subtracting(previous)
            hiddenAdditions.formIntersection(current)
            if !trimmedSearchText.isEmpty, !added.isEmpty {
                hiddenAdditions.formUnion(added.subtracting(filteredItems.map(\.id)))
            }
        }
        .onChange(of: searchText) { _, _ in hiddenAdditions.removeAll() }
        .onDisappear { stopInput() }
    }

    private var feedback: ShelfImportFeedbackView {
        let hidden = orderedItems.first { hiddenAdditions.contains($0.id) }
        return ShelfImportFeedbackView(shelf: shelf, viewport: viewport, showingResults: $showingResults,
                                       hiddenCount: hiddenAdditions.count, scope: scope) {
            scrollTarget = hidden?.id
            searchText = ""
        }
    }

    private var scope: String {
        guard !trimmedSearchText.isEmpty, !selection.ids.isEmpty else { return "" }
        return L10n.format("%d of %d match", filteredItems.count, orderedItems.count)
    }

    private var orderedItems: [ShelfItem] {
        shelf.visibleItems.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned
            }
            return lhs.addedAt > rhs.addedAt
        }
    }

    private var filteredItems: [ShelfItem] {
        let query = trimmedSearchText.lowercased()
        guard !query.isEmpty else { return orderedItems }
        return orderedItems.filter { item in
            item.displayName.localizedCaseInsensitiveContains(query)
                || item.subtitle.localizedCaseInsensitiveContains(query)
                || (item.previewText?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedItems: [ShelfItem] {
        filteredItems.filter { selection.ids.contains($0.id) && !shelf.removingItemIDs.contains($0.id) }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .rightMouseDown, .leftMouseDown]) { event in
            guard contentActive, viewport.isActive, appState.shelfEnabled, !showingResults, clearRequest == nil,
                  let window = event.window as? IslandPanel, window.viewport === viewport,
                  window.attachedSheet == nil else { return event }
            if event.type != .keyDown {
                if event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                   let hoveredItem, !selection.ids.contains(hoveredItem) {
                    selection.select(hoveredItem, in: filteredItems.map(\.id))
                }
                return event
            }
            return handleKey(event, in: window) ? nil : event
        }
    }

    private func handleKey(_ event: NSEvent, in window: IslandPanel) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let editor = window.firstResponder as? NSTextView
        if editor?.hasMarkedText() == true { return false }
        if modifiers == .command, event.keyCode == 3 {
            searchFocused = true
            DispatchQueue.main.async { [weak window] in
                guard searchFocused, window?.viewport === viewport else { return }
                (window?.firstResponder as? NSTextView)?.selectAll(nil)
            }
            return true
        }
        if searchFocused {
            guard modifiers.isEmpty, [36, 76, 125, 53].contains(event.keyCode) else { return false }
            searchFocused = false
            window.makeFirstResponder(nil)
            if event.keyCode != 53 {
                if selection.ids.isEmpty { selection.move(1, in: filteredItems.map(\.id), extending: false) }
                scrollTarget = selection.focusedItem(in: selectedItems)?.id
            }
            return true
        }
        guard editor == nil else { return false }
        if modifiers == .command {
            switch event.keyCode {
            case 0: selection.selectAll(filteredItems.map(\.id))
            case 8: shelf.copy(selectedItems)
            case 9: _ = shelf.paste()
            case 6:
                guard shelf.pendingRemoval != nil else { return false }
                shelf.undoRemoval()
            default: return false
            }
            return true
        }
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        if window.firstResponder is NSControl, [36, 49, 76].contains(event.keyCode) { return false }
        switch event.keyCode {
        case 123, 124, 125, 126:
            let step = event.keyCode == 125 || event.keyCode == 126 ? gridColumns : 1
            selection.move(event.keyCode == 123 || event.keyCode == 126 ? -step : step,
                           in: filteredItems.map(\.id), extending: modifiers == .shift)
            scrollTarget = selection.focusedID
        case 49:
            guard !selectedItems.isEmpty else { return false }
            shelf.quickLook(selectedItems, focusedID: selection.focusedID)
        case 36, 76:
            guard let item = selection.focusedItem(in: selectedItems) else { return false }
            shelf.open(item)
        case 51, 117: shelf.requestRemoval(selectedItems)
        case 53:
            if !selection.ids.isEmpty { selection.clear() }
            else if !searchText.isEmpty { searchText = "" }
            else { appState.dismiss() }
        default: return false
        }
        return true
    }

    private func stopInput() {
        searchFocused = false
        hoveredItem = nil
        clearRequest = nil
        showingResults = false
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

private struct ShelfDropTargetStyle: ViewModifier {
    let isTargeted: Bool

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.025)))
            .overlay {
                RoundedRectangle(cornerRadius: 16).stroke(
                    isTargeted ? Color.accentColor.opacity(0.9) : Color.white.opacity(0.055),
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: isTargeted ? [6] : []))
            }
            .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct AirDropDropPane: View {
    @EnvironmentObject private var viewport: IslandViewport
    @ObservedObject var shelf: ShelfStore
    let selectedItems: [ShelfItem]
    @State private var isTargeted = false

    private static let icon = NSSharingService(named: .sendViaAirDrop)?.image

    private var hint: String {
        if isTargeted { return L10n.text("Release to AirDrop") }
        if selectedItems.isEmpty { return L10n.text("Drop to share") }
        return L10n.format("Share %d selected", selectedItems.count)
    }

    var body: some View {
        Button {
            if selectedItems.isEmpty { shelf.openAirDropPicker(viewport: viewport) }
            else { shelf.shareViaAirDrop(items: selectedItems, viewport: viewport) }
        } label: {
            ViewThatFits(in: .vertical) {
                VStack(spacing: 8) {
                    if let icon = Self.icon {
                        Image(nsImage: icon).resizable().scaledToFit().frame(width: 32, height: 32)
                    } else {
                        Image(systemName: "dot.radiowaves.up.forward").font(.system(size: 28))
                    }
                    Text("AirDrop").font(IslandTypography.heading)
                    Text(hint).font(IslandTypography.metadata)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(IslandPalette.secondary)
                }
                Text(isTargeted ? hint : L10n.text("AirDrop")).font(IslandTypography.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(ShelfDropTargetStyle(isTargeted: isTargeted))
        }
        .buttonStyle(IslandButtonStyle())
        .accessibilityIdentifier("shelf-airdrop")
        .help(selectedItems.isEmpty ? L10n.text("Choose files for AirDrop…") : hint)
        .onDrop(of: ShelfStore.acceptedDropTypes, isTargeted: $isTargeted) { providers in
            shelf.handleAirDropDrop(providers: providers, viewport: viewport)
        }
    }
}

private struct TrayDropPane: View {
    @EnvironmentObject private var viewport: IslandViewport
    let layout: ShelfGridLayout
    let items: [ShelfItem]
    let allItems: [ShelfItem]
    let selectedItems: [ShelfItem]
    @Binding var scrollTarget: UUID?
    @Binding var hoveredItem: UUID?
    @Binding var clearRequest: ShelfClearRequest?
    let feedback: ShelfImportFeedbackView
    @Binding var searchText: String
    @Binding var selection: ShelfSelection
    var searchFocused: FocusState<Bool>.Binding
    @Binding var gridColumns: Int

    @ObservedObject var shelf: ShelfStore
    @EnvironmentObject private var appState: AppState
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: ShelfGridLayout.sectionSpacing * layout.spacingScale) {
            if !layout.scrollsControls { toolbar }
            fileViewport
        }
        .padding(.horizontal, ShelfGridLayout.panelPadding)
        .padding(.vertical, ShelfGridLayout.panelPadding * layout.spacingScale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .modifier(ShelfDropTargetStyle(isTargeted: isTargeted))
        .overlay {
            if isTargeted {
                Label("Release to add to Shelf", systemImage: "tray.and.arrow.down")
                    .font(IslandTypography.heading)
                    .padding(10)
                    .background(.black.opacity(0.9), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 16))
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf-tray")
        .alert(L10n.text("Clear Shelf?"), isPresented: Binding(get: { clearRequest != nil },
            set: { if !$0 { clearRequest = nil } }), presenting: clearRequest) { request in
            Button(L10n.text(request.includesPinned ? "Clear All" : "Clear Unpinned"), role: .destructive) {
                shelf.clear(request)
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { request in Text(request.message) }
        .onDrop(of: ShelfStore.acceptedDropTypes, isTargeted: $isTargeted) { providers in
            viewport.handleShelfDrop(providers, into: shelf, in: appState)
        }
    }

    private var toolbar: some View {
        ShelfToolbar(shelf: shelf, allItems: allItems, matches: items, selected: selectedItems,
                     searchText: $searchText, searchFocused: searchFocused,
                     selection: $selection, clearRequest: $clearRequest)
    }

    private var fileViewport: some View {
        GeometryReader { geometry in
            let columns = ShelfGridLayout.columns(for: geometry.size.width - ShelfGridLayout.gridPadding * 2)
            ScrollViewReader { proxy in
                StableScrollView {
                    VStack(spacing: 0) {
                        if layout.scrollsControls {
                            toolbar
                            feedback
                        }
                        files(columns: columns)
                            .frame(minHeight: items.isEmpty && !layout.scrollsControls ? geometry.size.height : 0)
                    }
                    .frame(minHeight: geometry.size.height, alignment: .top)
                    .background {
                        Color.clear.contentShape(Rectangle()).onTapGesture { selection.clear() }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("shelf-file-scroll")
                .onChange(of: scrollTarget) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                    scrollTarget = nil
                }
                .onChange(of: searchFocused.wrappedValue) { _, focused in
                    if focused && layout.scrollsControls { proxy.scrollTo("shelf-toolbar", anchor: .top) }
                }
            }
            .onChange(of: columns, initial: true) { _, count in gridColumns = count }
        }
        .frame(maxHeight: ShelfGridLayout.viewportHeight)
    }

    @ViewBuilder
    private func files(columns: Int) -> some View {
        if items.isEmpty {
            VStack(spacing: 8) {
                if allItems.isEmpty {
                    Label("Drop files here", systemImage: "tray.and.arrow.down")
                    Button(L10n.text("Paste (⌘V)")) { _ = shelf.paste() }
                } else {
                    Label("No matches", systemImage: "magnifyingglass")
                    Button(L10n.text("Clear Search")) { searchText = "" }
                }
            }
            .font(IslandTypography.secondary)
            .buttonStyle(IslandButtonStyle(.secondary))
            .frame(maxWidth: .infinity)
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: ShelfGridLayout.spacing), count: columns),
                      spacing: ShelfGridLayout.spacing) {
                ForEach(items) { item in
                    TrayItemTile(item: item,
                                 isSelected: selection.ids.contains(item.id) && !shelf.removingItemIDs.contains(item.id),
                                 batchItems: selectedItems,
                                 focused: selection.focusedID == item.id && !searchFocused.wrappedValue,
                                 hoveredItem: $hoveredItem, select: { modifiers in
                        searchFocused.wrappedValue = false
                        selection.select(item.id, in: items.map(\.id), extending: modifiers.contains(.shift), toggling: modifiers.contains(.command))
                    }, shelf: shelf)
                        .id(item.id)
                        .transition(appState.motion.reduced ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .padding(ShelfGridLayout.gridPadding)
        }
    }

}

private struct ExpandedShelfChip: View {
    let item: ShelfItem
    @ObservedObject private var shelf = ShelfStore.shared

    var body: some View {
        Button {
            shelf.open(item)
        } label: {
            HStack(spacing: 8) {
                ShelfItemArtworkView(item: item, size: 24, cornerRadius: 6)

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(item.subtitle)
                        .font(IslandTypography.metadata)
                        .foregroundStyle(IslandPalette.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: 164, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
            )
        }
        .buttonStyle(IslandButtonStyle())
        .hoverPointer()
        .onDrag {
            shelf.dragProvider(for: item)
        }
        .contextMenu {
            ShelfItemActionsMenu(item: item, shelf: shelf)
        }
        .disabled(shelf.isRemoving(item))
        .allowsHitTesting(!shelf.isRemoving(item))
        .opacity(shelf.isRemoving(item) ? 0.5 : 1)
    }
}

private struct TrayItemTile: View {
    @EnvironmentObject private var viewport: IslandViewport
    let item: ShelfItem
    let isSelected: Bool
    let batchItems: [ShelfItem]
    let focused: Bool
    @Binding var hoveredItem: UUID?
    let select: (NSEvent.ModifierFlags) -> Void
    @ObservedObject var shelf: ShelfStore
    private var isHovering: Bool { hoveredItem == item.id }
    private var showsRemove: Bool { isHovering && batchItems.count < 2 }
    private var subtitle: String {
        if shelf.removalFailures.contains(item.id) { return L10n.text("Removal failed") }
        if item.isMissing { return L10n.text(item.ownership == .reference ? "Original missing" : "Copy missing") }
        if item.ownership == .managedCopy { return L10n.format("%@ · Copy", item.subtitle) }
        return item.subtitle
    }

    private var helpText: String {
        if shelf.removalFailures.contains(item.id) {
            return L10n.text("Unable to remove this item. Check file access and retry.")
        }
        if item.isFileBacked {
            return [item.displayName, item.ownershipDescription, item.path].compactMap { $0 }.joined(separator: "\n")
        }
        return item.displayName + "\n" + item.subtitle
    }

    private func badge(_ symbol: String, warning: Bool = false) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(warning ? Color.yellow : Color.white)
            .frame(width: 15, height: 15)
            .background(.black.opacity(0.65), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.24)))
    }

    private var artwork: some View {
        ShelfItemArtworkView(item: item, size: 46, cornerRadius: 9)
            .overlay(alignment: .topLeading) {
                HStack(spacing: 2) {
                    if item.isPinned { badge("pin.fill").accessibilityLabel(L10n.text("Pinned")) }
                    if item.isMissing || shelf.removalFailures.contains(item.id) {
                        badge("exclamationmark.triangle.fill", warning: true).accessibilityHidden(true)
                    }
                }
                .offset(x: -5, y: -4)
            }
            .overlay(alignment: .topTrailing) {
                if showsRemove {
                    Button { shelf.requestRemoval([item]) } label: {
                        badge("xmark").frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(IslandButtonStyle())
                    .offset(x: 12, y: -8)
                    .accessibilityLabel(L10n.text("Remove"))
                }
            }
    }

    private var card: some View {
        VStack(spacing: 6) {
            artwork
            VStack(spacing: 2) {
                Text(item.displayName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .top)

                Text(subtitle)
                    .font(IslandTypography.metadata)
                    .foregroundStyle(IslandPalette.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .frame(height: ShelfGridLayout.itemHeight, alignment: .top)
        .background(isSelected ? Color(nsColor: .selectedContentBackgroundColor).opacity(0.5)
                    : Color.white.opacity(isHovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topTrailing) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill").padding(3).allowsHitTesting(false)
            }
        }
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 8).strokeBorder(IslandPalette.primary, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }

    var body: some View {
        card
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { shelf.open(item) }
            .islandLocalGestures()
            .onTapGesture { select(NSEvent.modifierFlags) }
            .onHover { hovering in
                if hovering { hoveredItem = item.id }
                else if hoveredItem == item.id { hoveredItem = nil }
            }
            .onDrag {
                shelf.dragProvider(for: item)
            }
            .overlay(alignment: .top) {
                if isSelected, batchItems.count > 1 {
                    ShelfBatchDragSource(items: batchItems, select: select, open: { shelf.open(item) })
                        .frame(maxWidth: .infinity)
                        .frame(height: ShelfGridLayout.itemHeight)
                }
            }
            .contextMenu {
                if isSelected, batchItems.count > 1 {
                    Button("Quick Look") { shelf.quickLook(batchItems, focusedID: item.id) }
                    Button(L10n.text("Copy")) { shelf.copy(batchItems) }
                    Button(L10n.text("Share...")) { shelf.share(items: batchItems, viewport: viewport) }
                    Button(L10n.text("Remove")) { shelf.requestRemoval(batchItems) }
                } else { ShelfItemActionsMenu(item: item, shelf: shelf) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("shelf-item-\(item.id)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .disabled(shelf.isRemoving(item) || isPendingRemoval)
            .allowsHitTesting(!shelf.isRemoving(item) && !isPendingRemoval)
            .accessibilityHidden(isPendingRemoval)
            .opacity(shelf.isRemoving(item) ? 0.5 : 1)
            .help(helpText)
    }

    private var isPendingRemoval: Bool { shelf.pendingRemoval?.itemIDs.contains(item.id) == true }
}

private struct ShelfItemActionsMenu: View {
    @EnvironmentObject private var viewport: IslandViewport
    let item: ShelfItem
    @ObservedObject var shelf: ShelfStore

    var body: some View {
        Button(item.isPinned ? L10n.text("Unpin") : L10n.text("Pin")) {
            shelf.togglePinned(item)
        }

        if !item.isMissing {
            Button("Open") {
                shelf.open(item)
            }
        }

        if item.canQuickLook {
            Button("Quick Look") {
                shelf.quickLook([item], focusedID: item.id)
            }
        }

        if item.isFileBacked && !item.isMissing {
            Button("Show in Finder") {
                shelf.reveal(item)
            }
            if item.ownership == .reference {
                Button(L10n.text("Save a Copy")) { shelf.saveCopy(item) }
            }
        }
        if item.isFileBacked && item.ownership == .reference {
            Button(L10n.text("Locate Original…")) { shelf.locateFile(item) }
        }

        Divider()

        if !item.isMissing || !item.isFileBacked {
            Button(copyTitle) {
                shelf.copy(item)
            }
        }

        if item.isFileBacked {
            Button("Copy Path") {
                shelf.copyPath(item)
            }
        }

        if !item.isMissing || !item.isFileBacked {
            Divider()

            Button("Share...") {
                shelf.share(items: [item], viewport: viewport)
            }

            Button("Share via AirDrop") {
                shelf.shareViaAirDrop(items: [item], viewport: viewport)
            }
        }

        Divider()

        if shelf.removalFailures.contains(item.id) {
            Button(L10n.text("Retry Removal")) { shelf.retryFailedRemovals(only: item) }
        }
        Button("Remove") {
            shelf.requestRemoval([item])
        }
    }

    private var copyTitle: String {
        switch item.kind {
        case .link: return L10n.text("Copy Link")
        case .text: return L10n.text("Copy Text")
        default: return L10n.text("Copy Item")
        }
    }
}

private struct ShelfItemArtworkView: View {
    let item: ShelfItem
    let size: CGFloat
    let cornerRadius: CGFloat

    @State private var previewImage: NSImage?

    var body: some View {
        Group {
            if let previewImage {
                Image(nsImage: previewImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(nsImage: item.icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(item.isFileBacked ? 0 : 2)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: item.id) {
            previewImage = await ShelfThumbnailLoader.thumbnail(for: item, size: size)
        }
    }
}

@MainActor
private enum ShelfThumbnailLoader {
    static func thumbnail(for item: ShelfItem, size: CGFloat) async -> NSImage? {
        guard item.isFileBacked, !item.isMissing, let url = item.resolvedFileURL else {
            return nil
        }

        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: size * 2, height: size * 2),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: [.thumbnail, .lowQualityThumbnail]
        )

        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.nsImage)
            }
        }
    }
}
