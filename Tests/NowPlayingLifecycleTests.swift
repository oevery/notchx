import AppKit
import Foundation
import XCTest
@testable import NotchX

@MainActor
func playingTrackFixture(scheduler: ModuleRefreshScheduler) throws -> NowPlayingManager {
    let frame = #"{"payload":{"title":"Test track","playing":true,"duration":300,"elapsedTime":60}}"#
    let update = try JSONDecoder().decode(NowPlayingUpdate.self, from: Data(frame.utf8))
    return NowPlayingManager(testing: update, scheduler: scheduler)
}

final class NowPlayingLifecycleTests: XCTestCase {
    func testAdapterLoadsBothComponentsFromTheRunningHost() throws {
        let resources = try XCTUnwrap(Bundle.main.resourceURL)
        let adapter = try XCTUnwrap(MediaRemoteAdapter.bundled())
        XCTAssertEqual(adapter.arguments, [
            resources.appendingPathComponent("MediaRemoteAdapter/mediaremote-adapter.pl").path,
            resources.appendingPathComponent("MediaRemoteAdapter/MediaRemoteAdapter.framework").path
        ])
    }

    @MainActor
    func testOwnedStreamReconnectsOnceAfterEOFAndStopsWithItsOwner() async throws {
        let stream = MediaRemoteStream()
        let script = #"print qq({"type":"data","payload":{"title":"Track"}}\n);"#
        let source = MediaRemoteAdapter(executable: URL(fileURLWithPath: "/usr/bin/perl"), arguments: ["-e", script])
        var titles: [String] = []
        var disconnects = 0
        defer { stream.stop() }
        stream.start(source) { update in
            if let title = update.payload.title { titles.append(title) }
            if titles.count == 2 { stream.stop() }
        } disconnected: {
            disconnects += 1
        }
        try await NativeUI.waitFor("next stream after termination", timeout: .seconds(5)) { titles.count == 2 }
        XCTAssertEqual(titles, ["Track", "Track"])
        XCTAssertEqual(disconnects, 1)
        await NativeUI.drainMainQueue()
        XCTAssertEqual(disconnects, 1)
        XCTAssertFalse(stream.isRunning)
    }

    @MainActor
    func testNewStreamArtworkSupersedesBothOldDownloadAndDelayedClear() async throws {
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let bytes = try XCTUnwrap(image.tiffRepresentation)
        var pending: CheckedContinuation<Data, Never>?
        let artwork = PlaybackArtworkLoader { _ in await withCheckedContinuation { pending = $0 } }
        var results: [NSImage?] = []
        artwork.load(resolve: { "https://example.invalid/old" }, resolved: { _ in }) { results.append($0) }
        try await NativeUI.waitFor("artwork request started") { pending != nil }
        artwork.receive(bytes.base64EncodedString(), clearMissing: true) { results.append($0) }
        pending?.resume(returning: bytes)
        artwork.receive(nil, clearMissing: true) { results.append($0) }
        artwork.receive(bytes.base64EncodedString(), clearMissing: true) { results.append($0) }
        artwork.invalidateSource()
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results.allSatisfy { $0 != nil })

        artwork.receive(nil, clearMissing: true) { results.append($0) }
        artwork.invalidateSource()
        XCTAssertEqual(results.count, 3)
        XCTAssertNil(results.last ?? nil)
        artwork.receive(bytes.base64EncodedString(), clearMissing: true) { results.append($0) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(results.count, 4)
        XCTAssertNotNil(results.last ?? nil)
    }

    func testCancellationBeforeAndAfterEnqueueFinishesWithoutExecutingQueuedWork() async {
        let queue = DispatchQueue(label: "notchx.tests.script-queue")
        let blocked = DispatchSemaphore(value: 0)
        let started = expectation(description: "queue blocked")
        queue.async { started.fulfill(); blocked.wait() }
        defer { blocked.signal() }
        await fulfillment(of: [started], timeout: 2)

        let pending = NowPlayingScriptJob<Int>()
        let enqueued = expectation(description: "job enqueued")
        let waiter = Task {
            await withCheckedContinuation { continuation in
                pending.enqueue(on: queue, continuation: continuation) {
                    XCTFail("Cancelled queued work executed")
                    return 42
                }
                enqueued.fulfill()
            }
        }
        await fulfillment(of: [enqueued], timeout: 2)
        pending.cancel()
        pending.cancel()
        let cancelled = await waiter.value
        XCTAssertNil(cancelled)
        blocked.signal()
        queue.sync {}

        let cancelledBeforeEnqueue = NowPlayingScriptJob<Int>()
        cancelledBeforeEnqueue.cancel()
        let beforeValue = await withCheckedContinuation { continuation in
            cancelledBeforeEnqueue.enqueue(on: queue, continuation: continuation) {
                XCTFail("Previously cancelled work executed")
                return 42
            }
        }
        XCTAssertNil(beforeValue)
    }

    func testRunningCancellationDiscardsLateResultWhileNormalWorkCompletes() async {
        let queue = DispatchQueue(label: "notchx.tests.running-script")
        let running = NowPlayingScriptJob<Int>()
        let started = expectation(description: "script started")
        let finish = DispatchSemaphore(value: 0)
        defer { finish.signal() }
        let waiter = Task {
            await withCheckedContinuation { continuation in
                running.enqueue(on: queue, continuation: continuation) {
                    started.fulfill()
                    finish.wait()
                    return 42
                }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        running.cancel()
        let cancelled = await waiter.value
        XCTAssertNil(cancelled)
        finish.signal()
        queue.sync {}

        let normal = NowPlayingScriptJob<Int>()
        let value = await withCheckedContinuation { continuation in
            normal.enqueue(on: queue, continuation: continuation) { 42 }
        }
        XCTAssertEqual(value, 42)
    }

    func testClosedAdapterPipeDoesNotInstallAnotherReader() async {
        let pipe = JSONLinesPipeHandler()
        await pipe.close()
        await pipe.close()
        await pipe.readJSONLines(as: Int.self) { _ in
            XCTFail("Closed adapter pipe delivered data")
        }
    }
}
