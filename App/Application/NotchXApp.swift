import SwiftUI

@main
struct NotchXApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @AppStorage(L10n.preferenceKey) private var language = AppLanguage.system.rawValue

    var body: some Scene {
        // The delegate routes both the application command and the status menu
        // to the same native window, including during first-run setup.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button(L10n.text("Settings...")) { appDelegate.requestSettings() }
                        .keyboardShortcut(",", modifiers: .command)
                        .id(language)
                }
            }
    }
}
