import XCTest
import Combine
import SwiftUI
import AppKit
@testable import NotchX

@MainActor
final class PresentationBehaviorTests: XCTestCase {
    func testFullscreenMatchesOnlyTheCoveredDisplay() {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let windows = [display.offsetBy(dx: 0.5, dy: -0.5)]
        XCTAssertTrue(IslandWindowController.isFullscreenWindowPresent(on: display, windows: windows))
        XCTAssertFalse(IslandWindowController.isFullscreenWindowPresent(on: display.offsetBy(dx: -1440, dy: 0), windows: windows))
        XCTAssertFalse(IslandWindowController.isFullscreenWindowPresent(on: display.offsetBy(dx: 0, dy: 900), windows: windows))
    }

    func testDisplayMeasurementsChangeOnlyTheReportingIsland() {
        withPlayingMedia { state, _, _ in
            let notch = NSRect(x: 620, y: 868, width: 180, height: 32)
            let builtIn = IslandViewport(screen: IslandScreenGeometry(
                frame: NSRect(x: 0, y: 0, width: 1440, height: 900), notch: notch))
            let external = IslandViewport(screen: IslandScreenGeometry(
                frame: NSRect(x: 1440, y: -184, width: 1200, height: 474),
                visibleFrame: NSRect(x: 1440, y: -150, width: 1200, height: 416)))
            state.updateDisplayTargets([external.screen, builtIn.screen])
            XCTAssertTrue(state.hasNotchedTarget)

            let compact = builtIn.layout(for: state)
            let wide = external.layout(for: state)
            XCTAssertEqual(compact.compactModule, .builtIn(.nowPlaying))
            XCTAssertEqual(compact.compactModule, wide.compactModule)
            XCTAssertTrue(compact.shouldUseMinimalCompactLayout)
            XCTAssertEqual(compact.compactMinimalCenterGapWidth, notch.width)
            XCTAssertTrue(wide.usesWideCompactLayout)
            XCTAssertEqual(wide.currentContentSize, Constants.nonNotchCompactSize)
            let builtInFrame = builtIn.windowFrame(for: compact)
            let externalFrame = external.windowFrame(for: wide)
            XCTAssertEqual(builtInFrame.midX, notch.midX)
            XCTAssertEqual(builtInFrame.maxY, notch.maxY)
            XCTAssertEqual(externalFrame.midX, external.screen.frame.midX)
            XCTAssertEqual(externalFrame.maxY, external.screen.frame.maxY)
            XCTAssertEqual(builtIn.pointerRegion?.frame, builtInFrame)
            XCTAssertEqual(external.pointerRegion?.frame, externalFrame)
            let regions = [builtIn.pointerRegion, external.pointerRegion].compactMap { $0 }
            XCTAssertEqual(IslandPointerRegion.hit(at: externalFrame.origin, regions: regions, keepingHover: false)?.hasNotch, false)
            XCTAssertEqual(IslandPointerRegion.hit(at: notch.origin, regions: regions, keepingHover: false)?.hasNotch, true)
            XCTAssertEqual(external.shelfApproachFrame(for: wide, keepingPresentation: false)?.width, externalFrame.width + 80)
            state.hideSideSlots = true
            XCTAssertFalse(builtIn.layout(for: state).shouldUseMinimalCompactLayout)
            XCTAssertEqual(external.layout(for: state).windowSize, wide.windowSize)

            state.open()
            XCTAssertEqual(builtIn.layout(for: state).tab, .home)
            XCTAssertTrue(builtIn.layout(for: state).hasFullExpandedShoulderBarSpace)
            XCTAssertEqual(builtIn.layout(for: state).currentContentTopInset, notch.height + Constants.expandedNotchHeightBoost)
            XCTAssertFalse(external.layout(for: state).hasFullExpandedShoulderBarSpace)
            XCTAssertEqual(external.layout(for: state).currentContentTopInset, 0)

            state.agentEnabled = true
            state.presentFullExpandedModule(.agent)
            let builtInPage = builtIn.layout(for: state)
            builtIn.measureReadingArea([CGSize(width: builtInPage.pageWidth, height: 140)], for: builtInPage.selection, in: state)
            let before = builtIn.layout(for: state).windowSize
            let externalPage = external.layout(for: state)
            external.measureReadingArea([CGSize(width: externalPage.pageWidth, height: 360)], for: externalPage.selection, in: state)
            XCTAssertEqual(external.layout(for: state).windowSize.height, 428)
            XCTAssertEqual(builtIn.layout(for: state).windowSize, before)
            XCTAssertEqual(builtIn.layout(for: state).tab, external.layout(for: state).tab)
            let detail = external.layout(for: state)
            let frame = external.windowFrame(for: detail)
            XCTAssertEqual(frame.minY, external.screen.visibleFrame.minY + 12)
            XCTAssertEqual(external.pointerRegion?.frame, frame)
            XCTAssertEqual(external.shelfApproachFrame(for: detail, keepingPresentation: true)?.height, detail.currentSize.height)
            builtIn.updateScreen(IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: 720, height: 900)))
            let narrow = builtIn.layout(for: state)
            XCTAssertLessThan(narrow.pageWidth, builtInPage.pageWidth)
            XCTAssertNil(narrow.readingSize)
            builtIn.measureReadingArea([CGSize(width: builtInPage.pageWidth, height: 400)], for: builtInPage.selection, in: state)
            XCTAssertNil(builtIn.layout(for: state).readingSize)
            builtIn.measureReadingArea([CGSize(width: narrow.pageWidth, height: 160)], for: narrow.selection, in: state)
            XCTAssertEqual(builtIn.layout(for: state).pageSize.height, 160)
            builtIn.setActive(false, in: state)
            builtIn.setActive(true, in: state)
            XCTAssertNil(builtIn.layout(for: state).readingSize)
            state.updateDisplayTargets([external.screen])
            XCTAssertFalse(state.hasNotchedTarget)
            state.endCompactControlInteraction()
            state.dismiss()
            state.handleSurfaceTap()
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.nowPlaying)))
            state.endCompactControlInteraction()
        }
    }

    func testReadingAreaGrowsAndShrinksOnlyForTheCurrentPageAtItsFinalWidth() {
        withState { state, _, _ in
            state.weatherEnabled = true
            state.presentFullExpandedModule(.weather)
            let short = IslandViewport(screen: IslandScreenGeometry(
                frame: NSRect(x: -1200, y: 50, width: 1200, height: 360),
                visibleFrame: NSRect(x: -1200, y: 80, width: 1200, height: 306)))
            let tall = IslandViewport(screen: IslandScreenGeometry(
                frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                notch: NSRect(x: 630, y: 868, width: 180, height: 32)))
            let page = short.layout(for: state)
            XCTAssertEqual(page.pageSize, CGSize(width: 578, height: 158))
            XCTAssertEqual(tall.layout(for: state).pageSize, page.pageSize)

            let long = CGSize(width: 578, height: 800)
            short.measureReadingArea([long], for: page.selection, in: state)
            let capped = short.layout(for: state)
            XCTAssertEqual(short.windowFrame(for: capped).minY, 92)
            XCTAssertEqual(capped.pageSize.height, 198)
            XCTAssertEqual(tall.layout(for: state).pageSize.height, 158)
            tall.measureReadingArea([long], for: page.selection, in: state)
            XCTAssertEqual(tall.layout(for: state).currentContentSize.height, 420)

            let controls = CGSize(width: 578, height: 55.2)
            short.measureReadingArea([CGSize(width: 550, height: 120), controls], for: page.selection, in: state)
            XCTAssertEqual(short.layout(for: state).windowSize, capped.windowSize)
            short.measureReadingArea([CGSize(width: 578, height: 120), controls], for: page.selection, in: state)
            XCTAssertEqual(short.layout(for: state).pageSize.height, 176)
            short.measureReadingArea([CGSize(width: 578, height: 110)], for: page.selection, in: state)
            XCTAssertEqual(short.layout(for: state).windowSize, page.windowSize)

            state.selectFullExpandedTab(.module(.builtIn(.connectivity)))
            let current = short.layout(for: state)
            XCTAssertEqual(current.pageWidth, page.pageWidth)
            short.measureReadingArea([CGSize(width: current.pageWidth, height: 170)], for: current.selection, in: state)
            short.measureReadingArea([long], for: page.selection, in: state)
            XCTAssertEqual(short.layout(for: state).pageSize.height, 170)
            short.setActive(false, in: state)
            short.measureReadingArea([long], for: current.selection, in: state)
            XCTAssertNil(short.layout(for: state).readingSize)
        }
    }

    func testHomeRetainsItsMeasurementWhenThePreviouslySelectedModuleIsDisabled() {
        withState { state, _, _ in
            let viewport = IslandViewport()
            state.presentFullExpandedModule(.shelf)
            state.showHomeTab()
            defer { state.endCompactControlInteraction() }
            let home = viewport.layout(for: state)
            XCTAssertEqual(state.activeModule, .builtIn(.shelf))
            viewport.measureReadingArea([CGSize(width: home.pageWidth, height: 260)], for: home.selection, in: state)
            state.shelfEnabled = false
            XCTAssertNil(state.activeModule)
            XCTAssertEqual(viewport.layout(for: state).pageSize.height, 260)
        }
    }

    func testHomePreviewExplainsFilteredSlotsAndRestoresChoicesAfterRelaunch() {
        withState { state, defaults, _ in
            state.open()
            state.setHomePanel(.nowPlaying, for: .center)
            state.weatherEnabled = false
            let layout = state.moduleConfiguration.homeLayout
            XCTAssertEqual(layout.panels, [.nowPlaying])
            XCTAssertEqual(layout.states, [.leading: .visible, .center: .duplicate, .trailing: .disabled])
            XCTAssertFalse(state.activityState.isVisible(.builtIn(.weather)))
            let before = defaults.dictionaryRepresentation() as NSDictionary
            let preview = HomeLayoutSettingsView().environmentObject(state).frame(width: 500)
            XCTAssertGreaterThan(NSHostingView(rootView: preview).fittingSize.height, 0)
            XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, before)

            let restored = AppState(preferenceStore: defaults)
            XCTAssertEqual(restored.moduleConfiguration.homeLayout.states, layout.states)
            restored.weatherEnabled = true
            XCTAssertEqual(restored.homePanels, [.nowPlaying, .weather])
            restored.nowPlayingEnabled = false
            restored.weatherEnabled = false
            XCTAssertEqual(restored.moduleConfiguration.homeLayout.emptyReason, .disabled)
            restored.setHomePanel(.none, for: .center)
            XCTAssertEqual(restored.moduleConfiguration.homeLayout.emptyReason, .mixed)
            restored.setHomePanel(.none, for: .leading)
            restored.setHomePanel(.none, for: .trailing)
            XCTAssertEqual(restored.moduleConfiguration.homeLayout.emptyReason, .unconfigured)
            restored.setHomePanel(.calendar, for: .trailing)
            XCTAssertEqual(restored.homePanels, [.calendar])
        }
    }

    func testPlaybackActionsStaySeparateAndCenteredAsModesChange() async throws {
        let domain = "app.notchx.tests.playback-actions.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        var data = HomeMusicPresentation(title: "",
            subtitle: "Artist", isPlaying: true, canControlPlayback: true, progress: 0,
            elapsedText: "0:00", durationText: "4:00", duration: 240, canSeek: true,
            sourceName: "Player", canOpenPlayer: true, canChangeMode: true)
        var actions: [String] = []
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
        for (width, detail) in [(CGFloat(228), false), (594, false), (380, true), (586, true)] {
            var frames: [CGRect] = []
            let chinese = width == 228 || width == 586
            let language = chinese ? "zh-Hans" : "en"
            let localized = arguments.merging([L10n.preferenceKey: language]) { _, value in value }
            UserDefaults.standard.setVolatileDomain(localized, forName: UserDefaults.argumentDomain)
            data.title = chinese ? "很长的歌曲标题 · 现场特别演出版本（节选）" : "A very long song title with a live recording"
            for modes in [false, true] {
                data.shuffleMode = modes ? .tracks : nil
                data.repeatMode = modes ? .playlist : nil
                let view = HomeNowPlayingContent(data: data, isDetailed: detail, availableWidth: width,
                    togglePlayPause: { actions.append("pause") }, seek: { _ in actions.append("seek") },
                    openPlayer: { actions.append("player") },
                    openPlayback: { actions.append("detail") }, toggleShuffle: { actions.append("shuffle") },
                    cycleRepeat: { actions.append("repeat") })
                    .frame(width: width).padding(12).background(.black)
                    .environmentObject(state).environment(\.colorScheme, .dark).environment(\.locale, L10n.locale)
                let host = NSHostingView(rootView: view)
                let window = NativeUI.offscreenWindow(host, size: host.fittingSize)
                defer { window.close() }
                func button(_ label: String) -> AnyObject? {
                    NativeUI.elements(in: host).first {
                        $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == label
                    }
                }
                let pause = L10n.text("Pause")
                try await NativeUI.waitFor("playback controls", in: host) { button(pause) != nil }
                let playFrame = try XCTUnwrap(button(pause)?.accessibilityFrame?())
                frames.append(playFrame)
                XCTAssertEqual(playFrame.size, CGSize(width: 40, height: 40))
                if detail && modes && width == 586 {
                    let shuffle = try XCTUnwrap(button(L10n.text("Shuffle tracks — disable shuffle")))
                    let repeatButton = try XCTUnwrap(button(L10n.text("Repeat all — repeat one next")))
                    let left = try XCTUnwrap(shuffle.accessibilityFrame?())
                    let right = try XCTUnwrap(repeatButton.accessibilityFrame?())
                    XCTAssertEqual(left.size, CGSize(width: 32, height: 32))
                    XCTAssertEqual(left.size, right.size)
                    XCTAssertEqual((left.midX + right.midX) / 2, playFrame.midX, accuracy: 0.5)
                    actions.removeAll()
                    XCTAssertEqual(shuffle.accessibilityPerformPress?(), true)
                    XCTAssertEqual(repeatButton.accessibilityPerformPress?(), true)
                    XCTAssertEqual(actions, ["shuffle", "repeat"])
                }
                actions.removeAll()
                XCTAssertEqual(button(pause)?.accessibilityPerformPress?(), true)
                XCTAssertEqual(actions, ["pause"])
                if !detail {
                    XCTAssertEqual(button(data.title)?.accessibilityPerformPress?(), true)
                    XCTAssertEqual(button(L10n.format("Open %@", data.sourceName))?.accessibilityPerformPress?(), true)
                    XCTAssertEqual(actions, ["pause", "detail", "player"])
                }
                XCTAssertFalse(window.isVisible)
                if !detail && !modes {
                    actions.removeAll()
                    let slider = try XCTUnwrap(NativeUI.elements(in: host).first { $0.accessibilityRole?() == .slider })
                    _ = slider.accessibilityPerformIncrement?()
                    await NativeUI.drainMainQueue()
                    XCTAssertEqual(actions, ["seek"])
                }
            }
            XCTAssertEqual(frames[0].midX, frames[1].midX, accuracy: 0.5)
            XCTAssertEqual(frames[0].midY, frames[1].midY, accuracy: 0.5)
        }
    }

    func testUnknownPositionAllowsExplicitSeekingAndReadOnlyProgressHasNoSlider() async throws {
        let domain = "app.notchx.tests.seek.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        var seeks: [Double] = []
        for writable in [false, true] {
            func bar(progress: Double?, track: String = "track") -> some View {
                PlaybackSeekBar(progress: progress, duration: 240,
                                elapsedText: progress == nil ? "—:—" : "1:00", durationText: "4:00",
                                canSeek: writable, isSeeking: false, trackID: track) { seeks.append($0) }
                    .frame(width: 228).environmentObject(state)
            }
            let host = NSHostingView(rootView: bar(progress: writable ? nil : 0.25))
            let window = NativeUI.offscreenWindow(host, size: CGSize(width: 228, height: 60))
            defer { window.close() }
            func element(_ role: NSAccessibility.Role) -> AnyObject? {
                NativeUI.elements(in: host).first { $0.accessibilityRole?() == role }
            }
            try await NativeUI.waitFor("seek capability", in: host) {
                element(writable ? .button : .progressIndicator) != nil
            }
            XCTAssertNil(element(.slider))
            if writable {
                XCTAssertEqual(element(.button)?.accessibilityPerformPress?(), true)
                try await NativeUI.waitFor("explicit target", in: host) { element(.slider) != nil }
                host.rootView = bar(progress: 0.25)
                await NativeUI.drainMainQueue()
                host.layoutSubtreeIfNeeded()
                XCTAssertNotNil(element(.button), "Cancel remains available when the same track reports its position")
                XCTAssertTrue(seeks.isEmpty)
                _ = element(.slider)?.accessibilityPerformIncrement?()
                await NativeUI.drainMainQueue()
                XCTAssertEqual(seeks.count, 1)
                XCTAssertGreaterThan(try XCTUnwrap(seeks.first), 0.5)
                host.rootView = bar(progress: nil)
                try await NativeUI.waitFor("unknown position", in: host) { element(.slider) == nil }
                XCTAssertEqual(element(.button)?.accessibilityPerformPress?(), true)
                try await NativeUI.waitFor("second explicit target", in: host) { element(.slider) != nil }
                host.rootView = bar(progress: 0.25)
                await NativeUI.drainMainQueue()
                XCTAssertEqual(element(.button)?.accessibilityPerformPress?(), true)
                try await NativeUI.waitFor("cancel returns to reported position", in: host) {
                    element(.button) == nil && element(.slider) != nil
                }
                XCTAssertEqual(seeks.count, 1)
                host.rootView = bar(progress: nil)
                try await NativeUI.waitFor("position lost", in: host) { element(.slider) == nil }
                XCTAssertEqual(element(.button)?.accessibilityPerformPress?(), true)
                try await NativeUI.waitFor("explicit target before track change", in: host) { element(.slider) != nil }
                host.rootView = bar(progress: nil, track: "next")
                try await NativeUI.waitFor("track change cancels target", in: host) { element(.slider) == nil }
                XCTAssertEqual(seeks.count, 1)
            }
        }
    }

    func testHomeHeadingsWorkWithoutContent() async throws {
        let domain = "app.notchx.tests.home-headings.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        state.open()
        defer { state.endCompactControlInteraction() }
        let layout = IslandViewport().layout(for: state)
        let view = HomeScreenView(panels: state.homePanels, weatherPreferences: state.weatherPreferences,
                                  availableWidth: layout.pageWidth)
            .frame(width: layout.pageWidth).padding(16).background(.black)
            .environmentObject(state).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        let window = NativeUI.offscreenWindow(host, size: host.fittingSize)
        defer { window.close() }
        for (label, module) in [(L10n.text("Now Playing"), ModuleType.nowPlaying),
                                (L10n.text("Today"), .calendar), (L10n.text("Weather"), .weather)] {
            func heading() -> AnyObject? {
                NativeUI.elements(in: host).first {
                    $0.accessibilityRole?() == .button && $0.accessibilityLabel?().hasPrefix(label) == true
                }
            }
            try await NativeUI.waitFor(label, in: host) { heading() != nil }
            XCTAssertEqual(heading()?.accessibilityPerformPress?(), true)
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(module)))
            state.showHomeTab()
        }
        XCTAssertFalse(window.isVisible)
    }

    func testNarrowHomeStacksTheThreeConfiguredPanels() {
        withState { state, _, _ in
            state.open()
            XCTAssertEqual(state.homePanels.count, 3)
            @MainActor func homeHeight(_ panels: [HomePanel], screenWidth: CGFloat) -> CGFloat {
                let screen = IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: screenWidth, height: 900))
                let width = IslandViewport(screen: screen).layout(for: state).pageWidth
                let home = HomeScreenView(panels: panels, weatherPreferences: state.weatherPreferences, availableWidth: width)
                    .frame(width: width).environmentObject(state)
                return NSHostingView(rootView: home).fittingSize.height
            }
            let panels = state.homePanels
            let combined = panels.reduce(CGFloat.zero) { $0 + homeHeight([$1], screenWidth: 720) }
            XCTAssertGreaterThan(homeHeight(panels, screenWidth: 720), combined)
            XCTAssertLessThan(homeHeight(panels, screenWidth: 1440), combined)
        }
    }

    func testConnectivityPageMeasuresTheDeviceListAndRecoversItsShortHeight() async throws {
        let domain = "app.notchx.tests.reading.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        state.presentFullExpandedModule(.connectivity)
        defer { state.endCompactControlInteraction() }
        let bluetooth = BluetoothManager.shared
        let original = bluetooth.connectedDevices
        defer { bluetooth.connectedDevices = original }
        let viewport = IslandViewport()
        bluetooth.connectedDevices = []
        let host = NSHostingView(rootView: IslandContainerView(viewport: viewport).environmentObject(state))
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 900, height: 500))
        defer { window.close() }
        try await NativeUI.waitFor("connection controls measured", in: host) {
            viewport.layout(for: state).readingSize != nil
        }
        let initial = viewport.layout(for: state).pageSize
        bluetooth.connectedDevices = (0..<30).map { index in
            BluetoothDeviceInfo(id: "\(index)", name: "耳机 Headphones \(index)", isConnected: true,
                                deviceType: .headphones, batteryLevel: nil)
        }
        try await NativeUI.waitFor("device document exceeds its viewport", in: host) {
            let layout = viewport.layout(for: state)
            return layout.pageSize.height > initial.height && (layout.readingSize?.height ?? 0) > layout.pageSize.height
        }
        viewport.updateScreen(IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: 1200, height: 230)))
        try await NativeUI.waitFor("short display keeps the device list scrollable below the controls", in: host) {
            NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }.contains { scroll in
                let visible = scroll.contentView.bounds.height
                return visible >= 32 && visible < 98 && (scroll.documentView?.bounds.height ?? 0) > 420
            }
        }
        bluetooth.connectedDevices = []
        try await NativeUI.waitFor("empty device list releases space for the settings buttons", in: host) {
            guard let measured = viewport.layout(for: state).readingSize, measured.height <= 98 else { return false }
            return NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }.contains { scroll in
                scroll.contentView.bounds.height >= measured.height && scroll.bounds.width == measured.width
            }
        }
        viewport.updateScreen(IslandScreenGeometry())
        try await NativeUI.waitFor("empty device list restores the initial size", in: host) {
            viewport.layout(for: state).pageSize == initial
        }
    }

    func testShortWeatherPageReachesLastForecastHourAndBottomInBothLanguages() async throws {
        let domain = "app.notchx.tests.weather-page.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let state = AppState(preferenceStore: defaults)
        defer {
            state.endCompactControlInteraction()
            UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            defaults.removePersistentDomain(forName: domain)
        }
        state.presentFullExpandedModule(.weather)
        let manager = WeatherManager(preferenceStore: defaults)
        manager.selectCity(WeatherCity(name: "Shanghai", latitude: 31.2, longitude: 121.5))
        let start = Date().timeIntervalSince1970
        let times = (0..<25).map { start + Double($0 * 3600) }
        let forecast: [String: Any] = [
            "current": ["temperature_2m": -10.0, "apparent_temperature": -18.0, "relative_humidity_2m": 80,
                        "weather_code": 71, "wind_speed_10m": 7.0] as [String: Any],
            "daily": ["temperature_2m_max": [-2.0], "temperature_2m_min": [-15.0], "uv_index_max": [1.0],
                      "time": [start], "weather_code": [71]] as [String: Any],
            "hourly": ["time": times, "temperature_2m": Array(repeating: -10.0, count: 25),
                       "weather_code": Array(repeating: 71, count: 25),
                       "precipitation_probability": Array(repeating: 90, count: 25)] as [String: Any]
        ]
        XCTAssertTrue(manager.parseWeatherResponse(forecast))
        manager.weather.locationName = String(repeating: "Long district name 很长的区县名称 ", count: 4)
        for language in ["en", "zh-Hans"] {
            UserDefaults.standard.setVolatileDomain(arguments.merging([L10n.preferenceKey: language]) { _, new in new },
                                                   forName: UserDefaults.argumentDomain)
            let view = WeatherExpandedView(manager: manager, preferences: state.weatherPreferences)
                .environmentObject(state)
                .environment(\.islandPresentationState, .fullExpanded)
                .environment(\.locale, Locale(identifier: language))
                .frame(width: 500, height: 125)
            let host = NSHostingView(rootView: view)
            let window = NativeUI.offscreenWindow(host, size: CGSize(width: 500, height: 125))
            defer { window.close() }
            try await NativeUI.waitFor("both forecast axes are reachable in \(language)", in: host) {
                let scrolls = NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }
                guard let horizontal = scrolls.first(where: { ($0.documentView?.bounds.width ?? 0) > $0.contentSize.width + 1 }),
                      let vertical = scrolls.first(where: { ($0.documentView?.bounds.height ?? 0) > $0.contentSize.height + 1 }),
                      let row = horizontal.documentView, let page = vertical.documentView else { return false }
                if horizontal.contentView.bounds.maxX < row.bounds.maxX - 1 {
                    row.scroll(NSPoint(x: row.bounds.maxX - horizontal.contentSize.width, y: 0))
                    return false
                }
                if vertical.contentView.bounds.maxY < page.bounds.maxY - 1 {
                    page.scroll(NSPoint(x: 0, y: page.bounds.maxY - vertical.contentSize.height))
                    return false
                }
                return horizontal.contentSize.height > 0 && horizontal.contentView.bounds.minX > 0
                    && vertical.contentView.bounds.minY > 0
            }
        }
    }

    func testWeatherSegmentsReplaceScrolledWeekAndFallBackWhenIndicesDisappear() async throws {
        let domain = "app.notchx.tests.weather-sections.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let state = AppState(preferenceStore: defaults)
        defer { defaults.removePersistentDomain(forName: domain) }
        let manager = WeatherManager(preferenceStore: defaults)
        manager.configure(enabled: true, warnings: false, indices: true)
        manager.selectCity(WeatherCity(name: "湖北省 · 武汉市 · 洪山", latitude: 30.5, longitude: 114.4))
        let start = Date().timeIntervalSince1970
        let hours = (0..<25).map { start + Double($0 * 3600) }
        let days = (0..<7).map { start + Double($0 * 86400) }
        let forecast: [String: Any] = [
            "current": ["temperature_2m": 13, "apparent_temperature": 11, "relative_humidity_2m": 48,
                        "weather_code": 1, "wind_speed_10m": 1, "is_day": 1],
            "daily": ["temperature_2m_min": [7, 4, -1, 2, 4, 3, 2], "temperature_2m_max": [14, 11, 5, 8, 10, 11, 12],
                      "time": days, "weather_code": [3, 3, 3, 3, 2, 3, 0], "uv_index_max": [4],
                      "apparent_temperature_min": [4, 1, -4, 0, 2, 1, 0], "apparent_temperature_max": [12, 9, 3, 6, 8, 9, 10]],
            "hourly": ["time": hours, "temperature_2m": Array(repeating: 13, count: 25),
                       "apparent_temperature": Array(repeating: 11, count: 25),
                       "weather_code": Array(repeating: 1, count: 25),
                       "precipitation_probability": Array(repeating: 0, count: 25)]
        ]
        let data = try JSONSerialization.data(withJSONObject: forecast)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(manager.parseWeatherResponse(json))
        manager.weather.indices = (0..<6).map {
            Qingchuan.Index(id: String($0), name: "Index \($0)", level: "Moderate",
                            advice: "Long advice for a small weather viewport. Check the hourly forecast.")
        }
        let view = WeatherExpandedView(manager: manager, preferences: state.weatherPreferences)
            .environmentObject(state).environment(\.islandPresentationState, .fullExpanded)
            .environment(\.colorScheme, .dark).background(Color(white: 0.22))
        let host = NSHostingView(rootView: view)
        let window = NativeUI.offscreenWindow(host, size: CGSize(width: 578, height: 250))
        defer { window.close() }
        func picker() -> NSSegmentedControl? {
            NativeUI.nativeViews(in: host).compactMap { $0 as? NSSegmentedControl }.first
        }
        func scrollingBody() -> NSScrollView? {
            NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }.first {
                ($0.documentView?.bounds.height ?? 0) > $0.contentSize.height + 10
            }
        }
        try await NativeUI.waitFor("three weather sections", in: host) { picker()?.segmentCount == 3 }
        let control = try XCTUnwrap(picker())
        control.selectedSegment = 1
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
        try await NativeUI.waitFor("bottom of week", in: host) {
            guard manager.section == .week, let scroll = scrollingBody(), let page = scroll.documentView else { return false }
            page.scroll(NSPoint(x: 0, y: page.bounds.maxY - scroll.contentSize.height))
            return scroll.contentView.bounds.minY > 10
        }
        control.selectedSegment = 2
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
        try await NativeUI.waitFor("indices at the top", in: host) {
            guard manager.section == .indices, let scroll = scrollingBody() else { return false }
            return scroll.contentView.bounds.minY < 1 && NativeUI.find(in: host, id: "weather-index-0") != nil
        }
        manager.configure(enabled: true, warnings: false, indices: false)
        try await NativeUI.waitFor("overview selected", in: host) {
            manager.section == .overview && picker()?.segmentCount == 2 && picker()?.selectedSegment == 0
        }
        manager.selectSection(.week)
        manager.selectCity(nil)
        XCTAssertEqual(manager.section, .overview)
    }

    func testShortCalendarAndNotificationPagesScrollWithTheirControls() async throws {
        let domain = "app.notchx.tests.short-pages.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        defer { state.endCompactControlInteraction() }
        let notifications = NotificationManager.shared
        let saved = notifications.recentNotifications
        defer { notifications.recentNotifications = saved }
        func meeting(_ index: Int) -> IslandNotification {
            IslandNotification(sourceID: "fixture-\(index)", appName: "Calendar",
                bundleIdentifier: nil, appIcon: "bell", appIconURL: nil, title: "Meeting", body: "Room \(index)",
                senderName: nil, previewText: nil, avatarURL: nil, timestamp: Date(), tapAction: nil)
        }
        notifications.recentNotifications = [meeting(1)]
        for module in [ModuleType.calendar, .notifications] {
            state.setModuleEnabled(module, enabled: true)
            state.presentFullExpandedModule(module)
            let viewport = IslandViewport(screen: IslandScreenGeometry(
                frame: NSRect(x: 0, y: 0, width: 1200, height: 180)))
            let page = viewport.layout(for: state).pageSize
            let host = NSHostingView(rootView: IslandContainerView(viewport: viewport).environmentObject(state))
            let window = NativeUI.offscreenWindow(host, size: CGSize(width: 900, height: 500))
            defer { window.close() }
            func pageScroll() -> NSScrollView? {
                NativeUI.nativeViews(in: host).compactMap { $0 as? NSScrollView }.first {
                    $0.contentView.bounds.size == page && ($0.documentView?.bounds.height ?? 0) > page.height
                }
            }
            try await NativeUI.waitFor("\(module) scrolls the complete page", in: host) { pageScroll() != nil }
            let scroll = try XCTUnwrap(pageScroll())
            let document = try XCTUnwrap(scroll.documentView)
            let lastButton: String
            if module == .notifications {
                let singleHeight = document.bounds.height
                notifications.recentNotifications = (1...6).map(meeting)
                try await NativeUI.waitFor("additional notifications grow the document", in: host) {
                    document.bounds.height > singleHeight + page.height
                }
                lastButton = L10n.text("Clear All")
            } else {
                let manager = CalendarManager.shared
                let lastDay = try XCTUnwrap(manager.calendar.range(of: .day, in: .month, for: manager.displayedMonthStart)?.last)
                let date = try XCTUnwrap(manager.calendar.date(byAdding: .day, value: lastDay - 1, to: manager.displayedMonthStart))
                lastButton = CalendarPresentation.formatted(date, template: "yMMMMdEEEE", timeZone: manager.calendar.timeZone)
            }
            try await NativeUI.waitFor("\(module) shows \(lastButton) at the end", in: host) {
                // Lazy rows refine the scroll extent as they enter the viewport.
                if scroll.contentView.bounds.maxY < document.bounds.maxY - 1 {
                    document.scroll(NSPoint(x: 0, y: document.bounds.maxY - page.height))
                    return false
                }
                let visible = window.convertToScreen(scroll.convert(scroll.contentView.frame, to: nil))
                return scroll.contentView.bounds.minY > 0 && NativeUI.elements(in: host).contains { element in
                    guard element.accessibilityRole?() == .button, element.accessibilityLabel?() == lastButton,
                          let frame = element.accessibilityFrame?() else { return false }
                    return !frame.isEmpty && visible.contains(frame)
                }
            }
        }
    }

    func testWideNotchFallsBackToInlineControlsAndAllStatesRespectTheDisplay() {
        withState { state, _, _ in
            let screen = IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: 800, height: 300),
                                              notch: NSRect(x: 240, y: 268, width: 320, height: 32))
            let viewport = IslandViewport(screen: screen)
            state.calendarEnabled = true
            state.showHUD(module: .calendar, autoDismiss: false)
            let summary = viewport.layout(for: state)
            XCTAssertEqual(summary.pageSize, CGSize(width: 340, height: 70))
            viewport.measureReadingArea([CGSize(width: 340, height: 100)], for: summary.selection, in: state)
            XCTAssertEqual(viewport.layout(for: state).pageSize.height, 100)
            state.open()
            state.shelfEnabled = true
            state.agentEnabled = true
            for tab: FullExpandedTab in [.home, .module(.builtIn(.shelf)), .module(.builtIn(.agent))] {
                state.selectFullExpandedTab(tab)
                let layout = viewport.layout(for: state)
                XCTAssertFalse(layout.hasFullExpandedShoulderBarSpace)
                XCTAssertEqual(layout.fullExpandedShoulderGapWidth, 340)
                XCTAssertEqual(layout.currentContentTopInset, 37)
                XCTAssertEqual(layout.pageSize.height, tab == .home ? 135 : 131)
                let frame = viewport.windowFrame(for: layout)
                XCTAssertEqual(frame.minY, 12)
                XCTAssertEqual(viewport.pointerRegion?.frame, frame)
                XCTAssertEqual(layout.windowSize(for: .compact), layout.size(for: .compact))
            }
        }
    }

    func testRemovedDisplayReleasesOnlyItsOwnMotionAndDrag() {
        withState { state, _, _ in
            let a = IslandViewport(screen: IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: 1200, height: 800)))
            let b = IslandViewport(screen: IslandScreenGeometry(frame: NSRect(x: -1100, y: 0, width: 1100, height: 600)))
            let compact = a.windowFrame(for: a.layout(for: state))
            a.renderedSize = a.layout(for: state).currentSize
            b.renderedSize = b.layout(for: state).currentSize
            state.open()
            a.renderedSize = a.layout(for: state).currentSize
            let opening = state.beginSurfaceMotion(owner: a.owner)
            XCTAssertTrue(b.hasPendingLayout(for: state))
            b.renderedSize = b.layout(for: state).currentSize
            let removed = state.beginSurfaceMotion(owner: b.owner)
            let reserved = a.windowFrame(for: a.layout(for: state), reserving: compact.size)
            _ = b.windowFrame(for: b.layout(for: state))
            state.dismiss()
            a.renderedSize = a.layout(for: state).currentSize
            let closing = state.beginSurfaceMotion(owner: a.owner)
            let reversing = a.windowFrame(for: a.layout(for: state), reserving: reserved.size)
            XCTAssertEqual(reversing, reserved)
            XCTAssertEqual(a.pointerRegion?.frame, reserved)
            XCTAssertTrue(b.hasPendingLayout(for: state))
            b.setActive(false, in: state)
            XCTAssertFalse(b.hasPendingLayout(for: state))
            XCTAssertFalse(a.hasPendingLayout(for: state))
            XCTAssertNil(b.pointerRegion)
            XCTAssertNil(b.shelfApproachFrame(for: b.layout(for: state), keepingPresentation: true))
            state.finishSurfaceMotion(owner: b.owner, token: removed)
            state.finishSurfaceMotion(owner: a.owner, token: opening)
            XCTAssertTrue(state.isSurfaceMotionActive)
            state.finishSurfaceMotion(owner: a.owner, token: closing)
            XCTAssertFalse(state.isSurfaceMotionActive)
            XCTAssertEqual(a.windowFrame(for: a.layout(for: state)), compact)
            XCTAssertEqual(a.pointerRegion?.frame, compact)

            b.setActive(true, in: state)
            state.beginShelfDragPresentation(owner: a.owner)
            state.beginShelfDragPresentation(owner: b.owner)
            b.setActive(false, in: state)
            XCTAssertTrue(state.isShelfDragActive)
            state.endShelfDragPresentation(owner: a.owner)
            XCTAssertFalse(state.isShelfDragActive)
        }
    }

    func testCollapseKeepsWindowMotionAliveUntilEveryCurrentOwnerCompletes() {
        let state = AppState(preferenceStore: UserDefaults(suiteName: "app.notchx.tests.motion." + UUID().uuidString)!)
        state.currentState = .fullExpanded
        let a = UUID(), b = UUID()
        let old = state.beginSurfaceMotion(owner: a), current = state.beginSurfaceMotion(owner: a), other = state.beginSurfaceMotion(owner: b)
        state.currentState = .compact
        XCTAssertTrue(state.isSurfaceMotionActive)
        state.finishSurfaceMotion(owner: a, token: old)
        XCTAssertTrue(state.isSurfaceMotionActive)
        state.finishSurfaceMotion(owner: a, token: current)
        XCTAssertTrue(state.isSurfaceMotionActive)
        state.finishSurfaceMotion(owner: b, token: other)
        XCTAssertFalse(state.isSurfaceMotionActive)
    }

    private func withState(_ body: (AppState, UserDefaults, String) throws -> Void) rethrows {
        let domain = "app.notchx.tests.presentation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        let state = AppState(preferenceStore: defaults)
        defer {
            state.cancelAutoDismiss()
            state.cancelFullExpandedDismiss()
            defaults.removePersistentDomain(forName: domain)
        }
        try body(state, defaults, domain)
    }

    private func withPlayingMedia(_ body: (AppState, NowPlayingManager, ModulePresentationBridge) -> Void) {
        let media = NowPlayingManager.shared
        let previous = (media.title, media.sourceName, media.isPlaying, media.providerStatus,
                        media.duration, media.elapsedTime)
        defer {
            (media.title, media.sourceName, media.isPlaying, media.providerStatus,
             media.duration, media.elapsedTime) = previous
        }
        media.title = "Current track"
        media.sourceName = "Test player"
        media.isPlaying = true
        media.providerStatus = .playing("Test player")
        media.duration = 300
        media.elapsedTime = 60
        withState { state, _, _ in
            let bridge = ModulePresentationBridge(state: state, calendarAccessDidChange: {})
            defer { bridge.stop() }
            bridge.reconcile()
            body(state, media, bridge)
        }
    }

    func testProgressIsLocalAndTrackIdentityReachesTheIsland() async throws {
        let domain = "app.notchx.tests.playback.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        let media = NowPlayingManager.shared
        let previous = (media.title, media.isPlaying, media.providerStatus, media.elapsedTime)
        let bridge = ModulePresentationBridge(state: state, calendarAccessDidChange: {})
        defer {
            bridge.stop()
            (media.title, media.isPlaying, media.providerStatus, media.elapsedTime) = previous
        }
        let viewport = IslandViewport()
        media.title = "First"
        media.isPlaying = true
        media.providerStatus = .playing("Fixture")
        media.elapsedTime = 60
        bridge.reconcile()
        XCTAssertEqual(viewport.layout(for: state).compactModule, .builtIn(.nowPlaying))
        var changes = 0
        let observation = state.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        for _ in 1...5 {
            media.elapsedTime += 1
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(changes, 0)
        let firstTrack = state.playbackArtworkTrackID
        media.title = "Second"
        try await NativeUI.waitFor("artwork identity refresh") { state.playbackArtworkTrackID != firstTrack }
        XCTAssertEqual(state.playbackArtworkTrackID, media.presentationTrackID)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(viewport.layout(for: state).compactModule, .builtIn(.nowPlaying))
        media.providerStatus = .unavailable("Fixture")
        try await NativeUI.waitFor("player withdrawn") { viewport.layout(for: state).compactModule == .builtIn(.battery) }
    }

    func testActivityOrderAppliesImmediatelyAcrossRestoreUndoAndPauseRetention() throws {
        try withState { state, defaults, domain in
            let scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
            let media = try playingTrackFixture(scheduler: scheduler)
            let bridge = ModulePresentationBridge(state: state, music: { media }, calendarAccessDidChange: {})
            defer {
                bridge.stop()
                media.setEnabled(false)
                scheduler.shutdown()
            }
            bridge.reconcile()
            state.setKeepAwakeActive(true)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
            state.moveModule(.tools, to: .nowPlaying)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.tools))
            let restore = SettingsRestoreSession(defaults: defaults, domainName: domain, appState: state)
            restore.restoreGroup(.moduleOrder)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
            restore.undo(.moduleOrder)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.tools))
            state.moveModule(.nowPlaying, to: .tools)
            media.isPlaying = false
            media.providerStatus = .paused("Test player")
            bridge.reconcile()
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.tools))
            state.setKeepAwakeActive(false)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
            state.compactMusicEnabled = false
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.battery))
        }
    }

    func testPressAndEarlyExitCancelHoverBeforeOpeningTools() async throws {
        let domain = "app.notchx.tests.hover.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let state = AppState(preferenceStore: defaults)
        defer {
            state.cancelHoverActivation()
            state.endCompactControlInteraction()
            state.cancelFullExpandedDismiss()
            defaults.removePersistentDomain(forName: domain)
        }
        state.hoverExpandDelay = 0.01
        state.setKeepAwakeActive(true)
        state.handleHoverChange(true)
        state.handleHoverChange(false)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(state.currentState, .compact)
        state.handleHoverChange(true)
        state.beginIslandPress()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(state.currentState, .compact)
        state.handlePointerSample(hovering: false, moved: true, leftButtonDown: false)
        state.handleHoverChange(true)
        try await NativeUI.waitFor("hover opens the displayed activity") { state.currentState == .fullExpanded }
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.tools)))
    }

    func testPointerKeepsTheVisibleActivityAndCancelsDisabledPress() {
        withPlayingMedia { state, _, _ in
            state.moveModule(.tools, to: .nowPlaying)
            state.handleHoverChange(true)
            state.setKeepAwakeActive(true)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
            state.handleSurfaceTap()
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.nowPlaying)))
            state.handleHoverChange(false)
            state.dismiss()
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.tools))
            state.handlePointerSample(hovering: true, moved: true, leftButtonDown: true)
            state.toolsEnabled = false
            state.activateIslandEntry(tapped: .tools)
            state.handleSurfaceTap()
            XCTAssertEqual(state.currentState, .compact)
            state.handlePointerSample(hovering: false, moved: true, leftButtonDown: false)
            state.handleSurfaceTap()
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.nowPlaying)))
        }
    }

    func testIdleInformationOpensDetailsButHoverOpensHomeAndDisabledAlertsAllowManualVolume() {
        withState { state, _, _ in
            for idle in [IslandIdleContent.weather, .battery, .calendar] {
                guard let module = idle.module else { return XCTFail("Expected an information module") }
                state.presentationPreferences.idleContent = idle
                state.handleHorizontalSwipe(forward: true)
                XCTAssertEqual(state.currentState, .compact)
                state.activateIslandEntry()
                XCTAssertEqual(state.fullExpandedSelectedTab, .home)
                state.dismiss()
                state.activateIslandEntry(tapped: module)
                XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(module)))
                state.dismiss()
            }
            state.presentationPreferences[.volume].enabled = false
            state.presentEvent(.volume)
            XCTAssertEqual(state.currentState, .compact)
            XCTAssertTrue(state.enabledModulesInOrder.contains(.volumeHUD))
            XCTAssertTrue(state.enabledModulesInOrder.contains(.battery))
            XCTAssertFalse(state.availableModules.contains(.builtIn(.volumeHUD)))
            state.open()
            state.selectFullExpandedTab(.module(.builtIn(.volumeHUD)))
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.volumeHUD)))
            for module in state.enabledModulesInOrder { state.setModuleEnabled(module, enabled: false) }
            XCTAssertTrue(state.enabledModulesInOrder.isEmpty)
            XCTAssertEqual(state.fullExpandedSelectedTab, .home)
            state.dismiss()
            XCTAssertNil(state.compactPresentationModule)
        }
    }

    func testCompactMusicPreferenceDoesNotDisableManualPlaybackOrStealOpenPages() {
        withPlayingMedia { state, _, _ in
            state.compactMusicEnabled = false
            XCTAssertFalse(state.modulePreferenceStore.bool(forKey: SettingsDefaults.NowPlaying.compactMusic.key))
            state.setActiveModule(.nowPlaying)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.battery))
            state.presentNowPlaying()
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.nowPlaying)))
            state.selectFullExpandedTab(.module(.builtIn(.shelf)))
            state.setActiveModule(.nowPlaying)
            XCTAssertEqual(state.activeModule, .builtIn(.shelf))
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.shelf)))
            state.dismiss()
            state.compactMusicEnabled = true
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
            state.currentState = .expanded
            state.setActiveModule(.calendar, userInitiated: true)
            state.setActiveModule(.nowPlaying)
            XCTAssertEqual(state.activeModule, .builtIn(.calendar))
        }
    }

    func testClosingShelfReturnsToCurrentMusicAndNextOpenStartsAtHome() {
        withPlayingMedia { state, media, bridge in
            state.currentState = .fullExpanded
            state.selectFullExpandedTab(.module(.builtIn(.shelf)))
            state.dismiss()
            XCTAssertNil(state.activeModule)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
            state.open()
            XCTAssertEqual(state.fullExpandedSelectedTab, .home)
            state.dismiss()
            media.isPlaying = false
            // An unavailable player yields immediately, regardless of the
            // user's separate pause-retention preference.
            media.providerStatus = .unavailable("Test player")
            bridge.reconcile()
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.battery))
            state.batteryEnabled = false
            XCTAssertNil(state.compactPresentationModule)
        }
    }

    func testStaleMediaYieldsButTimelineEndDoesNotOverrideSourcePlaybackState() {
        withPlayingMedia { state, media, bridge in
            state.setActiveModule(.nowPlaying)
            for status in [NowPlayingProviderStatus.stale("Test player"), .unavailable("Test player"), .paused("Test player")] {
                media.providerStatus = status
                bridge.reconcile()
                XCTAssertEqual(state.compactPresentationModule, .builtIn(.battery))
            }
            media.providerStatus = .paused("Test player")
            XCTAssertNil(media.playbackStatusDescription)
            media.providerStatus = .stale("Test player")
            XCTAssertFalse(media.canControlPlayback)
            XCTAssertNotNil(media.playbackStatusDescription)
            media.providerStatus = .playing("Test player")
            bridge.reconcile()
            media.elapsedTime = media.duration
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
            media.elapsedTime = 0
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
        }
    }

    func testClosingPreservesHeldActivityAndDoesNotInterruptLockedOrDraggingContent() {
        withPlayingMedia { state, _, _ in
            state.teleprompterEnabled = true
            state.holdPresentation(for: .builtIn(.teleprompter))
            state.setActiveModule(.teleprompter, userInitiated: true)
            state.dismiss()
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.teleprompter))
            state.open()
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.teleprompter)))
            state.releasePresentationHold(for: .builtIn(.teleprompter))
            state.selectFullExpandedTab(.module(.builtIn(.shelf)))
            state.lockFullExpandedInPlace = true
            state.dismiss()
            XCTAssertEqual(state.currentState, .fullExpanded)
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.shelf)))
            state.lockFullExpandedInPlace = false
            let interaction = state.beginControlInteraction()
            state.dismiss()
            XCTAssertEqual(state.currentState, .fullExpanded)
            state.endControlInteraction(interaction)
            state.dismiss()
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
        }
    }

    func testCompactCyclingOpensTemporaryBrowseInsteadOfPinningModule() {
        withState { state, _, _ in
            state.cycleModule(forward: true)
            XCTAssertEqual(state.currentState, .expanded)
            XCTAssertNotNil(state.activeModule)
            state.dismiss()
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.battery))
        }
    }

    func testReleasingHeldActivityInvalidatesTheCompactViewImmediately() {
        withPlayingMedia { state, _, _ in
            state.holdPresentation(for: .builtIn(.teleprompter))
            var changes = 0
            let observation = state.objectWillChange.sink { changes += 1 }
            defer { observation.cancel() }
            state.releasePresentationHold(for: .builtIn(.teleprompter))
            XCTAssertGreaterThan(changes, 0)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.nowPlaying))
        }
    }

    func testTransientEventsReturnToIdleInsteadOfRememberingBrowsedModule() {
        withState { state, _, _ in
            state.setActiveModule(.calendar, userInitiated: true)
            state.showHUD(module: .volumeHUD)
            state.showHUD(module: .volumeHUD)
            state.showHUD(module: .battery)
            XCTAssertEqual(state.activeModule, .builtIn(.battery))
            state.dismiss()
            XCTAssertEqual(state.currentState, .compact)
            XCTAssertNil(state.activeModule)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.battery))
        }
    }

    func testLatestTimeoutWinsAndManualSelectionCancelsPendingDismissal() async throws {
        let domain = "app.notchx.tests.timer.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        let state = AppState(preferenceStore: defaults)
        defer {
            state.cancelAutoDismiss()
            defaults.removePersistentDomain(forName: domain)
        }
        state.setActiveModule(.weather)
        state.showHUD(module: .volumeHUD, autoDismissDelay: 0.03)
        state.showHUD(module: .battery, autoDismissDelay: 0.3)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(state.currentState, .expanded)
        XCTAssertEqual(state.activeModule, .builtIn(.battery))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(state.currentState, .compact)
        XCTAssertNil(state.activeModule)
        state.showHUD(module: .volumeHUD, autoDismissDelay: 0.03)
        state.setActiveModule(.calendar, userInitiated: true)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(state.currentState, .expanded)
        XCTAssertEqual(state.activeModule, .builtIn(.calendar))
    }

    func testSliderInteractionDefersTimeoutEvenOutsideWindow() async throws {
        let domain = "app.notchx.tests.drag.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        let state = AppState(preferenceStore: defaults)
        defer {
            state.cancelAutoDismiss()
            defaults.removePersistentDomain(forName: domain)
        }
        state.setActiveModule(.weather)
        state.showHUD(module: .volumeHUD, autoDismissDelay: 0.03)
        let interaction = state.beginControlInteraction()
        state.handleHoverChange(false)
        state.showHUD(module: .volumeHUD, autoDismissDelay: 0.03)
        state.showHUD(module: .battery)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(state.currentState, .expanded)
        XCTAssertEqual(state.activeModule, .builtIn(.volumeHUD))
        state.endControlInteraction(interaction)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(state.currentState, .compact)
        XCTAssertNil(state.activeModule)
    }

    func testTransientWithoutPreviousContentClearsAndSkipsDisabledReturnTarget() {
        withState { state, _, _ in
            state.showHUD(module: .volumeHUD)
            state.dismiss()
            XCTAssertNil(state.activeModule)
            state.setActiveModule(.weather)
            state.showHUD(module: .volumeHUD)
            state.weatherEnabled = false
            state.dismiss()
            XCTAssertNil(state.activeModule)
        }
    }

    func testWithdrawingAPressedHUDCancelsTheClickOnTheUnderlyingPage() {
        withState { state, _, _ in
            state.setActiveModule(.calendar)
            state.showHUD(module: .volumeHUD)
            state.handlePointerSample(hovering: true, moved: true, leftButtonDown: true)
            state.volumeHUDEnabled = false
            XCTAssertEqual(state.activeModule, .builtIn(.calendar))
            state.handleSurfaceTap()
            XCTAssertEqual(state.currentState, .expanded)
            state.handlePointerSample(hovering: true, moved: false, leftButtonDown: false)
            state.handleSurfaceTap()
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.calendar)))
        }
    }

    func testDisablingTransientRestoresUnderlyingModule() {
        withState { state, _, _ in
            state.setActiveModule(.calendar)
            state.showHUD(module: .volumeHUD)
            state.volumeHUDEnabled = false
            state.reconcileEnabledModules()
            XCTAssertEqual(state.activeModule, .builtIn(.calendar))
        }
    }

    func testMediaUpdatesDoNotReplaceHUDAndUserSelectionSupersedesReturnTarget() {
        withState { state, _, _ in
            state.setActiveModule(.weather)
            state.showHUD(module: .volumeHUD)
            state.setActiveModule(.nowPlaying)
            XCTAssertEqual(state.activeModule, .builtIn(.volumeHUD))
            state.dismiss()
            XCTAssertNil(state.activeModule)
            state.showHUD(module: .volumeHUD)
            state.setActiveModule(.calendar, userInitiated: true)
            state.dismiss()
            XCTAssertNil(state.activeModule)
        }
    }

    func testEventsCannotInterruptHeldActivityOrOpenWorkspace() {
        withState { state, _, _ in
            state.setActiveModule(.calendar)
            state.holdPresentation(for: .builtIn(.calendar))
            state.showHUD(module: .volumeHUD)
            XCTAssertEqual(state.activeModule, .builtIn(.calendar))
            state.releasePresentationHold(for: .builtIn(.calendar))
            state.currentState = .fullExpanded
            state.showHUD(module: .battery)
            XCTAssertEqual(state.activeModule, .builtIn(.calendar))
            XCTAssertEqual(state.currentState, .fullExpanded)
        }
    }

    func testHomeMusicVisibilityFollowsConfiguredEnabledPanels() {
        withState { state, defaults, _ in
            state.open()
            XCTAssertTrue(state.activityState.isVisible(.builtIn(.nowPlaying)))
            state.setHomePanel(.none, for: .leading)
            XCTAssertEqual(defaults.string(forKey: "home.leadingPanel"), "none")
            XCTAssertFalse(state.activityState.isVisible(.builtIn(.nowPlaying)))
            defaults.set("nowPlaying", forKey: "home.centerPanel")
            defaults.set("nowPlaying", forKey: "home.trailingPanel")
            state.reloadModulePreferences()
            XCTAssertEqual(state.homePanels, [.nowPlaying])
            XCTAssertTrue(state.activityState.isVisible(.builtIn(.nowPlaying)))
            state.nowPlayingEnabled = false
            XCTAssertFalse(state.activityState.isVisible(.builtIn(.nowPlaying)))
            defaults.set(true, forKey: "module.nowPlaying.enabled")
            state.reloadModulePreferences()
            XCTAssertEqual(state.homePanels, [.nowPlaying])
            state.selectFullExpandedTab(.module(.builtIn(.calendar)))
            XCTAssertFalse(state.activityState.isVisible(.builtIn(.nowPlaying)))
        }
    }

    func testPlaybackPageHasANavigationEntryAndSharesPresentationLifecycle() {
        withState { state, _, _ in
            XCTAssertTrue(state.fullExpandedTabs.contains(.module(.builtIn(.nowPlaying))))
            XCTAssertTrue(state.canPresentFullExpandedModule(.builtIn(.nowPlaying)))
            state.presentNowPlaying()
            XCTAssertEqual(state.currentState, .fullExpanded)
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.nowPlaying)))
            XCTAssertTrue(state.activityState.isVisible(.builtIn(.nowPlaying)))
            state.showHomeTab()
            XCTAssertEqual(state.fullExpandedSelectedTab, .home)
            state.nowPlayingEnabled = false
            state.reconcileEnabledModules()
            state.presentNowPlaying()
            XCTAssertEqual(state.fullExpandedSelectedTab, .home)
            XCTAssertFalse(state.fullExpandedTabs.contains(.module(.builtIn(.nowPlaying))))
        }
    }

    func testExplicitNavigationWorksImmediatelyAfterOpeningPlayback() {
        withState { state, _, _ in
            state.presentNowPlaying()
            XCTAssertFalse(state.canHandleIslandSurfaceGesture)
            for target: FullExpandedTab in [.home, .module(.builtIn(.nowPlaying)), .module(.builtIn(.shelf)), .home] {
                state.selectFullExpandedTab(target)
                XCTAssertEqual(state.fullExpandedSelectedTab, target)
                XCTAssertEqual(state.currentState, .fullExpanded)
            }
        }
    }

    func testScrollKeepsItsLocalOwnerAndOnlyNavigatesOncePerSwipe() {
        let regions = IslandGestureRegions()
        regions.frames = [CGRect(x: 0, y: 0, width: 100, height: 44)]
        let outside = CGPoint(x: 150, y: 20)
        var scroll = IslandScrollGesture()
        func input(_ phase: NSEvent.Phase, at time: TimeInterval, point: CGPoint = outside,
                   momentum: NSEvent.Phase = [], dy: CGFloat = 0) -> SwipeDirection? {
            scroll.consume(phase: phase, momentum: momentum, timestamp: time, dx: -12, dy: dy, canNavigate: true) {
                regions.ownsSurface(at: point)
            }
        }
        XCTAssertNil(input(.began, at: 1, point: CGPoint(x: 15, y: 10)))
        XCTAssertNil(input(.changed, at: 1.5))
        XCTAssertNil(input(.changed, at: 1.6))
        XCTAssertNil(input(.began, at: 2))
        XCTAssertEqual(input(.changed, at: 2.1), .left)
        XCTAssertNil(input(.changed, at: 2.6))
        XCTAssertNil(input(.changed, at: 2.7))
        XCTAssertNil(input([], at: 3.2, momentum: .began))
        XCTAssertNil(input([], at: 3.3, momentum: .changed))
        XCTAssertNil(input(.began, at: 4, dy: 30))
        XCTAssertNil(input(.changed, at: 4.1))
        XCTAssertNil(input(.began, at: 5))
        scroll.cancel()
        XCTAssertNil(input(.changed, at: 5.1))
        XCTAssertNil(input([], at: 6))
        XCTAssertEqual(input([], at: 6.1), .left)
    }

    func testScrubbingBlocksSurfaceGesturesAndDismissal() {
        withState { state, _, _ in
            state.currentState = .fullExpanded
            let interaction = state.beginControlInteraction()
            XCTAssertFalse(state.canHandleIslandSurfaceGesture)
            state.handleHorizontalSwipe(forward: true)
            XCTAssertEqual(state.fullExpandedSelectedTab, .home)
            state.dismiss()
            XCTAssertEqual(state.currentState, .fullExpanded)
            state.endControlInteraction(interaction)
            state.beginCompactControlInteraction(timeout: 0.25)
            XCTAssertFalse(state.canHandleIslandSurfaceGesture)
        }
    }

    func testModuleOrderPersistsAndRestoreUndoDoesNotChangeSelectionOrEnablement() {
        withState { state, defaults, domain in
            state.agentEnabled = false
            state.setHomePanel(.weather, for: .leading)
            state.setHomePanel(.nowPlaying, for: .trailing)
            state.compactMusicEnabled = false
            state.hideSideSlots = true
            state.handleSurfaceTap()
            XCTAssertEqual(state.fullExpandedSelectedTab, .home)
            XCTAssertTrue(state.activityState.isVisible(.builtIn(.nowPlaying)))
            state.presentNowPlaying()
            XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.nowPlaying)))
            state.endCompactControlInteraction()
            state.dismiss()
            state.setActiveModule(.calendar, userInitiated: true)
            state.moveModule(.weather, to: .nowPlaying)
            let reordered = state.orderedModules
            XCTAssertEqual(reordered.first, .weather)
            XCTAssertEqual(AppState(preferenceStore: defaults).orderedModules, reordered)
            XCTAssertEqual(state.availableModules.first, .builtIn(.weather))
            XCTAssertEqual(state.fullExpandedTabs[1], .module(.builtIn(.weather)))
            let session = SettingsRestoreSession(defaults: defaults, domainName: domain, appState: state)
            session.requestModuleRestore(.nowPlaying)
            session.cancelModuleRestore()
            XCTAssertFalse(state.compactMusicEnabled)
            session.requestModuleRestore(.nowPlaying)
            session.confirmModuleRestore()
            XCTAssertTrue(state.compactMusicEnabled)
            XCTAssertEqual(state.orderedModules, reordered)
            session.restoreGroup(.moduleOrder)
            XCTAssertEqual(state.orderedModules, ModuleType.allCases)
            session.undo(.moduleOrder)
            XCTAssertEqual(state.orderedModules, reordered)
            XCTAssertEqual(state.homePanels, [.weather, .calendar, .nowPlaying])
            XCTAssertTrue(state.compactMusicEnabled)
            XCTAssertTrue(state.hideSideSlots)
            XCTAssertFalse(state.agentEnabled)
            XCTAssertEqual(state.compactPresentationModule, .builtIn(.calendar))
            session.restoreGroup(.moduleOrder)
            state.moveModule(.calendar, by: -1)
            session.discardUndoIfChanged(.moduleOrder)
            XCTAssertFalse(session.canUndo(.moduleOrder))
        }
    }

    func testInvalidOrOutdatedModuleOrderKeepsEveryKnownModuleExactlyOnce() {
        let modules = ModuleOrder.resolve("weather,removed,weather,calendar")
        XCTAssertEqual(Array(modules.prefix(2)), [.weather, .calendar])
        XCTAssertEqual(Set(modules), Set(ModuleType.allCases))
        XCTAssertEqual(modules.count, ModuleType.allCases.count)
    }
}

final class PlaybackPositionTests: XCTestCase {
    func testCachedTrackExpiresAndCannotBePresentedAsLiveOrControllable() {
        let capturedAt = Date(timeIntervalSince1970: 1000)
        let snapshot = NowPlayingSnapshot(
            providerID: "mediaRemoteAdapter", title: "Previous track", artist: "Artist", album: "Album",
            duration: 300, elapsedTime: 20, playbackRate: 1, isPlaying: true,
            sourceName: "Test player", bundleIdentifier: "test.player", albumArtist: "",
            artworkURL: nil, trackIdentifier: "track", isLocalFile: false, browserTabURL: "", capturedAt: capturedAt
        )
        XCTAssertTrue(snapshot.canRetainAsHistory(at: capturedAt.addingTimeInterval(599)))
        XCTAssertFalse(snapshot.canRetainAsHistory(at: capturedAt.addingTimeInterval(600)))
        XCTAssertFalse(snapshot.canRetainAsHistory(at: capturedAt.addingTimeInterval(-1)))
        let disconnected = NowPlayingProviderStatus.stale(snapshot.sourceName)
        XCTAssertFalse(disconnected.isLivePlayback)
        XCTAssertFalse(disconnected.canControlPlayback)
        XCTAssertTrue(NowPlayingProviderStatus.paused(snapshot.sourceName).canControlPlayback)
    }
    func testPositionCatchesUpAfterHiddenTimeAndHonorsSlowPlayback() {
        let start = Date(timeIntervalSince1970: 100)
        let position = PlaybackPosition(elapsed: 20, capturedAt: start, duration: 300, rate: 0.5, isPlaying: true)
        XCTAssertEqual(position.elapsed(at: start.addingTimeInterval(120)), 80)
        XCTAssertEqual(position.elapsed(at: start.addingTimeInterval(-10)), 20)
    }

    func testPauseSeekTrackChangeAndEndAreAnchoredToLatestSourcePosition() {
        let start = Date(timeIntervalSince1970: 100)
        let later = start.addingTimeInterval(10)
        let paused = PlaybackPosition(elapsed: 40, capturedAt: start, duration: 300, rate: 1, isPlaying: false)
        XCTAssertEqual(paused.elapsed(at: later), 40)
        let sought = PlaybackPosition(elapsed: 200, capturedAt: later, duration: 300, rate: 2, isPlaying: true)
        XCTAssertEqual(sought.elapsed(at: later.addingTimeInterval(60)), 300)
        let nextTrack = PlaybackPosition(elapsed: 0, capturedAt: later, duration: 100, rate: 1, isPlaying: true)
        XCTAssertEqual(nextTrack.elapsed(at: later.addingTimeInterval(2)), 2)
        let unknownDuration = PlaybackPosition(elapsed: 40, capturedAt: start, duration: 0, rate: 1, isPlaying: true)
        XCTAssertEqual(unknownDuration.elapsed(at: later), 0)
    }
}

final class SettingsPermissionReturnTests: XCTestCase {
    func testAuthorizationReturnSurvivesRestartAndIsConsumedOnce() {
        let domain = "app.notchx.tests.permission.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let now = Date(timeIntervalSince1970: 100)
        SettingsPermissionReturn(defaults: defaults).begin(pane: .module(.calendar), now: now)
        let reopened = SettingsPermissionReturn(defaults: defaults)
        XCTAssertEqual(reopened.take(now: now.addingTimeInterval(30)), .module(.calendar))
        XCTAssertNil(reopened.take(now: now.addingTimeInterval(31)))
    }

    func testExplicitCloseAndExpiredRequestDoNotReopenSettings() {
        let domain = "app.notchx.tests.permission.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let session = SettingsPermissionReturn(defaults: defaults)
        let now = Date(timeIntervalSince1970: 100)
        session.begin(pane: .general, now: now)
        session.cancel()
        XCTAssertNil(session.take(now: now))
        session.begin(pane: .module(.teleprompter), now: now)
        XCTAssertNil(session.take(now: now.addingTimeInterval(601)))
        XCTAssertNil(session.take(now: now))
    }
}

@MainActor
final class MusicLayoutTests: XCTestCase {
    func testMusicFitsHomeAndDetailBudgetsAcrossStatesAndLanguages() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("build/verification/music-layout")
        if NativeUI.captureImages {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        let domain = "app.notchx.tests.music-layout." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults)
        state.open()
        let cover = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.orange.setFill()
            rect.fill()
            return true
        }
        for language in ["zh-Hans", "en"] {
            let chinese = language == "zh-Hans"
            let title = chinese ? "梦醒时分（现场演唱会特别版本）很长的歌曲名称" : "A very long live recording title that must remain on one line"
            let subtitles = chinese
                ? ["梁静茹 • 理性与感性作品音乐会 LIVE", "梁静茹 • 理性与感性作品音乐会 LIVE", "播放器 最近播放", "播放器 不可用"]
                : ["Artist • Live concert album", "Artist • Live concert album", "Player last played", "Player unavailable"]
            for (index, subtitle) in subtitles.enumerated() {
                let data = HomeMusicPresentation(title: title, subtitle: subtitle,
                    isPlaying: index == 0, canControlPlayback: index < 2, progress: 60.0 / 230,
                    elapsedText: index == 3 ? "—:—" : "1:00", durationText: "3:50",
                    albumArt: index < 2 ? cover : nil, duration: 230, canSeek: index < 2, isSeeking: index == 1, trackID: "fixture-track",
                    sourceName: chinese ? "网易云音乐" : "NetEase Cloud Music", canOpenPlayer: true,
                    shuffleMode: .tracks, repeatMode: .playlist, canChangeMode: index < 2)
                for detailed in [false, true] {
                    state.selectFullExpandedTab(detailed ? .module(.builtIn(.nowPlaying)) : .home)
                    let viewport = IslandViewport()
                    let layout = viewport.layout(for: state)
                    let width = detailed ? layout.pageWidth : HomePanel.nowPlaying.minimumWidth
                    let panel = HomeNowPlayingContent(data: data, isDetailed: detailed, availableWidth: width)
                        .environmentObject(state)
                        .environment(\.locale, Locale(identifier: language))
                        .environment(\.colorScheme, .dark)
                        .frame(width: width)
                    let required = NSHostingView(rootView: panel).fittingSize.height
                    let page = IslandReadingArea { panel }
                        .modifier(IslandPageLayout(layout: layout))
                        .environmentObject(viewport).environmentObject(state)
                    let host = NSHostingView(rootView: page)
                    let window = NativeUI.offscreenWindow(host, size: layout.pageSize)
                    defer { window.close() }
                    try await NativeUI.waitFor("music page measurement", in: host) {
                        viewport.layout(for: state).readingSize != nil
                    }
                    let height = viewport.layout(for: state).pageSize.height
                    XCTAssertLessThanOrEqual(required, height, "\(language) status=\(index) width=\(width)")
                    guard NativeUI.captureImages else { continue }
                    let renderer = ImageRenderer(content: panel.frame(height: height, alignment: .top).clipped().padding(8).background(Color.black))
                    renderer.scale = 2
                    let image = try XCTUnwrap(renderer.nsImage)
                    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation)))
                    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: root.appendingPathComponent("\(language)-\(index)-\(Int(width)).png"))
                }
            }
        }
    }
}
