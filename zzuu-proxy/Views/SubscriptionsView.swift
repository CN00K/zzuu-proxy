import SwiftUI
import UniformTypeIdentifiers

struct SubscriptionsView: View {
    @EnvironmentObject private var store: SubscriptionStore
    @Environment(\.colorScheme) private var scheme
    @State private var urlText = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var showScanner = false
    @State private var showFileImporter = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    EditorialHeader(section: "SUBSCRIPTIONS", title: "订阅")
                        .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 4, trailing: 20))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("粘贴 Clash 订阅链接", text: $urlText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.subheadline.monospaced())
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(Theme.grouped(scheme),
                                        in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        HStack(spacing: 8) {
                            Button("导入链接") { Task { await importURL() } }
                                .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: false))
                                .disabled(busy || urlText.isEmpty)
                            Button { showScanner = true } label: {
                                Label("扫码", systemImage: "qrcode.viewfinder")
                            }
                            .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                            Button { showFileImporter = true } label: {
                                Label("文件", systemImage: "folder")
                            }
                            .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                            Spacer()
                            if busy { ProgressView() }
                        }
                        if let errorText {
                            Text(errorText).font(.footnote).foregroundStyle(.red)
                        }
                    }
                    .padding(.vertical, 6)
                } header: {
                    MonoLabel(text: "Import / 导入订阅")
                }
                .listRowBackground(Theme.card(scheme))
                .listRowSeparatorTint(Theme.hairline(scheme))

                Section {
                    if store.subscriptions.isEmpty {
                        Text("还没有订阅").foregroundStyle(.secondary)
                    }
                    ForEach(store.subscriptions) { sub in
                        subscriptionRow(sub)
                    }
                    .onDelete { offsets in
                        for index in offsets { store.delete(store.subscriptions[index]) }
                    }
                } header: {
                    MonoLabel(text: "Mine / 我的订阅")
                }
                .listRowBackground(Theme.card(scheme))
                .listRowSeparatorTint(Theme.hairline(scheme))

                Section {
                    Color.clear.frame(height: 72)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .pageBackground()
            .navigationBarHidden(true)
            .sheet(isPresented: $showScanner) {
                QRScannerView { code in
                    showScanner = false
                    urlText = code
                    Task { await importURL() }
                }
            }
            .fileImporter(isPresented: $showFileImporter,
                          allowedContentTypes: [.yamlConfig, .text, .data]) { result in
                Task { await importFile(result) }
            }
        }
    }

    private func subscriptionRow(_ sub: Subscription) -> some View {
        let selected = store.selected?.id == sub.id
        return Button {
            store.selectedID = sub.id
        } label: {
            HStack(spacing: 12) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.foreground(scheme))
                } else {
                    Image(systemName: "circle")
                        .foregroundStyle(Color.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(sub.name)
                        .foregroundStyle(Theme.foreground(scheme))
                        .lineLimit(1)
                    Text(detailLine(sub))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if sub.urlString != nil {
                    Button {
                        Task { await refresh(sub) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(Theme.foreground(scheme))
                    }
                    .buttonStyle(.borderless)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func detailLine(_ sub: Subscription) -> String {
        var parts: [String] = []
        if sub.total > 0 { parts.append("剩余 \(Format.bytes(sub.remainingBytes))") }
        if let expire = sub.expireDate { parts.append("到期 \(Format.date(expire))") }
        parts.append("更新 \(Format.date(sub.updatedAt))")
        return parts.joined(separator: " · ")
    }

    private func importURL() async {
        busy = true
        errorText = nil
        defer { busy = false }
        do {
            try await store.importFromURL(urlText)
            urlText = ""
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func refresh(_ sub: Subscription) async {
        busy = true
        errorText = nil
        defer { busy = false }
        do { try await store.refresh(sub) } catch { errorText = error.localizedDescription }
    }

    private func importFile(_ result: Result<URL, Error>) async {
        errorText = nil
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let yaml = try String(contentsOf: url, encoding: .utf8)
            try store.importFromFile(name: url.deletingPathExtension().lastPathComponent, yaml: yaml)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

extension UTType {
    static var yamlConfig: UTType { UTType(filenameExtension: "yaml") ?? .text }
}
