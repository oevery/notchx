import AppKit
import SwiftUI
import XCTest
@testable import NotchX

@MainActor
private struct CompactContentProbe: NSViewRepresentable {
    let name: String
    var visible = true
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier(name)
        view.wantsLayer = true
        view.layer?.backgroundColor = (visible ? NSColor.orange : .clear).cgColor
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor
final class CompactSlotLayoutTests: XCTestCase {
    func testSharedSlotsCenterDifferentContentSizesAndAllCountWidths() async throws {
        let cover = NSImage(size: CGSize(width: 26, height: 26), flipped: false) { rect in
            NSColor.orange.setFill(); rect.fill(); return true
        }
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let window = makeWindow(host: host, height: 32)
        defer { window.contentView = nil; window.close() }
        for height in [32, 37] as [CGFloat] {
            window.setContentSize(CGSize(width: 279, height: height))
            for count in [1, 12, 100] {
                for kind in [CompactSlot<AnyView>.Kind.brand, .artwork] {
                    host.rootView = AnyView(CompactSideSlots(centerGapWidth: 179,
                        leading: AnyView(CompactSlot(kind: kind) { size in
                            AnyView(ZStack {
                                if kind == .brand {
                                    AgentBrandIcon(provider: count == 12 ? "claude" : "codex", size: size)
                                } else {
                                    PlaybackArtworkImage(image: cover, size: size, cornerRadius: Constants.compactArtworkCornerRadius)
                                }
                                CompactContentProbe(name: "left-content", visible: false).frame(width: size, height: size)
                            })
                        }), trailing: AnyView(CompactSlotCount(count: count).accessibilityIdentifier("count")))
                        .padding(.horizontal, 6).background(Color.black))
                    try await NativeUI.waitFor("centered native content", in: host) {
                        guard let probe = NativeUI.nativeViews(in: host).first(where: { $0.identifier?.rawValue == "left-content" }) else { return false }
                        let frame = probe.convert(probe.bounds, to: host)
                        return abs(frame.midX - 28) < 0.5 && abs(frame.midY - height / 2) < 0.5
                            && abs(frame.width - (kind == .brand ? 18 : 26)) < 0.5
                    }
                    let countFrame = try NativeUI.frame(in: host, id: "count")
                    XCTAssertEqual(countFrame.midX, window.frame.minX + 251, accuracy: 0.5)
                    XCTAssertEqual(countFrame.midY, window.frame.minY + height / 2, accuracy: 0.5)
                    XCTAssertEqual(countFrame.width, 44, accuracy: 0.5)
                    try capture(host, name: "slots-" + String(count) + "-" + String(Int(height)) + (kind == .brand ? "-brand" : "-artwork"))
                }
            }
        }
    }

    func testSpectrumDrawingStaysCenteredAcrossResizeAndAnimationChanges() throws {
        let view = CompactAudioSpectrumView(frame: CGRect(x: 0, y: 0, width: 20, height: 16))
        defer { view.setPlayback(isPlaying: false, animates: false) }
        for size in [CGSize(width: 20, height: 16), CGSize(width: 26, height: 26), CGSize(width: 30, height: 20)] {
            view.setFrameSize(size)
            for playing in [false, true, false] {
                view.setPlayback(isPlaying: playing, animates: true)
                view.layoutSubtreeIfNeeded()
                let bars = try XCTUnwrap(view.layer?.sublayers?.compactMap { $0 as? CAShapeLayer })
                let union = bars.reduce(CGRect.null) { $0.union($1.frame) }
                XCTAssertEqual(union.width, 16, accuracy: 0.01)
                XCTAssertEqual(union.midX, view.bounds.midX, accuracy: 0.01)
                XCTAssertEqual(union.midY, view.bounds.midY, accuracy: 0.01)
            }
        }
    }

    func testCompactMusicHasOnePlaybackPageEntryAndCenteredSpectrum() async throws {
        let media = NowPlayingManager.shared
        let original = (media.title, media.isPlaying)
        defer { (media.title, media.isPlaying) = original }
        media.title = "Afterglow"
        let domain = "app.notchx.tests.compact-music." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        let notch = NSRect(x: 630, y: 868, width: 179, height: 32)
        for gap in [notch, nil] {
            let state = AppState(preferenceStore: defaults)
            state.holdPresentation(for: .builtIn(.nowPlaying))
            let screen = IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: 1440, height: 900), notch: gap)
            let layout = IslandViewport(screen: screen).layout(for: state)
            let size = layout.size(for: .compact)
            let host = NSHostingView(rootView: CompactView(layout: layout)
                .environmentObject(state)
                .environment(\.islandContentSelection, layout.selection)
                .frame(width: size.width, height: size.height)
                .background(Color.black))
            let window = makeWindow(host: host, height: size.height)
            window.setContentSize(size)
            defer {
                state.endCompactControlInteraction()
                window.contentView = nil
                window.close()
            }
            let entry = try await NativeUI.waitForElement(in: host, id: "compact-open-playback")
            XCTAssertEqual(entry.accessibilityLabel?(), L10n.text("Open playback page"))
            for playing in [true, false, true] {
                media.isPlaying = playing
                let status = L10n.text(playing ? "Playing" : "Paused")
                try await NativeUI.waitFor("current playback status", in: host) {
                    let value: (() -> Any?)? = entry.accessibilityValue
                    return (value?() as? String)?.contains(status) == true
                }
                let buttons = NativeUI.elements(in: host).filter { $0.accessibilityRole?() == .button }
                XCTAssertEqual(buttons.count, 1)
                let spectrum = try XCTUnwrap(NativeUI.nativeViews(in: host).first { $0 is CompactAudioSpectrumView })
                let frame = spectrum.convert(spectrum.bounds, to: host)
                XCTAssertEqual(frame.midY, size.height / 2, accuracy: 0.5)
                if gap != nil {
                    XCTAssertEqual(frame.midX, 251, accuracy: 0.5)
                } else {
                    XCTAssertGreaterThan(frame.midX, size.width / 2)
                }
                try capture(host, name: "music-\(Int(size.width))-\(playing)")
            }
            XCTAssertEqual(entry.accessibilityPerformPress?(), true)
            await NativeUI.drainMainQueue()
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.nowPlaying)))
            XCTAssertEqual(state.currentState, .fullExpanded)
            XCTAssertTrue(media.isPlaying)
        }
    }

    func testDecorativeCurvesAreOutsideCompactInteractionShape() {
        let rect = CGRect(x: 0, y: 0, width: 279, height: 32)
        let surface = PillShape(topCornerRadius: 6, bottomCornerRadius: 12, outwardTopCorners: true)
        let hit = IslandInteractionShape(surface: surface, horizontalInset: 6).path(in: rect)
        for x in [1, 3, 5, 274, 276, 278] as [CGFloat] {
            XCTAssertFalse(hit.contains(CGPoint(x: x, y: 1)))
        }
        for x in [7, 28, 50, 229, 251, 272] as [CGFloat] {
            XCTAssertTrue(hit.contains(CGPoint(x: x, y: 16)))
        }
        XCTAssertEqual(IslandInteractionShape(surface: surface, horizontalInset: 0).path(in: rect), surface.path(in: rect))
    }

    private func makeWindow(host: NSView, height: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 279, height: height),
            styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        return window
    }

    private func capture(_ view: NSView, name: String) throws {
        // Geometry assertions always run; PNGs are optional visual-review output.
        guard NativeUI.captureImages else { return }
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/verification/compact-polish")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: root.appendingPathComponent(name + ".png"))
    }
}
