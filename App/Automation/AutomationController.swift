import AppKit
import Combine
import Foundation

@MainActor
protocol AutomationNetwork: AnyObject {
    var identityChanges: AnyPublisher<WiFiIdentity, Never> { get }
    func readIdentity() -> WiFiIdentity
    func updateWiFiInfo()
}

extension WiFiManager: AutomationNetwork {
    var identityChanges: AnyPublisher<WiFiIdentity, Never> {
        $identity.removeDuplicates().dropFirst().eraseToAnyPublisher()
    }
}

@MainActor
final class AutomationController: ObservableObject {
    @Published private(set) var preferences = AutomationPreferences()
    @Published private(set) var policy = AutomationPolicy()
    @Published private(set) var receipt: AutomationReceipt?
    @Published private(set) var previewResult: AutomationPolicy.Preview?
    @Published private(set) var lockPaused = false
    @Published private(set) var lastLockRequest: (ruleID: UUID, date: Date)?
    @Published private(set) var idleUnavailable = false
    @Published private(set) var readFailed = false
    @Published private(set) var writeFailed = false
    @Published private(set) var receiptWriteFailed = false
    let session = AutomationSession()
    var onActionFailure: ((AutomationReceipt, String) -> Void)?
    var demandChanged: (() -> Void)?
    private(set) var serviceDemand = AutomationServiceDemand()
    var batteryLevelsChanged: (([String: Int]) -> Void)?
    private let audio: () -> any AutomationAudio
    private let network: () -> any AutomationNetwork
    private let now: () -> Date
    @Published private(set) var draft: AutomationRule?
    private var batteryDevices: [String] = []
    private var store: AutomationStore?
    private var observingPower: AnyCancellable?
    private var observingNetwork: AnyCancellable?
    private var observingOutput: AnyCancellable?
    private var clockObservers = Set<AnyCancellable>()
    private var deadline: Timer?
    private var idleLock = IdleLockSchedule()
    private var idleCheck: Task<Void, Never>?
    private var pendingOutput: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var listingDevices = false
    private var configuring = false
    private var sleeping = false
    private lazy var actions = AutomationActions(audio: audio) { [weak self] action in
        self?.record(action) ?? false
    }

    init(audio: @escaping @MainActor () -> any AutomationAudio = { VolumeManager.shared },
         network: @escaping @MainActor () -> any AutomationNetwork = { WiFiManager.shared },
         now: @escaping () -> Date = Date.init) {
        self.audio = audio
        self.network = network
        self.now = now
    }

    func start(store: AutomationStore = .init(
        directory: URL.applicationSupportDirectory.appendingPathComponent("NotchX/Automation", isDirectory: true)
    )) {
        guard self.store == nil else { return }
        self.store = store
        session.onSnapshot = { [weak self] snapshot, baseline in
            self?.accept(snapshot, baseline: baseline)
        }
        session.onDisconnect = { [weak self] in self?.resetActivity() }
        reload()
    }

    func reload() {
        guard let store else { return }
        do {
            preferences = try store.load()
            receipt = store.lastAction()
            receiptWriteFailed = false
            readFailed = false
            writeFailed = false
        } catch {
            preferences = AutomationPreferences()
            readFailed = true
        }
        reconfigure()
    }

    @discardableResult
    func save(_ next: AutomationPreferences) -> Bool {
        guard let store, !readFailed else { return false }
        guard next != preferences else {
            writeFailed = false
            return true
        }
        do {
            try store.save(next)
            writeFailed = false
            let changed = preferences.activeRules != next.activeRules
            let keepVolume = preferences.volumeRules == next.volumeRules
            previewResult = nil
            draft = nil
            preferences = next
            if changed { reconfigure(keepVolume: keepVolume) }
            else if session.inputs.preview != nil { refresh() }
            return true
        } catch {
            writeFailed = true
            return false
        }
    }

    /// When the battery feature already owns IOPS, share that observation.
    /// Otherwise only rules using the power source subscribe to hs.power.
    func useNativePower(_ enabled: Bool) {
        guard enabled != (observingPower != nil) else { return }
        observingPower = nil
        if enabled {
            observingPower = BatteryManager.shared.$supply.removeDuplicates().dropFirst()
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }
        }
        refresh()
    }

    func requestBatteries(_ addresses: [String]) {
        guard store != nil else { return }
        let next = Array(Set(addresses)).sorted()
        guard !next.isEmpty || next != batteryDevices else { return }
        batteryDevices = next
        refresh(force: true)
    }

    func setListingDevices(_ enabled: Bool) {
        guard store != nil, listingDevices != enabled else { return }
        listingDevices = enabled
        refresh()
    }

    func preview(_ rule: AutomationRule?) {
        guard store != nil, draft != nil || rule != nil || previewResult != nil else { return }
        draft = rule
        previewResult = nil
        refresh(force: rule != nil)
    }

    func setLockPaused(_ paused: Bool) {
        guard lockPaused != paused else { return }
        lockPaused = paused
        guard preferences.activeRules.contains(where: \.locksScreen) else { return }
        resetIdleLock()
        refresh()
    }

    func stop() {
        observingPower = nil
        observingNetwork = nil
        observingOutput = nil
        clockObservers.removeAll()
        deadline?.invalidate()
        deadline = nil
        refreshTask?.cancel()
        refreshTask = nil
        session.stop()
        resetActivity()
        store = nil
        sleeping = false
        serviceDemand = AutomationServiceDemand()
        draft = nil
        listingDevices = false
        demandChanged = nil
        batteryLevelsChanged = nil
        batteryDevices = []
    }

    private func cancelPendingOutput() {
        pendingOutput?.cancel()
        pendingOutput = nil
        if var pending = receipt, pending.result == .pending {
            pending.result = .uncertain
            _ = record(pending)
        }
    }

    private func resetActivity() {
        resetIdleLock()
        policy = AutomationPolicy()
        previewResult = nil
        cancelPendingOutput()
        actions.cancel()
    }

    private func resetIdleLock() {
        idleCheck?.cancel()
        idleCheck = nil
        idleLock = IdleLockSchedule()
        idleUnavailable = false
    }

    private func reconfigure(keepVolume: Bool = false) {
        configuring = true
        refreshTask?.cancel()
        refreshTask = nil
        if keepVolume {
            resetIdleLock()
            previewResult = nil
        } else {
            resetActivity()
        }
        deadline?.invalidate()
        deadline = nil
        let rules = preferences.activeRules
        serviceDemand = AutomationServiceDemand(rules: rules)
        if serviceDemand.networkRules.isEmpty {
            observingNetwork = nil
        } else if observingNetwork == nil {
            observingNetwork = network().identityChanges.sink { [weak self] _ in self?.scheduleRefresh() }
        }
        if serviceDemand.volumeRules.isEmpty {
            observingOutput = nil
        } else if observingOutput == nil {
            observingOutput = audio().outputChanges.sink { [weak self] _ in
                guard let self, let rule = self.actions.observeOutput() else { return }
                self.policy.setManualOverride(rule)
            }
        }
        if rules.isEmpty {
            clockObservers.removeAll()
            sleeping = false
        } else if clockObservers.isEmpty {
            observeClock()
        }
        // Install consumers before the registry starts their sources.
        // The first configuration reads the current values after activation.
        demandChanged?()
        configuring = false
        refresh(force: true)
    }

    private func observeClock() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.sleeping = true
                self?.cancelPendingOutput()
                self?.resetIdleLock()
                self?.refreshTask?.cancel()
                self?.deadline?.invalidate()
            }.store(in: &clockObservers)
        let center = NotificationCenter.default
        Publishers.Merge3(workspace.publisher(for: NSWorkspace.didWakeNotification),
                          center.publisher(for: .NSSystemClockDidChange),
                          center.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: RunLoop.main).sink { [weak self] event in
                if event.name == NSWorkspace.didWakeNotification {
                    self?.sleeping = false
                    self?.resetIdleLock()
                }
                self?.scheduleRefresh()
            }.store(in: &clockObservers)
    }

    func refreshNetworkPermission(monitoring: Bool) {
        if monitoring { network().updateWiFiInfo() }
        if draft?.wifi != nil { refresh(force: true) }
    }

    private func scheduleRefresh() {
        guard !sleeping, !configuring else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.refreshTask = nil
            self?.refresh(force: true)
        }
    }

    static func nextBoundary(rules: [AutomationRule], now: Date, calendar: Calendar) -> Date? {
        let points = rules.compactMap(\.hours).flatMap { [$0.start, $0.end] }
        guard !points.isEmpty else { return nil }
        var dates = Set(points).flatMap { minute in
            [Calendar.RepeatedTimePolicy.first, .last].compactMap { occurrence in
                calendar.nextDate(after: now, matching: DateComponents(hour: minute / 60, minute: minute % 60),
                                  matchingPolicy: .nextTime, repeatedTimePolicy: occurrence)
            }
        }
        // At a fall-back transition the wall clock can re-enter a time window
        // before either of its endpoints is reached for the second time.
        if let transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: now) {
            dates.append(transition)
        }
        return dates.min()
    }

    private var comparisonRules: [AutomationRule] {
        guard let draft, !preferences.enabled else { return [] }
        return preferences.rules.filter { $0.enabled && $0.id != draft.id }
    }

    private func inputs() -> AutomationInputs {
        let time = Calendar.current.dateComponents([.hour, .minute], from: now())
        let minute = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        let peers = comparisonRules
        let needsNetwork = observingNetwork != nil || draft?.wifi != nil || peers.contains { $0.wifi != nil }
        let identity: WiFiIdentity = needsNetwork ? network().readIdentity() : .unavailable
        func condition(_ rule: AutomationRule) -> AutomationCondition {
            AutomationCondition(rule: rule, network: identity, minute: minute, lockPaused: lockPaused)
        }
        return AutomationInputs(rules: preferences.activeRules.map(condition), listUSB: listingDevices,
                                batteryDevices: batteryDevices,
                                nativeSupply: observingPower == nil ? nil : BatteryManager.shared.supply,
                                preview: draft.map(condition), comparison: peers.map(condition))
    }

    private func refresh(force: Bool = false) {
        guard !sleeping, !configuring, store != nil else { return }
        // UI-only demand must not shorten a pending network debounce.
        if refreshTask != nil, !preferences.activeRules.isEmpty { return }
        refreshTask?.cancel()
        refreshTask = nil
        session.configure(inputs(), resync: force)
        deadline?.invalidate()
        deadline = nil
        if let when = Self.nextBoundary(rules: preferences.activeRules, now: now(), calendar: .current) {
            let timer = Timer(fire: when, interval: 0, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.refresh(force: true) }
            }
            RunLoop.main.add(timer, forMode: .common)
            deadline = timer
        }
    }

    private func accept(_ snapshot: AutomationSnapshot, baseline: Bool) {
        guard refreshTask == nil, !sleeping else { return }
        let rules = preferences.activeRules
        if snapshot.preview != nil, let draft {
            previewResult = AutomationPolicy.preview(draft, snapshot: snapshot, rules: preferences.rules)
            self.draft = nil
        }
        guard session.inputs == inputs() else {
            scheduleRefresh()
            return
        }
        if !batteryDevices.isEmpty { batteryLevelsChanged?(snapshot.levels ?? [:]) }
        let decision = policy.accept(snapshot, rules: rules, baseline: baseline)
        updateIdleLock(snapshot.screen)
        switch decision {
        case .none: break
        case .apply(let rule): apply(rule)
        case .leave(let rule):
            cancelPendingOutput()
            pendingOutput = Task { [weak self] in
                guard let self, !Task.isCancelled, self.policy.volumeWinner == nil,
                      self.refreshTask == nil, self.session.inputs == self.inputs() else { return }
                await self.actions.leave(rule)
            }
        }
    }

    private func updateIdleLock(_ screen: AutomationSnapshot.Screen?) {
        if let requested = screen?.requested { lastLockRequest = (requested, now()) }
        idleCheck?.cancel()
        idleCheck = nil
        idleUnavailable = screen != nil && screen?.idleSeconds == nil
        let step = idleLock.next(rule: policy.lockWinner, screen: screen, now: ProcessInfo.processInfo.systemUptime)
        switch step {
        case .stopped: break
        case .sample(let delay):
            idleCheck = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay), clock: .suspending) } catch { return }
                self?.refresh(force: true)
            }
        case .request(let id):
            session.requestIdleLock(for: id)
        }
    }

    func canApplyNow(_ rule: AutomationRule) -> Bool {
        session.status == .ready && !sleeping && refreshTask == nil
            && policy.permitsVolume(rule.id, rules: preferences.activeRules)
            && (receiptWriteFailed || receipt?.ruleID != rule.id || receipt?.result != .pending)
    }

    func applyNow(_ id: UUID) {
        guard let rule = preferences.activeRules.first(where: { $0.id == id }),
              canApplyNow(rule), session.inputs == inputs() else { return }
        policy.setManualOverride(nil)
        apply(rule)
    }

    private func eligible(_ rule: AutomationRule) -> Bool {
        !sleeping && refreshTask == nil && session.status == .ready
            && policy.permitsVolume(rule.id, rules: preferences.activeRules)
            && session.inputs == inputs()
    }

    private func apply(_ rule: AutomationRule) {
        cancelPendingOutput()
        pendingOutput = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let result = await self.actions.apply(rule) { self.eligible(rule) }
            if !Task.isCancelled, result == .overridden { self.policy.setManualOverride(rule) }
        }
    }

    private func record(_ action: AutomationReceipt) -> Bool {
        guard let store else { return false }
        do {
            try store.record(action)
            receipt = action
            if [.failed, .unavailable].contains(action.result),
               let rule = preferences.rules.first(where: { $0.id == action.ruleID }) {
                onActionFailure?(action, rule.name)
            }
            receiptWriteFailed = false
            return true
        } catch {
            receiptWriteFailed = true
            return false
        }
    }
}
