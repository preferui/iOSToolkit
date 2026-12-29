import AVFoundation
import Network
import UIKit

/// Cài IPA trực tiếp lên máy: mở máy chủ HTTPS cục bộ (127.0.0.1, gọi qua tên miền LocalTLS.host) rồi gọi itms-services (giống Feather/Asspp).
/// IPA từ App Store còn nguyên chữ ký Apple nên không cần chứng chỉ.
final class LocalInstaller: @unchecked Sendable {
    static let shared = LocalInstaller()
    private let queue = DispatchQueue(label: "ioskit.installer")
    private var listener: NWListener?
    private var ipaPath = ""
    private var bg: UIBackgroundTaskIdentifier = .invalid
    private var player: AVAudioPlayer?
    var onSent: (() -> Void)?

    private var manifest = ""
    private var manifestRequested = false
    private var session = 0

    func install(ipa: URL, bundleID: String, name: String, version: String, completion: @escaping (String?) -> Void) {
        stop()
        session += 1
        let current = session
        ipaPath = ipa.path
        guard LocalTLS.isTrusted else {
            Diag.log("cài đặt: chứng chỉ cục bộ CHƯA được tin cậy")
            completion("Chứng chỉ chưa được tin cậy. Mở “Chứng chỉ cài đặt”, cài hồ sơ rồi bật “iOS Toolkit Local CA” trong Cài đặt tin cậy chứng nhận.")
            return
        }
        do {
            let ident = try LocalTLS.identity()
            startServer(ident: ident, bundleID: bundleID, name: name, version: version, completion: completion)
        } catch {
            Diag.log("TLS cục bộ: \(error)")
            completion(error.localizedDescription)
        }
    }

    private var profile = Data()

    /// Mở Safari tải hồ sơ chứng chỉ từ chính máy này.
    func installCertificate(completion: @escaping (String?) -> Void) {
        stop()
        session += 1
        let current = session
        do { profile = try LocalTLS.profile() } catch { completion(error.localizedDescription); return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        guard let l = try? NWListener(using: params) else { completion("Không mở được máy chủ cục bộ."); return }
        queue.sync { listener = l }
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        var fired = false
        l.stateUpdateHandler = { [weak self] st in
            guard let self, !fired, case .ready = st, let port = l.port?.rawValue,
                  let url = URL(string: "http://127.0.0.1:\(port)/iOSToolkit.mobileconfig") else { return }
            fired = true
            DispatchQueue.main.async {
                self.bg = UIApplication.shared.beginBackgroundTask { [weak self] in self?.stop() }
                self.startKeepAlive()
                UIApplication.shared.open(url, options: [:]) { ok in completion(ok ? nil : "Không mở được Safari.") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
                    if current == self?.session { self?.stop() }
                }
            }
        }
        l.start(queue: queue)
    }

    private func startServer(ident: sec_identity_t, bundleID: String, name: String, version: String, completion: @escaping (String?) -> Void) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, ident)
        let params = NWParameters(tls: tls)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        guard let l = try? NWListener(using: params) else {
            DispatchQueue.main.async { completion("Không mở được máy chủ cục bộ.") }
            return
        }
        queue.sync { listener = l; manifestRequested = false }
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        var fired = false
        l.stateUpdateHandler = { [weak self] st in
            guard let self, !fired else { return }
            switch st {
            case .ready:
                fired = true
                let port = l.port?.rawValue ?? 0
                self.open(port: port, bundleID: bundleID, name: name, version: version, completion: completion)
            case let .failed(e):
                fired = true
                Diag.log("máy chủ cục bộ lỗi: \(e)")
                DispatchQueue.main.async { completion("Máy chủ cục bộ bị lỗi.") }
            default: break
            }
        }
        l.start(queue: queue)
    }

    private func open(port: UInt16, bundleID: String, name: String, version: String, completion: @escaping (String?) -> Void) {
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
        let base = "https://\(LocalTLS.host):\(port)"
        let ipaURL = base + "/app.ipa"
        manifest = """
        <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>items</key><array><dict><key>assets</key><array><dict><key>kind</key><string>software-package</string><key>url</key><string>\(esc(ipaURL))</string></dict></array><key>metadata</key><dict><key>bundle-identifier</key><string>\(esc(bundleID))</string><key>bundle-version</key><string>\(esc(version))</string><key>kind</key><string>software</string><key>title</key><string>\(esc(name))</string></dict></dict></array></dict></plist>
        """
        let manifestURL = base + "/manifest.plist"
        guard let url = URL(string: "itms-services://?action=download-manifest&url=" + enc(manifestURL)) else {
            DispatchQueue.main.async { completion("Không tạo được liên kết cài đặt.") }
            return
        }
        Diag.log("cài đặt: \(base) · chứng chỉ tin cậy: \(LocalTLS.isTrusted)")
        let started = session
        selfTest(base) { [weak self] problem in
            guard let self, started == self.session else { return }
            if let problem { self.stop(); completion(problem); return }
            self.bg = UIApplication.shared.beginBackgroundTask { [weak self] in self?.stop() }
            self.startKeepAlive()
            let current = self.session
            UIApplication.shared.open(url, options: [:]) { ok in completion(ok ? nil : "iOS từ chối mở liên kết cài đặt.") }
            // iOS phải đọc manifest rồi mới hiện hộp thoại "Cài đặt".
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, current == self.session, !self.queue.sync(execute: { self.manifestRequested }) else { return }
                Diag.log("cài đặt: iOS không đọc được manifest cục bộ")
                self.stop()
                completion("iOS chưa đọc được tệp cài đặt. Vào “Chứng chỉ cài đặt”, cài hồ sơ và bật tin cậy hoàn toàn rồi bấm Cài lại.")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1200) { [weak self] in
                if current == self?.session { self?.stop() }
            }
        }
    }

    /// Tự gọi thử máy chủ trước khi giao cho iOS. Trả lỗi (trên luồng chính) chỉ khi tên miền không phân giải được.
    private func selfTest(_ base: String, done: @escaping (String?) -> Void) {
        var req = URLRequest(url: URL(string: base + "/ping")!, timeoutInterval: 6)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { _, response, error in
            var problem: String?
            if let e = error as? URLError, e.code == .cannotFindHost || e.code == .dnsLookupFailed || e.code == .notConnectedToInternet {
                problem = "Không phân giải được \(LocalTLS.host). Kiểm tra mạng; nếu dùng DNS chặn quảng cáo, VPN hoặc router chặn địa chỉ nội bộ thì tắt đi (hoặc dùng DNS 1.1.1.1) rồi bấm Cài lại."
            }
            if let error { Diag.log("cài đặt: tự kiểm tra máy chủ lỗi: \(error.localizedDescription)") }
            else { Diag.log("cài đặt: tự kiểm tra máy chủ HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)") }
            DispatchQueue.main.async { done(problem) }
        }.resume()
    }

    func stop() {
        listener?.cancel(); listener = nil
        player?.stop(); player = nil
        if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
    }

    // Phát âm thanh im lặng để iOS không treo app khi đang truyền file lớn lúc app ở nền.
    private func startKeepAlive() {
        var wav = Data()
        let rate: UInt32 = 8000, samples = 8000
        func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 255), UInt8((v >> 8) & 255), UInt8((v >> 16) & 255), UInt8((v >> 24) & 255)] }
        func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8)] }
        wav.append(contentsOf: Array("RIFF".utf8)); wav.append(contentsOf: le32(UInt32(36 + samples * 2)))
        wav.append(contentsOf: Array("WAVEfmt ".utf8)); wav.append(contentsOf: le32(16)); wav.append(contentsOf: le16(1)); wav.append(contentsOf: le16(1))
        wav.append(contentsOf: le32(rate)); wav.append(contentsOf: le32(rate * 2)); wav.append(contentsOf: le16(2)); wav.append(contentsOf: le16(16))
        wav.append(contentsOf: Array("data".utf8)); wav.append(contentsOf: le32(UInt32(samples * 2)))
        wav.append(Data(count: samples * 2))
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(data: wav)
        player?.numberOfLoops = -1
        player?.volume = 0
        player?.play()
    }

    // MARK: HTTP

    private func handle(_ c: NWConnection) {
        c.stateUpdateHandler = { st in
            if case let .failed(e) = st { Diag.log("cài đặt: kết nối tới máy chủ cục bộ lỗi: \(e)") }
            if case let .waiting(e) = st { Diag.log("cài đặt: bắt tay TLS lỗi: \(e)") }
        }
        c.start(queue: queue)
        c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data, let req = String(data: data, encoding: .utf8) else { c.cancel(); return }
            let first = req.components(separatedBy: "\r\n").first ?? ""
            if first.contains(".mobileconfig") {
                self.send(c, status: "200 OK", headers: "Content-Type: application/x-apple-aspen-config\r\n", body: self.profile); return
            }
            if first.contains("/ping") {
                self.send(c, status: "200 OK", headers: "Content-Type: text/plain\r\n", body: Data("ok".utf8)); return
            }
            if first.contains("/manifest.plist") {
                self.manifestRequested = true
                self.send(c, status: "200 OK", headers: "Content-Type: text/xml\r\n", body: Data(self.manifest.utf8)); return
            }
            guard first.contains("/app.ipa"), let size = (try? FileManager.default.attributesOfItem(atPath: self.ipaPath)[.size]) as? UInt64 else {
                self.send(c, status: "404 Not Found", headers: "", body: Data()); return
            }
            let head = first.hasPrefix("HEAD")
            var start: UInt64 = 0, end = size == 0 ? 0 : size - 1, partial = false
            if let r = req.range(of: #"(?i)range:\s*bytes=(\d*)-(\d*)"#, options: .regularExpression) {
                let nums = req[r].components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }.compactMap { UInt64($0) }
                let line = String(req[r])
                if line.contains("=-"), let n = nums.first { start = size > n ? size - n : 0; partial = true }
                else if let a = nums.first { start = a; if nums.count > 1 { end = min(nums[1], end) }; partial = true }
            }
            guard start <= end || size == 0 else { self.send(c, status: "416 Range Not Satisfiable", headers: "", body: Data()); return }
            let length = size == 0 ? 0 : end - start + 1
            var h = "Content-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\nContent-Length: \(length)\r\n"
            if partial { h += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
            let headData = Data(("HTTP/1.1 \(partial ? "206 Partial Content" : "200 OK")\r\n" + h + "Connection: close\r\n\r\n").utf8)
            if head { c.send(content: headData, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() }); return }
            guard let fh = FileHandle(forReadingAtPath: self.ipaPath) else { self.send(c, status: "404 Not Found", headers: "", body: Data()); return }
            try? fh.seek(toOffset: start)
            c.send(content: headData, completion: .contentProcessed { [weak self] err in
                if err != nil { c.cancel(); return }
                self?.stream(c, fh: fh, remaining: length, whole: !partial)
            })
        }
    }

    private func stream(_ c: NWConnection, fh: FileHandle, remaining: UInt64, whole: Bool) {
        let n = Int(min(remaining, 256 * 1024))
        let chunk = n > 0 ? ((try? fh.read(upToCount: n)) ?? Data()) : Data()
        if chunk.isEmpty {
            try? fh.close()
            c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                c.cancel()
                if whole { DispatchQueue.main.async { self?.onSent?() } }
            })
            return
        }
        c.send(content: chunk, completion: .contentProcessed { [weak self] err in
            if err != nil { try? fh.close(); c.cancel(); return }
            self?.stream(c, fh: fh, remaining: remaining - UInt64(chunk.count), whole: whole)
        })
    }

    private func send(_ c: NWConnection, status: String, headers: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var all = Data(head.utf8); all.append(body)
        c.send(content: all, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}

import SwiftUI

struct CertificateSetupView: View {
    @State private var trusted = false
    @State private var error: String?
    @State private var asking = false
    @State private var removing = false
    @State private var note: String?
    @AppStorage("ioskit.cert.downloaded") private var downloaded = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            Section {
                Label(trusted ? "Đã tin cậy, cài được IPA" : "Chưa tin cậy", systemImage: trusted ? "checkmark.seal.fill" : "xmark.seal")
                    .foregroundColor(trusted ? .green : .orange)
                Button {
                    error = nil; note = nil; removing = false; downloaded = true
                    LocalInstaller.shared.installCertificate { error = $0 }
                } label: { Label("Tải hồ sơ chứng chỉ", systemImage: "square.and.arrow.down") }
                if let error { Text(error).foregroundColor(.red) }
            } footer: {
                Text("Chỉ làm một lần:\n1. Bấm nút trên, chọn “Cho phép” trong Safari.\n2. Cài đặt → Đã tải về hồ sơ → Cài đặt.\n3. Cài đặt → Cài đặt chung → Giới thiệu → Cài đặt tin cậy chứng nhận → bật “iOS Toolkit Local CA”.\n\nChứng chỉ được tạo riêng trên máy này. Khoá ký của nó đã bị xoá ngay sau khi tạo. Muốn gỡ: Cài đặt chung → Quản lý VPN & Thiết bị.")
            }

            if trusted || downloaded || removing {
                Section {
                    Button(role: .destructive) { asking = true } label: { Label("Xoá chứng chỉ", systemImage: "trash") }
                    if let note { Text(note).font(.footnote) }
                } footer: {
                    Text("Xoá hồ sơ thì mục bật tin cậy trong Cài đặt chung → Giới thiệu cũng tự mất theo.")
                }
            } else if let note {
                Section { Text(note).font(.footnote) }
            }
        }
        .navigationTitle("Chứng chỉ cài đặt")
        .confirmationDialog("Xoá chứng chỉ cài đặt?", isPresented: $asking, titleVisibility: .visible) {
            Button("Mở Cài đặt để xoá", role: .destructive) { openSettings() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("iOS không cho app tự xoá hồ sơ. Trong Cài đặt, chọn “iOS Toolkit - Chứng chỉ cài đặt” → Xoá hồ sơ → nhập mật mã, rồi quay lại đây.")
        }
        .onAppear { trusted = LocalTLS.isTrusted }
        .onChange(of: phase) { value in if value == .active { check() } }
    }

    private func openSettings() {
        removing = true
        note = "Đang chờ bạn xoá hồ sơ. Đường dẫn: Cài đặt → Cài đặt chung → VPN & Quản lý thiết bị → iOS Toolkit - Chứng chỉ cài đặt → Xoá hồ sơ."
        guard let url = URL(string: "App-prefs:General&path=ManagedConfigurationList") else { return }
        UIApplication.shared.open(url, options: [:]) { ok in
            if !ok { note = "Không mở được Cài đặt tự động. Hãy tự mở: Cài đặt → Cài đặt chung → VPN & Quản lý thiết bị → iOS Toolkit - Chứng chỉ cài đặt → Xoá hồ sơ." }
        }
    }

    private func check() {
        trusted = LocalTLS.isTrusted
        guard removing else { return }
        if trusted {
            note = "Hồ sơ vẫn còn. Vào Cài đặt chung → VPN & Quản lý thiết bị để xoá."
        } else {
            LocalTLS.reset()
            removing = false; downloaded = false
            note = "iOS không còn tin chứng chỉ này, khoá trên máy cũng đã xoá. Nếu vẫn thấy hồ sơ trong VPN & Quản lý thiết bị thì xoá nốt."
        }
    }
}
