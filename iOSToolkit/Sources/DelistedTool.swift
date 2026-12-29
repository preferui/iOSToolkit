import ApplePackage
import SwiftUI
import UIKit

/// Tìm app trên App Store, và xem lịch sử đã tải của Apple ID (nơi còn giữ app đã gỡ).
struct FoundApp: Identifiable {
    let id: Int64
    var name: String
    var developer = ""
    var note = ""
    var listedIn: [String] = []
    var checked = true
}

enum DelistedSearch {
    static let stores = ["vn", "us"]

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

    /// nil = không hỏi được Apple.
    private static func lookup(_ ids: [Int64], country: String) async -> [Int64: (String, String)]? {
        let list = ids.map(String.init).joined(separator: ",")
        guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(list)&country=\(country)&entity=software&limit=200"),
              let d = try? await data(url, timeout: 20),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let results = j["results"] as? [[String: Any]] else { return nil }
        var out: [Int64: (String, String)] = [:]
        for r in results {
            if let id = (r["trackId"] as? NSNumber)?.int64Value { out[id] = (r["trackName"] as? String ?? "", r["artistName"] as? String ?? "") }
        }
        return out
    }

    /// extra: nước của Apple ID, để app chỉ bán ở đó không bị coi là đã gỡ.
    static func check(_ apps: [FoundApp], extra: String? = nil) async -> [FoundApp] {
        var result = apps
        for i in result.indices { result[i].checked = true; result[i].listedIn = [] }
        var countries = stores
        if let e = extra?.lowercased(), !countries.contains(e) { countries.append(e) }
        for start in stride(from: 0, to: apps.count, by: 100) {
            let range = start..<min(start + 100, apps.count)
            for country in countries {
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

    /// Tìm theo ID/link, hoặc theo tên trên App Store VN và US.
    static func search(_ query: String) async throws -> [FoundApp] {
        if let id = appID(query) { return await check([FoundApp(id: id, name: "App \(id)")]) }
        var found: [FoundApp] = []
        var failure: Error?
        for country in stores {
            var c = URLComponents(string: "https://itunes.apple.com/search")!
            c.queryItems = [.init(name: "term", value: query), .init(name: "country", value: country), .init(name: "entity", value: "software"), .init(name: "limit", value: "30")]
            do {
                let j = try JSONSerialization.jsonObject(with: try await data(c.url!, timeout: 20)) as? [String: Any]
                for r in j?["results"] as? [[String: Any]] ?? [] {
                    guard let id = (r["trackId"] as? NSNumber)?.int64Value else { continue }
                    if let i = found.firstIndex(where: { $0.id == id }) { found[i].listedIn.append(country.uppercased()) }
                    else { found.append(FoundApp(id: id, name: r["trackName"] as? String ?? "", developer: r["artistName"] as? String ?? "", listedIn: [country.uppercased()])) }
                }
            } catch { failure = error }
        }
        if found.isEmpty, let failure { throw failure }
        return found
    }
}

struct DelistedToolView: View {
    @ObservedObject private var store = AccountStore.shared
    @State private var tab = 0
    @State private var query = ""
    @State private var results: [FoundApp] = []
    @State private var email = ""
    @State private var owned: [FoundApp] = []
    @State private var filter = ""
    @State private var onlyRemoved = true
    @State private var busy = false
    @State private var message: String?
    @State private var copied: Int64?

    private var shown: [FoundApp] {
        if tab == 0 { return results }
        return owned.filter { (!onlyRemoved || ($0.listedIn.isEmpty && $0.checked)) && (filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) || String($0.id) == filter) }
    }

    var body: some View {
        List {
            Picker("", selection: $tab) {
                Text("App Store").tag(0)
                Text("Đã tải").tag(1)
            }
            .pickerStyle(.segmented)
            .disabled(busy)

            if tab == 0 { searchSection } else { historySection }

            Section {
                if busy { HStack { ProgressView(); Text(message ?? "Đang tìm…").font(.footnote) } }
                else if let message { Text(message).font(.footnote).foregroundColor(.secondary) }
                ForEach(shown) { row($0) }
            }
        }
        .navigationTitle("Tìm app")
        .onAppear { if store.account(email) == nil { email = store.accounts.first?.email ?? "" } }
        .onChange(of: tab) { _ in message = nil; if tab == 1 && owned.isEmpty { loadCache() } }
        .onChange(of: email) { _ in owned = []; if tab == 1 { loadCache() } }
    }

    private var searchSection: some View {
        Section {
            TextField("Tên app, ID hoặc link", text: $query).autocorrectionDisabled()
                .submitLabel(.search).onSubmit { Task { await search() } }
            Button("Tìm") { Task { await search() } }
                .disabled(busy || query.trimmingCharacters(in: .whitespaces).isEmpty)
        } footer: {
            Text("Tìm trên App Store VN và US. App đã gỡ không hiện ở đây, hãy xem tab “Đã tải”.")
        }
    }

    private var historySection: some View {
        Section {
            if store.accounts.isEmpty {
                NavigationLink { AddAccountView() } label: { Label("Thêm Apple ID", systemImage: "person.crop.circle.badge.plus") }
            } else {
                Picker("Tài khoản", selection: $email) { ForEach(store.accounts, id: \.email) { Text($0.email).tag($0.email) } }
                    .disabled(busy)
                Button("Đồng bộ lịch sử đã tải") { Task { await sync() } }.disabled(busy)
                TextField("Lọc theo tên hoặc ID", text: $filter).autocorrectionDisabled()
                Toggle("Chỉ hiện app đã gỡ", isOn: $onlyRemoved)
            }
        } footer: {
            Text("Gồm mọi app Apple ID này từng nhận, kể cả app đã bị gỡ. Lần đồng bộ đầu có thể mất vài phút.")
        }
    }

    private func row(_ a: FoundApp) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(a.name).font(.system(size: 16, weight: .semibold))
            Text("ID \(String(a.id))" + [a.developer, a.note].filter { !$0.isEmpty }.map { " · \($0)" }.joined()).font(.caption).foregroundColor(.secondary)
            Text(!a.listedIn.isEmpty ? "Còn bán: \(a.listedIn.joined(separator: ", "))" : a.checked ? "Không còn trên App Store" : "Chưa kiểm tra được")
                .font(.caption).foregroundColor(a.listedIn.isEmpty ? .orange : .green)
            Button(copied == a.id ? "Đã chép" : "Chép ID") { UIPasteboard.general.string = String(a.id); copied = a.id }
                .buttonStyle(.bordered).controlSize(.small)
        }
    }

    private func search() async {
        guard !busy else { return }
        busy = true; message = "Đang tìm…"; results = []
        defer { busy = false }
        do {
            results = try await DelistedSearch.search(query)
            message = results.isEmpty ? "Không tìm thấy trên App Store VN, US." : nil
        } catch {
            message = "Không tìm được: \(error.localizedDescription)"
        }
    }

    private func found(_ apps: [OwnedApp]) -> [FoundApp] {
        apps.map { FoundApp(id: $0.id, name: $0.name, note: $0.date, checked: false) }
    }

    private func loadCache() {
        let cached = found(PurchaseHistory.cached(email))
        guard !cached.isEmpty, !busy else { return }
        Task {
            busy = true; message = "Đang kiểm tra app nào đã gỡ…"
            owned = await DelistedSearch.check(cached, extra: country())
            busy = false; message = summary()
        }
    }

    private func country() -> String? {
        store.account(email).flatMap { Configuration.countryCode(for: $0.store) }
    }

    private func summary() -> String {
        if owned.isEmpty { return "Apple không trả về app nào. Hãy gửi Nhật ký để kiểm tra." }
        return "\(owned.count) app đã tải, \(owned.filter { $0.listedIn.isEmpty && $0.checked }.count) app không còn trên App Store."
    }

    private func sync() async {
        guard !busy, let account = store.account(email) else { return }
        busy = true; message = "Đang kết nối…"
        UIApplication.shared.isIdleTimerDisabled = true
        defer { busy = false; UIApplication.shared.isIdleTimerDisabled = false }
        do {
            let (apps, failed) = try await PurchaseHistory.fetch(account) { year, count in message = "Đang đọc năm \(year)… (\(count) lượt)" }
            message = "Đang kiểm tra app nào đã gỡ…"
            owned = await DelistedSearch.check(found(apps), extra: country())
            message = summary() + (failed > 0 ? " Có \(failed) năm không đọc được." : "")
        } catch {
            Diag.log("lịch sử mua: \(error)")
            message = error.localizedDescription
        }
    }
}
