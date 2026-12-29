import Crypto
import Foundation
import Network
import OpenSSL
import Security
import SwiftASN1
import X509

/// Danh tính TLS cho máy chủ cục bộ (127.0.0.1), tự tạo ngay trên máy (backloop.dev đã ngừng hoạt động).
/// Khoá của CA bị bỏ ngay sau khi ký chứng chỉ máy chủ, nên CA mà người dùng tin cậy không ký thêm được gì nữa.
enum LocalTLS {
    /// iOS từ chối liên kết cài đặt ghi thẳng 127.0.0.1 ("The manifest URL isn't external"),
    /// nên dùng tên miền có bản ghi DNS trỏ về 127.0.0.1. Chỉ mượn tên, chứng chỉ vẫn do CA trên máy ký.
    static let host = "ioskit.backloop.dev"

    private struct Pack: Codable {
        var ca: String
        var cert: String
        var key: String
        var expires: Date
    }

    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("iOSToolkit", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("local-tls-v2.json")
    }

    private static func pack() throws -> Pack {
        if let d = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Pack.self, from: d), p.expires > Date().addingTimeInterval(86_400) { return p }
        let now = Date()
        let expires = now.addingTimeInterval(820 * 86_400)
        let caKey = P256.Signing.PrivateKey()
        let leafKey = P256.Signing.PrivateKey()
        let suffix = String(UUID().uuidString.prefix(6))
        let caName = try DistinguishedName { CommonName("iOS Toolkit Local CA \(suffix)") }
        let leafName = try DistinguishedName { CommonName(host) }
        let ca = try Certificate(
            version: .v3, serialNumber: Certificate.SerialNumber(), publicKey: Certificate.PublicKey(caKey.publicKey),
            notValidBefore: now.addingTimeInterval(-86_400), notValidAfter: expires,
            issuer: caName, subject: caName, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                Critical(KeyUsage(keyCertSign: true))
            },
            issuerPrivateKey: Certificate.PrivateKey(caKey))
        let leaf = try Certificate(
            version: .v3, serialNumber: Certificate.SerialNumber(), publicKey: Certificate.PublicKey(leafKey.publicKey),
            notValidBefore: now.addingTimeInterval(-86_400), notValidAfter: expires,
            issuer: caName, subject: leafName, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.serverAuth])
                SubjectAlternativeNames([.ipAddress(ASN1OctetString(contentBytes: [127, 0, 0, 1])), .dnsName(host), .dnsName("localhost")])
            },
            issuerPrivateKey: Certificate.PrivateKey(caKey))
        let p = Pack(ca: try ca.serializeAsPEM().pemString, cert: try leaf.serializeAsPEM().pemString, key: leafKey.pemRepresentation, expires: expires)
        try JSONEncoder().encode(p).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return p
    }

    /// Xoá khoá và chứng chỉ đã tạo trên máy; hồ sơ cũ (nếu còn) không dùng được nữa.
    static func reset() {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent().appendingPathComponent("local-tls.json"))
    }

    private static func derBlocks(_ pem: String) -> [[UInt8]] {
        var out: [[UInt8]] = []
        for part in pem.components(separatedBy: "-----BEGIN ").dropFirst() {
            guard let headEnd = part.range(of: "-----\n") ?? part.range(of: "-----\r\n") ?? part.range(of: "-----") else { continue }
            let rest = part[headEnd.upperBound...]
            guard let end = rest.range(of: "-----END") else { continue }
            let b64 = rest[..<end.lowerBound].components(separatedBy: .whitespacesAndNewlines).joined()
            if let d = Data(base64Encoded: b64) { out.append([UInt8](d)) }
        }
        return out
    }

    static func makeP12(cert: String, ca: String, key: String) -> Data? {
        guard let certDER = derBlocks(cert).first, let keyDER = derBlocks(key).first else { return nil }
        var x: OpaquePointer?
        var pk: OpaquePointer?
        certDER.withUnsafeBufferPointer { b in
            var cur: UnsafePointer<UInt8>? = b.baseAddress
            x = d2i_X509(nil, &cur, certDER.count)
        }
        keyDER.withUnsafeBufferPointer { b in
            var cur: UnsafePointer<UInt8>? = b.baseAddress
            pk = d2i_AutoPrivateKey(nil, &cur, keyDER.count)
        }
        guard let x, let pk else { return nil }
        defer { X509_free(x); EVP_PKEY_free(pk) }
        let stack = OPENSSL_sk_new_null()
        var chain: [OpaquePointer] = []
        for der in derBlocks(ca) {
            der.withUnsafeBufferPointer { b in
                var cur: UnsafePointer<UInt8>? = b.baseAddress
                if let c = d2i_X509(nil, &cur, der.count) { chain.append(c); _ = OPENSSL_sk_push(stack, UnsafeMutableRawPointer(c)) }
            }
        }
        defer { for c in chain { X509_free(c) }; OPENSSL_sk_free(stack) }
        let pass = "rs"
        guard let p12 = PKCS12_create(pass, pass, pk, x, stack, NID_pbe_WithSHA1And3_Key_TripleDES_CBC, NID_pbe_WithSHA1And3_Key_TripleDES_CBC, 2048, -1, 0) else { return nil }
        defer { PKCS12_free(p12) }
        _ = PKCS12_set_mac(p12, pass, -1, nil, 0, 2048, EVP_sha1())   // iOS chỉ hiểu MAC SHA1
        let len = Int(i2d_PKCS12(p12, nil))
        guard len > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        let ok: Bool = buf.withUnsafeMutableBufferPointer { b in
            var cur: UnsafeMutablePointer<UInt8>? = b.baseAddress
            return i2d_PKCS12(p12, &cur) == len
        }
        return ok ? Data(buf) : nil
    }

    static func identity() throws -> sec_identity_t {
        let p = try pack()
        guard let p12 = makeP12(cert: p.cert, ca: p.ca, key: p.key) else { throw TLSError("Không tạo được danh tính TLS.") }
        var items: CFArray?
        let st = SecPKCS12Import(p12 as CFData, [kSecImportExportPassphrase as String: "rs"] as CFDictionary, &items)
        guard st == errSecSuccess, let arr = items as? [[String: Any]], let raw = arr.first?[kSecImportItemIdentity as String] else {
            throw TLSError("Nhập danh tính TLS lỗi (\(st)).")
        }
        // swiftlint:disable:next force_cast
        guard let ident = sec_identity_create(raw as! SecIdentity) else { throw TLSError("Không tạo được danh tính TLS.") }
        return ident
    }

    /// iOS đã tin cậy chứng chỉ chưa (đã cài hồ sơ VÀ bật tin cậy hoàn toàn).
    static var isTrusted: Bool {
        guard let p = try? pack(), let leaf = derBlocks(p.cert).first,
              let cert = SecCertificateCreateWithData(nil, Data(leaf) as CFData) else { return false }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(cert, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess, let trust else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }

    /// Hồ sơ cấu hình chỉ chứa chứng chỉ CA.
    static func profile() throws -> Data {
        let p = try pack()
        guard let der = derBlocks(p.ca).first else { throw TLSError("Chứng chỉ CA hỏng.") }
        let id = "com.realmios.ioskit.localca"
        let cert: [String: Any] = [
            "PayloadType": "com.apple.security.root", "PayloadVersion": 1, "PayloadIdentifier": id + ".cert",
            "PayloadUUID": UUID().uuidString, "PayloadDisplayName": "iOS Toolkit Local CA", "PayloadContent": Data(der),
        ]
        let root: [String: Any] = [
            "PayloadType": "Configuration", "PayloadVersion": 1, "PayloadIdentifier": id, "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": "iOS Toolkit - Chứng chỉ cài đặt",
            "PayloadDescription": "Cho phép iOS tin máy chủ cục bộ của iOS Toolkit khi cài IPA.", "PayloadContent": [cert],
        ]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }

    struct TLSError: LocalizedError {
        let errorDescription: String?
        init(_ m: String) { errorDescription = m }
    }
}
