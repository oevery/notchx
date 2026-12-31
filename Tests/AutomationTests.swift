import Combine
import Darwin
import JavaScriptCore
import SwiftUI
import XCTest
@testable import NotchX

@MainActor
final class AutomationTests: XCTestCase {
    private func networkRule(_ name: String = "Office") -> AutomationRule {
        AutomationRule(name: name, wifi: "Wi-Fi", outputUID: "speaker", outputName: "Speaker", volume: 20)
    }

    private func snapshot(_ matches: [UUID], unknown: [UUID] = []) -> AutomationSnapshot {
        AutomationSnapshot(version: 1, session: UUID(), revision: 1, sequence: 1,
                           matched: matches, unknown: unknown, devices: [], power: nil)
    }

    func testCatalogPreservesStorageAndDetectsOnlyMeaningfulChanges() throws {
        let domain = "app.notchx.tests.catalog.\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { store.removePersistentDomain(forName: domain) }
        store.set("weather,calendar,missing,calendar", forKey: ModuleOrder.key)
        store.set(false, forKey: "module.volumeHUD.enabled")
        let config = ModuleConfiguration(defaults: store)
        XCTAssertEqual(config.order.prefix(2), [.weather, .calendar])
        XCTAssertEqual(config.order.count, ModuleType.allCases.count)
        XCTAssertFalse(config[.volumeHUD])
        XCTAssertFalse(config[.agent])
        XCTAssertFalse(config[.teleprompter])
        XCTAssertEqual(ModuleType.allCases.compactMap { $0.definition.homePanel }, [.nowPlaying, .calendar, .weather])
        store.set(1, forKey: "unrelated")
        XCTAssertTrue(config.reloadExternalChanges().isEmpty)
        store.set(true, forKey: "module.volumeHUD.enabled")
        XCTAssertEqual(config.reloadExternalChanges(), [.volumeHUD])
        XCTAssertTrue(config.reloadExternalChanges().isEmpty)
        config[.agent] = true
        XCTAssertTrue(store.bool(forKey: "module.agent.enabled"))
    }

    func testIndependentConsumersShareAudioAndWiFiUntilLastRelease() throws {
        let domain = "app.notchx.tests.consumers.\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { store.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: store, preferenceDomainName: domain)
        for id in ModuleType.allCases { state.setModuleEnabled(id, enabled: false) }
        var running: Set<ObjectIdentifier> = []
        var signalModes: [Bool] = []
        let registry = NativeModuleRegistry(updateManager: { type, start in
            let id = ObjectIdentifier(type)
            if start { XCTAssertTrue(running.insert(id).inserted) }
            else { XCTAssertNotNil(running.remove(id)) }
            return true
        }, bluetoothAllowed: { true }, configureWiFi: { signal, automation in
            XCTAssertTrue(automation)
            signalModes.append(signal)
        })
        let one = networkRule(), two = networkRule("Other")
        let audio = ObjectIdentifier(VolumeManager.self)
        let wifi = ObjectIdentifier(WiFiManager.self)
        let bluetooth = ObjectIdentifier(BluetoothManager.self)
        registry.activateEnabledModules(in: state, demand: .init(rules: [one, two]))
        XCTAssertEqual(running, [audio, wifi])
        registry.activateEnabledModules(in: state, demand: .init(rules: [one, two]))
        state.setModuleEnabled(.volumeHUD, enabled: true)
        state.setModuleEnabled(.connectivity, enabled: true)
        registry.activateEnabledModules(in: state, demand: .init(rules: [one]))
        XCTAssertEqual(running, [audio, wifi, bluetooth])
        state.setModuleEnabled(.volumeHUD, enabled: false)
        state.setModuleEnabled(.connectivity, enabled: false)
        registry.activateEnabledModules(in: state, demand: .init(rules: [one]))
        XCTAssertEqual(running, [audio, wifi])
        XCTAssertEqual(registry.owners[.volumeHUD], [.rule(one.id)])
        let lock = AutomationRule(name: "Idle", wifi: "Wi-Fi", idleLockMinutes: 5)
        registry.activateEnabledModules(in: state, demand: .init(rules: [lock]))
        XCTAssertEqual(running, [wifi])
        XCTAssertEqual(registry.owners[.connectivity], [.rule(lock.id)])
        XCTAssertEqual(signalModes, [false, true, false])
        registry.activateEnabledModules(in: state)
        XCTAssertTrue(running.isEmpty)
        registry.shutdown()
    }

    func testWiFiAndTimeFactsNeverSendNamesAndPreserveUnknown() throws {
        var rule = networkRule()
        rule.hours = .init(start: 1380, end: 300)
        let hidden = AutomationCondition(rule: rule, network: .hidden, minute: 0)
        XCTAssertNil(hidden.wifiMatch)
        XCTAssertTrue(hidden.requiresWiFi)
        XCTAssertEqual(hidden.timeMatch, true)
        XCTAssertFalse(try String(decoding: JSONEncoder().encode(hidden), as: UTF8.self).contains("Wi-Fi"))
        XCTAssertNil(WiFiIdentity.unavailable.matches("Wi-Fi"))
        XCTAssertEqual(WiFiIdentity.disconnected.matches("Wi-Fi"), false)
        XCTAssertEqual(WiFiIdentity.network("wi-fi").matches("Wi-Fi"), false)
        XCTAssertEqual(WiFiIdentity.network("Wi-Fi").matches("Wi-Fi"), true)
        XCTAssertEqual(rule.hours?.contains(300), false)
        XCTAssertEqual(rule.hours?.contains(1380), true)
        rule.hours = .init(start: 0, end: 0)
        XCTAssertFalse(rule.valid)
    }

    func testNetworkIdentityAndRefreshPolicySeparateSignalAndAutomation() {
        XCTAssertNotEqual(WiFiIdentity.network("\u{00e9}"), .network("e\u{301}"))
        XCTAssertNil(WiFiManager.refreshPolicy(module: false, automation: true, monitoring: true))
        XCTAssertEqual(WiFiManager.refreshPolicy(module: true, automation: true, monitoring: true),
                       .visibleOnly(30, tolerance: 10))
        XCTAssertEqual(WiFiManager.refreshPolicy(module: false, automation: true, monitoring: false),
                       .interval(30, tolerance: 5))
        XCTAssertNil(WiFiManager.refreshPolicy(module: false, automation: false, monitoring: false))
    }

    func testCalendarBoundariesIncludeMidnightAndSkipMissingHours() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1)))
        var rule = networkRule()
        rule.hours = .init(start: 150, end: 0)
        let first = try XCTUnwrap(AutomationController.nextBoundary(rules: [rule], now: date, calendar: calendar))
        XCTAssertEqual(calendar.component(.hour, from: first), 3)
        let second = try XCTUnwrap(AutomationController.nextBoundary(rules: [rule], now: first, calendar: calendar))
        XCTAssertEqual(calendar.component(.hour, from: second), 0)
        XCTAssertEqual(calendar.component(.day, from: second), 9)
        XCTAssertNil(AutomationController.nextBoundary(rules: [], now: date, calendar: calendar))
        let fall = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 0)))
        let transition = try XCTUnwrap(calendar.timeZone.nextDaylightSavingTimeTransition(after: fall))
        rule.hours = .init(start: 90, end: 120)
        let before = transition.addingTimeInterval(-60)
        XCTAssertEqual(AutomationController.nextBoundary(rules: [rule], now: before, calendar: calendar), transition)
        XCTAssertEqual(AutomationController.nextBoundary(rules: [rule], now: transition, calendar: calendar),
                       transition.addingTimeInterval(30 * 60))
    }

    func testPriorityReconnectionAndUnknownFactsDoNotReplayActions() {
        let first = networkRule(), second = networkRule("Second")
        let rules = [first, second]
        var policy = AutomationPolicy()
        XCTAssertEqual(policy.accept(snapshot([]), rules: rules, baseline: true), .none)
        XCTAssertEqual(policy.accept(snapshot([second.id]), rules: rules, baseline: false), .apply(second))
        XCTAssertEqual(policy.accept(snapshot([second.id, first.id]), rules: rules, baseline: false), .apply(first))
        XCTAssertEqual(policy.accept(snapshot([first.id]), rules: rules, baseline: false), .none)
        XCTAssertEqual(policy.accept(snapshot([second.id], unknown: [first.id]), rules: rules, baseline: false), .none)
        XCTAssertFalse(policy.permitsVolume(second.id, rules: rules))
        XCTAssertEqual(policy.accept(snapshot([first.id]), rules: rules, baseline: true), .none)
        XCTAssertEqual(policy.accept(snapshot([]), rules: rules, baseline: false), .leave(first))
        XCTAssertEqual(policy.accept(snapshot([]), rules: rules, baseline: false), .none)
    }

    func testUnknownFirstFrameAndTransientRedactionUseTheLastKnownState() {
        let rule = networkRule()
        var policy = AutomationPolicy()
        let unknown = snapshot([], unknown: [rule.id])
        XCTAssertEqual(policy.accept(unknown, rules: [rule], baseline: true), .none)
        XCTAssertEqual(policy.accept(snapshot([rule.id]), rules: [rule], baseline: false), .none)
        XCTAssertEqual(policy.accept(unknown, rules: [rule], baseline: false), .none)
        XCTAssertEqual(policy.accept(snapshot([rule.id]), rules: [rule], baseline: false), .none)
        XCTAssertEqual(policy.accept(snapshot([]), rules: [rule], baseline: false), .leave(rule))
        XCTAssertEqual(policy.accept(unknown, rules: [rule], baseline: false), .none)
        XCTAssertEqual(policy.accept(snapshot([rule.id]), rules: [rule], baseline: false), .apply(rule))
    }

    func testManualChangesBlockCompetingRulesUntilExitAndPreviewHonorsPriority() {
        let first = networkRule("First"), second = networkRule("Second")
        let rules = [first, second]
        var policy = AutomationPolicy()
        _ = policy.accept(snapshot([second.id]), rules: rules, baseline: true)
        XCTAssertEqual(policy.priority(of: first, for: \.adjustsVolume, in: rules, preview: true), .ahead(second))
        policy.setManualOverride(second)
        XCTAssertEqual(policy.accept(snapshot([first.id, second.id]), rules: rules, baseline: false), .none)
        XCTAssertEqual(policy.priority(of: second, for: \.adjustsVolume, in: rules), .lower(first))
        XCTAssertEqual(policy.accept(snapshot([]), rules: rules, baseline: false), .leave(first))
        XCTAssertEqual(policy.accept(snapshot([first.id]), rules: rules, baseline: false), .apply(first))
    }

    // Captures the version 1 fields before lock actions were introduced.
    private let legacyRules = Data("""
        {"version":1,"enabled":true,"rules":[{
            "id":"3558ECE6-C8F2-42D7-B5A6-32ECE5A8EE21","name":"Office","enabled":true,
            "matchAny":false,"wifi":"Wi-Fi","outputUID":"speaker","outputName":"Speaker",
            "selectOutput":false,"volume":20,"restoreOnExit":false
        }]}
        """.utf8)

    func testExistingRulesStayVolumeOnlyAndLockRulesCanSaveWithoutAnOutput() throws {
        let saved = try JSONDecoder().decode(AutomationPreferences.self, from: legacyRules)
        let volume = try XCTUnwrap(saved.activeRules.first)
        XCTAssertTrue(volume.adjustsVolume)
        XCTAssertFalse(volume.locksScreen)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(volume), as: UTF8.self).contains("idleLockMinutes"))

        var lock = AutomationRule(name: "Office", wifi: "Wi-Fi", idleLockMinutes: 5)
        var both = volume
        both.idleLockMinutes = 15
        let prefs = AutomationPreferences(enabled: true, rules: [lock, both])
        XCTAssertTrue(prefs.valid)
        XCTAssertEqual(try JSONDecoder().decode(AutomationPreferences.self, from: JSONEncoder().encode(prefs)), prefs)
        for invalid in [0, -1, 1441] {
            lock.idleLockMinutes = invalid
            XCTAssertFalse(lock.valid)
        }
        lock.idleLockMinutes = nil
        XCTAssertFalse(lock.valid)
    }

    func testVolumeAndLockChooseTheirOwnFirstMatchingRule() {
        let lock = AutomationRule(name: "Lock", wifi: "Wi-Fi", idleLockMinutes: 5)
        var both = networkRule("Volume and lock")
        both.idleLockMinutes = 15
        let rules = [lock, both]
        var policy = AutomationPolicy()
        _ = policy.accept(snapshot([]), rules: rules, baseline: true)
        let decision = policy.accept(snapshot([lock.id, both.id]), rules: rules, baseline: false)
        XCTAssertEqual(decision, .apply(both))
        XCTAssertEqual(policy.lockWinner, lock)
        XCTAssertFalse(policy.permitsVolume(lock.id, rules: rules))
        XCTAssertEqual(policy.priority(of: both, for: \.adjustsVolume, in: rules), .first)
        XCTAssertEqual(policy.priority(of: both, for: \.locksScreen, in: rules), .lower(lock))
        policy.setManualOverride(both)
        XCTAssertEqual(policy.accept(snapshot([both.id], unknown: [lock.id]), rules: rules, baseline: false), .none)
        XCTAssertNil(policy.lockWinner)
        XCTAssertEqual(policy.accept(snapshot([both.id]), rules: rules, baseline: false), .none)
        XCTAssertEqual(policy.lockWinner, both)
        XCTAssertEqual(policy.volumeWinner, both)
        XCTAssertEqual(policy.accept(snapshot([lock.id]), rules: rules, baseline: false), .leave(both))
        XCTAssertEqual(policy.lockWinner, lock)
    }

    func testEditorValidatesSelectedActionsAndConditionsSeparately() {
        var rule = AutomationRule()
        XCTAssertEqual(rule.issues(choosingUSB: false, volumeEnabled: true), [.name, .conditions, .output])
        rule.name = "  "
        rule.hours = .init(start: 20, end: 20)
        rule.wifi = String(repeating: "家", count: 11)
        XCTAssertEqual(rule.issues(choosingUSB: true, volumeEnabled: false), [.name, .ssid, .hours, .usb, .action])
        rule.name = "Night"
        rule.hours = .init(start: 1320, end: 420)
        rule.wifi = String(repeating: "a", count: 32)
        rule.idleLockMinutes = 30
        XCTAssertTrue(rule.valid)
        XCTAssertTrue(rule.conditionIssues(choosingUSB: false).isEmpty)
        XCTAssertEqual(rule.issues(choosingUSB: false, volumeEnabled: true), [.output])
        rule.idleLockMinutes = 0
        XCTAssertEqual(rule.issues(choosingUSB: false, volumeEnabled: false), [.minutes])
    }

    func testPreviewAttributesUnknownAndLowerPriorityPerAction() throws {
        let volume = networkRule()
        let lock = AutomationRule(name: "Lock", powerSource: .ac, idleLockMinutes: 8)
        var draft = networkRule("Both")
        draft.idleLockMinutes = 15
        var frame = snapshot([lock.id], unknown: [volume.id])
        frame.preview = .matched
        frame.details = ["wifi": .matched]
        frame.comparison = []
        let result = try XCTUnwrap(AutomationPolicy.preview(draft, snapshot: frame, rules: [volume, lock]))
        XCTAssertEqual(result.volume, .waiting(volume))
        XCTAssertEqual(result.lock, .lower(lock))
        let inputs = AutomationInputs(rules: [volume, lock].map { AutomationCondition(rule: $0, network: .hidden, minute: 0) },
                                      nativeSupply: "ac", preview: AutomationCondition(rule: draft, network: .hidden, minute: 0))
        frame.screen = .init(idleSeconds: 10, locked: false)
        XCTAssertTrue(frame.isValid(for: inputs))
        frame.details = ["time": .unknown]
        XCTAssertFalse(frame.isValid(for: inputs))
    }

    func testFailedRuleSaveKeepsLastReadableOrderForRetry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AutomationStore(directory: directory)
        let controller = AutomationController()
        controller.start(store: store)
        defer { controller.stop() }
        let original = AutomationPreferences(rules: [networkRule("One"), networkRule("Two")])
        XCTAssertTrue(controller.save(original))
        let obstacle = directory.appendingPathComponent("rules.previous.json")
        try FileManager.default.createDirectory(at: obstacle, withIntermediateDirectories: false)
        var next = original
        next.rules.reverse()
        XCTAssertFalse(controller.save(next))
        XCTAssertTrue(controller.writeFailed)
        XCTAssertEqual(controller.preferences, original)
        XCTAssertEqual(try store.load(), original)
        try FileManager.default.removeItem(at: obstacle)
        XCTAssertTrue(controller.save(next))
        XCTAssertEqual(try store.load(), next)
        XCTAssertFalse(controller.writeFailed)
    }

    func testIdleDeadlineUsesNewInputAndStartsFreshOnUnlockOrSceneChange() {
        let office = AutomationRule(name: "Office", wifi: "Wi-Fi", idleLockMinutes: 5)
        let home = AutomationRule(name: "Home", wifi: "Home", idleLockMinutes: 30)
        var schedule = IdleLockSchedule()
        let alreadyIdle = AutomationSnapshot.Screen(idleSeconds: 1800, locked: false)
        XCTAssertEqual(schedule.next(rule: office, screen: alreadyIdle, now: 0), .sample(after: 300))
        let recent = AutomationSnapshot.Screen(idleSeconds: 4, locked: false)
        XCTAssertEqual(schedule.next(rule: office, screen: recent, now: 300), .sample(after: 296))
        let due = AutomationSnapshot.Screen(idleSeconds: 300, locked: false)
        XCTAssertEqual(schedule.next(rule: office, screen: due, now: 596), .request(office.id))
        XCTAssertEqual(schedule.next(rule: office, screen: alreadyIdle, now: 600), .sample(after: 300))
        let locked = AutomationSnapshot.Screen(idleSeconds: 310, locked: true)
        XCTAssertEqual(schedule.next(rule: office, screen: locked, now: 606), .stopped)
        XCTAssertEqual(schedule.next(rule: office, screen: alreadyIdle, now: 700), .sample(after: 300))
        XCTAssertEqual(schedule.next(rule: home, screen: alreadyIdle, now: 999), .sample(after: 1800))
        XCTAssertEqual(schedule.next(rule: nil, screen: alreadyIdle, now: 2800), .stopped)
        XCTAssertEqual(schedule.next(rule: office, screen: nil, now: 2900), .stopped)
        XCTAssertEqual(schedule.next(rule: office, screen: alreadyIdle, now: 3000), .sample(after: 300))
    }

    func testBundledScriptRechecksInactivityAndConsumesLockRequestsOnlyOnce() throws {
        // Run the exact bundled script in JavaScriptCore. This context contains
        // only controlled hardware functions, with no access to the real lock API.
        let context = try XCTUnwrap(JSContext())
        let script = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NotchXAutomation.app/Contents/Resources/NotchX.js")
        context.evaluateScript("""
            var notchxEngineVersion = "fixture";
            var reply, calls = 0, seconds = 1800;
            var observers = {};
            function notchxReply(text) { reply = text; }
            const hs = {
                hostinfo: { idleTime: () => seconds },
                power: {
                    isScreenLocked: false,
                    on: (event, fn) => { observers[event] = fn; },
                    off: event => { delete observers[event]; },
                    lockScreen: () => { calls++; }
                }
            };
            """)
        context.evaluateScript(try String(contentsOf: script, encoding: .utf8))
        XCTAssertNil(context.exception)
        let receive = try XCTUnwrap(context.objectForKeyedSubscript("notchxReceive"))
        let session = UUID()
        let rule = AutomationRule(name: "Office", wifi: "Wi-Fi", idleLockMinutes: 5)
        let condition = AutomationCondition(rule: rule, network: .network("Wi-Fi"), minute: 0)
        @discardableResult
        func send(_ revision: Int, rules: [AutomationCondition], request: UUID? = nil) throws -> AutomationSnapshot {
            let message = AutomationRequest(session: session, revision: revision, rules: rules,
                                            listUSB: false, observePower: false, batteryDevices: [],
                                            nativeSupply: nil, preview: condition, requestLock: request)
            let json = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
            XCTAssertEqual(receive.call(withArguments: [json])?.toBool(), true)
            let reply = try XCTUnwrap(context.objectForKeyedSubscript("reply")?.toString())
            return try JSONDecoder().decode(AutomationSnapshot.self, from: Data(reply.utf8))
        }
        XCTAssertNil(try send(1, rules: []).screen)
        XCTAssertNil(try send(2, rules: [condition]).screen?.requested)
        context.evaluateScript("seconds = 2")
        XCTAssertNil(try send(3, rules: [condition], request: rule.id).screen?.requested)
        context.evaluateScript("seconds = 300; hs.power.isScreenLocked = true")
        XCTAssertNil(try send(4, rules: [condition], request: rule.id).screen?.requested)
        context.evaluateScript("hs.power.isScreenLocked = false")
        let other = AutomationRule(name: "Other", wifi: "Other", idleLockMinutes: 1)
        let uncertain = AutomationCondition(rule: other, network: .hidden, minute: 0)
        try send(5, rules: [uncertain, condition], request: rule.id)
        XCTAssertEqual(context.evaluateScript("calls")?.toInt32(), 0)
        XCTAssertEqual(try send(6, rules: [condition], request: rule.id).screen?.requested, rule.id)
        try send(6, rules: [condition], request: rule.id)
        context.evaluateScript("observers.screensDidUnlock()")
        try send(7, rules: [condition])
        let paused = AutomationCondition(rule: rule, network: .network("Wi-Fi"), minute: 0, lockPaused: true)
        XCTAssertNil(try send(8, rules: [paused], request: rule.id).screen)
        XCTAssertEqual(context.evaluateScript("Object.keys(observers).length")?.toInt32(), 0)
        XCTAssertEqual(context.evaluateScript("calls")?.toInt32(), 1)
        XCTAssertNil(context.exception)
    }

    func testUSBSelectionWaitsForDiscoveryAndNeverRetriesARejectedWrite() async throws {
        let audio = TestOutput()
        let actions = AutomationActions(audio: { audio }, record: { _ in true })
        let dock = USBDevice(vendorID: 70, productID: 240, locationID: 2, name: "Dock")
        XCTAssertTrue(USBDevice.uniqueDevices([dock, dock]).isEmpty)
        XCTAssertEqual(USBDevice.uniqueDevices([dock]), [dock])
        let rule = AutomationRule(name: "USB", usb: dock, outputUID: "dock", selectOutput: true, volume: 40)
        let payload = try JSONEncoder().encode(AutomationCondition(rule: rule, network: .unavailable, minute: 0))
        XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains("Dock"))
        let failed = await actions.apply(rule)
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(audio.selectionAttempts, 1)
        XCTAssertTrue(audio.writes.isEmpty)
        audio.unavailableCount = 1
        audio.selection = .requested
        let success = await actions.apply(rule)
        XCTAssertEqual(success, .applied)
        XCTAssertEqual(audio.selectionAttempts, 2)
        XCTAssertEqual(audio.writes, [0.4])
        _ = await actions.apply(rule)
        XCTAssertEqual(audio.writes, [0.4])
    }

    func testUSBWaitCancelsOnManualOutputChangeAndLateConfirmationIsReadOnly() async throws {
        let audio = TestOutput()
        let actions = AutomationActions(audio: { audio }, record: { _ in true })
        let usb = USBDevice(vendorID: 10, productID: 11, locationID: 1, name: nil)
        let rule = AutomationRule(name: "USB", usb: usb, outputUID: "target", selectOutput: true)
        audio.unavailableCount = 1
        let pending = Task { await actions.apply(rule) }
        try await NativeUI.waitFor("USB discovery") { audio.unavailableCount == 0 }
        audio.uid = "headphones"
        let result = await pending.value
        XCTAssertEqual(result, .overridden)
        XCTAssertEqual(audio.selectionAttempts, 0)
        XCTAssertTrue(audio.writes.isEmpty)
        audio.uid = "target"
        audio.confirms = false
        let delayed = Task { await actions.apply(rule) }
        try await NativeUI.waitFor("submitted") { !audio.writes.isEmpty }
        audio.volume = 0.3
        let confirmed = await delayed.value
        XCTAssertEqual(confirmed, .applied)
        XCTAssertEqual(audio.writes, [0.3])
    }

    func testReadbackRestorationOverrideAndChangedDevice() async {
        let audio = TestOutput()
        var rule = networkRule()
        rule.restoreOnExit = true
        var ledger = [AutomationResult]()
        let actions = AutomationActions(audio: { audio }, record: { ledger.append($0.result); return true })
        let applied = await actions.apply(rule)
        XCTAssertEqual(applied, .applied)
        await actions.leave(rule)
        XCTAssertEqual(audio.writes, [0.2, 0.6])
        XCTAssertEqual(ledger, [.pending, .applied, .pending, .restored])
        let reapplied = await actions.apply(rule)
        XCTAssertEqual(reapplied, .applied)
        audio.volume = 0.4
        actions.observeOutput()
        audio.volume = 0.2
        await actions.leave(rule)
        XCTAssertEqual(ledger.last, .overridden)
        XCTAssertEqual(audio.writes.count, 3)
        audio.uid = "other"
        let changedDevice = await actions.apply(rule)
        XCTAssertEqual(changedDevice, .unavailable)
        XCTAssertEqual(audio.writes.count, 3)
    }

    func testUnconfirmedActionsAreNotRetriedOrRestored() async {
        let audio = TestOutput()
        var rule = networkRule()
        rule.restoreOnExit = true
        audio.confirms = false
        let actions = AutomationActions(audio: { audio }, record: { _ in true })
        let result = await actions.apply(rule)
        XCTAssertEqual(result, .uncertain)
        await actions.leave(rule)
        XCTAssertEqual(audio.writes.count, 1)
        let blocked = AutomationActions(audio: { audio }, record: { _ in false })
        let blockedResult = await blocked.apply(rule)
        XCTAssertEqual(blockedResult, .failed)
        XCTAssertEqual(audio.writes.count, 1)
    }

    func testRuleStorePreservesUnknownVersionAndConvertsAbandonedReceipt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AutomationStore(directory: directory)
        let rule = networkRule()
        let settings = AutomationPreferences(enabled: true, rules: [rule])
        XCTAssertEqual(try store.load(), AutomationPreferences())
        try store.save(settings)
        XCTAssertEqual(try store.load(), settings)
        try store.save(AutomationPreferences())
        let backup = directory.appendingPathComponent("rules.previous.json")
        XCTAssertEqual(try JSONDecoder().decode(AutomationPreferences.self, from: Data(contentsOf: backup)), settings)
        try store.save(settings)
        try store.record(AutomationReceipt(ruleID: rule.id, date: Date(), result: .pending))
        XCTAssertEqual(store.lastAction()?.result, .uncertain)
        XCTAssertThrowsError(try store.save(.init(enabled: true, rules: [rule, rule])))
        XCTAssertEqual(try store.load(), settings)
        let file = directory.appendingPathComponent("rules.json")
        let newer = try JSONEncoder().encode(AutomationPreferences(version: 2))
        try newer.write(to: file)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.save(settings))
        let controller = AutomationController(audio: { TestOutput() }, network: { TestNetwork() })
        defer { controller.stop() }
        controller.start(store: store)
        XCTAssertTrue(controller.readFailed)
        XCTAssertFalse(controller.save(settings))
        XCTAssertEqual(controller.serviceDemand, AutomationServiceDemand())
        XCTAssertEqual(controller.session.status, .stopped)
        XCTAssertEqual(try Data(contentsOf: file), newer)
    }

    func testProtocolIsBoundedAndHandlesFragmentedAndCoalescedUnicode() throws {
        var buffer = AutomationFrames()
        let one = Data("温度🌡".utf8)
        let two = Data("hello".utf8)
        let bytes = try AutomationFrames.encode(one) + AutomationFrames.encode(two)
        XCTAssertEqual(try buffer.append(bytes.prefix(3)), [])
        XCTAssertEqual(try buffer.append(bytes[3..<6]), [])
        XCTAssertEqual(try buffer.append(bytes.dropFirst(6)), [one, two])
        XCTAssertThrowsError(try buffer.append(Data([0, 1, 0, 1])))
        XCTAssertThrowsError(try AutomationFrames.encode(Data()))
        XCTAssertThrowsError(try AutomationFrames.encode(Data(count: AutomationFrames.maximum + 1)))
    }

    func testSnapshotRejectsDuplicateForeignOrConflictingIDs() {
        let rule = networkRule()
        let inputs = AutomationInputs(rules: [.init(rule: rule, network: .hidden, minute: 0)])
        XCTAssertTrue(snapshot([rule.id]).isValid(for: inputs))
        XCTAssertFalse(snapshot([rule.id, rule.id]).isValid(for: inputs))
        XCTAssertFalse(snapshot([rule.id], unknown: [rule.id]).isValid(for: inputs))
        XCTAssertFalse(snapshot([UUID()]).isValid(for: inputs))
    }

    func testStreamDiscardsDuplicatesAndSupersededRevisionsThenResyncsAfterAGap() {
        var stream = AutomationStream()
        let id = UUID()
        func receive(_ sequence: Int, revision: Int = 2, session: UUID? = nil) -> AutomationStream.Disposition {
            let message = AutomationSnapshot(version: 1, session: session ?? id, revision: revision, sequence: sequence,
                                             matched: [], unknown: [], devices: [], power: nil)
            return stream.receive(message, session: id, revision: 2)
        }
        XCTAssertEqual(receive(1, revision: 1), .ignore)
        XCTAssertEqual(receive(2), .accept)
        XCTAssertEqual(receive(2), .ignore)
        XCTAssertEqual(receive(1), .ignore)
        XCTAssertEqual(receive(4), .resync)
        XCTAssertEqual(receive(5), .accept)
        XCTAssertEqual(receive(6, revision: 3), .invalid)
        XCTAssertEqual(receive(6, session: UUID()), .invalid)
    }

    func testMissingEmbeddedEngineDoesNotLaunchAnExternalProgramOrLoop() {
        let session = AutomationSession(bundle: Bundle(for: AutomationTests.self))
        session.configure(.init(listUSB: true))
        XCTAssertEqual(session.status, .failed)
        XCTAssertEqual(session.lastFailure, .missingEngine)
        XCTAssertNil(session.processIdentifier)
        session.retry()
        XCTAssertEqual(session.status, .failed)
        XCTAssertEqual(session.restartCount, 0)
        session.stop()
        XCTAssertEqual(session.status, .stopped)
    }

    func testBluetoothReportsMustBeAuthorizedAndLimitedToRequestedDevices() {
        var inputs = AutomationInputs()
        inputs.batteryDevices = ["01-02-03-04-05-06"]
        var response = snapshot([])
        response.levels = [inputs.batteryDevices[0]: 50]
        XCTAssertFalse(response.isValid(for: inputs))
        response.bluetoothAllowed = true
        XCTAssertTrue(response.isValid(for: inputs))
        response.levels = [inputs.batteryDevices[0]: -1]
        XCTAssertFalse(response.isValid(for: inputs))
        response.levels = ["other": 75]
        XCTAssertFalse(response.isValid(for: inputs))
    }

    func testEmbeddedEngineInNativeHostWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["NOTCHX_AUTOMATION_INTEGRATION"] == "1" else {
            throw XCTSkip("Use mise run test:automation for the isolated helper process")
        }
        let session = AutomationSession()
        defer { session.stop() }
        var rule = networkRule()
        rule.hours = .init(start: 60, end: 180)
        var policy = AutomationPolicy()
        var selections = [UUID]()
        session.onSnapshot = { snapshot, baseline in
            let next = policy.accept(snapshot, rules: [rule], baseline: baseline)
            if case .apply(let selected) = next { selections.append(selected.id) }
        }
        func send(_ identity: WiFiIdentity, listUSB: Bool = false) async throws {
            let inputs = AutomationInputs(rules: [.init(rule: rule, network: identity, minute: 120)],
                                          listUSB: listUSB, observePower: true)
            let previous = session.lastResponse
            session.configure(inputs, resync: true)
            try await NativeUI.waitFor("HS2 snapshot", timeout: .seconds(8)) {
                session.status == .ready && session.lastResponse != previous
            }
        }
        try await send(.disconnected)
        XCTAssertNotNil(session.power)
        try await send(.network("Wi-Fi"))
        try await send(.network("Wi-Fi"))
        XCTAssertEqual(selections, [rule.id])
        try await send(.hidden)
        XCTAssertEqual(policy.unknown, [rule.id])
        try await send(.network("Wi-Fi"), listUSB: true)
        XCTAssertEqual(selections, [rule.id])
        // Reuse an attached device when available. The test only observes USB.
        if let device = session.devices.first {
            rule.usb = device
            try await send(.network("Wi-Fi"))
            XCTAssertTrue(policy.matched.contains(rule.id))
            rule.usb = nil
            try await send(.network("Wi-Fi"))
        }
        let firstPID = try XCTUnwrap(session.processIdentifier)
        XCTAssertEqual(kill(firstPID, SIGTERM), 0)
        try await NativeUI.waitFor("controlled restart", timeout: .seconds(10)) {
            session.status == .ready && session.restartCount == 1 && session.processIdentifier != firstPID
        }
        XCTAssertEqual(selections, [rule.id])
        XCTAssertNotNil(session.responseMilliseconds)
        XCTAssertNotNil(session.engineVersion)
        rule.powerSource = .ac
        let facts = [AutomationCondition(rule: rule, network: .network("Wi-Fi"), minute: 120)]
        session.configure(.init(rules: facts, nativeSupply: "battery"))
        try await NativeUI.waitFor("native battery") { session.status == .ready && policy.matched.isEmpty }
        XCTAssertNil(session.power)
        session.configure(.init(rules: facts, nativeSupply: "ac"))
        try await NativeUI.waitFor("native AC power") { session.status == .ready && policy.matched == [rule.id] }
        XCTAssertEqual(selections, [rule.id, rule.id])
        // Only subscribe to real idle data. A standalone session has no host
        // scheduler and cannot issue lock commands on its own.
        var screen: AutomationSnapshot.Screen?
        session.onSnapshot = { response, _ in screen = response.screen }
        let idleRule = AutomationRule(name: "Idle", wifi: "Wi-Fi", idleLockMinutes: 5)
        let idle = AutomationCondition(rule: idleRule, network: .network("Wi-Fi"), minute: 120)
        session.configure(.init(rules: [idle]))
        try await NativeUI.waitFor("HS2 idle sample") { session.status == .ready && screen != nil }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(screen?.idleSeconds), 0)
        XCTAssertNil(screen?.requested)
        session.configure(.init(rules: facts, nativeSupply: "ac"))
        try await NativeUI.waitFor("idle observation released") { session.status == .ready && screen == nil }
        let lastPID = try XCTUnwrap(session.processIdentifier)
        session.configure(AutomationInputs())
        XCTAssertEqual(session.status, .stopped)
        try await NativeUI.waitFor("owned child exited") { kill(lastPID, 0) != 0 && errno == ESRCH }
    }

    func testLegacyRuleAndTwoVolumePagesShareServicesWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["NOTCHX_AUTOMATION_INTEGRATION"] == "1" else {
            throw XCTSkip("Use mise run test:automation for the embedded engine")
        }
        let domain = "app.notchx.tests.volume-pages.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try legacyRules.write(to: directory.appendingPathComponent("rules.json"))
        let store = AutomationStore(directory: directory)
        let audio = TestOutput()
        let network = TestNetwork()
        let controller = AutomationController(audio: { audio }, network: { network })
        let state = AppState(preferenceStore: defaults, preferenceDomainName: domain, automation: controller)
        for module in ModuleType.allCases { state.setModuleEnabled(module, enabled: false) }
        var starts = [ObjectIdentifier]()
        var stops = [ObjectIdentifier]()
        let registry = NativeModuleRegistry(updateManager: { manager, enabled in
            if enabled { starts.append(ObjectIdentifier(manager)) }
            else { stops.append(ObjectIdentifier(manager)) }
            return true
        }, configureWiFi: { signal, automation in
            XCTAssertFalse(signal)
            XCTAssertTrue(automation)
        })
        controller.demandChanged = { [weak state] in
            guard let state else { return }
            registry.activateEnabledModules(in: state, demand: state.automation.serviceDemand)
        }
        state.moduleEnablementDidChange = controller.demandChanged
        defer { controller.stop(); registry.shutdown() }
        network.identity = .network("Wi-Fi")
        controller.start(store: store)
        let rule = try XCTUnwrap(controller.preferences.activeRules.first)
        try await NativeUI.waitFor("legacy baseline") { controller.policy.volumeWinner == rule }
        let pid = try XCTUnwrap(controller.session.processIdentifier)
        XCTAssertNil(controller.policy.lockWinner)
        XCTAssertTrue(audio.writes.isEmpty)
        network.identity = .disconnected
        try await NativeUI.waitFor("leave legacy scene") { controller.policy.volumeWinner == nil }
        network.identity = .network("Wi-Fi")
        try await NativeUI.waitFor("read back legacy volume") { controller.receipt?.result == .applied }
        XCTAssertEqual(audio.writes, [0.2])

        state.volumeHUDEnabled = true
        XCTAssertEqual(registry.owners[.volumeHUD], [.module, .rule(rule.id)])
        try await exerciseVolumePages(in: state)
        state.volumeHUDEnabled = false
        XCTAssertEqual(registry.owners[.volumeHUD], [.rule(rule.id)])
        XCTAssertEqual(registry.owners[.connectivity], [.rule(rule.id)])
        XCTAssertEqual(controller.policy.volumeWinner, rule)
        network.identity = .disconnected
        try await NativeUI.waitFor("rule still observes exits after closing HUD") { controller.policy.volumeWinner == nil }
        XCTAssertEqual(controller.session.processIdentifier, pid)
        XCTAssertEqual(network.observationCount, 1)
        XCTAssertEqual(audio.observationCount, 1)
        XCTAssertEqual(starts.count, 2)
        XCTAssertEqual(Set(starts), [ObjectIdentifier(VolumeManager.self), ObjectIdentifier(WiFiManager.self)])
        XCTAssertTrue(stops.isEmpty)

        let disabled = AutomationPreferences(enabled: false, rules: [rule])
        XCTAssertTrue(controller.save(disabled))
        XCTAssertEqual(try store.load(), disabled)
        XCTAssertEqual(stops.count, 2)
        XCTAssertEqual(Set(stops), Set(starts))
        XCTAssertTrue(registry.owners.isEmpty)
        XCTAssertEqual(network.cancellationCount, 1)
        XCTAssertEqual(audio.cancellationCount, 1)
        XCTAssertEqual(controller.session.status, .stopped)
        try await NativeUI.waitFor("last rule released its process") { kill(pid, 0) != 0 && errno == ESRCH }

        // Exit while the re-enabled rule still owns both services.
        audio.volume = 0.6
        network.identity = .network("Wi-Fi")
        XCTAssertTrue(controller.save(.init(enabled: true, rules: [rule])))
        try await NativeUI.waitFor("fresh baseline with rule enabled") { controller.policy.volumeWinner == rule }
        let activePID = try XCTUnwrap(controller.session.processIdentifier)
        controller.stop()
        registry.shutdown()
        XCTAssertEqual(network.cancellationCount, 2)
        XCTAssertEqual(audio.cancellationCount, 2)
        XCTAssertEqual(starts.count, 4)
        XCTAssertEqual(stops.count, 4)
        XCTAssertTrue(registry.owners.isEmpty)
        try await NativeUI.waitFor("shutdown released the active process") { kill(activePID, 0) != 0 && errno == ESRCH }
        XCTAssertEqual(audio.writes, [0.2])
    }

    private func exerciseVolumePages(in state: AppState) async throws {
        let scheduler = ModuleRefreshScheduler(isolatedForTesting: true)
        let media = MediaAppVolumeManager(scheduler: scheduler, hasAutomationAccess: { _ in false })
        state.refreshScheduler = scheduler
        defer { state.refreshScheduler = nil; media.stop(); scheduler.shutdown() }
        state.presentEvent(.volume)
        state.handleSurfaceTap()
        XCTAssertEqual(state.fullExpandedSelectedTab, .module(.builtIn(.volumeHUD)))
        let first = IslandViewport(screen: IslandScreenGeometry(frame: NSRect(x: 0, y: 0, width: 1440, height: 900)))
        let second = IslandViewport(screen: IslandScreenGeometry(frame: NSRect(x: 1440, y: 0, width: 1200, height: 800)))
        let windows = [first, second].map { viewport in
            let frame = viewport.windowFrame(for: viewport.layout(for: state))
            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: VolumeTestPage(state: state, viewport: viewport, media: media))
            return window
        }
        defer { windows.forEach { $0.close() } }
        for window in windows {
            XCTAssertFalse(window.isVisible)
            let host = try XCTUnwrap(window.contentView)
            _ = try await NativeUI.waitForElement(in: host, id: "volume-mute")
        }
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 1)
        first.setActive(false, in: state)
        let removed = try XCTUnwrap(windows.first?.contentView)
        try await NativeUI.waitFor("first page removed", in: removed) {
            NativeUI.find(in: removed, id: "volume-mute") == nil
        }
        let remaining = try XCTUnwrap(windows.last?.contentView)
        _ = try await NativeUI.waitForElement(in: remaining, id: "volume-mute")
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 1)
        state.dismiss()
        try await NativeUI.waitFor("last page released its scan", in: remaining) { scheduler.jobCountForTesting == 0 }
        XCTAssertEqual(scheduler.scheduledTimerCountForTesting, 0)
    }

    func testControllerWithEmbeddedEngineAndControlledSystemBoundariesWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["NOTCHX_AUTOMATION_INTEGRATION"] == "1" else {
            throw XCTSkip("Use mise run test:automation for the native controller integration")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AutomationStore(directory: directory)
        let audio = TestOutput()
        let network = TestNetwork()
        let controller = AutomationController(audio: { audio }, network: { network })
        let session = controller.session
        let domain = "app.notchx.tests.automation.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let state = AppState(preferenceStore: defaults, preferenceDomainName: domain, automation: controller)
        for module in ModuleType.allCases { state.setModuleEnabled(module, enabled: false) }
        var running = Set<ObjectIdentifier>()
        let registry = NativeModuleRegistry(updateManager: { manager, enabled in
            if enabled { running.insert(ObjectIdentifier(manager)) }
            else { running.remove(ObjectIdentifier(manager)) }
            return true
        }, bluetoothAllowed: { false }, configureWiFi: { signal, automation in
            XCTAssertFalse(signal)
            XCTAssertTrue(automation)
        })
        controller.demandChanged = { [weak state] in
            guard let state else { return }
            registry.activateEnabledModules(in: state, demand: state.automation.serviceDemand)
        }
        state.moduleEnablementDidChange = controller.demandChanged
        controller.start(store: store)
        defer { controller.stop() }
        var rule = networkRule()
        rule.restoreOnExit = true
        network.identity = .network("Wi-Fi")
        controller.preview(rule)
        try await NativeUI.waitFor("preview without active rules") { controller.previewResult?.match == .matched }
        XCTAssertTrue(audio.writes.isEmpty)
        XCTAssertTrue(controller.preferences.rules.isEmpty)
        XCTAssertTrue(running.isEmpty)
        XCTAssertEqual(session.status, .stopped)
        var paused = networkRule("Disabled")
        paused.enabled = false
        let higher = networkRule("Earlier")
        paused.idleLockMinutes = 1
        XCTAssertTrue(controller.save(.init(rules: [paused, higher])))
        var both = rule
        both.hours = .init(start: 1, end: 2)
        both.matchAny = true
        both.idleLockMinutes = 5
        controller.preview(both)
        controller.preview(nil)
        XCTAssertNil(controller.previewResult)
        controller.preview(both)
        try await NativeUI.waitFor("isolated simulated priority") { controller.previewResult?.volume == .lower(higher) }
        XCTAssertEqual(controller.previewResult?.lock, .first)
        XCTAssertEqual(controller.previewResult?.details["wifi"], .matched)
        XCTAssertNotNil(controller.previewResult?.details["time"])
        XCTAssertNil(controller.lastLockRequest)
        XCTAssertNil(controller.receipt)
        XCTAssertTrue(audio.writes.isEmpty)
        XCTAssertTrue(running.isEmpty)
        XCTAssertEqual(session.status, .stopped)
        controller.setListingDevices(true)
        controller.preview(nil)
        XCTAssertTrue(session.inputs.listUSB)
        XCTAssertNil(session.inputs.preview)
        try await NativeUI.waitFor("USB list outlives preview") { session.status == .ready }
        controller.setListingDevices(false)
        XCTAssertEqual(session.status, .stopped)
        XCTAssertTrue(audio.writes.isEmpty)
        controller.setLockPaused(true)
        let power = AutomationRule(name: "Power", powerSource: .ac, idleLockMinutes: 5)
        XCTAssertTrue(controller.save(.init(enabled: true, rules: [power])))
        try await NativeUI.waitFor("HS2 owns power") { session.status == .ready && session.power != nil }
        XCTAssertNil(session.inputs.nativeSupply)
        state.batteryEnabled = true
        try await NativeUI.waitFor("native power replaces HS2 subscription") {
            session.status == .ready && session.inputs.nativeSupply != nil && session.power == nil
        }
        XCTAssertFalse(session.inputs.needsPower)
        state.batteryEnabled = false
        try await NativeUI.waitFor("HS2 resumes power") { session.status == .ready && session.power != nil }
        XCTAssertNil(session.inputs.nativeSupply)
        XCTAssertTrue(running.isEmpty)
        XCTAssertTrue(controller.save(.init(enabled: true, rules: [rule])))
        controller.setLockPaused(false)
        XCTAssertFalse(state.volumeHUDEnabled)
        XCTAssertFalse(state.connectivityEnabled)
        XCTAssertEqual(running, [ObjectIdentifier(VolumeManager.self), ObjectIdentifier(WiFiManager.self)])
        try await NativeUI.waitFor("saved baseline") { controller.policy.volumeWinner == rule }
        state.volumeHUDEnabled = true
        state.volumeHUDEnabled = false
        XCTAssertEqual(registry.owners[.volumeHUD], [.rule(rule.id)])
        XCTAssertTrue(audio.writes.isEmpty)
        controller.applyNow(rule.id)
        try await NativeUI.waitFor("confirmed explicit action") { controller.receipt?.result == .applied }
        XCTAssertEqual(audio.writes, [0.2])
        audio.volume = 0.4
        audio.changes.send()
        XCTAssertEqual(controller.receipt?.result, .overridden)
        network.identity = .disconnected
        try await NativeUI.waitFor("leave overridden scene") { controller.policy.volumeWinner == nil }
        XCTAssertEqual(audio.writes, [0.2])
        network.identity = .network("Wi-Fi")
        network.identity = .disconnected
        network.identity = .network("Wi-Fi")
        try await NativeUI.waitFor("debounced entry") { controller.receipt?.result == .applied }
        XCTAssertEqual(audio.writes, [0.2, 0.2])
        // Adding an independent lock rule while Tools is holding the screen
        // must preserve the existing volume scene's eventual restoration.
        controller.setLockPaused(true)
        let lock = AutomationRule(name: "Idle", wifi: "Wi-Fi", idleLockMinutes: 5)
        XCTAssertTrue(controller.save(.init(enabled: true, rules: [lock, rule])))
        try await NativeUI.waitFor("separate lock and volume priorities") {
            session.status == .ready && controller.policy.lockWinner == lock && controller.policy.volumeWinner == rule
        }
        XCTAssertFalse(session.inputs.needsIdle)
        XCTAssertTrue(controller.save(.init(enabled: true, rules: [rule])))
        controller.setLockPaused(false)
        network.identity = .hidden
        try await NativeUI.waitFor("redacted identity") { controller.policy.unknown.contains(rule.id) }
        XCTAssertEqual(audio.writes.count, 2)
        network.identity = .disconnected
        try await NativeUI.waitFor("restore original volume") { controller.receipt?.result == .restored }
        XCTAssertEqual(audio.writes, [0.2, 0.2, 0.4])
        XCTAssertEqual(store.lastAction()?.result, .restored)
        network.identity = .network("Wi-Fi")
        try await NativeUI.waitFor("second entry") { controller.receipt?.result == .applied }
        let pid = try XCTUnwrap(session.processIdentifier)
        XCTAssertEqual(kill(pid, SIGTERM), 0)
        try await NativeUI.waitFor("fresh process baseline", timeout: .seconds(8)) {
            session.restartCount == 1 && controller.policy.volumeWinner == rule
        }
        XCTAssertEqual(audio.writes.count, 4)
        controller.setLockPaused(true)
        rule.restoreOnExit = false
        XCTAssertTrue(controller.save(.init(enabled: true, rules: [rule])))
        try await NativeUI.waitFor("non-restoring baseline") { controller.policy.volumeWinner == rule }
        network.identity = .disconnected
        try await NativeUI.waitFor("leave without restoring") { controller.policy.volumeWinner == nil }
        XCTAssertEqual(audio.writes.count, 4)
        audio.volume = 0.6
        network.identity = .network("Wi-Fi")
        try await NativeUI.waitFor("reentry changes volume once") { audio.writes.count == 5 && controller.receipt?.result == .applied }
        XCTAssertEqual(audio.volume, 0.2)

        state.notificationsEnabled = true
        let feed = NotificationManager(state: state)
        feed.setEnabled(true)
        defer { feed.setEnabled(false) }
        audio.uid = "missing-output"
        controller.applyNow(rule.id)
        try await NativeUI.waitFor("failed action reaches the feed") { feed.presented?.kind == .automation }
        XCTAssertEqual(feed.latestNotification?.detail, rule.name)
        XCTAssertEqual(feed.latestNotification?.action, .rule(rule.id))
        feed.endBanner()
        controller.reload()
        try await NativeUI.waitFor("reload restores the rule baseline") { controller.policy.volumeWinner == rule }
        XCTAssertEqual(controller.receipt?.result, .unavailable)
        XCTAssertEqual(feed.recentNotifications.map(\.kind), [.automation])
        XCTAssertNil(feed.presented)
        feed.setEnabled(false)
        state.notificationsEnabled = false
        XCTAssertTrue(controller.save(.init(enabled: true, rules: [lock])))
        try await NativeUI.waitFor("lock keeps network only") { controller.policy.lockWinner == lock }
        XCTAssertEqual(running, [ObjectIdentifier(WiFiManager.self)])
        XCTAssertTrue(controller.serviceDemand.volumeRules.isEmpty)
        XCTAssertEqual(network.observationCount, 1)
        XCTAssertEqual(audio.observationCount, 1)
        XCTAssertTrue(controller.save(.init(enabled: false, rules: [lock])))
        XCTAssertTrue(running.isEmpty)
        XCTAssertEqual(session.status, .stopped)
        XCTAssertNil(controller.policy.volumeWinner)
        XCTAssertEqual(audio.writes, [0.2, 0.2, 0.4, 0.2, 0.2])
    }
}

private struct VolumeTestPage: View {
    @ObservedObject var state: AppState
    @ObservedObject var viewport: IslandViewport
    let media: MediaAppVolumeManager

    var body: some View {
        if viewport.isActive {
            let layout = viewport.layout(for: state)
            IslandContentScope(state: .fullExpanded, tab: .module(.builtIn(.volumeHUD))) {
                SystemHUDExpandedView(media: media)
            }
            .environmentObject(state)
            .environment(\.islandContentSelection, layout.selection)
        }
    }
}

@MainActor
private final class TestOutput: AutomationAudio {
    let changes = PassthroughSubject<Void, Never>()
    var observationCount = 0
    var cancellationCount = 0
    var outputChanges: AnyPublisher<Void, Never> {
        observationCount += 1
        return changes.handleEvents(receiveCancel: { [weak self] in self?.cancellationCount += 1 })
            .eraseToAnyPublisher()
    }
    var uid = "speaker"
    var volume: Float = 0.6
    var confirms = true
    var writes = [Float]()
    var selection: AutomationSelection = .failed
    var selectionAttempts = 0
    var unavailableCount = 0

    func currentOutput() -> AutomationOutput? { AutomationOutput(uid: uid, volume: volume, writable: true) }
    func selectForAutomation(uid: String) -> AutomationSelection {
        if unavailableCount > 0 {
            unavailableCount -= 1
            return .missing
        }
        selectionAttempts += 1
        if selection == .requested { self.uid = uid }
        return selection
    }
    func writeForAutomation(uid: String, volume: Float) -> Bool {
        guard uid == self.uid else { return false }
        writes.append(volume)
        if confirms { self.volume = volume }
        return true
    }
}

@MainActor
private final class TestNetwork: AutomationNetwork {
    @Published var identity: WiFiIdentity = .disconnected
    var observationCount = 0
    var cancellationCount = 0
    var identityChanges: AnyPublisher<WiFiIdentity, Never> {
        observationCount += 1
        return $identity.removeDuplicates().dropFirst()
            .handleEvents(receiveCancel: { [weak self] in self?.cancellationCount += 1 })
            .eraseToAnyPublisher()
    }
    func readIdentity() -> WiFiIdentity { identity }
    func updateWiFiInfo() {}
}
