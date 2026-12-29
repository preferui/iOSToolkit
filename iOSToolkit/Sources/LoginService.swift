import ApplePackage
import Foundation

/// Đăng nhập App Store có thử lại.
///
/// Cửa xác thực của Apple thỉnh thoảng từ chối yêu cầu TRƯỚC khi xét tài khoản
/// (HTTP 204/403/404/5xx, hoặc chuyển hướng không kèm địa chỉ). Gửi lại thì thường qua.
/// Sai mật khẩu / thiếu mã 2FA là phán quyết thật của Apple nên KHÔNG thử lại.
enum LoginService {
    static let maxAttempts = 6

    static func isGateRefusal(_ error: Error) -> Bool {
        let m = error.localizedDescription
        if m.contains("redirect location") { return true }
        return m.range(of: #"HTTP (204|301|302|403|404|5\d\d)"#, options: .regularExpression) != nil
    }

    @MainActor
    static func authenticate(
        email: String, password: String, code: String = "", cookies: [Cookie] = [],
        session: inout ApplePackage.Authenticator?,
        onRetry: (Int) -> Void = { _ in }
    ) async throws -> Account {
        var attempt = 1
        while true {
            do {
                let s: ApplePackage.Authenticator
                if let session { s = session } else {
                    Diag.log("đăng nhập: tạo phiên SAP…")
                    s = try await ApplePackage.Authenticator(cookies: cookies)
                    session = s
                }
                Diag.log("đăng nhập: gửi yêu cầu xác thực (lần \(attempt)/\(maxAttempts))…")
                return try await s.authenticate(email: email, password: password, code: code)
            } catch {
                guard isGateRefusal(error) else { throw error }
                Diag.log("đăng nhập: Apple từ chối ở cửa (\(error.localizedDescription))")
                if attempt >= maxAttempts { throw GateError(last: error.localizedDescription) }
                attempt += 1
                onRetry(attempt)
                // Đang có mã 2FA thì giữ phiên; còn lại cứ 2 lần hỏng thì tạo phiên mới.
                if code.isEmpty && attempt % 2 == 1 { session = nil }
                try await Task.sleep(nanoseconds: UInt64(min(attempt, 5)) * 1_000_000_000)
            }
        }
    }

    /// Làm mới phiên cho tài khoản đã lưu.
    @MainActor
    static func refresh(_ account: Account) async throws -> Account {
        var session: ApplePackage.Authenticator?
        return try await authenticate(email: account.email, password: account.password, cookies: account.cookie, session: &session)
    }

    struct GateError: LocalizedError {
        let last: String
        var errorDescription: String? {
            "Apple từ chối \(maxAttempts) lần liền trước khi kiểm tra mật khẩu (không phải sai mật khẩu). Hãy đợi vài phút, hoặc đổi Wi-Fi ↔ 4G rồi thử lại.\nChi tiết: \(last)"
        }
    }
}
