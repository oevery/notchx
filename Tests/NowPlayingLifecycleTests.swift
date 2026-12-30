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
    @MainActor
    func testNetEaseLoadingAllowsAnotherSkipAndPauseButGuardsTrackActions() async throws {
        let playing = #"{"bundleIdentifier":"com.netease.163music","title":"Song","duration":210,"playing":true,"shuffleMode":1}"#
        let loading = #"{"bundleIdentifier":"com.netease.163music","title":"Song","duration":210,"playing":false,"shuffleMode":1}"#
        let payload = try JSONDecoder().decode(NowPlayingPayload.self, from: Data(playing.utf8))
        let scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
        var commands: [[String]] = []
        var reads = 0
        let manager = NowPlayingManager(testing: NowPlayingUpdate(payload: payload, diff: false), scheduler: scheduler) { command in
            if command == ["get"] {
                reads += 1
                return Data(loading.utf8)
            }
            commands.append(command)
            return Data()
        }
        defer { manager.setEnabled(false) }
        XCTAssertTrue(manager.canSeek)
        XCTAssertTrue(manager.canChangePlaybackMode)
        manager.nextTrack()
        XCTAssertTrue(manager.isTransportPending)
        XCTAssertFalse(manager.canControlPlayback)
        XCTAssertTrue(manager.supportsSeeking)
        manager.nextTrack()
        try await NativeUI.waitFor("loading pause after first skip") { reads == 1 }
        XCTAssertTrue(manager.isPlaying)
        XCTAssertTrue(manager.canControlPlayback)
        XCTAssertFalse(manager.isTransportPending)
        XCTAssertTrue(manager.supportsSeeking)
        XCTAssertFalse(manager.canSeek)
        XCTAssertFalse(manager.canControlTrack)
        XCTAssertFalse(manager.canChangePlaybackMode)
        manager.toggleShuffle()
        manager.seek(to: 60, for: manager.presentationTrackID)
        XCTAssertNil(manager.pendingSeek)
        manager.skipTrack(forward: false)
        try await NativeUI.waitFor("second skip readback") { reads == 2 }
        manager.togglePlayPause()
        try await NativeUI.waitFor("confirmed pause releases loading hold") { reads == 3 && !manager.isPlaying }
        XCTAssertEqual(commands, [["send", "4"], ["send", "5"], ["send", "1"]])
        XCTAssertTrue(manager.canSeek)
        XCTAssertTrue(manager.canChangePlaybackMode)
    }

    @MainActor
    func testPlayerOpenRetryAndLateResultsRespectLatestHandoffAndOtherErrors() throws {
        let domain = "app.notchx.tests.player-open.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        state.presentFullExpandedModule(.nowPlaying)
        state.lockFullExpandedInPlace = true
        var launches: [@MainActor (Bool) -> Void] = []
        state.launchApplication = { _, finish in launches.append(finish) }
        let frame = #"{"payload":{"bundleIdentifier":"com.apple.finder","title":"Song","playing":true}}"#
        let update = try JSONDecoder().decode(NowPlayingUpdate.self, from: Data(frame.utf8))
        let manager = NowPlayingManager(testing: update, scheduler: ModuleRefreshScheduler(isolatedForTesting: true))
        defer { manager.setEnabled(false) }
        func open() throws -> @MainActor (Bool) -> Void {
            manager.openCurrentPlayer(fromIsland: state)
            return try XCTUnwrap(launches.popLast())
        }

        try open()(false)
        XCTAssertEqual(manager.controlError, L10n.text("Unable to open the current player."))
        let lateFailure = try open()
        try open()(true)
        lateFailure(false)
        XCTAssertTrue(manager.controlError.isEmpty)
        XCTAssertEqual(state.currentState, .fullExpanded)

        let superseded = try open()
        state.presentFullExpandedModule(.calendar)
        superseded(false)
        XCTAssertTrue(manager.controlError.isEmpty)
        XCTAssertTrue(state.presentationHandoffs.isEmpty)

        state.presentFullExpandedModule(.nowPlaying)
        state.lockFullExpandedInPlace = false
        let lateSuccess = try open()
        try open()(false)
        lateSuccess(true)
        XCTAssertEqual(state.currentState, .fullExpanded)
        XCTAssertFalse(manager.controlError.isEmpty)
        let retry = try open()
        manager.nextTrack()
        retry(true)
        XCTAssertEqual(manager.controlError, L10n.text("Playback command failed. Please try again."))
        XCTAssertEqual(state.currentState, .compact)
        XCTAssertTrue(state.presentationHandoffs.isEmpty)
    }

    @MainActor
    func testMissingPositionAndTrackReplacementDoNotImplyZeroOrReuseArtwork() throws {
        XCTAssertEqual(NowPlayingScriptSource.seconds("0"), 0)
        for missing in ["", "missing value", "NaN", "Infinity", "-1"] {
            XCTAssertNil(NowPlayingScriptSource.seconds(missing))
        }
        let scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
        func frame(_ fields: [String: Any]) throws -> NowPlayingUpdate {
            let data = try JSONSerialization.data(withJSONObject: ["payload": fields])
            return try JSONDecoder().decode(NowPlayingUpdate.self, from: data)
        }
        let image = NSImage(size: CGSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.orange.setFill()
            rect.fill()
            return true
        }
        let art = try XCTUnwrap(image.tiffRepresentation).base64EncodedString()
        let first = try frame(["title": "One", "duration": 180, "elapsedTime": 0, "artworkData": art, "uniqueIdentifier": "id"])
        let zero = NowPlayingManager(testing: first, scheduler: scheduler)
        XCTAssertNotNil(zero.albumArt)
        XCTAssertEqual(zero.progress, 0)
        XCTAssertEqual(zero.formattedElapsedTime, "0:00")

        let second = try frame(["title": "Two", "duration": 180, "uniqueIdentifier": "id"])
        let changed = NowPlayingManager(testing: first, second, scheduler: scheduler)
        XCTAssertTrue(changed.canSeek)
        XCTAssertNil(changed.albumArt)
        XCTAssertNil(changed.progress)
        XCTAssertEqual(changed.formattedElapsedTime, "—:—")
        XCTAssertEqual(changed.formattedDuration, "3:00")
        changed.seek(to: 45, for: zero.presentationTrackID)
        XCTAssertNil(changed.pendingSeek)
        changed.setEnabled(false)
        XCTAssertFalse(changed.canSeek)

        let live = NowPlayingManager(testing: try frame(["title": "Stream", "elapsedTime": 75]), scheduler: scheduler)
        XCTAssertFalse(live.canSeek)
        XCTAssertNil(live.progress)
        XCTAssertEqual(live.formattedElapsedTime, "1:15")
        XCTAssertTrue(live.formattedDuration.isEmpty)
    }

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
