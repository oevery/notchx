import Combine
import Darwin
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
        let registry = NativeModuleRegistry(updateManager: { type, start in
            let id = ObjectIdentifier(type)
            if start { XCTAssertTrue(running.insert(id).inserted) }
            else { XCTAssertNotNil(running.remove(id)) }
            return true
        }, bluetoothAllowed: { true })
        let one = networkRule(), two = networkRule("Other")
        let audio = ObjectIdentifier(VolumeManager.self)
        let wifi = ObjectIdentifier(WiFiManager.self)
        let bluetooth = ObjectIdentifier(BluetoothManager.self)
        registry.activateEnabledModules(in: state, rules: [one, two])
        XCTAssertEqual(running, [audio, wifi])
        registry.activateEnabledModules(in: state, rules: [one, two])
        state.setModuleEnabled(.volumeHUD, enabled: true)
        state.setModuleEnabled(.connectivity, enabled: true)
        registry.activateEnabledModules(in: state, rules: [one])
        XCTAssertEqual(running, [audio, wifi, bluetooth])
        state.setModuleEnabled(.volumeHUD, enabled: false)
        state.setModuleEnabled(.connectivity, enabled: false)
        registry.activateEnabledModules(in: state, rules: [one])
        XCTAssertEqual(running, [audio, wifi])
        XCTAssertEqual(registry.owners[.volumeHUD], [.rule(one.id)])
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
        XCTAssertFalse(policy.permits(second.id, rules: rules))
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
        XCTAssertEqual(policy.preview(first, match: .matched, rules: rules), .takesPriority(second.name))
        policy.setManualOverride(second)
        XCTAssertEqual(policy.accept(snapshot([first.id, second.id]), rules: rules, baseline: false), .none)
        XCTAssertEqual(policy.preview(second, match: .matched, rules: rules), .lowerPriority(first.name))
        XCTAssertEqual(policy.accept(snapshot([]), rules: rules, baseline: false), .leave(first))
        XCTAssertEqual(policy.accept(snapshot([first.id]), rules: rules, baseline: false), .apply(first))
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

    func testLogWindowCoversEnergyThrottlingAndIsBoundedAfterSleep() {
        let previous = Date()
        XCTAssertEqual(WhatsAppLogSource.lookback(lastSuccess: nil, now: previous), 20)
        XCTAssertEqual(WhatsAppLogSource.lookback(lastSuccess: previous, now: previous.addingTimeInterval(60)), 65)
        XCTAssertEqual(WhatsAppLogSource.lookback(lastSuccess: previous, now: previous.addingTimeInterval(7200)), 180)
        XCTAssertEqual(WhatsAppLogSource.lookback(lastSuccess: previous, now: previous.addingTimeInterval(-40)), 20)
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
        let lastPID = try XCTUnwrap(session.processIdentifier)
        session.configure(AutomationInputs())
        XCTAssertEqual(session.status, .stopped)
        try await NativeUI.waitFor("owned child exited") { kill(lastPID, 0) != 0 && errno == ESRCH }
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
        let state = AppState(preferenceStore: defaults, preferenceDomainName: domain)
        for module in ModuleType.allCases { state.setModuleEnabled(module, enabled: false) }
        var running = Set<ObjectIdentifier>()
        let registry = NativeModuleRegistry(updateManager: { manager, enabled in
            if enabled { running.insert(ObjectIdentifier(manager)) }
            else { running.remove(ObjectIdentifier(manager)) }
            return true
        }, bluetoothAllowed: { false })
        controller.demandChanged = { [weak controller] in
            registry.activateEnabledModules(in: state, rules: controller?.preferences.activeRules ?? [])
        }
        controller.start(store: store)
        defer { controller.stop() }
        var rule = networkRule()
        rule.restoreOnExit = true
        network.identity = .network("Wi-Fi")
        controller.preview(rule)
        try await NativeUI.waitFor("preview without active rules") { controller.previewResult == .matched }
        XCTAssertTrue(audio.writes.isEmpty)
        XCTAssertTrue(controller.preferences.rules.isEmpty)
        controller.preview(nil)
        XCTAssertEqual(session.status, .stopped)
        XCTAssertTrue(controller.save(.init(enabled: true, rules: [rule])))
        XCTAssertFalse(state.volumeHUDEnabled)
        XCTAssertFalse(state.connectivityEnabled)
        XCTAssertEqual(running, [ObjectIdentifier(VolumeManager.self), ObjectIdentifier(WiFiManager.self)])
        try await NativeUI.waitFor("saved baseline") { controller.policy.winner == rule }
        XCTAssertTrue(audio.writes.isEmpty)
        controller.applyNow(rule.id)
        try await NativeUI.waitFor("confirmed explicit action") { controller.receipt?.result == .applied }
        XCTAssertEqual(audio.writes, [0.2])
        audio.volume = 0.4
        audio.changes.send()
        XCTAssertEqual(controller.receipt?.result, .overridden)
        network.identity = .disconnected
        try await NativeUI.waitFor("leave overridden scene") { controller.policy.winner == nil }
        XCTAssertEqual(audio.writes, [0.2])
        network.identity = .network("Wi-Fi")
        network.identity = .disconnected
        network.identity = .network("Wi-Fi")
        try await NativeUI.waitFor("debounced entry") { controller.receipt?.result == .applied }
        XCTAssertEqual(audio.writes, [0.2, 0.2])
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
            session.restartCount == 1 && controller.policy.winner == rule
        }
        XCTAssertEqual(audio.writes.count, 4)
        XCTAssertTrue(controller.save(.init(enabled: false, rules: [rule])))
        XCTAssertTrue(running.isEmpty)
        XCTAssertEqual(session.status, .stopped)
        XCTAssertNil(controller.policy.winner)
        XCTAssertEqual(audio.writes.count, 4)
    }
}

@MainActor
private final class TestOutput: AutomationAudio {
    let changes = PassthroughSubject<Void, Never>()
    var outputChanges: AnyPublisher<Void, Never> { changes.eraseToAnyPublisher() }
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
    var identityChanges: AnyPublisher<WiFiIdentity, Never> {
        $identity.removeDuplicates().dropFirst().eraseToAnyPublisher()
    }
    func readIdentity() -> WiFiIdentity { identity }
    func updateWiFiInfo() {}
}
