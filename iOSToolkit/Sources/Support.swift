import SwiftUI
import UIKit

private let repo = "preferui/iOSToolkit"

/// Trạng thái từ xa: cập nhật (đọc GitHub Releases) và bảo trì (đọc app-status.json ở nhánh main).
/// Không tải được thì coi như bình thường, không chặn người dùng.
@MainActor
final class RemoteStatus: ObservableObject {
    static let shared = RemoteStatus()

    struct Notice: Decodable {
        var on: Bool
        var message: String?
    }
    private struct StatusFile: Decodable {
        var all: Notice?
        var tools: [String: Notice]?
    }
    struct Update {
        let build: Int
        let url: URL
    }
    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let draft: Bool
        let assets: [Asset]
    }

    @Published private var file: StatusFile?
    @Published private(set) var update: Update?
    @Published private(set) var updateMessage = ""
    @Published private(set) var checking = false

    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    static var build: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }

    /// Thông báo bảo trì của một công cụ (nil = dùng bình thường).
    func maintenance(_ tool: String) -> String? {
        let n = [file?.all, file?.tools?[tool]].compactMap { $0 }.first { $0.on }
        guard let n else { return nil }
        let m = n.message ?? ""
        return m.isEmpty ? "Tính năng đang bảo trì, vui lòng quay lại sau." : m
    }

    private func fetch<T: Decodable>(_ type: T.Type, _ address: String) async throws -> T {
        var req = URLRequest(url: URL(string: address)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("iOSToolkit", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func refresh() async {
        checking = true
        defer { checking = false }
        file = try? await fetch(StatusFile.self, "https://raw.githubusercontent.com/\(repo)/main/app-status.json")
        do {
            let releases = try await fetch([Release].self, "https://api.github.com/repos/\(repo)/releases?per_page=100")
            // Chỉ so với các bản cùng nhánh này (tag "stable-<số>").
            let newest = releases.compactMap { r -> Update? in
                guard !r.draft, r.tag_name.hasPrefix("stable-"), let n = Int(r.tag_name.dropFirst(7)),
                      let ipa = r.assets.first(where: { $0.name.hasSuffix(".ipa") }) else { return nil }
                return Update(build: n, url: ipa.browser_download_url)
            }.max { $0.build < $1.build }
            update = newest.flatMap { $0.build > Self.build ? $0 : nil }
            updateMessage = update == nil ? "Bạn đang dùng bản mới nhất." : ""
        } catch {
            updateMessage = "Không kiểm tra được cập nhật. Thử lại sau."
        }
    }
}

struct MaintenanceView: View {
    let message: String
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "wrench.and.screwdriver.fill").font(.system(size: 44)).foregroundColor(.orange)
            Text("Đang bảo trì").font(.title2.bold())
            Text(message).multilineTextAlignment(.center).foregroundColor(.secondary)
        }
        .padding(32)
    }
}

struct SupportView: View {
    @ObservedObject var status = RemoteStatus.shared

    private var reportURL: URL {
        var c = URLComponents(string: "https://github.com/\(repo)/issues/new")!
        c.queryItems = [
            URLQueryItem(name: "title", value: "Lỗi: "),
            URLQueryItem(name: "body", value: "Mô tả lỗi:\n\n---\niOS Toolkit \(RemoteStatus.version) (\(RemoteStatus.build)) · \(UIDevice.current.model) · iOS \(UIDevice.current.systemVersion)"),
        ]
        return c.url!
    }

    var body: some View {
        List {
            Section("Cập nhật") {
                HStack { Text("Phiên bản"); Spacer(); Text("\(RemoteStatus.version) (\(RemoteStatus.build))").foregroundColor(.secondary) }
                if let u = status.update {
                    Link(destination: u.url) { Label("Tải bản mới (build \(u.build))", systemImage: "arrow.down.circle.fill") }
                }
                Button {
                    Task { await status.refresh() }
                } label: {
                    HStack { Label("Kiểm tra cập nhật", systemImage: "arrow.clockwise"); if status.checking { Spacer(); ProgressView() } }
                }
                .disabled(status.checking)
                if !status.updateMessage.isEmpty { Text(status.updateMessage).font(.footnote).foregroundColor(.secondary) }
            }
            Section("Cài IPA") {
                NavigationLink { CertificateSetupView() } label: { Label("Chứng chỉ cài đặt", systemImage: "checkmark.shield") }
            }
            Section {
                Link(destination: reportURL) { Label("Báo lỗi trên GitHub", systemImage: "exclamationmark.bubble") }
                ShareLink(item: Diag.url) { Label("Gửi tệp nhật ký", systemImage: "square.and.arrow.up") }
                NavigationLink { DiagView() } label: { Label("Xem nhật ký", systemImage: "doc.text.magnifyingglass") }
            } header: { Text("Hỗ trợ") } footer: {
                Text("Trang báo lỗi là công khai: không dán mật khẩu, mã 2FA hay Apple ID vào đó.")
            }
        }
        .navigationTitle("Cập nhật & Hỗ trợ")
    }
}
