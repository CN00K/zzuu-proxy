import SwiftUI

@main
struct ZzuuProxyApp: App {
    @StateObject private var store = SubscriptionStore()
    @StateObject private var tunnel = TunnelManager()
    @StateObject private var settingsStore = SettingsStore()
    @StateObject private var updateChecker = UpdateChecker()
    @StateObject private var announcements = AnnouncementService()
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(tunnel)
                .environmentObject(settingsStore)
                .environmentObject(updateChecker)
                .environmentObject(announcements)
                .preferredColorScheme(colorScheme)
                .task {
                    await announcements.fetchOnLaunch()
                    await updateChecker.checkOnLaunch()
                    await store.autoUpdateIfNeeded(settings: settingsStore.settings)
                    store.scheduleExpiryNotifications(enabled: settingsStore.settings.notifyExpire)
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        Task {
                            await store.autoUpdateIfNeeded(
                                settings: settingsStore.settings)
                        }
                    }
                }
        }
    }

    private var colorScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
