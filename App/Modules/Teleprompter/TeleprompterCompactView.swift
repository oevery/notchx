import SwiftUI

struct TeleprompterCompactView: View {
    @Environment(\.islandContentActive) private var contentActive
    @Environment(\.islandMotion) private var motion
    @ObservedObject private var manager = TeleprompterManager.shared
    @ObservedObject private var speech = TeleprompterManager.shared.speechRecognizer

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: iconName)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(manager.isPlaying ? 0.9 : 0.45))
                .symbolEffect(.pulse, isActive: contentActive && manager.isPlaying && !motion.reduced)

            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(manager.hasScript ? 0.8 : 0.35))
                .lineLimit(1)
        }
    }

    private var iconName: String {
        if speech.error != nil && !manager.isCountingDown { return "exclamationmark.triangle.fill" }
        return manager.listeningMode.iconName
    }

    private var label: String {
        guard manager.hasScript else { return L10n.text("No script") }
        if let seconds = manager.countdownValue { return String(seconds) }
        if let error = speech.error, manager.listeningMode == .wordTracking {
            return error
        }
        if manager.listeningMode == .wordTracking { return manager.trackingStatus }
        if manager.isPlaying { return L10n.format("Playing · %d%%", Int(manager.readingProgress * 100)) }
        return manager.listeningMode.label
    }
}
