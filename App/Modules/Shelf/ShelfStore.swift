import AppKit
import Foundation
import UniformTypeIdentifiers

enum ShelfItemKind: String, Codable, Hashable {
    case file
    case folder
    case image
    case link
    case text
}

enum ShelfRetentionOption: Int, CaseIterable, Identifiable {
    case never = 0
    case oneDay = 1
    case oneWeek = 7
    case oneMonth = 30
    case threeMonths = 90

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .never: return L10n.text("Keep forever")
        case .oneDay: return L10n.text("1 day")
        case .oneWeek: return L10n.text("7 days")
        case .oneMonth: return L10n.text("30 days")
        case .threeMonths: return L10n.text("90 days")
        }
    }
}

struct ShelfItem: Identifiable, Codable, Hashable {
    let id: UUID
    let kind: ShelfItemKind
    let displayName: String
    let path: String?
    let bookmarkData: Data?
    let urlString: String?
    let textValue: String?
    let addedAt: Date
    var lastAccessedAt: Date?
    var isPinned: Bool
    let ownership: ShelfFileOwnership

    init(
        id: UUID = UUID(),
        kind: ShelfItemKind,
        displayName: String,
        path: String? = nil,
        bookmarkData: Data? = nil,
        urlString: String? = nil,
        textValue: String? = nil,
        addedAt: Date = Date(),
        lastAccessedAt: Date? = nil,
        isPinned: Bool = false,
        ownership: ShelfFileOwnership = .reference
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.path = path
        self.bookmarkData = bookmarkData
        self.urlString = urlString
        self.textValue = textValue
        self.addedAt = addedAt
        self.lastAccessedAt = lastAccessedAt
        self.isPinned = isPinned
        self.ownership = ownership
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case kind
        case displayName
        case path
        case bookmarkData
        case urlString
        case textValue
        case addedAt
        case lastAccessedAt
        case isPinned, ownership
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try container.decode(ShelfItemKind.self, forKey: .kind)
        displayName = try container.decode(String.self, forKey: .displayName)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        bookmarkData = try container.decodeIfPresent(Data.self, forKey: .bookmarkData)
        urlString = try container.decodeIfPresent(String.self, forKey: .urlString)
        textValue = try container.decodeIfPresent(String.self, forKey: .textValue)
        addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        lastAccessedAt = try container.decodeIfPresent(Date.self, forKey: .lastAccessedAt)
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        ownership = try container.decodeIfPresent(ShelfFileOwnership.self, forKey: .ownership)
            ?? (path.map { path in
                ([ShelfFileStorage.defaultRoot] + ShelfFileStorage.legacyImageRoots)
                    .contains { ShelfFileStorage(root: $0).owns(URL(fileURLWithPath: path)) }
            } == true ? .managedCopy : .reference)
    }

    static func file(from url: URL, ownership: ShelfFileOwnership = .reference) -> ShelfItem {
        let bookmarkData = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let kind = fileKind(for: url)
        return ShelfItem(
            kind: kind,
            displayName: displayName(for: url),
            path: url.path,
            bookmarkData: bookmarkData,
            ownership: ownership
        )
    }

    static func link(_ url: URL) -> ShelfItem {
        ShelfItem(
            kind: .link,
            displayName: linkDisplayName(for: url),
            urlString: url.absoluteString
        )
    }

    static func text(_ value: String) -> ShelfItem {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = trimmed.components(separatedBy: .newlines).first ?? trimmed
        let title = firstLine.isEmpty ? "Text snippet" : String(firstLine.prefix(72))
        return ShelfItem(kind: .text, displayName: title, textValue: trimmed)
    }

    func replacingFile(with url: URL, ownership: ShelfFileOwnership) -> ShelfItem {
        let file = Self.file(from: url, ownership: ownership)
        return ShelfItem(id: id, kind: file.kind, displayName: file.displayName, path: file.path,
                         bookmarkData: file.bookmarkData, addedAt: addedAt, lastAccessedAt: lastAccessedAt,
                         isPinned: isPinned, ownership: ownership)
    }

    var ownershipDescription: String {
        ownership == .managedCopy ? L10n.text("Saved copy") : L10n.text("Original file reference")
    }

    var dedupeKey: String {
        switch kind {
        case .file, .folder, .image:
            return "\(kind.rawValue):\(resolvedFileURL?.standardizedFileURL.path ?? path ?? displayName)"
        case .link:
            return "link:\(urlString ?? displayName)"
        case .text:
            return "text:\(textValue ?? displayName)"
        }
    }

    var subtitle: String {
        switch kind {
        case .file, .folder, .image:
            if isMissing {
                return L10n.text("Missing")
            }
            guard let url = resolvedFileURL ?? path.map({ URL(fileURLWithPath: $0) }) else {
                return L10n.text("File")
            }
            if kind == .folder || url.hasDirectoryPath {
                return L10n.text("Folder")
            }
            if kind == .image {
                return L10n.text("Image")
            }
            let ext = url.pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            return ext.isEmpty ? L10n.text("File") : ext.uppercased()
        case .link:
            guard let url = resolvedURL else { return L10n.text("Link") }
            return url.host(percentEncoded: false) ?? L10n.text("Link")
        case .text:
            let count = textValue?.count ?? 0
            return count == 1 ? L10n.text("1 character") : L10n.format("%d characters", count)
        }
    }

    var previewText: String? {
        switch kind {
        case .file, .folder, .image:
            guard let url = resolvedFileURL ?? path.map({ URL(fileURLWithPath: $0) }) else {
                return nil
            }
            let folder = url.deletingLastPathComponent().lastPathComponent
            return folder.isEmpty ? url.path : folder
        case .link:
            return urlString
        case .text:
            guard let textValue else { return nil }
            let collapsed = textValue.replacingOccurrences(of: "\n", with: " ")
            return String(collapsed.prefix(110))
        }
    }

    var resolvedURL: URL? {
        switch kind {
        case .file, .folder, .image:
            return resolvedFileURL
        case .link:
            guard let urlString else { return nil }
            return URL(string: urlString)
        case .text:
            return nil
        }
    }

    var resolvedFileURL: URL? {
        if let bookmarkData {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return url
            }
        }

        if let path {
            return URL(fileURLWithPath: path)
        }

        return nil
    }

    var icon: NSImage {
        switch kind {
        case .file, .folder, .image:
            if let url = resolvedFileURL ?? path.map({ URL(fileURLWithPath: $0) }) {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
            if kind == .image {
                return Self.symbolImage(systemName: "photo.fill")
            }
            return Self.symbolImage(systemName: "doc.fill")
        case .link:
            return Self.symbolImage(systemName: "link")
        case .text:
            return Self.symbolImage(systemName: "text.alignleft")
        }
    }

    var isFileBacked: Bool {
        switch kind {
        case .file, .folder, .image:
            return true
        case .link, .text:
            return false
        }
    }

    var canQuickLook: Bool {
        isFileBacked && !isMissing
    }

    var isMissing: Bool {
        guard isFileBacked else { return false }
        guard let url = resolvedFileURL ?? path.map({ URL(fileURLWithPath: $0) }) else {
            return true
        }
        return !FileManager.default.fileExists(atPath: url.path)
    }

    private static func fileKind(for url: URL) -> ShelfItemKind {
        if url.hasDirectoryPath {
            return .folder
        }

        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey]) {
            if values.isDirectory == true {
                return .folder
            }
            if values.contentType?.conforms(to: .image) == true {
                return .image
            }
        }

        if let type = UTType(filenameExtension: url.pathExtension),
           type.conforms(to: .image) {
            return .image
        }

        return .file
    }

    private static func displayName(for url: URL) -> String {
        if let localizedName = try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName,
           !localizedName.isEmpty {
            return localizedName
        }
        return url.lastPathComponent
    }

    private static func linkDisplayName(for url: URL) -> String {
        if let host = url.host(percentEncoded: false), !host.isEmpty {
            let suffix = url.path == "/" ? "" : url.path
            return host + suffix
        }
        return url.absoluteString
    }

    private static func symbolImage(systemName: String) -> NSImage {
        NSImage(systemSymbolName: systemName, accessibilityDescription: nil) ?? NSImage()
    }
}

@MainActor
final class ShelfStore: ObservableObject {
    static let shared = ShelfStore()

    static let acceptedDropTypes: [UTType] = [
        .fileURL,
        .data,
        .url,
        .image,
        .utf8PlainText,
        .plainText,
        .text
    ]

    @Published private(set) var importResults: [ShelfImportResult] = []
    @Published private(set) var operationMessage = ""
    @Published private(set) var items: [ShelfItem]
    @Published private(set) var removingItemIDs: Set<UUID> = []
    @Published private(set) var removalFailures: Set<UUID> = []
    @Published private(set) var pendingRemoval: ShelfPendingRemoval?
    @Published private(set) var lastAddedItemID: UUID?
    private var removalUndoTask: Task<Void, Never>?
    private let pendingRemovalKey = "module.shelf.pendingRemoval"
    @Published private var activeRemovalID: UUID?
    private enum RemovalReason { case explicit, unpinned, expired }
    private struct RemovalRequest {
        let item: ShelfItem
        let reason: RemovalReason
        let generation: UUID
    }
    private var removalQueue: [RemovalRequest] = []
    private var removalTask: Task<Void, Never>?
    @Published var retentionDays: Int {
        didSet {
            preferences.set(retentionDays, forKey: retentionKey)
            pruneExpiredItems()
        }
    }

    private let preferences: UserDefaults
    private let fileStorage: ShelfFileStorage
    private let appState: AppState
    private let presentation: ShelfPresentation
    private enum DropSource {
        case provider(NSItemProvider)
        case item(ShelfItem)

        var name: String? {
            switch self {
            case .provider(let provider): return provider.suggestedName
            case .item(let item): return item.displayName
            }
        }
    }

    private var retrySources: [UUID: DropSource] = [:]
    private struct PreparedAirDrop {
        let payload: [Any]
        let export: ShelfExportSession
    }
    @Published private var partialAirDrops: [UUID: PreparedAirDrop] = [:]
    private var transferTasks: [UUID: Task<Void, Never>] = [:]
    private let storageKey = "module.shelf.items"
    private let retentionKey = "module.shelf.retentionDays"
    private var isEnabled = false
    private var lifecycleGeneration = UUID()
    private var dropTasks: [UUID: Task<Void, Never>] = [:]
    private var dropSessions: [UUID: ShelfDropSession] = [:]
    var activeOpenPanel: NSOpenPanel? { presentation.activeOpenPanel }
    var activeSharingPicker: NSSharingServicePicker? { presentation.activeSharingPicker }
    private let exports: ShelfExportCoordinator

    init(preferences: UserDefaults = .standard, managedRoot: URL = ShelfFileStorage.defaultRoot,
         fileOperations: ShelfFileOperations = .live, exports: ShelfExportCoordinator? = nil, appState: AppState? = nil) {
        self.preferences = preferences
        self.fileStorage = ShelfFileStorage(root: managedRoot, operations: fileOperations)
        self.appState = appState ?? .shared
        self.presentation = ShelfPresentation(appState: appState ?? .shared)
        self.exports = exports ?? ShelfExportCoordinator()
        self.retentionDays = preferences.object(forKey: retentionKey) as? Int ?? ShelfRetentionOption.never.rawValue
        if let data = preferences.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([ShelfItem].self, from: data) {
            self.items = decoded
        } else {
            self.items = []
        }
        if let data = preferences.data(forKey: pendingRemovalKey) {
            pendingRemoval = try? JSONDecoder().decode(ShelfPendingRemoval.self, from: data)
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        lifecycleGeneration = UUID()
        if enabled {
            schedulePendingRemoval()
            pruneExpiredItems()
            let cache = exports.cache
            Task.detached { cache.cleanup() }
        } else {
            // Disabling keeps everything staged for undo. No delayed deletion
            // may unexpectedly resume when the module is enabled again.
            undoRemoval()
            cancelQueuedRemovals()
            cancelImports()
            retrySources.removeAll()
            partialAirDrops.removeAll()
            transferTasks.values.forEach { $0.cancel() }
            transferTasks.removeAll()
            presentation.close()
        }
    }

    var isEmpty: Bool {
        visibleItems.isEmpty
    }

    var visibleItems: [ShelfItem] {
        items.filter { !(pendingRemoval?.itemIDs.contains($0.id) ?? false) }
    }

    func clear(_ request: ShelfClearRequest) {
        let current = Dictionary(uniqueKeysWithValues: visibleItems.map { ($0.id, $0) })
        requestRemoval(request.candidates.filter { candidate in
            guard let item = current[candidate.id] else { return false }
            return item.isPinned == candidate.isPinned && item.ownership == candidate.ownership && item.path == candidate.path
        })
    }

    /// Keep model and files intact during the undo window, including across
    /// process restarts. Expiry uses the existing ownership-safe removal queue.
    func requestRemoval(_ candidates: [ShelfItem], now: Date = Date()) {
        guard isEnabled else { return }
        let requested = Set(candidates.map(\.id))
        let ids = Set(items.filter { requested.contains($0.id) && !removingItemIDs.contains($0.id) }.map(\.id))
        guard !ids.isEmpty else { return }
        if !presentation.quickLook.previewIDs.isDisjoint(with: ids) { presentation.quickLook.close() }
        let previousIDs = pendingRemoval?.itemIDs ?? []
        let newPins = Set(items.filter { ids.contains($0.id) && !previousIDs.contains($0.id) && $0.isPinned }.map(\.id))
        pendingRemoval = ShelfPendingRemoval(itemIDs: previousIDs.union(ids),
                                            pinnedIDs: (pendingRemoval?.pinnedIDs ?? []).union(newPins),
                                            deadline: now.addingTimeInterval(10))
        persistPendingRemoval()
        schedulePendingRemoval()
    }

    func undoRemoval() {
        removalUndoTask?.cancel()
        removalUndoTask = nil
        pendingRemoval = nil
        persistPendingRemoval()
    }

    @discardableResult
    func commitPendingRemoval(now: Date = Date()) -> Task<Void, Never>? {
        guard isEnabled, let pendingRemoval, now >= pendingRemoval.deadline else { return nil }
        let candidates = items.filter { pendingRemoval.itemIDs.contains($0.id) && $0.isPinned == pendingRemoval.pinnedIDs.contains($0.id) }
        undoRemoval()
        return enqueueRemovals(candidates, reason: .explicit)
    }

    private func persistPendingRemoval() {
        if let pendingRemoval, let data = try? JSONEncoder().encode(pendingRemoval) {
            preferences.set(data, forKey: pendingRemovalKey)
        } else { preferences.removeObject(forKey: pendingRemovalKey) }
    }

    private func schedulePendingRemoval() {
        removalUndoTask?.cancel()
        guard let pendingRemoval else { return }
        if pendingRemoval.deadline <= Date() { commitPendingRemoval(); return }
        let deadline = pendingRemoval.deadline
        removalUndoTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.commitPendingRemoval()
            if self?.pendingRemoval != nil { self?.schedulePendingRemoval() }
        }
    }

    func handleDrop(providers: [NSItemProvider], completion: (@MainActor (_ addedCount: Int) -> Void)? = nil) -> Bool {
        guard isEnabled, !providers.isEmpty,
              !providers.contains(where: { $0.registeredTypeIdentifiers.contains(ShelfDragOrigin.typeIdentifier) }) else { return false }
        beginDrop(providers.map(DropSource.provider), destination: .shelf, completion: completion)
        return true
    }

    var isImporting: Bool { !dropTasks.isEmpty }
    func isActiveBatch(_ id: UUID) -> Bool { dropTasks[id] != nil }

    func cancelImports() {
        let active = Set(dropTasks.keys)
        dropSessions.values.forEach { $0.cancel() }
        dropSessions.removeAll()
        dropTasks.values.forEach { $0.cancel() }
        dropTasks.removeAll()
        for index in importResults.indices where active.contains(importResults[index].batchID) {
            switch importResults[index].status {
            case .waiting, .importing, .ready: importResults[index].status = .cancelled
            case .added, .duplicate, .failed, .cancelled: break
            }
        }
    }

    func canRetryImport(_ result: ShelfImportResult) -> Bool {
        isEnabled && (result.status == .failed || result.status == .cancelled) && retrySources[result.id] != nil
    }

    func retryImport(_ result: ShelfImportResult, viewport: IslandViewport? = nil) {
        guard canRetryImport(result), let source = retrySources.removeValue(forKey: result.id) else { return }
        // Retry is an explicit action on an existing result, not a new drop
        // back into Shelf. Keep it independent of outgoing-drag rejection.
        if case .item(let item) = source, let current = items.first(where: { $0.id == item.id }) {
            beginDrop([.item(current)], destination: result.destination, viewport: viewport)
        } else {
            beginDrop([source], destination: result.destination, viewport: viewport)
        }
    }

    func clearImportResults() {
        guard !isImporting else { return }
        importResults.removeAll()
        retrySources.removeAll()
        partialAirDrops.removeAll()
        operationMessage = ""
    }

    @discardableResult
    func add(_ incomingItems: [ShelfItem]) -> Int {
        guard isEnabled, !incomingItems.isEmpty else { return 0 }

        var merged = items
        var existingKeys = Set(merged.map(\.dedupeKey))
        var addedCount = 0

        let reservedPaths = Set(items.filter { removingItemIDs.contains($0.id) }.compactMap(\.path)
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        for item in incomingItems {
            let conflictsWithRemoval = item.path.map { path in
                let incoming = URL(fileURLWithPath: path).standardizedFileURL.path
                return reservedPaths.contains { incoming == $0 || incoming.hasPrefix($0 + "/") }
            } ?? false
            guard !removingItemIDs.contains(item.id), !conflictsWithRemoval else { continue }
            let key = item.dedupeKey
            guard !existingKeys.contains(key) else { continue }
            merged.append(item)
            lastAddedItemID = item.id
            existingKeys.insert(key)
            addedCount += 1
        }

        guard addedCount > 0 else { return 0 }
        items = merged
        pruneExpiredItems()
        persist()
        return addedCount
    }

    /// Reference entries disappear immediately; owned files remain visible until
    /// their background deletion succeeds, so failures can be retried safely.
    @discardableResult
    func remove(_ item: ShelfItem) -> Task<Void, Never>? {
        guard let current = items.first(where: { $0.id == item.id }) else { return nil }
        return enqueueRemovals([current], reason: .explicit)
    }

    @discardableResult
    func clear() -> Task<Void, Never>? { enqueueRemovals(items, reason: .explicit) }

    @discardableResult
    func clearUnpinned() -> Task<Void, Never>? {
        enqueueRemovals(items.filter { !$0.isPinned }, reason: .unpinned)
    }

    var retryableRemovals: Set<UUID> {
        removalFailures.subtracting(pendingRemoval?.itemIDs ?? [])
    }

    @discardableResult
    func retryFailedRemovals(only item: ShelfItem? = nil) -> Task<Void, Never>? {
        let retryable = retryableRemovals
        let candidates = items.filter { retryable.contains($0.id) && (item == nil || item?.id == $0.id) }
        return enqueueRemovals(candidates, reason: .explicit)
    }

    func isRemoving(_ item: ShelfItem) -> Bool { activeRemovalID == item.id }

    func togglePinned(_ item: ShelfItem) {
        guard !isRemoving(item) else { return }
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].isPinned.toggle()
        items[index].lastAccessedAt = Date()
        persist()
    }

    func open(_ item: ShelfItem) {
        switch item.kind {
        case .file, .folder, .image:
            withResolvedFileURL(for: item) { url in
                self.appState.openExternalURL(url, for: .shelf)
            }
        case .link:
            if let url = item.resolvedURL {
                appState.openExternalURL(url, for: .shelf)
                touch([item])
            }
        case .text:
            copy(item)
        }
    }

    func reveal(_ item: ShelfItem) {
        guard item.isFileBacked else { return }
        withResolvedFileURL(for: item) { url in
            self.appState.performExternalAction(for: .shelf) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                return true
            }
        }
    }

    func quickLook(_ candidates: [ShelfItem], focusedID: UUID?) {
        let preview = ShelfPreview(items: candidates, focusedID: focusedID)
        operationMessage = L10n.format("%d of %d available for Quick Look", preview.urls.count, candidates.count)
        guard !preview.urls.isEmpty else { return }
        presentation.quickLook.preview(preview)
        for item in candidates where preview.itemIDs.contains(item.id) {
            if let url = item.resolvedFileURL { refreshReferenceBookmark(item, url: url) }
        }
        touch(candidates.filter { preview.itemIDs.contains($0.id) })
    }

    func copy(_ item: ShelfItem) {
        if let value = item.urlString ?? item.textValue {
            NSPasteboard.general.clearContents()
            reportCopy(NSPasteboard.general.setString(value, forType: .string), count: 1)
            touch([item])
        } else {
            copy([item])
        }
    }

    private func reportCopy(_ success: Bool, count: Int) {
        operationMessage = success ? L10n.format("Copied %d items", count) : L10n.text("Could not copy to the clipboard.")
    }

    func copy(_ candidates: [ShelfItem], to pasteboard: NSPasteboard = .general) {
        guard !candidates.isEmpty else { return }
        performExport(candidates) { [weak self] payload, export in
            let writers: [NSPasteboardWriting] = payload.compactMap { value in
                if let url = value as? URL { return url as NSURL }
                if let text = value as? String { return text as NSString }
                return nil
            }
            guard !writers.isEmpty else { export.finish(); return }
            pasteboard.clearContents()
            let success = pasteboard.writeObjects(writers)
            self?.reportCopy(success, count: writers.count)
            if success { self?.exports.keepOnClipboard(export) }
            else { export.finish() }
        }
    }

    @discardableResult
    func paste(from pasteboard: NSPasteboard = .general, completion: (@MainActor (Int) -> Void)? = nil) -> Bool {
        let providers = (pasteboard.pasteboardItems ?? []).compactMap { entry -> NSItemProvider? in
            let types = entry.types.filter { identifier in
                guard let type = UTType(identifier.rawValue) else { return false }
                return Self.acceptedDropTypes.contains { type.conforms(to: $0) }
            }
            guard !types.isEmpty else { return nil }
            let provider = NSItemProvider()
            for type in types {
                // Let the existing importer choose its representation before
                // asking the clipboard producer to materialize any bytes.
                let readData: @MainActor @Sendable () -> Data? = { entry.data(forType: type) }
                provider.registerDataRepresentation(forTypeIdentifier: type.rawValue, visibility: .all) { completion in
                    // AppKit objects stay on their owning actor; the provider
                    // receives only the selected representation's Data.
                    Task { @MainActor in completion(readData(), nil) }
                    return nil
                }
            }
            return provider
        }
        let accepted = handleDrop(providers: providers, completion: completion)
        if !accepted { operationMessage = L10n.text("No supported items on the clipboard.") }
        return accepted
    }

    func copyPath(_ item: ShelfItem) {
        guard item.isFileBacked,
              let path = item.resolvedFileURL?.path ?? item.path else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        reportCopy(pasteboard.setString(path, forType: .string), count: 1)
        touch([item])
    }

    func dragProvider(for item: ShelfItem) -> NSItemProvider {
        if item.isFileBacked, let source = item.resolvedFileURL {
            refreshReferenceBookmark(item, url: source)
            let generation = lifecycleGeneration
            let provider = NSItemProvider()
            let export = exports.makeSession()
            provider.suggestedName = item.displayName
            let type = item.kind == .folder ? UTType.folder : (UTType(filenameExtension: source.pathExtension) ?? .data)
            provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { [weak self] completion in
                let progress = Progress(totalUnitCount: 1)
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        guard !progress.isCancelled else { throw CocoaError(.userCancelled) }
                        let exported = try export.copy(source)
                        guard !progress.isCancelled else {
                            export.discard(exported)
                            throw CocoaError(.userCancelled)
                        }
                        export.deliver()
                        progress.completedUnitCount = 1
                        completion(exported, false, nil)
                    } catch {
                        if !progress.isCancelled {
                            Task { @MainActor [weak self] in
                                guard let self, self.isEnabled, self.lifecycleGeneration == generation else { return }
                                self.operationMessage = L10n.text("Unable to export. Check the source files and available space.")
                            }
                        }
                        completion(nil, false, error)
                    }
                }
                return progress
            }
            return ShelfDragOrigin.mark(provider)
        }
        if let url = item.resolvedURL { return ShelfDragOrigin.mark(NSItemProvider(object: url as NSURL)) }
        return ShelfDragOrigin.mark(NSItemProvider(object: (item.textValue ?? item.displayName) as NSString))
    }

    @discardableResult
    func saveCopy(_ item: ShelfItem) -> Task<Void, Never>? {
        guard isEnabled, item.isFileBacked, item.ownership == .reference,
              let source = item.resolvedFileURL else { return nil }
        let id = UUID()
        let generation = lifecycleGeneration
        let storage = fileStorage
        operationMessage = L10n.text("Saving a copy…")
        let task = Task { [weak self] in
            defer { self?.transferTasks.removeValue(forKey: id) }
            do {
                let url = try await Task.detached { try storage.copyIn(source) }.value
                guard let self, self.isEnabled, self.lifecycleGeneration == generation, !Task.isCancelled,
                      let index = self.items.firstIndex(where: { $0.id == item.id && $0.path == item.path }) else {
                    storage.removeOwned(url)
                    return
                }
                self.items[index] = self.items[index].replacingFile(with: url, ownership: .managedCopy)
                self.persist()
                self.operationMessage = L10n.text("Copy saved. The original file is unchanged.")
            } catch {
                guard let self, self.isEnabled, self.lifecycleGeneration == generation, !Task.isCancelled else { return }
                self.operationMessage = L10n.text("Unable to save a copy. Check the file and available space.")
            }
        }
        transferTasks[id] = task
        return task
    }

    func locateFile(_ item: ShelfItem) {
        guard isEnabled, item.ownership == .reference else { return }
        presentation.locate(item) { [weak self] url in
            guard let self, self.isEnabled,
                  let index = self.items.firstIndex(where: { $0.id == item.id && $0.path == item.path && $0.ownership == .reference }) else { return }
            self.items[index] = self.items[index].replacingFile(with: url, ownership: .reference)
            self.persist()
        }
    }

    func handleAirDropDrop(providers: [NSItemProvider], viewport: IslandViewport? = nil) -> Bool {
        guard isEnabled, !providers.isEmpty else { return false }
        beginDrop(providers.map(DropSource.provider), destination: .airDrop, viewport: viewport)
        return true
    }

    func hasPartialAirDrop(_ batch: UUID) -> Bool { partialAirDrops[batch] != nil }

    func resolvePartialAirDrop(_ batch: UUID, share: Bool) {
        guard let prepared = partialAirDrops.removeValue(forKey: batch) else { return }
        if share {
            sendAirDrop(prepared, batch: batch)
        } else {
            prepared.export.finish()
            for index in importResults.indices where importResults[index].batchID == batch && importResults[index].status == .ready {
                importResults[index].status = .cancelled
            }
        }
    }

    private func sendAirDrop(_ prepared: PreparedAirDrop, batch: UUID) {
        let started = presentation.shareViaAirDrop(rawItems: prepared.payload, export: prepared.export)
        var accessed: [ShelfItem] = []
        for index in importResults.indices where importResults[index].batchID == batch && importResults[index].status == .ready {
            if started {
                if case .item(let item) = retrySources.removeValue(forKey: importResults[index].id) { accessed.append(item) }
            } else {
                importResults[index].status = .failed
                importResults[index].failure = L10n.text("AirDrop unavailable")
            }
        }
        if !accessed.isEmpty { touch(accessed) }
        operationMessage = started ? L10n.format("Prepared %d items for AirDrop", prepared.payload.count)
            : L10n.text("AirDrop is unavailable. Check the selected items and try again.")
    }

    private func beginDrop(_ sources: [DropSource], destination: ShelfDropDestination,
                           viewport: IslandViewport? = nil, completion: (@MainActor (Int) -> Void)? = nil) {
        let id = UUID()
        let generation = lifecycleGeneration
        let state = appState
        let revision = state.presentationRevision
        let sourceWindow = viewport ?? (NSApp.currentEvent?.window as? IslandPanel)?.viewport
        let activation = sourceWindow?.activationID
        let interaction = destination == .airDrop ? state.beginControlInteraction(for: .shelf) : nil
        let session = ShelfDropSession(storage: fileStorage)
        let entries = sources.enumerated().map { index, source in
            ShelfImportResult(destination: destination, id: UUID(), batchID: id,
                              name: source.name ?? L10n.format("Item %d", index + 1), status: .waiting)
        }
        if !isImporting, importResults.count > 100, partialAirDrops.isEmpty { clearImportResults() }
        operationMessage = ""
        importResults.append(contentsOf: entries)
        for (entry, source) in zip(entries, sources) { retrySources[entry.id] = source }
        dropSessions[id] = session
        dropTasks[id] = Task { [weak self] in
            defer { if let interaction { state.endControlInteraction(interaction) } }
            guard let self else { return }
            defer {
                session.cancel()
                self.dropTasks.removeValue(forKey: id)
                self.dropSessions.removeValue(forKey: id)
                self.objectWillChange.send()
            }
            var added = 0
            var payload: [Any] = []
            let export = destination == .airDrop ? self.exports.makeSession() : nil
            for (entry, source) in zip(entries, sources) {
                guard session.isActive, !Task.isCancelled else { return }
                self.setImportStatus(entry.id, .importing)
                let extracted: ShelfItem?
                switch source {
                case .provider(let provider): extracted = await session.extractItem(from: provider)
                case .item(let item): extracted = item
                }
                guard self.isEnabled, self.lifecycleGeneration == generation, session.isActive, !Task.isCancelled else { return }
                guard let item = extracted else {
                    session.discardCreatedFiles()
                    self.setImportStatus(entry.id, .failed)
                    continue
                }
                if let export {
                    // Copy each promise before discarding this provider's temporary files.
                    defer { session.discardCreatedFiles() }
                    do {
                        let values = try await export.prepare([item], refreshBookmark: self.refreshReferenceBookmark)
                        guard session.isActive, !Task.isCancelled else { return }
                        payload.append(contentsOf: values)
                        self.setImportStatus(entry.id, values.isEmpty ? .failed : .ready, item: item)
                    } catch {
                        guard session.isActive, !Task.isCancelled else { return }
                        self.setImportStatus(entry.id, .failed, item: item, failure: L10n.text("Unable to export item"))
                    }
                } else if self.add([item]) > 0 {
                    session.commitCreatedFiles()
                    added += 1
                    self.setImportStatus(entry.id, .added, item: item)
                } else {
                    session.discardCreatedFiles()
                    self.setImportStatus(entry.id, .duplicate, item: item)
                }
            }
            if let export, !payload.isEmpty {
                guard state.presentationRevision == revision, sourceWindow?.isActive != false, sourceWindow?.activationID == activation else {
                    export.finish()
                    return
                }
                let prepared = PreparedAirDrop(payload: payload, export: export)
                if payload.count < entries.count {
                    self.partialAirDrops[id] = prepared
                } else {
                    self.sendAirDrop(prepared, batch: id)
                }
            }
            completion?(added)
        }
    }

    private func setImportStatus(_ id: UUID, _ status: ShelfImportStatus, item: ShelfItem? = nil, failure: String? = nil) {
        guard let index = importResults.firstIndex(where: { $0.id == id }) else { return }
        var result = importResults[index]
        result.status = status
        result.failure = failure
        if let item { result.name = item.displayName }
        importResults[index] = result
        if status == .added || status == .duplicate { retrySources.removeValue(forKey: id) }
    }

    func openAirDropPicker(viewport: IslandViewport? = nil) {
        guard isEnabled else { return }
        let activation = viewport?.activationID
        presentation.chooseAirDropItems { [weak self, weak viewport] items in
            guard viewport?.activationID == activation else { return }
            self?.shareViaAirDrop(items: items, viewport: viewport)
        }
    }

    func shareViaAirDrop(items: [ShelfItem], viewport: IslandViewport? = nil) {
        guard isEnabled, !items.isEmpty else { return }
        beginDrop(items.map(DropSource.item), destination: .airDrop, viewport: viewport)
    }

    func share(items: [ShelfItem], from sourceView: NSView? = nil, viewport: IslandViewport? = nil) {
        guard isEnabled else { return }
        let view: NSView?
        if let viewport {
            view = NSApp.windows.first { ($0 as? IslandPanel)?.viewport === viewport && $0.isVisible }?.contentView
        } else {
            view = sourceView ?? (NSApp.currentEvent?.window as? IslandPanel)?.contentView
        }
        guard let view else { return }
        let activation = viewport?.activationID
        let state = appState
        let revision = state.presentationRevision
        let interaction = state.beginControlInteraction(for: .shelf)
        performExport(items, onFailure: { state.endControlInteraction(interaction) }) { [presentation, weak view] payload, export in
            guard state.presentationRevision == revision, viewport?.activationID == activation else {
                state.endControlInteraction(interaction)
                export.finish()
                return
            }
            presentation.showPicker(payload, export: export, from: view, interaction: interaction)
        }
    }

    private func performExport(_ items: [ShelfItem], onFailure: @escaping () -> Void = {}, action: @escaping ([Any], ShelfExportSession) -> Void) {
        guard isEnabled else { onFailure(); return }
        let id = UUID()
        let generation = lifecycleGeneration
        transferTasks[id] = Task { [weak self] in
            var delivered = false
            defer { if !delivered { onFailure() }; self?.transferTasks.removeValue(forKey: id) }
            guard let self else { return }
            guard let payload = await self.prepareSharingPayload(items), self.isEnabled,
                  self.lifecycleGeneration == generation, !Task.isCancelled else { return }
            action(payload.items, payload.export)
            delivered = true
            self.touch(items)
        }
    }

    private func prepareSharingPayload(_ items: [ShelfItem]) async -> (items: [Any], export: ShelfExportSession)? {
        let export = exports.makeSession()
        operationMessage = L10n.text("Preparing export…")
        do {
            let payload = try await export.prepare(items, refreshBookmark: refreshReferenceBookmark)
            operationMessage = ""
            return payload.isEmpty ? nil : (payload, export)
        } catch {
            export.finish()
            if isEnabled, !Task.isCancelled { operationMessage = L10n.text("Unable to export. Check the source files and available space.") }
            return nil
        }
    }

    private func persist() {
        if let encoded = try? JSONEncoder().encode(items) {
            preferences.set(encoded, forKey: storageKey)
        }
    }

    private func refreshReferenceBookmark(_ item: ShelfItem, url: URL) {
        guard item.ownership == .reference, let data = item.bookmarkData else { return }
        var stale = false
        _ = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                     relativeTo: nil, bookmarkDataIsStale: &stale)
        guard stale || item.path != url.path,
              let index = items.firstIndex(where: { $0.id == item.id }),
              items[index].ownership == .reference, items[index].path == item.path,
              items[index].bookmarkData == data else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let updated = items[index].replacingFile(with: url, ownership: .reference)
        guard updated.bookmarkData != nil else { return }
        items[index] = updated
        persist()
    }

    private func withResolvedFileURL(for item: ShelfItem, _ action: (URL) -> Void) {
        guard let url = item.resolvedFileURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            NSSound.beep()
            return
        }
        let didAccess = url.startAccessingSecurityScopedResource()
        refreshReferenceBookmark(item, url: url)
        action(url)
        if didAccess {
            url.stopAccessingSecurityScopedResource()
        }
        touch([item])
    }

    private func touch(_ accessed: [ShelfItem]) {
        let ids = Set(accessed.map(\.id))
        let now = Date()
        var updated = items
        for index in updated.indices where ids.contains(updated[index].id) {
            updated[index].lastAccessedAt = now
        }
        items = updated
        persist()
    }

    private func pruneExpiredItems() {
        guard isEnabled, retentionDays > 0 else { return }
        let cutoff = Date().addingTimeInterval(TimeInterval(-retentionDays * 24 * 60 * 60))
        enqueueRemovals(visibleItems.filter { !$0.isPinned && $0.addedAt < cutoff && !removalFailures.contains($0.id) }, reason: .expired)
    }

    @discardableResult
    private func enqueueRemovals(_ candidates: [ShelfItem], reason: RemovalReason) -> Task<Void, Never>? {
        guard isEnabled else { return nil }
        if candidates.contains(where: { presentation.quickLook.previewIDs.contains($0.id) }) { presentation.quickLook.close() }
        var references: Set<UUID> = []
        for item in candidates where !removingItemIDs.contains(item.id) {
            removalFailures.remove(item.id)
            if item.ownership != .managedCopy || item.path == nil {
                references.insert(item.id)
            } else {
                removingItemIDs.insert(item.id)
                removalQueue.append(RemovalRequest(item: item, reason: reason, generation: lifecycleGeneration))
            }
        }
        if !references.isEmpty {
            items.removeAll { references.contains($0.id) }
            persist()
        }
        guard !removalQueue.isEmpty else { return removalTask }
        if removalTask == nil {
            removalTask = Task { [weak self] in
                guard let self else { return }
                await self.processRemovals()
            }
        }
        return removalTask
    }

    private func cancelQueuedRemovals() {
        for request in removalQueue { removingItemIDs.remove(request.item.id) }
        removalQueue.removeAll()
    }

    private func processRemovals() async {
        defer { activeRemovalID = nil; removalTask = nil }
        while !removalQueue.isEmpty {
            guard !Task.isCancelled else { cancelQueuedRemovals(); return }
            let request = removalQueue.removeFirst()
            let id = request.item.id
            guard isEnabled, request.generation == lifecycleGeneration,
                  let current = items.first(where: { $0.id == id }),
                  let path = current.path, current.path == request.item.path, current.ownership == request.item.ownership,
                  current.isPinned == request.item.isPinned else {
                removingItemIDs.remove(id)
                continue
            }
            if request.reason == .expired {
                let cutoff = Date().addingTimeInterval(TimeInterval(-retentionDays * 24 * 60 * 60))
                guard retentionDays > 0, !current.isPinned, current.addedAt < cutoff else {
                    removingItemIDs.remove(id)
                    continue
                }
            }
            activeRemovalID = id
            let stores = [fileStorage] + ShelfFileStorage.legacyImageRoots.map {
                ShelfFileStorage(root: $0, operations: fileStorage.operations)
            }
            let success = await Task.detached(priority: .utility) {
                let url = URL(fileURLWithPath: path)
                // Never delete a reference, another application's storage, or a
                // path escaping the owned root through a parent symlink.
                guard let owner = stores.first(where: { $0.owns(url) }) else { return true }
                return owner.removeOwned(url)
            }.value
            // An in-flight filesystem delete cannot be undone. Reconcile its
            // real result even after disable; only queued work is cancelled.
            if let index = items.firstIndex(where: { $0.id == id && $0.path == current.path && $0.ownership == current.ownership }) {
                if success {
                    items.remove(at: index)
                    removalFailures.remove(id)
                    persist()
                } else { removalFailures.insert(id) }
            }
            activeRemovalID = nil
            removingItemIDs.remove(id)
        }
    }
}
