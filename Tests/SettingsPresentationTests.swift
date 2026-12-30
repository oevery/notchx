import AppKit
import SwiftUI
import XCTest
@testable import NotchX

@MainActor
final class SettingsPresentationTests: XCTestCase {
    func testShoulderSettingsButtonStaysInsideItsToolbarWithPendingReminders() async throws {
        try await assertSettingsButton(layout: .shoulder, pendingReminder: true)
    }

    func testShoulderSettingsButtonOpensSettingsWithoutPendingReminders() async throws {
        try await assertSettingsButton(layout: .shoulder, pendingReminder: false)
    }

    func testInlineSettingsButtonOpensSettingsWithPendingReminders() async throws {
        try await assertSettingsButton(layout: .inline, pendingReminder: true)
    }

    private func assertSettingsButton(layout: FullExpandedTopBarLayout, pendingReminder: Bool) async throws {
        let domain = "app.notchx.tests.settings-presentation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        let state = AppState(preferenceStore: defaults)
        state.currentState = .fullExpanded
        state.showHomeTab()
        if pendingReminder { state.presentEvent(.calendarReminder) }
        let navigation = SettingsNavigation.shared
        let oldPane = navigation.selectedPane
        navigation.selectedPane = .general
        SettingsWindowController.shared.close()
        let host = NSHostingView(rootView:
            FullExpandedTopBarView(layout: layout, selectedTab: .home, contentWidth: 800, notchGap: 200)
                .environmentObject(state)
                .frame(width: 800, height: 40))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 40),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer {
            SettingsWindowController.shared.close()
            navigation.selectedPane = oldPane
            window.close()
            state.cancelAutoDismiss()
            state.cancelFullExpandedDismiss()
            defaults.removePersistentDomain(forName: domain)
        }
        host.layoutSubtreeIfNeeded()
        let deadline = Date().addingTimeInterval(3)
        while accessibilityElement(in: host, identifier: "island-settings") == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let button = try XCTUnwrap(accessibilityElement(in: host, identifier: "island-settings"))
        let frame = try XCTUnwrap(button.accessibilityFrame?())
        XCTAssertGreaterThan(frame.width, 0)
        // The shoulder bar is clipped inside 40 pt of horizontal padding.
        let rightInset: CGFloat = layout == .shoulder ? 40 : 0
        XCTAssertLessThanOrEqual(frame.maxX, window.frame.maxX - rightInset + 0.5)
        XCTAssertEqual(button.accessibilityPerformPress?(), true)
        XCTAssertEqual(SettingsWindowController.shared.window?.isVisible, true)
        XCTAssertEqual(state.currentState, .compact)
        XCTAssertEqual(state.presentationHandoffs.count, 1)
        SettingsWindowController.shared.close()
        XCTAssertTrue(state.presentationHandoffs.isEmpty)
        XCTAssertEqual(state.currentState, .compact, "Closing settings does not force the island back open")
    }

    func testModuleMenuTracksKeyboardCancellationAndChangesBetweenOpenings() async throws {
        let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let notch = NSRect(x: 630, y: 868, width: 180, height: 32)
        for gap in [notch, nil] {
            let domain = "app.notchx.tests.navigation.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            let state = AppState(preferenceStore: defaults)
            state.lockFullExpandedInPlace = true
            state.presentationPreferences[.volume].enabled = false
            state.open()
            state.presentEvent(.calendarReminder)
            let panel = IslandPanel(geometry: IslandScreenGeometry(frame: frame, notch: gap))
            let host = NSHostingView(rootView: IslandContainerView(viewport: panel.viewport).environmentObject(state))
            panel.setFrame(NSRect(x: 100, y: 100, width: 800, height: 550), display: false)
            panel.contentView = host
            panel.makeKeyAndOrderFront(nil)
            defer {
                panel.contentView = nil
                panel.close()
                state.cancelFullExpandedDismiss()
                defaults.removePersistentDomain(forName: domain)
            }

            let picker = try await NativeUI.waitForMenuButton(in: host, id: "island-all-modules")
            // AppKit extends the popup frame beyond its alignment rect on the leading side.
            let slot = picker.alignmentRect(forFrame: picker.frame)
            XCTAssertEqual(slot.size, CGSize(width: FullExpandedLayout.iconTabWidth, height: Constants.islandControlHeight))
            let container = try XCTUnwrap(picker.superview)
            for x in [slot.minX + 1, slot.maxX - 1] {
                let point = container.convert(NSPoint(x: x, y: slot.midY), to: host.superview)
                XCTAssertTrue(host.hitTest(point) === picker)
            }
            let menu = try XCTUnwrap(picker.menu)
            XCTAssertTrue(panel.makeFirstResponder(picker))
            try cancelWithKeyboard(picker, in: panel, state: state)
            XCTAssertTrue(panel.firstResponder === picker)
            XCTAssertEqual(state.fullExpandedSelectedTab, .home)
            XCTAssertEqual(state.pendingIslandEvents, [.calendarReminder])

            // Simulate preferences changing while the native menu is tracking.
            let delegate = try XCTUnwrap(menu.delegate)
            delegate.menuWillOpen?(menu)
            let previous = menu.items.map(\.title)
            state.moveModule(.volumeHUD, to: .nowPlaying)
            state.batteryEnabled = false
            await NativeUI.drainMainQueue()
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(menu.items.map(\.title), previous)
            delegate.menuDidClose?(menu)
            await NativeUI.drainMainQueue()
            menu.update()
            let entries = menu.items.dropFirst()
            XCTAssertEqual(entries.map(\.title), state.enabledModulesInOrder.map { L10n.text($0.displayName) })
            let volume = try XCTUnwrap(entries.first)
            menu.performActionForItem(at: menu.index(of: volume))
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.volumeHUD)))
            try await NativeUI.waitFor("selected volume menu item", in: host) {
                menu.items.dropFirst().first?.state == .on
            }
            XCTAssertEqual(state.pendingIslandEvents, [.calendarReminder])
        }
    }

    private func cancelWithKeyboard(_ picker: NSPopUpButton, in panel: NSPanel, state: AppState) throws {
        @MainActor func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code))
        }
        @MainActor func trackingTimer(after delay: TimeInterval, action: @escaping @MainActor () -> Void) -> Timer {
            let timer = Timer(timeInterval: delay, repeats: false) { _ in
                MainActor.assumeIsolated { action() }
            }
            RunLoop.main.add(timer, forMode: .eventTracking)
            return timer
        }
        let escape = try key(53, "\u{1b}")
        let menu = try XCTUnwrap(picker.menu)
        let cancel = trackingTimer(after: 0.05) {
            XCTAssertTrue(state.isControlInteractionActive)
            NSApp.postEvent(escape, atStart: true)
        }
        let timeout = trackingTimer(after: 2) {
            XCTFail("Escape did not close the module menu")
            menu.cancelTracking()
        }
        defer {
            cancel.invalidate()
            timeout.invalidate()
        }
        panel.sendEvent(try key(49, " "))
        XCTAssertFalse(cancel.isValid, "Space should have entered menu tracking")
        XCTAssertFalse(state.isControlInteractionActive)
    }

    func testSettingsWindowCanOpenCloseAndReopenThroughTheSharedEntry() {
        let navigation = SettingsNavigation.shared
        let oldPane = navigation.selectedPane
        navigation.selectedPane = .general
        defer { SettingsWindowController.shared.close(); navigation.selectedPane = oldPane }
        AppDelegate.showSettingsWindow()
        let window = SettingsWindowController.shared.window
        XCTAssertNotNil(window?.contentViewController)
        XCTAssertEqual(window?.isVisible, true)
        SettingsWindowController.shared.close()
        XCTAssertEqual(window?.isVisible, false)
        AppDelegate.showSettingsWindow()
        XCTAssertTrue(SettingsWindowController.shared.window === window)
        XCTAssertEqual(window?.isVisible, true)
    }

    private func accessibilityElement(in root: Any, identifier: String) -> AnyObject? {
        let element = root as AnyObject
        if element.accessibilityIdentifier?() == identifier { return element }
        for child in element.accessibilityChildren?() ?? [] {
            if let match = accessibilityElement(in: child, identifier: identifier) { return match }
        }
        return nil
    }
}
