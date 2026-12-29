import AppKit

/// A deferred clear, a player lookup and a download all target the same
/// image slot. Replacing the request invalidates every step of the old one.
@MainActor
final class PlaybackArtworkLoader {
    private var work: Task<Void, Never>?
    private var pendingClear: (() -> Void)?
    private var decoder = PlaybackArtworkDecoder()
    private let download: (URL) async throws -> Data

    init(download: @escaping (URL) async throws -> Data = { url in
        try await URLSession.shared.data(for: URLRequest(url: url)).0
    }) {
        self.download = download
    }

    func cancel() {
        work?.cancel()
        work = nil
        pendingClear = nil
    }

    func invalidateSource() {
        // History may keep the current cover, but never the previous track's placeholder.
        let clear = pendingClear
        cancel()
        clear?()
    }

    func reset() {
        cancel()
        decoder = PlaybackArtworkDecoder()
    }

    func receive(_ encoded: String?, clearMissing: Bool, display: @escaping (NSImage?) -> Void) {
        if let image = decoder.decode(encoded) {
            cancel()
            display(image)
        } else if clearMissing {
            // A separate artwork event can follow immediately after a track change.
            cancel()
            pendingClear = { display(nil) }
            work = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.pendingClear = nil
                display(nil)
            }
        }
    }

    func load(resolve: @escaping () async -> String?, resolved: @escaping (String) -> Void,
              display: @escaping (NSImage) -> Void) {
        cancel()
        work = Task { [download] in
            guard !Task.isCancelled, let address = await resolve(), !Task.isCancelled,
                  let url = URL(string: address) else { return }
            resolved(address)
            guard let data = try? await download(url), !Task.isCancelled, let image = NSImage(data: data) else { return }
            display(image)
        }
    }

    static func browserArtworkURL(for snapshot: NowPlayingSnapshot) -> String? {
        if let url = snapshot.artworkURL, !url.isEmpty { return url }
        guard snapshot.browserTabURL.contains("youtube.com"),
              let components = URLComponents(string: snapshot.browserTabURL),
              let id = components.queryItems?.first(where: { $0.name == "v" })?.value else { return nil }
        return "https://img.youtube.com/vi/\(id)/mqdefault.jpg"
    }

    deinit { work?.cancel() }
}

/// Preserve the displayed image identity across repeated full media snapshots.
/// Keeping this at the decode boundary also avoids repeated image decompression.
struct PlaybackArtworkDecoder {
    private var encodedData: String?
    private var image: NSImage?

    mutating func decode(_ value: String?) -> NSImage? {
        guard value != encodedData else { return image }
        encodedData = value
        image = value.flatMap {
            Data(base64Encoded: $0.trimmingCharacters(in: .whitespacesAndNewlines))
        }.flatMap { NSImage(data: $0) }
        return image
    }
}
