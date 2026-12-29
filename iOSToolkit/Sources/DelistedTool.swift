import SwiftUI
import UIKit

/// Tìm ID app theo tên trong kho lưu trữ web (Wayback Machine), rồi hỏi Apple xem còn bán không.
/// Chỉ thấy những trang App Store mà Wayback từng lưu.
struct FoundApp: Identifiable {
    let id: Int64
    var name: String
    var developer = ""
    var listedIn: [String] = []
    var checked = true
}

enum DelistedSearch {
    static let stores = ["vn", "us"]

    static func slug(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
    }

    static func appID(_ text: String) -> Int64? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = Int64(t) { return n }
        guard let r = t.range(of: #"id\d+"#, options: .regularExpression) else { return nil }
        return Int64(t[r].dropFirst(2))
    }

    private static func data(_ url: URL, timeout: TimeInterval) async throws -> Data {
        let (d, r) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: timeout))
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return d
    }

    private static func archive(_ prefix: String) async throws -> [(Int64, String)] {
        var c = URLComponents(string: "https://web.archive.org/cdx/search/cdx")!
        c.queryItems = [
            .init(name: "url", value: prefix), .init(name: "matchType", value: "prefix"), .init(name: "output", value: "json"),
            .init(name: "fl", value: "original"), .init(name: "collapse", value: "urlkey"), .init(name: "limit", value: "400"),
        ]
        let rows = try JSONSerialization.jsonObject(with: try await data(c.url!, timeout: 40)) as? [[String]] ?? []
        return rows.compactMap { row in
            guard let s = row.first, let url = s.removingPercentEncoding, let a = url.range(of: "/app/"),
                  let b = url.range(of: #"/id\d+"#, options: .regularExpression, range: a.upperBound..<url.endIndex),
                  let id = Int64(url[b].dropFirst(3)) else { return nil }
            return (id, String(url[a.upperBound..<b.lowerBound]).replacingOccurrences(of: "-", with: " "))
        }
    }

    /// nil = không hỏi được Apple.
    private static func lookup(_ ids: [Int64], country: String) async -> [Int64: (String, String)]? {
        let list = ids.map(String.init).joined(separator: ",")
        guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(list)&country=\(country)&entity=software"),
              let d = try? await data(url, timeout: 20),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let results = j["results"] as? [[String: Any]] else { return nil }
        var out: [Int64: (String, String)] = [:]
        for r in results {
            if let id = (r["trackId"] as? NSNumber)?.int64Value { out[id] = (r["trackName"] as? String ?? "", r["artistName"] as? String ?? "") }
        }
        return out
    }

    static func check(_ apps: [FoundApp]) async -> [FoundApp] {
        var result = apps
        for start in stride(from: 0, to: apps.count, by: 100) {
            let range = start..<min(start + 100, apps.count)
            for country in stores {
                let found = await lookup(range.map { apps[$0].id }, country: country)
                for i in range {
                    guard let found else { result[i].checked = false; continue }
                    if let (name, developer) = found[apps[i].id] {
                        result[i].name = name; result[i].developer = developer; result[i].listedIn.append(country.uppercased())
                    }
                }
            }
        }
        return result
    }

    static func search(_ query: String) async throws -> [FoundApp] {
        if let id = appID(query) { return await check([FoundApp(id: id, name: "App \(id)")]) }
        let slug = slug(query)
        var names: [Int64: String] = [:]
        var failures = 0
        var lastError: Error?
        let prefixes = stores.flatMap { ["apps.apple.com/\($0)/app/\(slug)", "itunes.apple.com/\($0)/app/\(slug)"] }
        for prefix in prefixes {
            do { for (id, name) in try await archive(prefix) where names[id] == nil { names[id] = name } }
            catch { failures += 1; lastError = error; Diag.log("tìm app: wayback lỗi \(error)") }
        }
        if failures == prefixes.count, let lastError { throw lastError }
        let apps = names.sorted { $0.value < $1.value }.prefix(300).map { FoundApp(id: $0.key, name: $0.value) }
        return await check(Array(apps))
    }
}

struct DelistedToolView: View {
    @State private var query = ""
    @State private var results: [FoundApp] = []
    @State private var onlyRemoved = true
    @State private var busy = false
    @State private var message: String?
    @State private var copied: Int64?

    private var shown: [FoundApp] { onlyRemoved ? results.filter { $0.listedIn.isEmpty } : results }

    var body: some View {
        List {
            Section {
                TextField("Tên app, ID hoặc link", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search).onSubmit { Task { await run() } }
                Button {
                    Task { await run() }
                } label: { HStack { Text(busy ? "Đang tìm…" : "Tìm"); if busy { Spacer(); ProgressView() } } }
                .disabled(busy || (DelistedSearch.slug(query).count < 3 && DelistedSearch.appID(query) == nil))
                Toggle("Chỉ hiện app không còn ở VN và US", isOn: $onlyRemoved)
                if let message { Text(message).font(.footnote).foregroundColor(.secondary) }
            } footer: {
                Text("Tên cần khớp từ đầu (ví dụ “flappy”). Nguồn là Wayback Machine nên không đầy đủ. Tìm được ID chưa chắc tải được: Apple ID của bạn phải từng nhận app đó.")
            }
            Section {
                ForEach(shown) { a in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(a.name).font(.system(size: 16, weight: .semibold))
                        Text("ID \(String(a.id))" + (a.developer.isEmpty ? "" : " · \(a.developer)")).font(.caption).foregroundColor(.secondary)
                        Text(!a.listedIn.isEmpty ? "Còn bán: \(a.listedIn.joined(separator: ", "))" : a.checked ? "Không thấy ở VN, US" : "Chưa kiểm tra được")
                            .font(.caption).foregroundColor(a.listedIn.isEmpty ? .orange : .green)
                        HStack {
                            Button(copied == a.id ? "Đã chép" : "Chép ID") { UIPasteboard.general.string = String(a.id); copied = a.id }
                            if let url = URL(string: "https://web.archive.org/web/2/https://apps.apple.com/us/app/id\(a.id)") { Link("Xem bản lưu", destination: url) }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
        }
        .navigationTitle("Tìm app đã gỡ")
    }

    private func run() async {
        guard !busy else { return }
        busy = true; message = nil; results = []
        defer { busy = false }
        do {
            results = try await DelistedSearch.search(query)
            message = results.isEmpty ? "Không tìm thấy trang nào được lưu." : "\(results.count) app, \(results.filter { $0.listedIn.isEmpty }.count) app không còn ở VN/US."
        } catch {
            message = "Wayback Machine không phản hồi: \(error.localizedDescription). Thử lại sau."
        }
    }
}
