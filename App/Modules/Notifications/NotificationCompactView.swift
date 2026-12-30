import SwiftUI

struct NotificationCompactView: View {
    @ObservedObject private var manager = NotificationManager.shared

    var body: some View {
        HStack(spacing: 6) {
            if let latestNotification = manager.latestNotification {
                let preview = manager.displayNotification(latestNotification)
                Image(systemName: preview.icon)
                    .font(.system(size: 10))
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)

                Text(verbatim: preview.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer(minLength: 0)

                if manager.recentNotifications.count > 1 {
                    Text("\(manager.recentNotifications.count)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.7))
                }
            } else {
                Text("No notifications")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.5))
            }
        }
    }
}
