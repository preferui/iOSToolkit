import ApplePackage
import Foundation

struct OwnedApp: Codable, Identifiable {
    let id: Int64
    let name: String
    let date: String
}

/// Lịch sử "đã tải/đã mua" của Apple ID (commerce/account/purchases), đọc theo từng năm.
/// Gồm cả app đã bị gỡ khỏi App Store. Apple cần đủ cookie của phiên đăng nhập.
enum PurchaseHistory {
    private static let userAgent = "Configurator/2.21 (Macintosh; OS X 15.2; 24C5089c) AppleWebKit/0620.1.16.11.6"

    struct Failure: LocalizedError {
        let status: Int
        var errorDescription: String? {
            status == 0 ? "Dữ liệu Apple trả về sai định dạng." : "Apple trả lỗi HTTP \(status) khi đọc lịch sử mua."
        }
    }

    private final class Session: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var jar: [String: String] = [:]

        init(cookies: [ApplePackage.Cookie]) {
            super.init()
            let now = Date().timeIntervalSince1970
            for c in cookies where !c.value.isEmpty && (c.expiresAt.map { $0 > now } ?? true) { jar[c.name] = c.value }
        }

        var header: String { lock.lock(); defer { lock.unlock() }; return jar.map { "\($0.key)=\($0.value)" }.joined(separator: "; ") }

        func absorb(_ r: HTTPURLResponse) {
            guard let url = r.url, let fields = r.allHeaderFields as? [String: String] else { return }
            lock.lock(); defer { lock.unlock() }
            for c in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) where !c.value.isEmpty { jar[c.name] = c.value }
        }

        // Tự gắn lại header khi Apple chuyển hướng (URLSession bỏ Cookie).
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            absorb(response)
            guard newRequest.url?.scheme == "https", newRequest.url?.host?.hasSuffix(".itunes.apple.com") == true else { completionHandler(nil); return }
            var next = newRequest
            for (k, v) in task.originalRequest?.allHTTPHeaderFields ?? [:] { next.setValue(v, forHTTPHeaderField: k) }
            next.setValue(header, forHTTPHeaderField: "Cookie")
            completionHandler(next)
        }
    }

    private static func page(_ account: Account, _ jar: Session, _ session: URLSession, year: Int, page: Int) async throws -> Data {
        var c = URLComponents()
        c.scheme = "https"
        c.host = (account.pod?.isEmpty == false ? "p\(account.pod!)-" : "") + "buy.itunes.apple.com"
        c.path = "/commerce/account/purchases"
        c.queryItems = [.init(name: "isDeepLink", value: "false"), .init(name: "isJsonApiFormat", value: "true")]
            + (page > 1 ? [.init(name: "page", value: String(page))] : [])
            + [.init(name: "range", value: "\(year)-all")]
        var req = URLRequest(url: c.url!, timeoutInterval: 30)
        let store = account.store.prefix { $0.isNumber }
        for (k, v) in [
            "User-Agent": userAgent, "Accept-Language": "en-us", "X-Dsid": account.directoryServicesIdentifier,
            "X-Apple-Store-Front": "\(store)-1", "X-Token": account.passwordToken, "Cookie": jar.header,
        ] { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw Failure(status: 0) }
        jar.absorb(http)
        guard http.statusCode == 200 else {
            Diag.log("lịch sử mua \(year): HTTP \(http.statusCode) \(String(decoding: data.prefix(200), as: UTF8.self))")
            throw Failure(status: http.statusCode)
        }
        return data
    }

    private static func year(_ account: Account, _ jar: Session, _ session: URLSession, _ y: Int) async throws -> [OwnedApp] {
        var apps: [OwnedApp] = []
        var seen = Set<String>()
        var skipped = Set<String>()
        for n in 1...500 {
            let data = try await page(account, jar, session, year: y, page: n)
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let attributes = (root["data"] as? [String: Any])?["attributes"] as? [String: Any] else { throw Failure(status: 0) }
            func text(_ v: Any?) -> String { (v as? String) ?? (v as? NSNumber)?.stringValue ?? "" }
            var fresh = 0
            for invoice in attributes["purchases"] as? [[String: Any]] ?? [] {
                let order = text(invoice["order-id"] ?? invoice["orderId"])
                if !order.isEmpty, !seen.insert(order).inserted { continue }
                fresh += 1
                for item in invoice["items"] as? [[String: Any]] ?? [] {
                    let kind = text(item["kind"]).lowercased()
                    guard kind == "app" || kind.hasSuffix(" app"), let id = Int64(text(item["item-id"] ?? item["itemId"])) else {
                        skipped.insert(kind); continue
                    }
                    let name = text(item["item-name"] ?? item["itemName"] ?? item["item-title"] ?? item["itemTitle"])
                    let date = text(item["purchase-date"] ?? item["purchaseDate"] ?? invoice["invoice-date"] ?? invoice["invoiceDate"])
                    apps.append(OwnedApp(id: id, name: name, date: String(date.prefix(10))))
                }
            }
            let complete = (attributes["is-complete"] ?? attributes["isComplete"]) as? Bool ?? true
            if complete || fresh == 0 { break }
        }
        if !skipped.isEmpty { Diag.log("lịch sử mua \(y): bỏ qua loại \(skipped.sorted().joined(separator: ", "))") }
        return apps
    }

    private static func cacheFile(_ email: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("iOSToolkit", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = email.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        return dir.appendingPathComponent("history-\(String(safe)).json")
    }

    static func cached(_ email: String) -> [OwnedApp] {
        (try? JSONDecoder().decode([OwnedApp].self, from: Data(contentsOf: cacheFile(email)))) ?? []
    }

    /// Trả về app đã sắp mới → cũ và số năm không đọc được.
    @MainActor
    static func fetch(_ start: Account, progress: (Int, Int) -> Void) async throws -> ([OwnedApp], Int) {
        var account = start
        var jar = Session(cookies: account.cookie)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        var session = URLSession(configuration: config, delegate: jar, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let now = Calendar(identifier: .gregorian).component(.year, from: Date())
        var all: [OwnedApp] = []
        var failed = 0
        var renewed = false
        for y in stride(from: now, through: 2008, by: -1) {
            progress(y, all.count)
            do {
                all += try await year(account, jar, session, y)
            } catch let e as Failure where (e.status == 401 || e.status == 403) && !renewed {
                renewed = true
                account = try await LoginService.refresh(account)
                AccountStore.shared.save(account)
                session.invalidateAndCancel()
                jar = Session(cookies: account.cookie)
                session = URLSession(configuration: config, delegate: jar, delegateQueue: nil)
                all += try await year(account, jar, session, y)
            } catch {
                if y == now || error is CancellationError { throw error }
                failed += 1
                Diag.log("lịch sử mua \(y): \(error)")
            }
        }
        var seen = Set<Int64>()
        let unique = all.sorted { $0.date > $1.date }.filter { seen.insert($0.id).inserted }
        Diag.log("lịch sử mua: \(unique.count) app, \(failed) năm lỗi")
        try? JSONEncoder().encode(unique).write(to: cacheFile(start.email), options: [.atomic, .completeFileProtection])
        return (unique, failed)
    }
}
