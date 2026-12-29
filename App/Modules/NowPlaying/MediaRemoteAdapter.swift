import Foundation

struct MediaRemoteAdapter {
    let executable: URL
    let arguments: [String]

    func run(_ command: [String]) async throws -> Data {
        try await AdapterProcessRunner.run(executable: executable, arguments: arguments + command)
    }

    static func bundled() -> MediaRemoteAdapter? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let directory = resources.appendingPathComponent("MediaRemoteAdapter", isDirectory: true)
        let script = directory.appendingPathComponent("mediaremote-adapter.pl")
        let framework = directory.appendingPathComponent("MediaRemoteAdapter.framework")
        let binary = framework.appendingPathComponent("MediaRemoteAdapter")
        let files = FileManager.default
        guard files.isExecutableFile(atPath: script.path),
              files.isExecutableFile(atPath: binary.path) else { return nil }
        return MediaRemoteAdapter(executable: URL(fileURLWithPath: "/usr/bin/perl"),
                                  arguments: [script.path, framework.path])
    }
}

/// One task owns the pipe, child and retry delay. A cancelled attempt cannot
/// publish into a new stream, even if the old child exits after stop().
@MainActor
final class MediaRemoteStream {
    private var worker: Task<Void, Never>?
    private var child: Process?
    private var pipe: JSONLinesPipeHandler?
    var isRunning: Bool { child?.isRunning == true }

    func start(_ adapter: MediaRemoteAdapter, receive: @escaping @MainActor (NowPlayingUpdate) -> Void,
               disconnected: @escaping @MainActor () -> Void) {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            var delay = 1
            while !Task.isCancelled {
                let pipe = JSONLinesPipeHandler()
                let process = Process()
                process.executableURL = adapter.executable
                // Diffs can omit an unchanged position when a new timestamp arrives.
                process.arguments = adapter.arguments + ["stream", "--no-diff"]
                process.standardOutput = await pipe.getPipe()
                guard !Task.isCancelled, self != nil else { await pipe.close(); return }
                self?.child = process
                self?.pipe = pipe
                do {
                    try process.run()
                    // Read through EOF. Process termination can precede the last buffered frame.
                    await pipe.readJSONLines(as: NowPlayingUpdate.self) { @MainActor [weak self] update in
                        guard !Task.isCancelled, self?.child === process,
                              update.type == nil || update.type == "data" else { return }
                        delay = 1
                        receive(update)
                    }
                } catch {
                    print("[NowPlaying] Failed to launch MediaRemote adapter: \(error)")
                }
                guard self?.child === process, !Task.isCancelled else { return }
                self?.closeAttempt()
                disconnected()
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                delay = min(delay * 2, 30)
            }
        }
    }

    private func closeAttempt() {
        if let child { AdapterProcessRunner.stopOwnedProcess(child) }
        child = nil
        if let pipe { Task { await pipe.close() } }
        pipe = nil
    }

    func stop() {
        worker?.cancel()
        worker = nil
        closeAttempt()
    }

    deinit {
        worker?.cancel()
        if let child { AdapterProcessRunner.stopOwnedProcess(child) }
        if let pipe { Task { await pipe.close() } }
    }
}
