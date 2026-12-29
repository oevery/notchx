import Foundation

struct WhatsAppLogEvent: Sendable {
    let eventID: String
    let timestamp: Date
    let avatarURL: String?
}

enum WhatsAppLogSource {
    /// Scheduled scans may be delayed by energy-saving mode. Overlap the
    /// previous successful scan, with a cap for wake and clock changes.
    static func lookback(lastSuccess: Date?, now: Date) -> Int {
        guard let lastSuccess else { return 20 }
        let elapsed = now.timeIntervalSince(lastSuccess)
        return Int(min(180, max(20, elapsed.rounded(.up) + 5)))
    }

    static func fetch(seconds: Int) async -> [WhatsAppLogEvent]? {
        let arguments = [
            "show",
            "--style", "compact",
            "--last", "\(seconds)s",
            "--predicate",
            "process == \"NotificationCenter\" AND eventMessage CONTAINS[c] \"whatsapp\""
        ]

        guard let data = try? await AdapterProcessRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/log"), arguments: arguments,
            timeout: 5, maximumOutputBytes: 2 * 1024 * 1024),
              let output = String(data: data, encoding: .utf8) else {
            return nil
        }

        let timestampFormatter = DateFormatter()
        timestampFormatter.locale = Locale(identifier: "en_US_POSIX")
        timestampFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"

        let addOrUpdatePattern = #"addOrUpdate listItem:\s+(net\.whatsapp\.WhatsApp:[^\s]+)"#
        let addOrUpdateRegex = try? NSRegularExpression(pattern: addOrUpdatePattern)
        let imagePattern = #"proxyIdentifier=([A-F0-9-]+\.png)"#
        let imageRegex = try? NSRegularExpression(pattern: imagePattern)
        var events: [WhatsAppLogEvent] = []
        var recentImageEvents: [(timestamp: Date, avatarURL: String)] = []

        for line in output.split(whereSeparator: \.isNewline) {
            let text = String(line)

            let timestampText = String(text.prefix(23))
            let timestamp = timestampFormatter.date(from: timestampText) ?? Date()

            if let imageRegex,
               let imageMatch = imageRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let imageRange = Range(imageMatch.range(at: 1), in: text) {
                let imageName = String(text[imageRange])
                let imagePath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Intents/Images/\(imageName)")
                if FileManager.default.fileExists(atPath: imagePath) {
                    recentImageEvents.append((timestamp: timestamp, avatarURL: URL(fileURLWithPath: imagePath).absoluteString))
                    if recentImageEvents.count > 20 {
                        recentImageEvents.removeFirst(recentImageEvents.count - 20)
                    }
                }
            }

            guard text.contains("addOrUpdate listItem:") else { continue }

            var eventID = text
            if let addOrUpdateRegex,
               let match = addOrUpdateRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range(at: 1), in: text) {
                eventID = String(text[range])
            }

            let avatarURL = recentImageEvents
                .filter { abs($0.timestamp.timeIntervalSince(timestamp)) <= 30 }
                .sorted(by: { abs($0.timestamp.timeIntervalSince(timestamp)) < abs($1.timestamp.timeIntervalSince(timestamp)) })
                .first?
                .avatarURL

            events.append(WhatsAppLogEvent(eventID: eventID, timestamp: timestamp, avatarURL: avatarURL))
        }

        return events
    }
}
