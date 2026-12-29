import AppKit
import Foundation
import JavaScriptCore

@main
@MainActor
final class AutomationEntry: NSObject, NSApplicationDelegate, ConfigProblemNotifierProtocol {
    private var manager: ManagerManager?
    private var channel: AutomationChannel?
    private var configFailed = false

    static func main() {
        guard Bundle.main.bundleIdentifier == "app.notchx.automation",
              CommandLine.arguments.dropFirst() == ["--notchx-automation"] else { return }
        let application = NSApplication.shared
        let delegate = AutomationEntry()
        application.delegate = delegate
        application.setActivationPolicy(.prohibited)
        withExtendedLifetime(delegate) { application.run() }
    }

    func notify(_ problem: ConfigProblem) { configFailed = true }
    func withdraw() { configFailed = false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let config = Bundle.main.url(forResource: "NotchX", withExtension: "js"),
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              config.resolvingSymlinksInPath().deletingLastPathComponent() == Bundle.main.resourceURL?.resolvingSymlinksInPath()
        else {
            NSApp.terminate(nil)
            return
        }
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["configLocation"] = config.path
        arguments["relaunchOnReload"] = false
        arguments["importSpoonsOnOpen"] = false
        arguments["offerCrashReports"] = false
        arguments["garbageLoggingEnabled"] = false
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        guard SettingsManager.shared.configLocation.path == config.path else {
            NSApp.terminate(nil)
            return
        }

        AXSelfRequestGuard.install()
        let manager = ManagerManager(configProblemNotifier: self)
        self.manager = manager
        do {
            try manager.boot()
        } catch {
            NSApp.terminate(nil)
            return
        }
        let engine = JSEngine.shared
        guard !configFailed, let root = engine.moduleRoot,
              let receive = engine["notchxReceive"] as? JSValue, receive.isObject else {
            NSApp.terminate(nil)
            return
        }
        root.updateChecker = { DisabledUpdates() }
        engine["notchxEngineVersion"] = version
        let reply: @convention(block) (String) -> Void = { [weak self] message in
            self?.channel?.send(Data(message.utf8))
        }
        engine["notchxReply"] = reply
        channel = AutomationChannel(handle: .standardInput) { [weak self] data in
            guard let self else { return }
            guard let data, let message = String(data: data, encoding: .utf8),
                  receive.call(withArguments: [message])?.toBool() == true else {
                self.channel?.close()
                NSApp.terminate(nil)
                return
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        channel?.close()
        channel = nil
        manager?.prepareForTermination()
    }
}

private final class DisabledUpdates: UpdateChecking {
    let canCheckForUpdates = false
    func checkForUpdates() {}
}
