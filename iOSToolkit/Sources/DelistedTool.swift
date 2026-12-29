import ApplePackage
import SwiftUI
import UIKit

/// App Apple ID từng tải nhưng nay không còn trên App Store.
struct RemovedApp: Identifiable, Codable {
    let id: Int64
    let name: String
    let date: String
}

struct RemovedScan: Codable {
    var when: Date
    var total: Int
    var removed: [RemovedApp]
    var unchecked: Int
    var failedYears: Int
}

/// Sống ngoài màn hình để đang quét mà thoát ra vẫn chạy tiếp.
@MainActor
final class RemovedScanner: ObservableObject {
    static let shared = RemovedScanner()

    @Published private(set) var running: String?   // email đang quét
    @Published private(set) var title = ""
    @Published private(set) var detail = ""
    @Published private(set) var fraction: Double = 0
    @Published private(set) var remaining: String?
    @Published var error: String?
    @Published private(set) var scans: [String: RemovedScan] = [:]

    private var stepStart = Date()

    private func file(_ email: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("iOSToolkit", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = email.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return dir.appendingPathComponent("removed-\(String(safe)).json")
    }

    func load(_ email: String) {
        guard scans[email] == nil, let d = try? Data(contentsOf: file(email)), let s = try? JSONDecoder().decode(RemovedScan.self, from: d) else { return }
        scans[email] = s
    }

    private func step(_ title: String) {
        self.title = title; detail = ""; fraction = 0; remaining = nil; stepStart = Date()
    }

    private func advance(_ done: Int, of total: Int, detail: String) {
        self.detail = detail
        fraction = total > 0 ? min(1, Double(done) / Double(total)) : 0
        let elapsed = Date().timeIntervalSince(stepStart)
        guard done > 0, done < total, elapsed > 2 else { remaining = done >= total ? nil : remaining; return }
        let s = Int((elapsed / Double(done) * Double(total - done)).rounded(.up))
        remaining = s >= 60 ? "Còn khoảng \(s / 60) phút \(s % 60) giây" : "Còn khoảng \(s) giây"
    }

    func scan(_ account: Account) async {
        guard running == nil else { return }
        let email = account.email
        running = email; error = nil
        UIApplication.shared.isIdleTimerDisabled = true
        defer { running = nil; UIApplication.shared.isIdleTimerDisabled = false }
        do {
            step("Bước 1/2: đọc lịch sử tải")
            detail = "Đang kết nối với Apple…"
            let (apps, failed) = try await PurchaseHistory.fetch(account) { done, total, year, count in
                self.advance(done, of: total, detail: "Năm \(year) (\(done)/\(total) năm) · thấy \(count) lượt tải app")
            }
            step("Bước 2/2: kiểm tra trên App Store")
            detail = "0/\(apps.count) app"
            var countries = ["vn", "us"]
            if let c = Configuration.countryCode(for: account.store)?.lowercased(), !countries.contains(c) { countries.append(c) }
            var removed: [RemovedApp] = []
            var unchecked = 0
            var done = 0
            let batches = stride(from: 0, to: apps.count, by: 100).map { Array(apps[$0 ..< min($0 + 100, apps.count)]) }
            var checked = 0
            for batch in batches {
                var listed = Set<Int64>()
                var failedLookup = false
                for country in countries {
                    if let found = await Self.lookup(batch.map { $0.id }, country: country) { listed.formUnion(found) }
                    else { failedLookup = true }
                    done += 1
                    advance(done, of: batches.count * countries.count, detail: "\(checked)/\(apps.count) app · \(removed.count) app đã gỡ")
                }
                for a in batch where !listed.contains(a.id) {
                    if failedLookup { unchecked += 1 }
                    else { removed.append(RemovedApp(id: a.id, name: a.name, date: a.date)) }
                }
                checked += batch.count
                detail = "\(checked)/\(apps.count) app · \(removed.count) app đã gỡ"
            }
            let result = RemovedScan(when: Date(), total: apps.count, removed: removed, unchecked: unchecked, failedYears: failed)
            scans[email] = result
            try? JSONEncoder().encode(result).write(to: file(email), options: [.atomic, .completeFileProtection])
            Diag.log("app đã gỡ: \(removed.count)/\(apps.count), chưa kiểm tra \(unchecked)")
        } catch {
            Diag.log("lịch sử mua: \(error)")
            self.error = error.localizedDescription
        }
    }

    /// ID còn bán ở nước này; nil = không hỏi được Apple (đã thử 2 lần).
    private static func lookup(_ ids: [Int64], country: String) async -> Set<Int64>? {
        let list = ids.map(String.init).joined(separator: ",")
        guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(list)&country=\(country)&entity=software&limit=200") else { return nil }
        for attempt in 1...2 {
            if let (d, r) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20)),
               (r as? HTTPURLResponse)?.statusCode == 200,
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let results = j["results"] as? [[String: Any]] {
                return Set(results.compactMap { ($0["trackId"] as? NSNumber)?.int64Value })
            }
            if attempt == 1 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
        }
        return nil
    }
}

struct DelistedToolView: View {
    @ObservedObject private var store = AccountStore.shared
    @ObservedObject private var scanner = RemovedScanner.shared
    @State private var email = ""
    @State private var filter = ""
    @State private var copied: Int64?

    private var scan: RemovedScan? { scanner.scans[email] }

    private var shown: [RemovedApp] {
        let all = scan?.removed ?? []
        return filter.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(filter) || String($0.id) == filter }
    }

    var body: some View {
        List {
            Section {
                if store.accounts.isEmpty {
                    NavigationLink { AddAccountView() } label: { Label("Thêm Apple ID", systemImage: "person.crop.circle.badge.plus") }
                } else {
                    Picker("Tài khoản", selection: $email) { ForEach(store.accounts, id: \.email) { Text($0.email).tag($0.email) } }
                    Button(scan == nil ? "Quét" : "Quét lại") {
                        if let account = store.account(email) { Task { await scanner.scan(account) } }
                    }
                    .disabled(scanner.running != nil)
                }
            }

            if let running = scanner.running {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(scanner.title).font(.subheadline.bold())
                            Spacer()
                            Text("\(Int(scanner.fraction * 100))%").font(.subheadline.monospacedDigit())
                        }
                        ProgressView(value: scanner.fraction)
                        Text(scanner.detail).font(.footnote.monospacedDigit())
                        Text(scanner.remaining ?? "Đang tính thời gian…").font(.footnote).foregroundColor(.secondary)
                        if running != email { Text(running).font(.caption).foregroundColor(.secondary) }
                    }
                    .padding(.vertical, 4)
                }
            }

            if let error = scanner.error { Section { Text(error).font(.footnote).foregroundColor(.red) } }

            if let scan {
                Section {
                    TextField("Lọc theo tên hoặc ID", text: $filter).autocorrectionDisabled()
                    ForEach(shown) { row($0) }
                } header: {
                    Text("\(scan.removed.count) app đã gỡ trong \(scan.total) app đã tải")
                } footer: {
                    Text(summary(scan))
                }
            }
        }
        .navigationTitle("App đã gỡ")
        .onAppear { if store.account(email) == nil { email = store.accounts.first?.email ?? "" }; scanner.load(email) }
        .onChange(of: email) { value in scanner.error = nil; scanner.load(value) }
        .toolGuide(.removed)
    }

    private func summary(_ s: RemovedScan) -> String {
        var t = "Quét lúc \(s.when.formatted(date: .numeric, time: .shortened))."
        if s.total == 0 { t += " Apple không trả về app nào, hãy gửi Nhật ký để kiểm tra." }
        if s.unchecked > 0 { t += " \(s.unchecked) app chưa kiểm tra được do lỗi mạng." }
        if s.failedYears > 0 { t += " \(s.failedYears) năm không đọc được." }
        return t
    }

    private func row(_ a: RemovedApp) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(a.name).font(.system(size: 16, weight: .semibold))
            Text("ID \(String(a.id))" + (a.date.isEmpty ? "" : " · tải ngày \(PurchaseHistory.display(a.date))")).font(.caption).foregroundColor(.secondary)
            Button(copied == a.id ? "Đã chép" : "Chép ID") { UIPasteboard.general.string = String(a.id); copied = a.id }
                .buttonStyle(.bordered).controlSize(.small)
        }
    }
}
