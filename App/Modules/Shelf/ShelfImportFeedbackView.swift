import SwiftUI

struct ShelfImportFeedbackView: View {
    @ObservedObject private var shelf: ShelfStore
    @State private var localHistory = false
    private let viewport: IslandViewport?
    private let showingResults: Binding<Bool>?
    private let hiddenCount: Int
    private let scope: String
    private let showAll: () -> Void

    init(shelf: ShelfStore? = nil, viewport: IslandViewport? = nil, showingResults: Binding<Bool>? = nil,
         hiddenCount: Int = 0, scope: String = "", showAll: @escaping () -> Void = {}) {
        _shelf = ObservedObject(wrappedValue: shelf ?? .shared)
        self.viewport = viewport
        self.showingResults = showingResults
        self.hiddenCount = hiddenCount
        self.scope = scope
        self.showAll = showAll
    }

    private var historyPresented: Binding<Bool> { showingResults ?? $localHistory }

    var body: some View {
        HStack(spacing: 6) {
            if shelf.isImporting || !shelf.removingItemIDs.isEmpty { ProgressView().controlSize(.small) }
            Text(summary).font(IslandTypography.metadata).lineLimit(1).help(summary)
                .foregroundStyle(shelf.retryableRemovals.isEmpty ? Color.secondary : .yellow)
            Spacer(minLength: 0)
            if hiddenCount > 0 {
                Button(L10n.text("Show All"), action: showAll)
                    .accessibilityIdentifier("shelf-show-all")
            }
            if !shelf.retryableRemovals.isEmpty {
                Button(L10n.text("Retry Removal")) { shelf.retryFailedRemovals() }
            }
            if !shelf.importResults.isEmpty {
                Button {
                    historyPresented.wrappedValue = true
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(resultsTitle).fixedSize()
                        Image(systemName: "list.bullet.rectangle")
                    }
                }
                .accessibilityLabel(resultsTitle)
                .help(resultsTitle)
                .accessibilityIdentifier("shelf-import-results")
                .popover(isPresented: historyPresented) {
                    history.modifier(IslandNativePopoverSurface())
                }
            }
            if shelf.isImporting {
                Button(L10n.text("Cancel Import")) { shelf.cancelImports() }
                    .fixedSize().layoutPriority(1)
            }
            if let pending = shelf.pendingRemoval {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = pending.secondsRemaining(at: context.date)
                    Button(L10n.format("Undo (%ds)", remaining)) { shelf.undoRemoval() }
                        .monospacedDigit()
                        .disabled(remaining == 0)
                        .accessibilityIdentifier("shelf-undo")
                }
                .fixedSize().layoutPriority(2)
            }
        }
        .basicControlSize(.small)
        .frame(height: ShelfGridLayout.feedbackHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shelf-feedback")
        .islandTransientInteraction(isPresented: historyPresented, module: .shelf)
    }

    private var resultsTitle: String {
        let failed = shelf.importResults.filter { $0.status == .failed && shelf.canRetryImport($0) }.count
        return failed == 0 ? L10n.text("Operation Results") : L10n.format("Results · %d failed", failed)
    }

    private var summary: String {
        if let pending = shelf.pendingRemoval {
            return L10n.format("Removed %d items", pending.itemIDs.count)
        }
        if shelf.isImporting {
            let active = shelf.importResults.filter { shelf.isActiveBatch($0.batchID) }
            let processed = active.filter { $0.status != .waiting && $0.status != .importing }.count
            if active.allSatisfy({ $0.destination == .airDrop }) {
                return L10n.format("Preparing AirDrop: %d of %d", processed, active.count)
            }
            return L10n.format("Import: %d of %d processed", processed, active.count)
        }
        if !shelf.removingItemIDs.isEmpty {
            return L10n.format("Removing items: %d", shelf.removingItemIDs.count)
        }
        if hiddenCount > 0 { return L10n.format("%d new or restored items hidden by search", hiddenCount) }
        if !shelf.operationMessage.isEmpty { return shelf.operationMessage }
        if !shelf.retryableRemovals.isEmpty {
            return L10n.format("Unable to remove %d items. They remain on Shelf.", shelf.retryableRemovals.count)
        }
        if !scope.isEmpty { return scope }
        guard let last = shelf.importResults.last else { return "" }
        let batch = shelf.importResults.filter { $0.batchID == last.batchID }
        let failures = batch.filter { $0.status == .failed }.count
        let cancelled = batch.filter { $0.status == .cancelled }.count
        if last.destination == .airDrop {
            let ready = batch.filter { $0.status == .ready }.count
            if shelf.hasPartialAirDrop(last.batchID) {
                return L10n.format("AirDrop: %d ready, %d failed. Review results.", ready, failures)
            }
            if cancelled > 0 { return L10n.text("Cancelled") }
            if failures > 0 { return L10n.format("%d failed", failures) }
            return L10n.format("Prepared %d items for AirDrop", ready)
        }
        let added = batch.filter { $0.status == .added }.count
        if cancelled > 0 { return L10n.format("%d added, %d cancelled", added, cancelled) }
        if failures > 0 { return L10n.format("%d added, %d failed", added, failures) }
        let duplicates = batch.filter { $0.status == .duplicate }.count
        if duplicates > 0 { return L10n.format("%d added, %d already on Shelf", added, duplicates) }
        return L10n.format("Added %d items", added)
    }

    private var history: some View {
        let batches = Dictionary(grouping: shelf.importResults, by: \.batchID)
        let ordered = shelf.importResults.reversed().filter { batches[$0.batchID]?.first?.id == $0.id }
        return VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Operation Results")).font(.headline)
                .accessibilityIdentifier("shelf-import-history-title")
            Text(L10n.text("Completed items are kept when an import is cancelled. Failed items can be retried or dragged in again."))
                .font(.caption).foregroundStyle(.secondary)
            StableScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(ordered) { first in
                        let entries = batches[first.batchID] ?? []
                        Text(first.destination == .airDrop ? L10n.text("AirDrop") : L10n.text("Shelf"))
                            .font(IslandTypography.heading)
                        ForEach(entries) { result in
                            HStack {
                                Text(result.name).lineLimit(1).truncationMode(.middle).help(result.name)
                                Spacer()
                                Text(result.failure ?? statusTitle(result.status)).font(.caption).foregroundStyle(.secondary)
                                if shelf.canRetryImport(result) {
                                    Button(L10n.text("Retry")) { shelf.retryImport(result, viewport: viewport) }
                                }
                            }
                        }
                        if shelf.hasPartialAirDrop(first.batchID) {
                            HStack {
                                Button(L10n.format("AirDrop %d ready items…", entries.filter { $0.status == .ready }.count)) {
                                    historyPresented.wrappedValue = false
                                    shelf.resolvePartialAirDrop(first.batchID, share: true)
                                }
                                Button(L10n.text("Cancel")) { shelf.resolvePartialAirDrop(first.batchID, share: false) }
                            }
                        }
                        Divider()
                    }
                }
            }
            Button(L10n.text("Clear Import Results")) { shelf.clearImportResults() }
                .disabled(shelf.isImporting)
        }
        .padding(16)
        .frame(width: 420, height: 280)
    }

    private func statusTitle(_ status: ShelfImportStatus) -> String {
        switch status {
        case .waiting: return L10n.text("Waiting")
        case .importing: return L10n.text("Importing…")
        case .added: return L10n.text("Added")
        case .duplicate: return L10n.text("Already on Shelf")
        case .failed: return L10n.text("Unable to read item")
        case .cancelled: return L10n.text("Cancelled")
        case .ready: return L10n.text("Prepared for sharing")
        }
    }
}
