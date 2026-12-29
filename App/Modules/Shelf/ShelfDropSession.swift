import AppKit
import UniformTypeIdentifiers

/// Provider callbacks can arrive after a drop is cancelled. Keep their progress and
/// cancellation gate independent of the store's actor so they cannot create files late.
final class ShelfDropSession: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var progresses: [Progress] = []
    private var cancellations: [() -> Void] = []
    private var createdFiles: [URL] = []

    private let storage: ShelfFileStorage

    init(storage: ShelfFileStorage) { self.storage = storage }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    private func track(_ progress: Progress) {
        lock.lock()
        if active {
            progresses.append(progress)
            lock.unlock()
        } else {
            lock.unlock()
            progress.cancel()
        }
    }

    private func onCancel(_ action: @escaping () -> Void) {
        lock.lock()
        if active {
            cancellations.append(action)
            lock.unlock()
        } else {
            lock.unlock()
            action()
        }
    }

    private func withCreatedFile(_ action: () -> URL?) -> URL? {
        lock.lock()
        guard active else { lock.unlock(); return nil }
        lock.unlock()
        let result = action()
        lock.lock()
        guard active else {
            lock.unlock()
            if let result {
                try? FileManager.default.removeItem(at: result)
                try? FileManager.default.removeItem(at: result.deletingLastPathComponent())
            }
            return nil
        }
        if let result {
            createdFiles.append(result)
            // Promised drops own this newly created UUID bucket as well as its file.
            createdFiles.append(result.deletingLastPathComponent())
        }
        lock.unlock()
        return result
    }

    private func trackCreatedFile(_ url: URL) {
        lock.lock()
        if active {
            createdFiles.append(url)
            lock.unlock()
        } else {
            lock.unlock()
            try? FileManager.default.removeItem(at: url)
        }
    }

    func commitCreatedFiles() {
        lock.lock()
        createdFiles.removeAll()
        lock.unlock()
    }

    func discardCreatedFiles() {
        lock.lock()
        let discarded = createdFiles
        createdFiles.removeAll()
        lock.unlock()
        discarded.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    func cancel() {
        lock.lock()
        active = false
        let pending = progresses
        progresses.removeAll()
        let actions = cancellations
        cancellations.removeAll()
        let abandonedFiles = createdFiles
        createdFiles.removeAll()
        lock.unlock()
        actions.forEach { $0() }
        pending.forEach { $0.cancel() }
        abandonedFiles.forEach { try? FileManager.default.removeItem(at: $0) }
    }
}

/// Resumes an async provider wait exactly once, even if cancellation wins the race.
private final class ShelfDropRequest<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?

    init(_ continuation: CheckedContinuation<Value?, Never>) {
        self.continuation = continuation
    }

    func finish(_ value: Value?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}

@MainActor
extension ShelfDropSession {
    func extractItem(from provider: NSItemProvider) async -> ShelfItem? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = await loadURL(from: provider, type: .fileURL),
           url.isFileURL {
            return await importFileURL(url)
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = await loadURL(from: provider, type: .url) {
            return url.isFileURL ? await importFileURL(url) : .link(url)
        }

        // Promised-file drag (Finder advertises only the content type, not
        // public.file-url). loadFileRepresentation resolves it to a temp URL
        // with the original filename, which we copy into shelf storage.
        if let imageTypeIdentifier = provider.registeredTypeIdentifiers.first(where: { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .image)
        }) {
            if let url = await loadPromisedFile(from: provider, typeIdentifier: imageTypeIdentifier) {
                return .file(from: url, ownership: .managedCopy)
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
           let data = await loadData(from: provider, type: .image),
           isActive,
           let item = imageItem(from: data, type: .image, suggestedName: provider.suggestedName) {
            if let url = item.resolvedFileURL { trackCreatedFile(url) }
            return item
        }

        for type in [UTType.utf8PlainText, .plainText, .text] {
            guard provider.hasItemConformingToTypeIdentifier(type.identifier),
                  let string = await loadString(from: provider, type: type) else {
                continue
            }

            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let url = recognizedURL(from: trimmed) {
                return url.isFileURL ? await importFileURL(url) : .link(url)
            }

            return .text(trimmed)
        }

        if let identifier = provider.registeredTypeIdentifiers.first(where: {
            guard let type = UTType($0) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .text) && !type.conforms(to: .url)
        }), let url = await loadPromisedFile(from: provider, typeIdentifier: identifier) {
            return .file(from: url, ownership: .managedCopy)
        }

        return nil
    }

    private func imageItem(from data: Data, type: UTType, suggestedName: String? = nil) -> ShelfItem? {
        let storageURL = storage.root
        guard data.count <= 20 * 1024 * 1024 else {
            return nil
        }

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: storageURL, withIntermediateDirectories: true)
            let fileExtension = type.preferredFilenameExtension ?? "png"
            let fileURL = storageURL.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
            try data.write(to: fileURL, options: [.atomic])
            let trimmedName = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let display: String
            if trimmedName.isEmpty {
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
                display = "Image \(formatter.string(from: Date())).\(fileExtension)"
            } else if (trimmedName as NSString).pathExtension.isEmpty {
                display = "\(trimmedName).\(fileExtension)"
            } else {
                display = trimmedName
            }
            return ShelfItem(
                kind: .image,
                displayName: display,
                path: fileURL.path,
                ownership: .managedCopy
            )
        } catch {
            return nil
        }
    }

    private func importFileURL(_ url: URL) async -> ShelfItem? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let source = url.standardizedFileURL.resolvingSymlinksInPath().path
        let temporary = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/tmp")]
            .contains { source.hasPrefix($0.standardizedFileURL.resolvingSymlinksInPath().path + "/") }
        guard temporary else { return .file(from: url) }
        return await Task.detached {
            self.withCreatedFile { try? self.storage.copyIn(url) }
                .map { ShelfItem.file(from: $0, ownership: .managedCopy) }
        }.value
    }

    private func recognizedURL(from string: String) -> URL? {
        guard let url = URL(string: string),
              let scheme = url.scheme?.lowercased() else {
            return nil
        }

        switch scheme {
        case "http", "https", "mailto", "file":
            return url
        default:
            return nil
        }
    }

    private func loadURL(from provider: NSItemProvider, type: UTType) async -> URL? {
        if let url = await loadObject(from: provider, as: NSURL.self) as URL?,
           type != .fileURL || url.isFileURL {
            return url
        }
        guard let data = await loadData(from: provider, type: type) else { return nil }
        return URL(dataRepresentation: data, relativeTo: nil)
    }

    private func loadString(from provider: NSItemProvider, type: UTType) async -> String? {
        if let text = await loadObject(from: provider, as: NSString.self) {
            return text as String
        }
        guard let data = await loadData(from: provider, type: type) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func loadObject<Value: NSItemProviderReading>(
        from provider: NSItemProvider, as type: Value.Type
    ) async -> Value? {
        guard provider.canLoadObject(ofClass: type) else { return nil }
        return await withCheckedContinuation { continuation in
            let request = ShelfDropRequest(continuation)
            self.onCancel { request.finish(nil) }
            guard self.isActive else { return }
            let progress = provider.loadObject(ofClass: type) { item, error in
                request.finish(self.isActive && error == nil ? item as? Value : nil)
            }
            self.track(progress)
        }
    }

    private func loadData(from provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            let request = ShelfDropRequest(continuation)
            self.onCancel { request.finish(nil) }
            guard self.isActive else { return }
            let progress = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                request.finish(self.isActive && error == nil ? data : nil)
            }
            self.track(progress)
        }
    }

    /// Copy before the provider's URL expires; cancelled in-flight copies are discarded.
    private func loadPromisedFile(from provider: NSItemProvider, typeIdentifier: String) async -> URL? {
        return await withCheckedContinuation { continuation in
            let request = ShelfDropRequest(continuation)
            self.onCancel { request.finish(nil) }
            guard self.isActive else { return }
            let progress = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, error in
                let result: URL? = self.withCreatedFile {
                    guard let tempURL, error == nil else { return nil }
                    return try? self.storage.copyIn(tempURL)
                }
                request.finish(result)
            }
            self.track(progress)
        }
    }
}
