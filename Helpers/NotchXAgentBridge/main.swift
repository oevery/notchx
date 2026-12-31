import Foundation
import Darwin

// Passive command hook. No output means the original client owns every decision.
private func runBridge() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard arguments.count == 2 || (arguments.count == 4 && arguments[2] == "--socket") else { return }
    let path = arguments.count == 4 ? arguments[3] : AgentUnixSocket.defaultPath
    guard AgentUnixSocket.ownedSocket(path) else { return }
    var input = Data()
    let deadline = ProcessInfo.processInfo.systemUptime + 1
    var bytes = [UInt8](repeating: 0, count: 16 * 1024)
    while true {
        try AgentUnixSocket.wait(STDIN_FILENO, events: Int16(POLLIN), until: deadline)
        let count = read(STDIN_FILENO, &bytes, bytes.count)
        if count < 0 && errno == EINTR { continue }
        guard count >= 0, input.count + count <= AgentHookEnvelope.maximumInputBytes else { return }
        if count == 0 { break }
        input.append(contentsOf: bytes.prefix(count))
    }
    let event = try AgentHookEnvelope.decodeHook(input, event: arguments[0], agent: arguments[1])
    try AgentUnixSocket.send(event, path: path)
}

try? runBridge()
