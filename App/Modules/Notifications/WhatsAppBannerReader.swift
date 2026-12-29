import AppKit
import ApplicationServices

/// Reads only the visible banner text used to enrich an observed log event.
@MainActor
struct WhatsAppBannerReader {
    func snapshotHasSignal(_ snapshot: (senderName: String?, previewText: String?)) -> Bool {
        snapshot.senderName != nil || snapshot.previewText != nil
    }

    func snapshotIsComplete(_ snapshot: (senderName: String?, previewText: String?)) -> Bool {
        snapshot.senderName != nil && snapshot.previewText != nil
    }

    func snapshotScore(_ snapshot: (senderName: String?, previewText: String?)) -> Int {
        var score = 0
        if let senderName = snapshot.senderName, !IslandNotification.looksLikeAppLabel(senderName) {
            score += 2
        }
        if let previewText = snapshot.previewText, !IslandNotification.looksLikeAppLabel(previewText) {
            score += 3
            if previewText.count >= 8 {
                score += 1
            }
        }
        return score
    }

    func capture() -> (senderName: String?, previewText: String?) {
        guard AXIsProcessTrusted() else {
            return (nil, nil)
        }

        let allCandidates =
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
            + NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter")
            + NSWorkspace.shared.runningApplications.filter { app in
                let name = (app.localizedName ?? "").lowercased()
                let bundleIdentifier = (app.bundleIdentifier ?? "").lowercased()
                return name.contains("notificationcenter")
                    || name.contains("notification center")
                    || name.contains("usernotificationcenter")
                    || name.contains("controlcenter")
                    || bundleIdentifier.contains("notificationcenter")
                    || bundleIdentifier.contains("controlcenter")
            }

        var seenProcessIDs = Set<pid_t>()
        let candidateApps = allCandidates
            .filter { app in
                guard app.processIdentifier > 0 else { return false }
                return seenProcessIDs.insert(app.processIdentifier).inserted
            }
            .sorted(by: { lhs, rhs in
                notificationUIProcessPriority(lhs) < notificationUIProcessPriority(rhs)
            })

        guard !candidateApps.isEmpty else {
            return (nil, nil)
        }

        var bestSnapshot: (senderName: String?, previewText: String?) = (nil, nil)
        var bestScore = snapshotScore(bestSnapshot)

        for app in candidateApps {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            let texts = collectAXText(from: root, maxDepth: 10, maxNodes: 1200)
            guard !texts.isEmpty else { continue }

            let snapshot = parseWhatsAppTextSnapshot(from: texts)
            let score = snapshotScore(snapshot)
            if score > bestScore {
                bestSnapshot = snapshot
                bestScore = score
            }

            if snapshotIsComplete(snapshot) {
                return snapshot
            }
        }

        return bestSnapshot
    }

    private func notificationUIProcessPriority(_ app: NSRunningApplication) -> Int {
        let bundleIdentifier = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()

        if bundleIdentifier.contains("usernotificationcenter") || name.contains("usernotificationcenter") {
            return 0
        }
        if bundleIdentifier == "com.apple.notificationcenterui" || name == "notificationcenter" || name.contains("notification center") {
            return 1
        }
        if bundleIdentifier == "com.apple.controlcenter" || name.contains("controlcenter") {
            return 2
        }
        return 3
    }

    private func collectAXText(from root: AXUIElement, maxDepth: Int, maxNodes: Int) -> [String] {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var visitedCount = 0
        var results: [String] = []

        while !queue.isEmpty && visitedCount < maxNodes {
            let (element, depth) = queue.removeFirst()
            visitedCount += 1

            appendStringAttribute(kAXTitleAttribute as CFString, from: element, into: &results)
            appendStringAttribute(kAXValueAttribute as CFString, from: element, into: &results)
            appendStringAttribute(kAXDescriptionAttribute as CFString, from: element, into: &results)
            appendStringAttribute("AXLabel" as CFString, from: element, into: &results)
            appendStringAttribute("AXHelp" as CFString, from: element, into: &results)

            guard depth < maxDepth else { continue }
            let childAttributes: [CFString] = [
                kAXChildrenAttribute as CFString,
                kAXVisibleChildrenAttribute as CFString,
                "AXContents" as CFString,
                "AXRows" as CFString
            ]

            for attribute in childAttributes {
                for child in childElements(of: element, attribute: attribute) {
                    queue.append((child, depth + 1))
                }
            }
        }

        return results
    }

    private func appendStringAttribute(_ attribute: CFString, from element: AXUIElement, into output: inout [String]) {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value else {
            return
        }

        if let string = value as? String {
            let normalized = string
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalized.isEmpty {
                output.append(normalized)
            }
            return
        }

        if let attributed = value as? NSAttributedString {
            let normalized = attributed.string
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalized.isEmpty {
                output.append(normalized)
            }
        }
    }

    private func childElements(of element: AXUIElement, attribute: CFString) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value else {
            return []
        }

        if let elements = value as? [AXUIElement] {
            return elements
        }

        return []
    }

    private func parseWhatsAppTextSnapshot(from rawTexts: [String]) -> (senderName: String?, previewText: String?) {
        var cleaned: [String] = []
        for text in rawTexts {
            guard let normalized = sanitizeSnapshotToken(text) else { continue }
            if cleaned.last?.localizedCaseInsensitiveCompare(normalized) != .orderedSame {
                cleaned.append(normalized)
            }
        }

        guard !cleaned.isEmpty else {
            return (nil, nil)
        }

        let filtered = cleaned.filter { text in
            !isActionLabel(text) && !isTimeLikeLabel(text)
        }

        guard !filtered.isEmpty else {
            return (nil, nil)
        }

        for token in filtered {
            if let inline = parseInlineSenderPreview(from: token) {
                return inline
            }
        }

        struct SnapshotCandidate {
            let senderName: String?
            let previewText: String?
            let score: Int
        }

        func buildCandidate(senderName: String?, previewText: String?) -> SnapshotCandidate? {
            let normalizedSender = cleanedSenderLabel(senderName)
            let normalizedPreview = cleanedPreviewLabel(previewText, senderName: normalizedSender)

            guard normalizedSender != nil || normalizedPreview != nil else {
                return nil
            }

            var score = 0
            if let sender = normalizedSender {
                score += 4
                if sender.count <= 28 {
                    score += 1
                }
            }
            if let preview = normalizedPreview {
                score += 5
                if preview.count >= 10 {
                    score += 1
                }
                if preview.split(whereSeparator: \.isWhitespace).count >= 2 {
                    score += 1
                }
            }
            if normalizedSender != nil && normalizedPreview != nil {
                score += 3
            }

            return SnapshotCandidate(
                senderName: normalizedSender,
                previewText: normalizedPreview,
                score: score
            )
        }

        var bestCandidate: SnapshotCandidate?
        func consider(senderName: String?, previewText: String?) {
            guard let candidate = buildCandidate(senderName: senderName, previewText: previewText) else {
                return
            }
            if bestCandidate == nil || candidate.score > bestCandidate?.score ?? 0 {
                bestCandidate = candidate
            }
        }

        let lookAhead = 6
        for (index, token) in filtered.enumerated() where IslandNotification.looksLikeAppLabel(token) {
            guard index + 1 < filtered.count else { continue }
            let endIndex = min(filtered.count, index + 1 + lookAhead)
            let window = Array(filtered[(index + 1)..<endIndex])
            guard !window.isEmpty else { continue }

            let sender = window.first(where: { isLikelySenderLabel($0) })
            var preview: String?

            if let sender,
               let senderIndex = window.firstIndex(of: sender),
               senderIndex + 1 < window.count {
                preview = window[(senderIndex + 1)...].first {
                    isLikelyPreviewLabel($0, excluding: sender)
                }
            }

            if preview == nil {
                preview = window.first { isLikelyPreviewLabel($0, excluding: sender) }
            }

            consider(senderName: sender, previewText: preview)
        }

        for index in filtered.indices {
            let first = filtered[index]
            let second = index + 1 < filtered.count ? filtered[index + 1] : nil
            let third = index + 2 < filtered.count ? filtered[index + 2] : nil

            if isLikelySenderLabel(first) {
                consider(senderName: first, previewText: second)
                consider(senderName: first, previewText: third)
            }

            if let second, isLikelySenderLabel(second) {
                consider(senderName: second, previewText: third)
            }

            if isLikelyPreviewLabel(first, excluding: nil) {
                consider(senderName: nil, previewText: first)
            }
        }

        if let bestCandidate {
            return (
                senderName: bestCandidate.senderName,
                previewText: bestCandidate.previewText
            )
        }

        if let preview = filtered.first(where: { isLikelyPreviewLabel($0, excluding: nil) }) {
            return (
                senderName: nil,
                previewText: cleanedPreviewLabel(preview, senderName: nil)
            )
        }

        return (nil, nil)
    }

    private func sanitizeSnapshotToken(_ value: String) -> String? {
        guard let raw = IslandNotification.sanitizedString(value) else { return nil }
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return collapsed
    }

    private func isActionLabel(_ value: String) -> Bool {
        let lowered = value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch lowered {
        case "open", "close", "clear all", "notifications", "notification center", "options", "reply", "mark as read":
            return true
        default:
            return false
        }
    }

    private func parseInlineSenderPreview(from value: String) -> (senderName: String?, previewText: String?)? {
        guard let text = IslandNotification.sanitizedString(value), text.contains(":") else { return nil }

        let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }

        let sender = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)

        guard isLikelySenderLabel(sender) else { return nil }

        let normalizedSender = cleanedSenderLabel(sender)
        let normalizedPreview = cleanedPreviewLabel(preview, senderName: normalizedSender)

        guard normalizedSender != nil || normalizedPreview != nil else {
            return nil
        }

        return (
            senderName: normalizedSender,
            previewText: normalizedPreview
        )
    }

    private func isLikelySenderLabel(_ value: String) -> Bool {
        guard let token = cleanedSenderLabel(value) else { return false }
        guard token.count >= 2, token.count <= 64 else { return false }
        guard !token.contains(":"), !token.contains("http://"), !token.contains("https://") else { return false }

        let wordCount = token.split(whereSeparator: \.isWhitespace).count
        guard wordCount >= 1, wordCount <= 8 else { return false }

        if token.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?")) != nil && token.count > 24 {
            return false
        }

        return true
    }

    private func isLikelyPreviewLabel(_ value: String, excluding sender: String?) -> Bool {
        guard let preview = cleanedPreviewLabel(value, senderName: sender) else {
            return false
        }
        guard preview.count >= 2 else { return false }
        let lowered = preview.lowercased()
        if lowered == "preview unavailable" {
            return false
        }
        return true
    }

    private func cleanedSenderLabel(_ value: String?) -> String? {
        guard let token = IslandNotification.sanitizedString(value) else { return nil }
        guard !IslandNotification.looksLikeAppLabel(token), !isTimeLikeLabel(token), !isActionLabel(token) else {
            return nil
        }
        return token
    }

    private func cleanedPreviewLabel(_ value: String?, senderName: String?) -> String? {
        guard var preview = IslandNotification.sanitizedString(value) else { return nil }
        guard !IslandNotification.looksLikeAppLabel(preview), !isTimeLikeLabel(preview), !isActionLabel(preview) else {
            return nil
        }

        if let senderName {
            let senderPrefix = "\(senderName):"
            if preview.lowercased().hasPrefix(senderPrefix.lowercased()) {
                preview = String(preview.dropFirst(senderPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if preview.localizedCaseInsensitiveCompare(senderName) == .orderedSame {
                return nil
            }
        }

        return preview.isEmpty ? nil : preview
    }

    private func isTimeLikeLabel(_ value: String) -> Bool {
        let lowered = value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if lowered == "just now" {
            return true
        }
        if lowered.hasSuffix(" ago") || lowered.hasSuffix("m ago") || lowered.hasSuffix("h ago") {
            return true
        }
        return false
    }
}
