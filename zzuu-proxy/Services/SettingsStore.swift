import Foundation

@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: AppSettings {
        didSet { scheduleSave() }
    }

    private var saveTask: Task<Void, Never>?

    init() {
        settings = AppSettings.load()
    }

    /// 备份恢复整份替换：立即落盘，不等防抖
    func replace(with restored: AppSettings) {
        var sanitized = restored
        sanitized.sanitize()
        settings = sanitized
        sanitized.save()
    }

    /// 防抖落盘：文本框逐字输入不每键全量编码写盘
    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = settings
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            snapshot.save()
            _ = self
        }
    }
}
