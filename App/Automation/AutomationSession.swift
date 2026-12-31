import Combine
import Foundation

/// Frames for an old revision still consume sequence numbers on the same socket.
struct AutomationStream {
    enum Disposition { case accept, ignore, resync, invalid }
    private var sequence = 0

    mutating func receive(_ snapshot: AutomationSnapshot, session: UUID, revision: Int) -> Disposition {
        guard snapshot.version == AutomationRequest.protocolVersion, snapshot.session == session,
              snapshot.revision > 0, snapshot.revision <= revision, snapshot.sequence > 0 else { return .invalid }
        guard snapshot.sequence > sequence else { return .ignore }
        let gap = snapshot.sequence != sequence + 1
        sequence = snapshot.sequence
        guard snapshot.revision == revision else { return .ignore }
        return gap ? .resync : .accept
    }
}

@MainActor
final class AutomationSession: ObservableObject {
    enum Failure {
        case missingEngine, launch, connection, timeout, incompatible

        var title: String {
            switch self {
            case .missingEngine: return L10n.text("Embedded engine is missing or invalid")
            case .launch: return L10n.text("Engine could not start")
            case .connection: return L10n.text("Engine connection lost")
            case .timeout: return L10n.text("Engine response timed out")
            case .incompatible: return L10n.text("Incompatible engine response")
            }
        }
    }

    private struct Manifest: Decodable {
        let version: String
        let bundleID: String
        let `protocol`: Int
    }

    enum Status: Equatable {
        case stopped, starting, syncing, ready, retrying, failed

        var title: String {
            switch self {
            case .stopped: return L10n.text("Stopped")
            case .starting: return L10n.text("Starting")
            case .syncing: return L10n.text("Syncing")
            case .ready: return L10n.text("Ready")
            case .retrying: return L10n.text("Reconnecting")
            case .failed: return L10n.text("Automation unavailable")
            }
        }
    }

    @Published private(set) var status: Status = .stopped
    @Published private(set) var restartCount = 0
    @Published private(set) var lastResponse: Date?
    @Published private(set) var lastFailure: Failure?
    @Published private(set) var responseMilliseconds: Int?
    @Published private(set) var devices: [USBDevice] = []
    @Published private(set) var ambiguousDevices = false
    @Published private(set) var power: AutomationSnapshot.Power?
    @Published private(set) var bluetoothAllowed: Bool?
    var onSnapshot: ((AutomationSnapshot, Bool) -> Void)?
    var onDisconnect: (() -> Void)?

    private(set) var inputs = AutomationInputs()
    private var process: Process?
    var processIdentifier: Int32? { process?.processIdentifier }
    private var channel: AutomationChannel?
    private var generation = UUID()
    private var revision = 0
    private var stream = AutomationStream()
    private var awaitingBaseline = true
    private var watchdog: Task<Void, Never>?
    private var restart: Task<Void, Never>?
    private var failures: [TimeInterval] = []
    private var sentAt: TimeInterval?
    private(set) var engineVersion: String?
    private let helper: URL
    private let executable: URL

    init(bundle: Bundle = .main) {
        helper = bundle.bundleURL.resolvingSymlinksInPath().appendingPathComponent("Contents/Helpers/NotchXAutomation.app")
        executable = helper.appendingPathComponent("Contents/MacOS/Hammerspoon 2")
    }

    private func embeddedVersion() -> String? {
        let file = helper.appendingPathComponent("Contents/Resources/Hammerspoon2.json")
        guard executable.resolvingSymlinksInPath().path == executable.path,
              file.resolvingSymlinksInPath().path == file.path,
              FileManager.default.isExecutableFile(atPath: executable.path),
              let data = try? Data(contentsOf: file),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.protocol == AutomationRequest.protocolVersion, manifest.bundleID == "app.notchx.automation",
              let bundle = Bundle(url: helper), bundle.bundleIdentifier == manifest.bundleID,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == manifest.version
        else { return nil }
        return manifest.version
    }

    func configure(_ next: AutomationInputs, resync: Bool = false) {
        guard next != inputs || resync else { return }
        inputs = next
        guard next.needed else { stop(); return }
        if !next.listUSB {
            devices = []
            ambiguousDevices = false
        }
        if next.batteryDevices.isEmpty { bluetoothAllowed = nil }
        if !next.needsPower { power = nil }
        guard status != .failed, restart == nil else { return }
        if channel == nil { launch() }
        else { sendConfiguration() }
    }

    func retry() {
        guard inputs.needed, status == .failed || status == .retrying else { return }
        failures.removeAll()
        restart?.cancel()
        restart = nil
        launch()
    }

    private func launch() {
        let token = UUID()
        generation = token
        status = .starting
        stream = AutomationStream()
        awaitingBaseline = true
        engineVersion = embeddedVersion()
        guard engineVersion != nil else {
            failed(token, reason: .missingEngine)
            return
        }
        do {
            let endpoints = try AutomationChannel.pair()
            defer { try? endpoints.child.close() }
            let child = Process()
            child.executableURL = executable
            child.arguments = ["--notchx-automation"]
            child.standardInput = endpoints.child
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            child.environment = ["LLVM_PROFILE_FILE": "/dev/null"]
            child.terminationHandler = { [weak self] _ in
                Task { @MainActor in self?.failed(token) }
            }
            try child.run()
            process = child
            channel = AutomationChannel(handle: endpoints.parent) { [weak self] message in
                guard let self, self.generation == token else { return }
                guard let message else { self.failed(token); return }
                self.receive(message)
            }
            sendConfiguration()
        } catch {
            failed(token, reason: .launch)
        }
    }

    func requestIdleLock(for id: UUID) {
        guard status == .ready, inputs.rules.contains(where: { $0.id == id && $0.idleLockMinutes != nil }) else { return }
        sendConfiguration(requestLock: id)
    }

    private func sendConfiguration(requestLock: UUID? = nil) {
        revision += 1
        let request = AutomationRequest(session: generation, revision: revision, rules: inputs.rules,
                                        listUSB: inputs.listUSB, observePower: inputs.observePower,
                                        batteryDevices: inputs.batteryDevices, nativeSupply: inputs.nativeSupply,
                                        preview: inputs.preview, comparison: inputs.comparison,
                                        requestLock: requestLock)
        guard let data = try? JSONEncoder().encode(request), data.count <= AutomationFrames.maximum else {
            failed(generation, reason: .incompatible)
            return
        }
        if !awaitingBaseline && requestLock == nil { status = .syncing }
        sentAt = ProcessInfo.processInfo.systemUptime
        channel?.send(data)
        watchdog?.cancel()
        watchdog = Task { [weak self, generation, revision] in
            do { try await Task.sleep(for: .seconds(5), clock: .suspending) } catch { return }
            guard self?.revision == revision else { return }
            self?.failed(generation, reason: .timeout)
        }
    }

    private func receive(_ data: Data) {
        guard let snapshot = try? JSONDecoder().decode(AutomationSnapshot.self, from: data),
              snapshot.engineVersion == engineVersion else {
            failed(generation, reason: .incompatible)
            return
        }
        switch stream.receive(snapshot, session: generation, revision: revision) {
        case .ignore: return
        case .invalid:
            failed(generation, reason: .incompatible)
            return
        case .resync:
            onDisconnect?()
            awaitingBaseline = true
            status = .syncing
            sendConfiguration()
            return
        case .accept: break
        }
        guard snapshot.isValid(for: inputs) else {
            failed(generation, reason: .incompatible)
            return
        }
        watchdog?.cancel()
        watchdog = nil
        if let sentAt {
            responseMilliseconds = Int(((ProcessInfo.processInfo.systemUptime - sentAt) * 1000).rounded())
            self.sentAt = nil
        }
        let baseline = awaitingBaseline
        awaitingBaseline = false
        status = .ready
        lastResponse = Date()
        let choices = USBDevice.uniqueDevices(snapshot.devices)
        if devices != choices { devices = choices }
        ambiguousDevices = choices.count != snapshot.devices.count
        if power != snapshot.power { power = snapshot.power }
        bluetoothAllowed = snapshot.bluetoothAllowed
        // The helper consumes the sample once. Retire it before another event
        // on this revision, without resyncing the running actions.
        if snapshot.preview != nil {
            inputs.preview = nil
            inputs.comparison = []
        }
        onSnapshot?(snapshot, baseline)
        if !inputs.needed && status == .ready { stop() }
    }

    private func failed(_ token: UUID, reason: Failure = .connection) {
        guard token == generation else { return }
        lastFailure = reason
        releaseChild()
        onDisconnect?()
        let now = ProcessInfo.processInfo.systemUptime
        failures.removeAll { now - $0 > 60 }
        failures.append(now)
        guard reason != .missingEngine, reason != .incompatible, failures.count < 3, inputs.needed else {
            status = .failed
            return
        }
        status = .retrying
        let delay = failures.count
        restart = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay), clock: .suspending) } catch { return }
            guard let self, self.inputs.needed else { return }
            self.restart = nil
            self.restartCount += 1
            self.launch()
        }
    }

    func stop() {
        inputs = AutomationInputs()
        restart?.cancel()
        restart = nil
        failures.removeAll()
        releaseChild()
        status = .stopped
    }

    private func releaseChild() {
        generation = UUID()
        watchdog?.cancel()
        watchdog = nil
        channel?.close()
        channel = nil
        devices = []
        ambiguousDevices = false
        power = nil
        bluetoothAllowed = nil
        guard let child = process else { return }
        process = nil
        // Closing the socket is the graceful shutdown signal, even on parent death.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if child.isRunning { child.terminate() }
        }
    }
}
