import XCTest
@testable import NotchX

@MainActor
final class PreferenceCompatibilityTests: XCTestCase {
    func testExistingHomeShelfAndReadingDataSurviveRestoreAndRelaunch() throws {
        let domain = "app.notchx.tests.upgrade.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let oldDirectory = root.appendingPathComponent("SuperIsland/ShelfImages")
        try FileManager.default.createDirectory(at: oldDirectory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: root)
        }

        let original = oldDirectory.appendingPathComponent("original.png")
        let contents = Data("old attachment".utf8)
        try contents.write(to: original)
        let oldItem = ["kind": "image", "displayName": "original.png", "path": original.path]
        defaults.set(try JSONSerialization.data(withJSONObject: [oldItem]), forKey: "module.shelf.items")
        defaults.set("weather,removed,calendar,weather", forKey: "modules.displayOrder")
        defaults.set(true, forKey: "general.hideSideSlots")
        defaults.set(false, forKey: "module.volumeHUD.enabled")
        defaults.set(["headset"], forKey: "connectivity.ignoredDeviceIDs")
        let city = WeatherCity(name: "Tokyo", latitude: 35.7, longitude: 139.7)
        defaults.set(try JSONEncoder().encode(city), forKey: WeatherCity.defaultsKey)
        defaults.set("weather", forKey: "home.leadingPanel")
        defaults.set("nowPlaying", forKey: "home.trailingPanel")
        let script = "Heading\n第二段"
        defaults.set(script, forKey: "teleprompter.script")
        defaults.set("unpublished draft", forKey: "teleprompter.draft")
        defaults.set(script, forKey: "teleprompter.readingPosition.script")
        defaults.set(Data(#"{"displayOffset":8,"progress":0.5}"#.utf8), forKey: "teleprompter.readingPosition")

        let state = AppState(preferenceStore: defaults, preferenceDomainName: domain)
        let order = state.orderedModules
        XCTAssertEqual(order.prefix(2), [.weather, .calendar])
        XCTAssertEqual(state.homePanels, [.weather, .calendar, .nowPlaying])
        XCTAssertNil(defaults.object(forKey: "home.centerPanel"))
        let restore = SettingsRestoreSession(appState: state)
        restore.restoreGroup(.moduleOrder)
        restore.undo(.moduleOrder)
        let managed = root.appendingPathComponent("NotchX/ShelfFiles")
        let shelf = ShelfStore(preferences: defaults, managedRoot: managed, appState: state)
        let item = try XCTUnwrap(shelf.items.first)
        XCTAssertEqual(item.ownership, .reference)
        shelf.togglePinned(item)

        let reopened = try XCTUnwrap(UserDefaults(suiteName: domain))
        let next = AppState(preferenceStore: reopened, preferenceDomainName: domain)
        XCTAssertEqual(next.orderedModules, order)
        XCTAssertTrue(next.hideSideSlots)
        XCTAssertFalse(next.volumeHUDEnabled)
        XCTAssertTrue(next.presentationPreferences[ignoringBluetooth: "headset"])
        let weather = WeatherManager(preferenceStore: reopened, locationManager: WeatherLocationProbe())
        XCTAssertEqual(weather.selectedCity?.name, city.name)
        XCTAssertEqual(next.homePanels, [.weather, .calendar, .nowPlaying])
        XCTAssertNil(reopened.object(forKey: "home.centerPanel"))
        XCTAssertNil(reopened.object(forKey: "module.agent.enabled"))
        let exports = ShelfExportCoordinator(cache: ShelfExportCache(root: root.appendingPathComponent("exports")))
        let restored = ShelfStore(preferences: reopened, managedRoot: managed, exports: exports, appState: next)
        restored.setEnabled(true)
        defer { restored.setEnabled(false) }
        let reference = try XCTUnwrap(restored.items.first)
        XCTAssertTrue(reference.isPinned)
        XCTAssertEqual(reference.id, item.id)
        XCTAssertEqual(reference.ownership, .reference)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(reference.resolvedFileURL)), contents)
        restored.remove(reference)
        XCTAssertTrue(restored.items.isEmpty)
        XCTAssertEqual(try Data(contentsOf: original), contents)

        let prompter = TeleprompterManager(preferences: reopened, appState: next)
        XCTAssertEqual(prompter.scriptText, script)
        XCTAssertEqual(TeleprompterSessionStore(preferences: reopened).draft, "unpublished draft")
        XCTAssertEqual(prompter.pendingResumePosition?.displayOffset, 8)
        prompter.resumeSavedPosition()
        XCTAssertEqual(prompter.seekRequest.progress, 0.5)
        XCTAssertFalse(prompter.isPlaying)
        XCTAssertFalse(prompter.speechRecognizer.isListening)
    }

    func testDirectoryMigrationFallsBackOnFailureAndCopiesOnceWhenAvailable() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let original = root.appendingPathComponent("SuperIsland/Fixtures", isDirectory: true)
        let target = root.appendingPathComponent("NotchX/Fixtures", isDirectory: true)
        try files.createDirectory(at: original, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let data = Data("legacy".utf8)
        try data.write(to: original.appendingPathComponent("item"))
        let unrelated = Data("existing file".utf8)
        let blockedParent = root.appendingPathComponent("NotchX")
        try unrelated.write(to: blockedParent)
        XCTAssertEqual(NativeStoragePaths.directory(in: root, component: "Fixtures"), original)
        XCTAssertEqual(try Data(contentsOf: blockedParent), unrelated)
        try files.removeItem(at: blockedParent)

        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let collision = target.deletingLastPathComponent().appendingPathComponent("Fixtures")
        try unrelated.write(to: collision)
        XCTAssertEqual(NativeStoragePaths.directory(in: root, component: "Fixtures"), original)
        XCTAssertEqual(try Data(contentsOf: collision), unrelated)
        try files.removeItem(at: collision)

        XCTAssertEqual(NativeStoragePaths.directory(in: root, component: "Fixtures"), target)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("item")), data)
        try Data("updated".utf8).write(to: target.appendingPathComponent("item"))
        let reopened = NativeStoragePaths.directory(in: root, component: "Fixtures")
        XCTAssertEqual(try Data(contentsOf: reopened.appendingPathComponent("item")), Data("updated".utf8))
        XCTAssertEqual(try Data(contentsOf: original.appendingPathComponent("item")), data)
    }
}
