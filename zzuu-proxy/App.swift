import SwiftUI

@main
struct ZzuuProxyApp: App {
    @StateObject private var store = SubscriptionStore()
    @StateObject private var tunnel = TunnelManager()
    @StateObject private var settingsStore = SettingsStore()
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(tunnel)
                .environmentObject(settingsStore)
                .preferredColorScheme(colorScheme)
                .task {
                    await store.autoUpdateIfNeeded(globalHours: settingsStore.settings.autoUpdateHours)
                    store.scheduleExpiryNotifications(enabled: settingsStore.settings.notifyExpire)
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task {
                            await store.autoUpdateIfNeeded(
                                globalHours: settingsStore.settings.autoUpdateHours)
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
