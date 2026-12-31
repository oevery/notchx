import Foundation
import XCTest
@testable import NotchX

enum AgentTestFixture {
    static func socket() -> String { "/tmp/nx-\(UUID().uuidString)/events.sock" }

    static func removeSocketDirectory(_ path: String) {
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: path).deletingLastPathComponent())
    }

    static func payload(_ session: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "PermissionRequest", "session_id": session, "turn_id": "turn",
            "cwd": "/private/work/project", "tool_name": "Bash",
            "tool_input": ["command": "never forward this command"]
        ])
    }

    static func permission(_ session: String = UUID().uuidString) throws -> AgentHookEnvelope {
        try AgentHookEnvelope.decodeHook(payload(session), event: "permission", agent: "codex")
    }

    static func invokeBridge(_ input: Data, path: String) async throws {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NotchXAgentBridge")
        let result = try await Task.detached {
            let process = Process(), stdin = Pipe(), stdout = Pipe()
            process.executableURL = helper
            process.arguments = ["permission", "codex", "--socket", path]
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            try process.run()
            try stdin.fileHandleForReading.close()
            try stdout.fileHandleForWriting.close()
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
            process.waitUntilExit()
            return (process.terminationStatus, try stdout.fileHandleForReading.readToEnd() ?? Data())
        }.value
        XCTAssertEqual(result.0, 0)
        XCTAssertTrue(result.1.isEmpty, "A notification hook must never emit an approval decision")
    }
}

final class AgentHookTransportTests: XCTestCase {
    func testSocketIsPrivateAndSingleOwnerAndBridgeExitsWithoutListener() async throws {
        let path = AgentTestFixture.socket()
        let server = AgentHookServer(path: path)
        defer { server.stop(); AgentTestFixture.removeSocketDirectory(path) }
        try server.start { _ in XCTFail("Unexpected event") }
        XCTAssertTrue(AgentUnixSocket.ownedSocket(path))
        XCTAssertThrowsError(try AgentHookServer(path: path).start { _ in })
        server.stop()
        XCTAssertFalse(AgentUnixSocket.ownedSocket(path))
        try await AgentTestFixture.invokeBridge(AgentTestFixture.payload(UUID().uuidString), path: path)
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: directory.path)
        XCTAssertThrowsError(try server.start { _ in })
    }

    func testPackageExposesSixHooksAndNoApprovalOutput() throws {
        let plugin = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("Magpie/notchx-alerts")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: plugin.appendingPathComponent("notify.sh").path))
        func dictionary(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: plugin.appendingPathComponent(path))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        XCTAssertEqual(try dictionary(".claude-plugin/plugin.json")["name"] as? String, MagpiePlugin.name)
        let manifest = try dictionary(".codex-plugin/plugin.json")
        XCTAssertEqual(manifest["name"] as? String, MagpiePlugin.name)
        let path = try XCTUnwrap(manifest["hooks"] as? String)
        let expected = ["hooks/hooks.json": ["UserPromptSubmit", "Stop", "PermissionRequest", "Notification"],
                        path: ["PermissionRequest", "Interrupt"]]
        XCTAssertEqual(expected.values.flatMap { $0 }.count, MagpiePlugin.hookCount)
        for (file, events) in expected {
            let hooks = try XCTUnwrap(try dictionary(file)["hooks"] as? [String: [[String: Any]]])
            XCTAssertEqual(Set(hooks.keys), Set(events))
            for name in events {
                let commands = try XCTUnwrap(hooks[name]?.first?["hooks"] as? [[String: Any]])
                let args = try XCTUnwrap(commands.first?["args"] as? [String])
                XCTAssertEqual(args.count, 2)
                guard args.count == 2 else { continue }
                let input = try JSONSerialization.data(withJSONObject: ["hook_event_name": name, "session_id": "fixture"])
                let event = try AgentHookEnvelope.decodeHook(input, event: args[0], agent: args[1])
                if name == "PermissionRequest" {
                    XCTAssertEqual(event.kind, .permission)
                    XCTAssertEqual(event.source, file == path ? .codex : .claude)
                }
            }
        }
    }

    func testMissingHooksAreRepairedWithoutReactivatingOldTargets() async throws {
        let folder = URL(fileURLWithPath: "/Applications/NotchX.app/Contents/Resources/Magpie/notchx-alerts")
        var record: [String: Any] = ["name": MagpiePlugin.name, "source": folder.path, "on": true, "agents": ["codex"]]
        let complete = (1...6).map { "\(MagpiePlugin.name)-\($0)" }
        var updates = 0
        let plugin = MagpiePlugin(folder: folder) { command in
            switch command {
            case ["library", "plugin", "list", "--json"]:
                return try JSONSerialization.data(withJSONObject: ["plugins": [record]])
            case ["library", "plugin", "agents", MagpiePlugin.name, "none"]:
                record["agents"] = [String]()
            case ["library", "plugin", "update", MagpiePlugin.name]:
                XCTAssertEqual(record["agents"] as? [String], [])
                record["hooks"] = complete
                updates += 1
            default:
                XCTFail("Unexpected plugin change")
            }
            return Data()
        }
        let missing = try await plugin.status()
        XCTAssertEqual(missing.state, .incomplete)
        XCTAssertEqual(missing.selected, ["codex"])
        let repaired = try await plugin.apply(.repair, from: missing)
        XCTAssertEqual(repaired, .init(state: .ready))
        record["agents"] = ["codex"]
        record["takes"] = [["agent": "codex", "any": true]]
        do {
            _ = try await plugin.apply(.repair, from: missing)
            XCTFail("A stale repair would clear the new selection")
        } catch MagpiePlugin.Failure.changed {}
        let refreshed = try await plugin.status()
        XCTAssertEqual(refreshed.receiving, ["codex"])
        XCTAssertEqual(updates, 1)
    }

    @MainActor
    func testSwitchesImportOnlyOnDemandAndPreserveExternalTargets() async throws {
        let folder = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("Magpie/notchx-alerts")
        let name = MagpiePlugin.name
        var selected: [String]?
        var writes: [[String]] = []
        var inventory: String? = "  Claude Code   —\n  Codex\t auto\n  Example IDE    —\n"
        let plugin = MagpiePlugin(folder: folder) { command in
            if command == ["ls"] {
                guard let inventory else { throw AdapterProcessError.timedOut }
                return Data(inventory.utf8)
            }
            if command.last == "--help" {
                if command[0] == "Unresolved" { return Data("Unresolved\nUnknown usage".utf8) }
                let names = ["Claude Code": "claude", "Codex": "codex", "Example IDE": "example-ide",
                             "Cursor CLI": "cursor", "Gemini CLI": "gemini",
                             "DeepSeek Harness": "dsh", "New Agent": "future-cli"]
                let id = try XCTUnwrap(names[command[0]])
                return Data("\(command[0])\n\nUsage:\n  magpie \(id)      show its current settings\n".utf8)
            }
            if command == ["library", "plugin", "list", "--json"] {
                guard let selected else { return Data(#"{"plugins":[]}"#.utf8) }
                let item: [String: Any] = [
                    "name": name, "source": folder.path, "on": true, "agents": selected,
                    "hooks": (1...6).map { "hook-\($0)" },
                    "takes": selected.map { ["agent": $0, "any": $0 == "codex" || $0 == "dsh"] }
                ]
                return try JSONSerialization.data(withJSONObject: ["plugins": [item]])
            }
            writes.append(command)
            switch command {
            case ["library", "plugin", "import", folder.path, "agents=codex"]: selected = ["codex"]
            case ["library", "plugin", "agents", name, "claude,codex"]: selected = ["claude", "codex"]
            case ["library", "plugin", "agents", name, "claude,other"]: selected = ["claude", "other"]
            case ["library", "plugin", "agents", name, "none"]: selected = []
            case ["library", "plugin", "agents", name, "dsh"]: selected = ["dsh"]
            case ["library", "plugin", "agents", name, "gemini"]: throw AdapterProcessError.failed(1)
            default: XCTFail("Unexpected target change: \(command)")
            }
            return Data()
        }
        let settings = AgentAlertSettings { plugin }
        settings.refresh()
        try await NativeUI.waitFor("initial status") { !settings.busy }
        XCTAssertEqual(settings.status?.state, .missing)
        XCTAssertEqual(settings.detected?.map(\.id), ["claude", "codex", "example-ide"])
        XCTAssertEqual(settings.visibleClients, [.claude, .codex])
        settings.enqueue(.select(.init("example-ide"), true))
        XCTAssertFalse(settings.busy)
        XCTAssertTrue(writes.isEmpty)
        settings.enqueue(.select(.codex, true))
        settings.enqueue(.select(.claude, true))
        try await NativeUI.waitFor("both clicks") { !settings.busy }
        XCTAssertEqual(writes, [["library", "plugin", "import", folder.path, "agents=codex"],
                                ["library", "plugin", "agents", name, "claude,codex"]])
        XCTAssertEqual(settings.status?.selected, ["codex", "claude"])
        XCTAssertEqual(settings.status?.receiving, ["codex"])
        XCTAssertEqual(settings.delivery(for: .claude), .unavailable)
        XCTAssertEqual(settings.delivery(for: .codex), .waiting)
        XCTAssertTrue(settings.attentionTitle?.contains("Claude Code") == true)

        inventory = "  Cursor CLI  —\n  Gemini CLI  —\n  Unresolved  —\n"
        settings.refresh()
        try await NativeUI.waitFor("newly detected and previously selected") { !settings.busy }
        XCTAssertEqual(settings.visibleClients, [.cursor, .gemini, .claude, .codex])
        XCTAssertTrue(settings.inventoryIncomplete)
        inventory = nil
        settings.refresh()
        try await NativeUI.waitFor("inventory failure preserves selected agents") { !settings.busy }
        XCTAssertNil(settings.detected)
        XCTAssertEqual(settings.visibleClients, [.claude, .codex])
        selected?.append("other")
        settings.enqueue(.select(.codex, false))
        try await NativeUI.waitFor("fresh target merge") { !settings.busy }
        XCTAssertEqual(settings.status?.selected, ["other", "claude"])
        selected = ["claude"]
        settings.enqueue(.select(.claude, false))
        try await NativeUI.waitFor("all off") { !settings.busy }
        XCTAssertEqual(settings.status?.selected, [])
        XCTAssertEqual(settings.status?.state, .ready)
        XCTAssertNil(settings.attentionTitle)
        inventory = "unexpected output"
        settings.refresh()
        try await NativeUI.waitFor("malformed inventory") { !settings.busy }
        XCTAssertTrue(settings.inventoryIncomplete)
        inventory = "  Example IDE hidden  —\n  Claude Code  CLI not found\n"
        settings.refresh()
        try await NativeUI.waitFor("no supported clients") { !settings.busy }
        XCTAssertEqual(settings.detected, [])
        XCTAssertFalse(settings.inventoryIncomplete)
        XCTAssertTrue(settings.visibleClients.isEmpty)
        inventory = "  Gemini CLI  —\n"
        settings.refresh()
        try await NativeUI.waitFor("Gemini installed") { !settings.busy }
        settings.enqueue(.select(.gemini, true))
        try await NativeUI.waitFor("failed selection readback") { !settings.busy }
        XCTAssertNotNil(settings.message)
        XCTAssertEqual(settings.status?.selected, [])
        inventory = "  New Agent  —\n  DeepSeek Harness  —\n  DeepSeek Harness  —\n"
        selected = ["future-cli"]
        settings.refresh()
        try await NativeUI.waitFor("external target can be removed") { !settings.busy }
        XCTAssertEqual(settings.visibleClients.map(\.name), ["New Agent", "DeepSeek Harness"])
        settings.enqueue(.select(.init("future-cli"), false))
        try await NativeUI.waitFor("unknown target disappears when deselected") { !settings.busy }
        XCTAssertEqual(settings.visibleClients.map(\.id), ["dsh"])
        let client = try XCTUnwrap(settings.visibleClients.first)
        settings.enqueue(.select(client, true))
        try await NativeUI.waitFor("new agent selection readback") { !settings.busy }
        XCTAssertEqual(settings.status?.selected, ["dsh"])
        XCTAssertEqual(settings.delivery(for: client), .configured)
    }

    @MainActor
    func testAlertStatusFollowsEachClientAcrossRequestsEventsAndReselection() async throws {
        let folder = try XCTUnwrap(AgentAlertSettings.pluginFolder)
        var agents = ["codex", "cursor"]
        var hookCount = 6
        let plugin = MagpiePlugin(folder: folder) { command in
            XCTAssertEqual(command, ["library", "plugin", "list", "--json"])
            let record: [String: Any] = [
                "name": MagpiePlugin.name, "source": folder.path, "on": true, "agents": agents,
                "hooks": (1...hookCount).map { "hook-\($0)" },
                "takes": agents.map { ["agent": $0, "any": true] }
            ]
            return try JSONSerialization.data(withJSONObject: ["plugins": [record]])
        }
        let alerts = AgentAlertSettings { plugin }
        let path = AgentTestFixture.socket()
        let manager = AgentManager(server: AgentHookServer(path: path), gateway: nil, alerts: alerts)
        defer {
            manager.setEnabled(false)
            AgentTestFixture.removeSocketDirectory(path)
        }
        manager.setEnabled(true)
        manager.setPanel(.activity, owner: UUID())
        try await NativeUI.waitFor("panel reads Magpie targets") { !alerts.busy }
        XCTAssertEqual(alerts.delivery(for: .codex), .waiting)
        XCTAssertNil(alerts.attentionTitle)
        let request = MagpieConcurrency.Request(id: 1, agent: "codex", session: nil, model: nil, effort: nil, ms: 40)
        manager.updateActivity(.init(requests: 1, waiting: 0, active: [request]))
        XCTAssertNil(alerts.attentionTitle, "A model request can precede the first hook even when the client trusts it")
        manager.updateActivity(.init(requests: 0, waiting: 0, active: []))
        XCTAssertEqual(alerts.delivery(for: .codex), .waiting)
        XCTAssertNil(alerts.attentionTitle)
        let event = try AgentTestFixture.permission()
        manager.receive(event, generation: UUID())
        XCTAssertEqual(alerts.delivery(for: .codex), .waiting)
        manager.receive(event, generation: manager.lifecycleGeneration)
        XCTAssertEqual(alerts.delivery(for: .codex), .connected(event.sentAt))
        XCTAssertEqual(alerts.delivery(for: .cursor), .waiting)
        XCTAssertNil(alerts.attentionTitle)
        XCTAssertEqual(manager.overview.alerts.first?.target.url, event.target.url)

        agents = ["cursor"]
        alerts.refreshForPanel()
        try await NativeUI.waitFor("external deselection") { !alerts.busy }
        XCTAssertEqual(alerts.delivery(for: .codex), .inactive)
        manager.receive(try AgentTestFixture.permission(), generation: manager.lifecycleGeneration)
        try await NativeUI.waitFor("late event while deselected") { !alerts.busy }
        agents.append("codex")
        alerts.refreshForPanel()
        try await NativeUI.waitFor("external reselection") { !alerts.busy }
        XCTAssertEqual(alerts.delivery(for: .codex), .waiting)
        XCTAssertNil(alerts.attentionTitle)
        agents.append("claude")
        let message = try AgentHookEnvelope.decodeHook(Data(#"{"hook_event_name":"UserPromptSubmit"}"#.utf8),
                                                       event: "prompt", agent: "auto")
        manager.receive(message, generation: manager.lifecycleGeneration)
        XCTAssertEqual(message.source, .auto)
        let permission = try AgentHookEnvelope.decodeHook(AgentTestFixture.payload(UUID().uuidString),
                                                          event: "permission", agent: "claude")
        manager.receive(permission, generation: manager.lifecycleGeneration)
        try await NativeUI.waitFor("first event after external selection") {
            alerts.delivery(for: .claude) == .connected(permission.sentAt)
        }
        XCTAssertEqual(alerts.delivery(for: .codex), .waiting)
        hookCount = 5
        alerts.refreshForPanel()
        try await NativeUI.waitFor("incomplete hook distribution") { !alerts.busy }
        XCTAssertNotNil(alerts.attentionTitle)
        hookCount = 6
        alerts.refreshForPanel()
        try await NativeUI.waitFor("restored hook distribution") { !alerts.busy }
        XCTAssertNil(alerts.attentionTitle, "Repair clears the warning even before a hook arrives")
        manager.receive(try AgentTestFixture.permission(), generation: manager.lifecycleGeneration)
        manager.setEnabled(false)
        XCTAssertEqual(alerts.delivery(for: .codex), .waiting)
    }

    func testMinimalEnvelopeDropsPrivateInputAndRejectsWrongEvent() throws {
        let data = try AgentTestFixture.payload(UUID().uuidString)
        let event = try AgentHookEnvelope.decodeHook(data, event: "permission", agent: "codex")
        let encoded = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        XCTAssertFalse(encoded.contains("never forward"))
        XCTAssertFalse(encoded.contains("/private/work"))
        XCTAssertEqual(event.project, "project")
        XCTAssertThrowsError(try AgentHookEnvelope.decodeHook(data, event: "interrupted", agent: "codex"))
        XCTAssertThrowsError(try AgentHookEnvelope.decodeHook(data, event: "permission", agent: "auto"))
        XCTAssertNil(try AgentHookEnvelope.decodeHook(data, event: "permission", agent: "claude").target.url)
        let missingThread = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "PermissionRequest", "conversation_id": UUID().uuidString
        ])
        let reminder = try AgentHookEnvelope.decodeHook(missingThread, event: "permission", agent: "codex")
        XCTAssertEqual(reminder.notice, .approval)
        XCTAssertNil(reminder.target.url)
    }
}
