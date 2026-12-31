import ServiceManagement
import Combine

/// System registration is authoritative; a failed write never leaves a guessed UI value.
@MainActor
final class LaunchAtLoginState: ObservableObject {
    static let shared = LaunchAtLoginState(needsApproval: { SMAppService.mainApp.status == .requiresApproval })
    @Published private(set) var isEnabled = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var requiresApproval = false
    var statusMessage: String? {
        requiresApproval ? L10n.text("Allow NotchX in System Settings → General → Login Items.") : errorMessage
    }
    private let needsApproval: () -> Bool
    private let read: () -> Bool
    private let write: (Bool) throws -> Void

    init(needsApproval: @escaping () -> Bool = { false },
         read: @escaping () -> Bool = { LaunchAtLogin.isEnabled },
         write: @escaping (Bool) throws -> Void = { try LaunchAtLogin.setEnabled($0) }) {
        self.needsApproval = needsApproval
        self.read = read
        self.write = write
        refresh()
    }

    func refresh() {
        let actual = read()
        let pending = needsApproval()
        if actual != isEnabled || pending != requiresApproval { errorMessage = nil }
        isEnabled = actual
        requiresApproval = pending
    }

    func setEnabled(_ enabled: Bool) {
        errorMessage = nil
        do { try write(enabled) }
        catch { errorMessage = error.localizedDescription }
        refresh()
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        guard isEnabled != enabled else { return }
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }

}
