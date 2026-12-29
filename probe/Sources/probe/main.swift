import ApplePackage
import Foundation

// Chỉ dùng tài khoản bịa. Apple "chịu xét" khi trả HTTP 200 + plist (sai mật khẩu).
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
let guid = DeviceIdentifier.random().uppercased()
Configuration.deviceIdentifier = guid
let email = "probe-\(UUID().uuidString.prefix(8).lowercased())@example.com"

func native(_ label: String, base: URL, attempt: String, ua: String) async {
    do {
        let signer = try await SAPSigner.connect()
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        var c = URLComponents(url: base, resolvingAgainstBaseURL: true)!
        c.queryItems = [URLQueryItem(name: "guid", value: guid)]
        var url = c.url!
        let body = try PropertyListSerialization.data(fromPropertyList: ["appleId": email, "attempt": attempt, "guid": guid, "password": "Wrong-Pass-123", "rmp": "0", "why": "signIn"], format: .xml, options: 0)
        let signature = try await signer.sign(body).base64EncodedString()
        for hop in 0..<4 {
            var q = URLRequest(url: url); q.httpMethod = "POST"; q.httpBody = body
            q.setValue(ua, forHTTPHeaderField: "User-Agent")
            q.setValue("application/x-apple-plist", forHTTPHeaderField: "Content-Type")
            q.setValue(signature, forHTTPHeaderField: "X-Apple-ActionSignature")
            let (data, resp) = try await session.data(for: q)
            let r = resp as! HTTPURLResponse
            let d = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
            let loc = r.value(forHTTPHeaderField: "Location")
            print("RESULT \(label) hop=\(hop) status=\(r.statusCode) bytes=\(data.count) location=\(loc.flatMap { URL(string: $0)?.host } ?? "-") failureType=\(d?["failureType"] ?? "-") message=\(d?["customerMessage"] ?? "-") amd=\(r.value(forHTTPHeaderField: "X-Apple-AMD-Action") ?? "-")")
            guard (300..<400).contains(r.statusCode), let loc, let next = URL(string: loc, relativeTo: url)?.absoluteURL, next.host?.hasSuffix(".apple.com") == true else { break }
            url = next
        }
    } catch { print("RESULT \(label) error=\(error)") }
}

let bag = try await Bag.fetchBag(redirectConfiguration: .disallow)
print("RESULT bag=\(bag.authEndpoint.absoluteString)")
let ua217 = Configuration.userAgent
let ua221 = ua217.replacingOccurrences(of: "Configurator/2.17", with: "Configurator/2.21")
let legacy = URL(string: "https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate/")!
let fast = URL(string: "https://auth.itunes.apple.com/auth/v1/native/fast/")!
for i in 1...3 {
    do { _ = try await ApplePackage.Authenticator.authenticate(email: email, password: "Wrong-Pass-123"); print("RESULT library#\(i) ok") }
    catch { print("RESULT library#\(i) \(error.localizedDescription)") }
    await native("urlsession-legacy-a1-ua221#\(i)", base: legacy, attempt: "1", ua: ua221)
    await native("urlsession-legacy-a4-ua217#\(i)", base: legacy, attempt: "4", ua: ua217)
    await native("urlsession-fast-a1-ua221#\(i)", base: fast, attempt: "1", ua: ua221)
    try await Task.sleep(nanoseconds: 5_000_000_000)
}
