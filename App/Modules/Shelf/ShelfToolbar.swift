import SwiftUI

struct ShelfToolbar: View {
    @EnvironmentObject private var viewport: IslandViewport
    @ObservedObject var shelf: ShelfStore
    let allItems: [ShelfItem]
    let matches: [ShelfItem]
    let selected: [ShelfItem]
    @Binding var searchText: String
    var searchFocused: FocusState<Bool>.Binding
    @Binding var selection: ShelfSelection
    @Binding var clearRequest: ShelfClearRequest?

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    if selected.isEmpty {
                        Text(scope).fixedSize()
                        Text("\(matches.count)").monospacedDigit()
                    } else {
                        actions(iconsOnly: false).fixedSize()
                        actions(iconsOnly: true).fixedSize()
                        Text(L10n.format("%d selected", selected.count))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                search.frame(width: min(150, max(76, geometry.size.width * 0.31)))
                IslandMenuButton(label: L10n.text("Shelf Actions"), symbol: "ellipsis",
                                 identifier: "shelf-actions", module: .shelf, items: menuItems)
                    .islandInputChrome(insetsContent: false)
                    .fixedSize()
                    .hoverPointer()
            }
            .frame(height: geometry.size.height)
        }
        .lineLimit(1)
        .font(IslandTypography.metadata)
        .buttonStyle(IslandButtonStyle(.secondary))
        .basicControlSize(.small)
        .frame(height: ShelfGridLayout.toolbarHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf-toolbar")
        .id("shelf-toolbar")
    }

    private var scope: String {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return L10n.format("%d of %d match", matches.count, allItems.count)
        }
        return L10n.format("Shelf · %d", allItems.count)
    }

    private var search: some View {
        let focused = Binding(get: { searchFocused.wrappedValue }, set: { searchFocused.wrappedValue = $0 })
        return HStack(spacing: 3) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField("Search", text: $searchText)
                .accessibilityIdentifier("shelf-search")
                .focused(searchFocused)
                .textFieldStyle(.plain)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchFocused.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Clear Search"))
                .help(L10n.text("Clear Search"))
            }
        }
        .background(IslandTextInputFocusBoundary(isFocused: focused))
        .islandInputChrome(focused: searchFocused.wrappedValue)
    }

    private func actions(iconsOnly: Bool) -> some View {
        HStack(spacing: 4) {
            Text(L10n.format("%d selected", selected.count))
            action("Copy", symbol: "doc.on.doc", icon: iconsOnly) { shelf.copy(selected) }
            action("Share...", symbol: "square.and.arrow.up", icon: iconsOnly) { shelf.share(items: selected, viewport: viewport) }
            action("Remove", symbol: "minus.circle", icon: iconsOnly) { shelf.requestRemoval(selected) }
                .accessibilityIdentifier("shelf-remove-selected")
        }
    }

    private func action(_ title: String, symbol: String, icon: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            if icon { Image(systemName: symbol) } else { Text(L10n.text(title)) }
        }
        .accessibilityLabel(L10n.text(title))
        .help(L10n.text(title))
    }

    private var menuItems: [IslandMenuItem] {
        var commands = [
            IslandMenuItem(title: L10n.text("Paste"), symbol: "doc.on.clipboard") { _ = shelf.paste() },
            IslandMenuItem(title: L10n.format("Select All (%d)", matches.count), isEnabled: !matches.isEmpty) {
                selection.selectAll(matches.map(\.id))
            }
        ]
        if !selected.isEmpty {
            commands.append(contentsOf: [
                IslandMenuItem(title: L10n.text("Quick Look"), symbol: "eye") {
                    shelf.quickLook(selected, focusedID: selection.focusedID)
                },
                IslandMenuItem(title: L10n.text("Copy"), symbol: "doc.on.doc") { shelf.copy(selected) },
                IslandMenuItem(title: L10n.text("Share..."), symbol: "square.and.arrow.up") { shelf.share(items: selected, viewport: viewport) },
                IslandMenuItem(title: L10n.format("Remove Selected (%d)", selected.count)) { shelf.requestRemoval(selected) }
            ])
        }
        let available = allItems.filter { !shelf.removingItemIDs.contains($0.id) }
        let unpinned = ShelfClearRequest(items: available, matches: matches, includingPinned: false)
        let entire = ShelfClearRequest(items: available, matches: matches, includingPinned: true)
        commands.append(IslandMenuItem(title: L10n.format("Remove All Unpinned from Shelf (%d)", unpinned.candidates.count),
                                       isEnabled: !unpinned.candidates.isEmpty) {
            if unpinned.needsConfirmation { clearRequest = unpinned }
            else { shelf.clear(unpinned) }
        })
        commands.append(IslandMenuItem(title: L10n.format("Clear Entire Shelf (%d)…", entire.candidates.count),
                                       isEnabled: !entire.candidates.isEmpty) { clearRequest = entire })
        return commands
    }
}
