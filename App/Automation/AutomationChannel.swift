import Darwin
import Dispatch
import Foundation

/// Both executables compile this file. The child inherits one end of a private
/// AF_UNIX socket pair as stdin. No filesystem name or public listener exists.
nonisolated struct AutomationFrames {
    enum Failure: Error { case invalidLength, disconnected }
    static let maximum = 64 * 1024
    private var pending = Data()

    static func encode(_ body: Data) throws -> Data {
        guard (1...maximum).contains(body.count) else { throw Failure.invalidLength }
        let size = UInt32(body.count)
        var frame = Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: size >> $0) })
        frame.append(body)
        return frame
    }

    mutating func append(_ bytes: Data) throws -> [Data] {
        pending.append(bytes)
        var messages = [Data]()
        var cursor = pending.startIndex
        while pending.endIndex - cursor >= 4 {
            let length = pending[cursor..<(cursor + 4)].reduce(0) { ($0 << 8) | Int($1) }
            guard (1...Self.maximum).contains(length) else { throw Failure.invalidLength }
            let end = cursor + 4 + length
            guard pending.endIndex >= end else { break }
            messages.append(Data(pending[(cursor + 4)..<end]))
            cursor = end
        }
        // removeFirst advances Data.startIndex and can retain the entire
        // connection history. Compact once per read, keeping only a partial frame.
        if cursor > pending.startIndex { pending.removeSubrange(..<cursor) }
        return messages
    }
}

/// All descriptor access, including teardown, is serialized on the IO queue.
/// Main-actor callbacks are enqueued in wire order and are scoped to a session.
nonisolated final class AutomationChannel: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.notchx.automation.socket", qos: .utility)
    private let source: DispatchSourceRead
    private let handle: FileHandle
    private var frames = AutomationFrames()
    private let deliver: @MainActor @Sendable (Data?) -> Void

    static func pair() throws -> (parent: FileHandle, child: FileHandle) {
        var descriptors: [Int32] = [-1, -1]
        guard unsafe socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
            throw AutomationFrames.Failure.disconnected
        }
        let parent = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
        for descriptor in descriptors {
            var flag: Int32 = 1
            var timeout = timeval(tv_sec: 1, tv_usec: 0)
            guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
                  unsafe setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag))) == 0,
                  unsafe setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0
            else { throw AutomationFrames.Failure.disconnected }
        }
        return (parent, child)
    }

    init(handle: FileHandle, deliver: @escaping @MainActor @Sendable (Data?) -> Void) {
        self.handle = handle
        self.deliver = deliver
        source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
        source.setCancelHandler { try? handle.close() }
        source.setEventHandler { [weak self] in self?.read() }
        source.activate()
    }

    private func read() {
        guard !source.isCancelled else { return }
        do {
            // FileHandle.read(upToCount:) can wait for the entire buffer on a stream socket.
            var bytes = [UInt8](repeating: 0, count: 16384)
            let count = unsafe recv(handle.fileDescriptor, &bytes, bytes.count, MSG_DONTWAIT)
            if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
            guard count > 0 else { throw AutomationFrames.Failure.disconnected }
            for message in try frames.append(Data(bytes.prefix(count))) {
                DispatchQueue.main.async { [deliver] in deliver(message) }
            }
        } catch { disconnect() }
    }

    func send(_ message: Data) {
        queue.async { [self] in
            guard !source.isCancelled else { return }
            do {
                try handle.write(contentsOf: AutomationFrames.encode(message))
            } catch { disconnect() }
        }
    }

    func close() {
        queue.async { [self] in source.cancel() }
    }

    private func disconnect() {
        guard !source.isCancelled else { return }
        source.cancel()
        DispatchQueue.main.async { [deliver] in deliver(nil) }
    }

    deinit { source.cancel() }
}
