import Foundation

enum CalendarPresentation {
    static func formatted(_ date: Date, template: String, locale: Locale = L10n.locale,
                          timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    static func timeRange(start: Date, end: Date, locale: Locale = L10n.locale, timeZone: TimeZone = .current) -> String {
        "\(formatted(start, template: "jmm", locale: locale, timeZone: timeZone)) - \(formatted(end, template: "jmm", locale: locale, timeZone: timeZone))"
    }
}

enum CalendarIssue: Equatable {
    case permission, denied, restricted, writeOnly, unknown, loadingCalendars, noCalendars, noSelection

    var message: String {
        switch self {
        case .permission: L10n.text("Allow calendar access to see your schedule.")
        case .denied: L10n.text("Calendar access is off.")
        case .restricted: L10n.text("Restricted by macOS settings.")
        case .writeOnly: L10n.text("Full access is required to read events.")
        case .unknown: L10n.text("Unknown. Check macOS Calendar privacy settings.")
        case .loadingCalendars: L10n.text("Loading calendars…")
        case .noCalendars: L10n.text("No calendars available")
        case .noSelection: L10n.text("No calendars selected")
        }
    }

    var action: String? {
        switch self {
        case .loadingCalendars: nil
        case .noSelection: L10n.text("Choose calendars")
        case .noCalendars: L10n.text("Calendar settings")
        case .restricted: L10n.text("Review access")
        case .denied, .writeOnly: L10n.text("Open System Settings")
        default: L10n.text("Manage calendar access")
        }
    }

    var symbol: String {
        switch self {
        case .loadingCalendars: "ellipsis"
        case .noCalendars: "calendar.badge.exclamationmark"
        case .noSelection: "line.3.horizontal.decrease"
        case .permission: "calendar.badge.plus"
        case .restricted: "lock.shield"
        case .writeOnly: "pencil"
        case .denied, .unknown: "lock.fill"
        }
    }
}

struct CalendarEventLinks {
    let meeting: URL?
    let platform: String?
    let webpage: URL?

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    init(_ event: CalendarEventSnapshot) {
        var candidates = [event.meetingURL].compactMap { $0 }
        for text in [event.location, event.notes].compactMap({ $0 }) {
            let matches = Self.detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
            candidates.append(contentsOf: matches.compactMap(\.url))
        }
        var conference: (URL, String)?
        var ordinary: URL?
        for url in candidates {
            guard let host = url.host?.lowercased(), !host.isEmpty,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            if let name = Self.platform(host: host, path: url.path) {
                if conference == nil { conference = (url, name) }
            } else if ordinary == nil {
                ordinary = url
            }
        }
        meeting = conference?.0
        platform = conference?.1
        webpage = ordinary
    }

    private static func platform(host: String, path: String) -> String? {
        func matches(_ pattern: String) -> Bool {
            path.range(of: pattern, options: .regularExpression) != nil
        }
        switch host {
        case "meet.google.com":
            guard matches("^/([a-z]{3}-[a-z]{4}-[a-z]{3}|lookup/[A-Za-z0-9_-]+)/?$") else { return nil }
            return "Google Meet"
        case "teams.microsoft.com":
            guard matches("^/meet/[0-9]+/?$") || matches("^/l/meetup-join/[A-Za-z0-9_-]+(:|%3[aA])[^/[:space:]]+/[0-9]+/?$") else { return nil }
            return "Microsoft Teams"
        case "meeting.tencent.com":
            guard matches("^/dm/[A-Za-z0-9_-]+/?$") else { return nil }
            return L10n.text("Tencent Meeting")
        case "vc.feishu.cn":
            guard matches("^/j/[0-9]+/?$") else { return nil }
            return L10n.text("Feishu")
        default:
            guard host == "zoom.us" || host.hasSuffix(".zoom.us"),
                  matches("^/([jsw]/[0-9]+|my/[A-Za-z0-9._-]+)/?$") else { return nil }
            return "Zoom"
        }
    }
}

extension CalendarEventSnapshot {
    var displayTitle: String {
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return L10n.text("Untitled") }
        return title
    }

    func timeLabel(calendar: Calendar) -> String {
        func format(_ date: Date, _ template: String) -> String {
            CalendarPresentation.formatted(date, template: template, timeZone: calendar.timeZone)
        }
        if isAllDay {
            let last = max(startDate, endDate.addingTimeInterval(-1))
            guard !calendar.isDate(startDate, inSameDayAs: last) else { return L10n.text("All Day") }
            return "\(L10n.text("All Day")) · \(format(startDate, "MMMd")) – \(format(last, "MMMd"))"
        }
        if !calendar.isDate(startDate, inSameDayAs: endDate) {
            return "\(format(startDate, "MMMdjmm")) – \(format(endDate, "MMMdjmm"))"
        }
        return CalendarPresentation.timeRange(start: startDate, end: endDate, timeZone: calendar.timeZone)
    }

    func countdown(at now: Date, compact: Bool = false) -> String? {
        guard !isAllDay, endDate > now else { return nil }
        let active = startDate <= now
        let seconds = (active ? endDate : startDate).timeIntervalSince(now)
        if !active && seconds < 60 { return compact ? L10n.text("<1m") : L10n.text("Soon") }
        let minutes = Int(ceil(seconds / 60))
        if compact {
            if minutes >= 60 {
                return active ? L10n.format("%d:%02d left", minutes / 60, minutes % 60)
                    : L10n.format("in %d:%02d", minutes / 60, minutes % 60)
            }
            return active ? L10n.format("%dm left", minutes) : L10n.format("%dm", minutes)
        }
        if active {
            if minutes >= 60 { return L10n.format("%dh %dm remaining", minutes / 60, minutes % 60) }
            return L10n.format("%d min remaining", minutes)
        }
        if minutes < 60 { return L10n.format("in %d min", minutes) }
        return L10n.format("in %dh %dm", minutes / 60, minutes % 60)
    }
}
