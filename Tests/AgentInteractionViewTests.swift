import AppKit
import SwiftUI
import XCTest
@testable import NotchX

@MainActor
final class AgentInteractionViewTests: XCTestCase {
    func testFixedMusicAndAgentCanvasesFitInsideSmallCurvesAndSoftBottomCorners() {
        let layout = CompactSideLayout()
        for gap in [179, 200] as [CGFloat] {
            for height in [32, 37] as [CGFloat] {
                let width = gap + 2 * layout.totalWidth
                XCTAssertEqual(width - gap, 100, "Both 44pt slots add their separate 6pt curves exactly once")
                let shape = PillShape(topCornerRadius: layout.cornerInset, bottomCornerRadius: 12, outwardTopCorners: true)
                let path = shape.path(in: CGRect(x: 0, y: 0, width: width, height: height))
                for center in [layout.cornerInset + layout.contentWidth / 2, width - layout.cornerInset - layout.contentWidth / 2] {
                    let r = layout.canvasSize / 2
                    for x in stride(from: center-r, through: center+r, by: 1) {
                        for y in stride(from: height/2-r, through: height/2+r, by: 1) {
                            XCTAssertTrue(path.contains(CGPoint(x: x, y: y)), "Clipped canvas for side width \(layout.totalWidth)")
                        }
                    }
                }
            }
        }
    }

    func testCompactCanvasesRemainInsideIntermediateCollapseGeometry() {
        let gap: CGFloat = 200, side = Constants.compactSideWidth, corner = Constants.compactSideCurve
        let end = CGSize(width: gap + side * 2 + corner * 2, height: 37)
        let start = CGSize(width: 658, height: 480)
        for startTop in [20, 40] as [CGFloat] {
            for index in 0...40 {
                let t = CGFloat(index) / 40
                let width = start.width + (end.width - start.width) * t
                let height = start.height + (end.height - start.height) * t
                let top = startTop + (corner - startTop) * t
                let startBottom = Constants.fullExpandedBottomCornerRadius
                let bottom = startBottom + (Constants.compactNotchBottomCornerRadius - startBottom) * t
                let shape = PillShape(topCornerRadius: top, bottomCornerRadius: bottom)
                var arch = shape; arch.outwardTopCorners = true
                let path = arch.path(in: CGRect(x: 0, y: 0, width: width, height: height))
                for centerX in [(width - gap - side) / 2, (width + gap + side) / 2] {
                    for x in stride(from: centerX - 13, through: centerX + 13, by: 2) {
                        for y in stride(from: (end.height - 26) / 2, through: (end.height + 26) / 2, by: 2) {
                            XCTAssertTrue(path.contains(CGPoint(x: x, y: y)), "Canvas clipped at collapse fraction \(t)")
                        }
                    }
                }
            }
        }
    }

    func testCompactRowAppearsDuringCollapseAndSurvivesReversal() async throws {
        let domain = "app.notchx.tests.agent-collapse." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defaults.set(true, forKey: "module.agent.enabled")
        let state = AppState(preferenceStore: defaults)
        defer {
            state.cancelAutoDismiss(); state.cancelFullExpandedDismiss(); state.cancelHoverActivation()
            defaults.removePersistentDomain(forName: domain)
        }
        state.holdPresentation(for: .builtIn(.agent))
        state.open()
        let viewport = IslandViewport()
        let view = NSHostingView(rootView: IslandContainerView(viewport: viewport).environmentObject(state))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 650), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view
        defer { window.contentView = nil; window.close() }
        await NativeUI.drainMainQueue(); view.layoutSubtreeIfNeeded()
        XCTAssertNil(NativeUI.find(in: view, id: "island-compact-row"), "Hidden compact controls must not enter accessibility or keyboard navigation")
        let gate = UUID()
        // Keep a second surface owner pending. Compact content must already
        // be present while the host still owns an unfinished collapse.
        let held = state.beginSurfaceMotion(owner: gate)
        withAnimation(state.notchAnimation) { state.currentState = .compact }
        await NativeUI.drainMainQueue(); view.layoutSubtreeIfNeeded()
        let row = try await NativeUI.waitForElement(in: view, id: "island-compact-row")
        XCTAssertTrue(state.isSurfaceMotionActive)
        state.finishSurfaceMotion(owner: gate, token: held)
        let frame = try XCTUnwrap(row.accessibilityFrame?())
        XCTAssertEqual(frame.maxY, window.frame.maxY, accuracy: 1)
        XCTAssertEqual(frame.midX, window.frame.midX, accuracy: 1)
        // AX container bounds follow the still-animating clipping surface;
        // the actual control must already occupy the compact top band.
        let provider = try await NativeUI.waitForElement(in: view, id: "agent-compact-provider")
        let control = try XCTUnwrap(provider.accessibilityFrame?())
        XCTAssertGreaterThanOrEqual(control.minY, window.frame.maxY - viewport.layout(for: state).size(for: .compact).height - 1)
        XCTAssertLessThanOrEqual(control.maxY, window.frame.maxY + 1)
        XCTAssertLessThanOrEqual(control.height, Constants.compactSlotContentSize + 1)
        XCTAssertEqual(window.contentView?.bounds.height, 650, "The backing canvas deliberately remains expanded")
        withAnimation(state.notchAnimation) { state.currentState = .fullExpanded }
        try await NativeUI.waitFor("compact controls hidden during reversal", in: view) { NativeUI.find(in: view, id: "island-compact-row") == nil }
        withAnimation(state.notchAnimation) { state.currentState = .compact }
        _ = try await NativeUI.waitForElement(in: view, id: "island-compact-row")
    }

    func testCompactMetricsReserveThePhysicalCameraEvenWithSmallerSavedSettings() {
        let notch = NSRect(x: 400, y: 900, width: 210, height: 37)
        let small = ScreenDetector.compactIslandMetrics(notch: notch, requestedSize: CGSize(width: 168, height: 32))
        XCTAssertGreaterThanOrEqual(small.size.width, notch.width)
        XCTAssertGreaterThanOrEqual(small.size.height, notch.height)
        let large = ScreenDetector.compactIslandMetrics(notch: notch, requestedSize: CGSize(width: 250, height: 45))
        XCTAssertEqual(large.size, CGSize(width: 250, height: 45))
    }

    func testSharedCompactSlotsKeepBothAgentControlsOutsideTheCameraGap() async throws {
        let domain = "app.notchx.tests.agent-slots." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        let gap: CGFloat = 200, side = Constants.compactSideWidth
        let corner = Constants.compactSideCurve, height: CGFloat = 37
        let shape = PillShape(topCornerRadius: corner, bottomCornerRadius: Constants.compactNotchBottomCornerRadius,
                              outwardTopCorners: true)
        let view = NSHostingView(rootView: CompactSideSlots(centerGapWidth: gap,
            leading: AnyView(AgentCompactLeadingView()), trailing: AnyView(AgentCompactCountView()))
            .padding(.horizontal, corner).clipShape(shape).environmentObject(state))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: gap + side * 2 + corner * 2, height: height), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view
        defer { window.close() }
        let left = try await NativeUI.waitForElement(in: view, id: "agent-compact-provider")
        let right = try await NativeUI.waitForElement(in: view, id: "agent-compact-count")
        let a = try XCTUnwrap(left.accessibilityFrame?()), b = try XCTUnwrap(right.accessibilityFrame?())
        // Both actual buttons fill their equal slot and share its center.
        for frame in [a,b] {
            XCTAssertEqual(frame.width, side, accuracy: 1)
            XCTAssertEqual(frame.height, height, accuracy: 1)
        }
        XCTAssertEqual(a.midY, b.midY, accuracy: 0.5)
        XCTAssertEqual(a.midX, window.frame.minX + corner + side / 2, accuracy: 1)
        XCTAssertEqual(b.midX, window.frame.maxX - corner - side / 2, accuracy: 1)
        XCTAssertLessThanOrEqual(a.maxX, window.frame.minX + corner + side)
        XCTAssertGreaterThanOrEqual(b.minX, window.frame.maxX - corner - side)
    }
}
