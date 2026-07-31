import SwiftUI

@main
struct GitHubBarNotifierApp: App {
    @StateObject private var store = NotificationStore()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environmentObject(store)
                .frame(width: 400, height: 500)
        } label: {
            Image(systemName: store.unreadCount > 0 ? "bell.badge.fill" : "bell.fill")
        }
        .menuBarExtraStyle(.window)

        Window("GitHub Bar Notifier — Settings", id: "settings") {
            SettingsView()
                .environmentObject(store)
        }
        .windowResizability(.contentSize)
    }
}
