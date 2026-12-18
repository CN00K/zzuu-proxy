import Foundation

@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: AppSettings {
        didSet { settings.save() }
    }

    init() {
        settings = AppSettings.load()
    }
}
