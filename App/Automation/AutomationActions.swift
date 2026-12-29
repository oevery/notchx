import Combine
import Foundation

enum AutomationSelection { case missing, requested, failed }

@MainActor
protocol AutomationAudio: AnyObject {
    var outputChanges: AnyPublisher<Void, Never> { get }
    func currentOutput() -> AutomationOutput?
    func selectForAutomation(uid: String) -> AutomationSelection
    func writeForAutomation(uid: String, volume: Float) -> Bool
}

extension VolumeManager: AutomationAudio {
    var outputChanges: AnyPublisher<Void, Never> {
        $volume.combineLatest($outputDeviceName)
            .dropFirst().receive(on: RunLoop.main)
            .map { _ in () }.eraseToAnyPublisher()
    }

    func selectForAutomation(uid: String) -> AutomationSelection {
        refreshOutputDevices()
        let matches = outputDevices.filter { $0.uid == uid }
        guard let target = matches.first else { return .missing }
        guard matches.count == 1 else { return .failed }
        selectOutputDevice(target.id)
        return controlError == nil ? .requested : .failed
    }

    func writeForAutomation(uid: String, volume: Float) -> Bool {
        guard let device = currentOutput(), device.uid == uid, device.writable else { return false }
        setVolume(volume)
        return controlError == nil
    }
}

/// Only a confirmed write owns a possible restoration. An override, a changed
/// output or a lost session releases that ownership, even if the value returns.
@MainActor
final class AutomationActions {
    private struct Restoration {
        let rule: AutomationRule
        let original: Float
        let applied: Float

        func matches(_ output: AutomationOutput?) -> Bool {
            guard let output, output.uid == rule.outputUID, let volume = output.volume else { return false }
            return abs(volume - applied) <= 0.001
        }
    }

    private var restoration: Restoration?
    private let audio: () -> any AutomationAudio
    private let record: (AutomationReceipt) -> Bool

    init(audio: @escaping () -> any AutomationAudio, record: @escaping (AutomationReceipt) -> Bool) {
        self.audio = audio
        self.record = record
    }

    func cancel() { restoration = nil }

    @discardableResult
    func observeOutput() -> AutomationRule? {
        guard let saved = restoration, !saved.matches(audio().currentOutput()) else { return nil }
        restoration = nil
        _ = finish(saved.rule, .overridden)
        return saved.rule
    }

    @discardableResult
    func apply(_ rule: AutomationRule, eligible: () -> Bool = { true }) async -> AutomationResult {
        guard !Task.isCancelled, eligible() else { return .unavailable }
        let output = audio()
        let initial = output.currentOutput()
        let previous = restoration
        restoration = nil
        if initial?.uid != rule.outputUID {
            guard rule.selectOutput, rule.usb != nil else { return finish(rule, .unavailable) }
            guard begin(rule) else { return .failed }
            if let failure = await waitForOutput(rule, initial: initial, eligible: eligible) {
                return finish(rule, failure)
            }
        }
        guard !Task.isCancelled, eligible(), let current = output.currentOutput(),
              current.uid == rule.outputUID, current.writable, let before = current.volume
        else { return finish(rule, .unavailable) }
        let value = Float(rule.volume) / 100
        if abs(before - value) <= 0.001 {
            if previous?.rule == rule, previous?.matches(current) == true { restoration = previous }
            return finish(rule, .applied)
        }
        guard begin(rule) else { return .failed }
        return await write(rule, value: value, original: before)
    }

    /// USB arrival can precede CoreAudio registration. Poll for discovery and
    /// confirmation only. Once selection was attempted, never issue it again.
    private func waitForOutput(_ rule: AutomationRule, initial: AutomationOutput?,
                               eligible: () -> Bool) async -> AutomationResult? {
        let output = audio()
        var selectionSent = false
        for _ in 0..<20 {
            guard !Task.isCancelled, eligible() else { return .unavailable }
            let current = output.currentOutput()
            if current?.uid == rule.outputUID { return nil }
            if let initial, let current, initial != current { return .overridden }
            if !selectionSent {
                switch output.selectForAutomation(uid: rule.outputUID) {
                case .missing: break
                case .failed: return .failed
                case .requested:
                    selectionSent = true
                    if output.currentOutput()?.uid == rule.outputUID { return nil }
                }
            }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return .uncertain }
        }
        return selectionSent ? .uncertain : .unavailable
    }

    func leave(_ rule: AutomationRule) async {
        guard !Task.isCancelled, let saved = restoration, saved.rule.id == rule.id else { return }
        restoration = nil
        guard rule.restoreOnExit else { return }
        let current = audio().currentOutput()
        guard saved.matches(current), current?.writable == true else {
            _ = finish(rule, .overridden)
            return
        }
        guard begin(rule) else { return }
        _ = await write(rule, value: saved.original, original: nil)
    }

    private func write(_ rule: AutomationRule, value: Float, original: Float?) async -> AutomationResult {
        let output = audio()
        guard output.writeForAutomation(uid: rule.outputUID, volume: value) else { return finish(rule, .failed) }
        // Some drivers acknowledge asynchronously. Read back the same device
        // without repeating the command or accepting a different device's echo.
        for attempt in 0...5 {
            if attempt > 0 {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return .uncertain }
            }
            guard !Task.isCancelled, let current = output.currentOutput(), current.uid == rule.outputUID else { break }
            if let confirmed = current.volume, abs(confirmed - value) <= 0.01 {
                if let original {
                    restoration = Restoration(rule: rule, original: original, applied: confirmed)
                    return finish(rule, .applied)
                }
                return finish(rule, .restored)
            }
        }
        return finish(rule, .uncertain)
    }

    private func begin(_ rule: AutomationRule) -> Bool {
        record(AutomationReceipt(ruleID: rule.id, date: Date(), result: .pending))
    }

    private func finish(_ rule: AutomationRule, _ result: AutomationResult) -> AutomationResult {
        guard !Task.isCancelled else { return .uncertain }
        _ = record(AutomationReceipt(ruleID: rule.id, date: Date(), result: result))
        return result
    }
}
