import Foundation

/// Shared by the rendered grid and its keyboard navigation.
struct ShelfGridLayout {
    static let itemHeight: CGFloat = 110
    static let spacing: CGFloat = 12
    static let gridPadding: CGFloat = 6
    static let panelPadding: CGFloat = 14
    static let toolbarHeight: CGFloat = 26
    static let sectionSpacing: CGFloat = 10
    static let feedbackHeight: CGFloat = 28
    static let feedbackSpacing: CGFloat = 8
    static let viewportHeight = itemHeight * 2 + spacing + gridPadding * 2
    static let contentHeight = toolbarHeight + sectionSpacing + viewportHeight
        + panelPadding * 2 + feedbackSpacing + feedbackHeight

    let spacingScale: CGFloat
    let scrollsControls: Bool

    init(height: CGFloat, minimumGridHeight: CGFloat) {
        let whitespace = 2 * Self.panelPadding + Self.sectionSpacing + Self.feedbackSpacing
        let remaining = height - Self.toolbarHeight - Self.feedbackHeight - minimumGridHeight
        spacingScale = min(1, max(0, remaining / whitespace))
        scrollsControls = remaining < 0
    }

    static func columns(for width: CGFloat) -> Int {
        max(1, Int((width + spacing) / (116 + spacing)))
    }
}

struct ShelfPendingRemoval: Codable {
    let itemIDs: Set<UUID>
    let pinnedIDs: Set<UUID>
    let deadline: Date

    func secondsRemaining(at date: Date) -> Int {
        max(0, Int(ceil(deadline.timeIntervalSince(date))))
    }
}

/// Selection is scoped to the visible search result, in its displayed order.
struct ShelfSelection {
    private(set) var ids: Set<UUID> = []
    private var anchor: UUID?
    private(set) var focusedID: UUID?

    mutating func select(_ id: UUID, in visibleIDs: [UUID], extending: Bool = false, toggling: Bool = false) {
        guard visibleIDs.contains(id) else { return }
        if extending, let anchor, let start = visibleIDs.firstIndex(of: anchor), let end = visibleIDs.firstIndex(of: id) {
            let range = Set(visibleIDs[min(start, end)...max(start, end)])
            ids = toggling ? ids.union(range) : range
        } else if toggling {
            if !ids.insert(id).inserted { ids.remove(id) }
            anchor = id
        } else { ids = [id]; anchor = id }
        focusedID = id
    }

    func focusedItem(in selected: [ShelfItem]) -> ShelfItem? {
        selected.first { $0.id == focusedID } ?? selected.first
    }

    mutating func selectAll(_ visibleIDs: [UUID]) {
        ids = Set(visibleIDs)
        anchor = visibleIDs.first
        focusedID = visibleIDs.last
    }

    mutating func move(_ delta: Int, in visibleIDs: [UUID], extending: Bool) {
        guard !visibleIDs.isEmpty else { return }
        let current = focusedID.flatMap { visibleIDs.firstIndex(of: $0) }
        let index = current.map { min(visibleIDs.count - 1, max(0, $0 + delta)) } ?? (delta < 0 ? visibleIDs.count - 1 : 0)
        select(visibleIDs[index], in: visibleIDs, extending: extending)
    }

    mutating func reconcile(_ visibleIDs: [UUID]) {
        ids.formIntersection(visibleIDs)
        if focusedID.map({ !visibleIDs.contains($0) }) ?? true {
            focusedID = visibleIDs.first { ids.contains($0) }
        }
        if anchor.map({ !visibleIDs.contains($0) }) ?? true { anchor = focusedID }
    }

    mutating func clear() { self = ShelfSelection() }
}

/// Freeze the displayed scope, including pins and ownership, while the user decides.
struct ShelfClearRequest {
    let candidates: [ShelfItem]
    let includesPinned: Bool
    let hiddenCount: Int

    init(items: [ShelfItem], matches: [ShelfItem], includingPinned: Bool) {
        includesPinned = includingPinned
        candidates = includingPinned ? items : items.filter { !$0.isPinned }
        let visible = Set(matches.map(\.id))
        hiddenCount = candidates.filter { !visible.contains($0.id) }.count
    }

    var needsConfirmation: Bool { includesPinned || hiddenCount > 0 }

    var message: String {
        let pinned = candidates.filter(\.isPinned).count
        let copies = candidates.filter { $0.isFileBacked && $0.ownership == .managedCopy }.count
        var lines = [L10n.format("Remove %d items from the entire Shelf, including %d pinned?", candidates.count, pinned)]
        if hiddenCount > 0 { lines.append(L10n.format("%d are hidden by your search.", hiddenCount)) }
        if copies > 0 { lines.append(L10n.format("%d saved copies will be deleted after 10 seconds.", copies)) }
        lines.append(L10n.text("Original files are kept. You can undo for 10 seconds."))
        return lines.joined(separator: "\n")
    }
}

struct ShelfPreview {
    let urls: [URL]
    let startIndex: Int
    let itemIDs: Set<UUID>

    init(items: [ShelfItem], focusedID: UUID?) {
        let files = items.compactMap { item -> (UUID, URL)? in
            guard item.isFileBacked, let url = item.resolvedFileURL,
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (item.id, url)
        }
        urls = files.map { $0.1 }
        startIndex = files.firstIndex { $0.0 == focusedID } ?? 0
        itemIDs = Set(files.map { $0.0 })
    }
}
