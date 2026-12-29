import SwiftUI

/// Bảng giới thiệu + cách dùng của từng công cụ, chỉ tự hiện ở lần đầu vào.
struct ToolGuide {
    let key: String
    let title: String
    let icon: String
    let color: Color
    let intro: String
    let steps: [String]
    let notes: [String]

    static let download = ToolGuide(
        key: "download", title: "Tải IPA", icon: "arrow.down.app.fill", color: .blue,
        intro: "Lấy file IPA từ App Store bằng Apple ID của bạn, rồi cài thẳng lên máy này.",
        steps: [
            "Bấm “Thêm Apple ID để bắt đầu”. Nếu thiết bị khác của bạn hiện mã 6 số, nhập mã đó rồi bấm Đăng nhập lần nữa.",
            "Dán link App Store hoặc ID app (dãy số đứng sau chữ “id” trong link).",
            "Cần bản cũ thì bấm “Liệt kê phiên bản” và chọn. Để trống là tải bản mới nhất.",
            "Bấm “Tải IPA”. File tải xong nằm ở mục “File đã tải”.",
            "Lần đầu cài: mở “Chứng chỉ cài đặt” và làm theo hướng dẫn trong đó. Sau đó bấm “Cài”.",
        ],
        notes: [
            "App trả phí phải mua rồi mới tải được.",
            "IPA vẫn còn mã hoá của Apple. Mở app mà iOS hỏi mật khẩu thì nhập mật khẩu của Apple ID đã tải.",
            "Muốn xoá file đã tải, vuốt dòng đó sang trái.",
        ])

    static let p12 = ToolGuide(
        key: "p12", title: "Đổi mật khẩu P12", icon: "key.fill", color: .green,
        intro: "Đổi mật khẩu file .p12 nằm trong gói zip chứng chỉ mà không cần giải nén.",
        steps: [
            "Bấm “Chọn gói zip chứng chỉ…” và chọn file .zip.",
            "Nhập mật khẩu cũ và mật khẩu mới. Bật “Hiện mật khẩu” để soát lại trước khi đổi.",
            "Bấm “Đổi mật khẩu”.",
            "Khi hộp lưu tệp mở ra, vào đúng thư mục chứa file zip cũ, bấm Lưu rồi chọn “Thay thế”.",
        ],
        notes: [
            "Gói có nhiều file .p12 thì tất cả đều được đổi, nên chúng phải đang dùng chung một mật khẩu cũ.",
            "Bản zip gốc được chép vào thư mục P12Backup (xem trong app Tệp).",
            "Đổi mật khẩu không làm chứng chỉ hết bị thu hồi hay gia hạn thêm.",
        ])

    static let clone = ToolGuide(
        key: "clone", title: "Nhân bản / Edit IPA", icon: "rectangle.on.rectangle", color: .teal,
        intro: "Đổi tên, Bundle ID, icon của một IPA để cài nhiều bản song song.",
        steps: [
            "Bấm “Chọn tệp .ipa…”.",
            "Sửa “Tên hiển thị” và “Bundle ID”. Bundle ID khác app gốc thì hai bản mới nằm cạnh nhau được.",
            "Cần nhiều bản thì tăng “Số bản sao”. Từ bản thứ 2, Bundle ID tự thêm .c2, .c3…",
            "Chọn icon mới nếu muốn phân biệt các bản.",
            "Bấm “Tạo IPA”, rồi lưu file hoặc chuyển qua phần ký.",
        ],
        notes: [
            "IPA tải thẳng từ App Store còn mã hoá, nhân bản xong sẽ không mở được. Hãy dùng IPA đã giải mã (decrypted).",
            "File tạo ra chưa có chữ ký, phải ký rồi mới cài được.",
        ])

    static let sign = ToolGuide(
        key: "sign", title: "Ký IPA", icon: "signature", color: .purple,
        intro: "Ký IPA bằng chứng chỉ của bạn ngay trên máy, ký xong cài luôn.",
        steps: [
            "Chọn file .ipa trong máy, hoặc bấm “Chọn IPA từ nguồn” để lấy từ kho (thêm được link JSON của kho khác).",
            "Bấm “Thêm chứng chỉ…”, chọn file .p12, file .mobileprovision và nhập mật khẩu p12.",
            "Chọn chứng chỉ rồi bấm “Ký IPA”.",
            "Bấm “Cài trực tiếp lên iPhone”. Lần đầu cần thiết lập “Chứng chỉ cài đặt” (ở nút ? ngoài màn hình chính).",
        ],
        notes: [
            "Dòng hạn dùng: xanh là còn hạn, cam là còn dưới 7 ngày, đỏ là đã hết hạn.",
            "Chứng chỉ không phải loại Doanh nghiệp thì UDID máy bạn phải có trong file .mobileprovision.",
            "IPA còn mã hoá App Store ký lại sẽ không mở được.",
            "Ký lỗi thì bấm “Xem nhật ký” để biết lỗi ở bước nào.",
        ])

    static let removed = ToolGuide(
        key: "removed", title: "App đã gỡ", icon: "trash.slash.fill", color: .indigo,
        intro: "Liệt kê những app Apple ID của bạn từng tải nhưng nay không còn trên App Store.",
        steps: [
            "Chọn Apple ID (chưa có thì bấm “Thêm Apple ID”).",
            "Bấm “Quét”. App đọc lịch sử từ 2008 đến nay, rồi hỏi App Store xem từng app còn không.",
            "Giữ app mở đến khi thanh tiến trình chạy xong.",
            "Muốn tải lại app nào: bấm “Chép ID”, qua “Tải IPA”, dán ID và thử “Liệt kê phiên bản”.",
        ],
        notes: [
            "Không phải app đã gỡ nào cũng tải lại được, có app Apple đã chặn hẳn.",
            "App chỉ bán ở một nước khác (ngoài Việt Nam, Mỹ và nước của tài khoản) cũng có thể lọt vào danh sách.",
            "Kết quả được lưu trên máy, lần sau vào không phải quét lại.",
        ])
}

private struct GuideView: View {
    let guide: ToolGuide
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: guide.icon).font(.system(size: 30, weight: .semibold)).foregroundColor(.white)
                            .frame(width: 64, height: 64).background(guide.color.gradient).clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        Text(guide.title).font(.title2.bold())
                        Text(guide.intro).font(.subheadline).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section("Cách dùng") {
                    ForEach(Array(guide.steps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("\(i + 1)").font(.headline).foregroundColor(guide.color).frame(width: 18)
                            Text(step)
                        }
                    }
                }
                Section("Nên biết") {
                    ForEach(guide.notes, id: \.self) { Text($0).font(.footnote) }
                }
            }
            Button { dismiss() } label: { Text("Bắt đầu dùng").font(.headline).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).padding()
        }
    }
}

private struct FirstRunGuide: ViewModifier {
    let guide: ToolGuide
    @State private var show = false

    func body(content: Content) -> some View {
        content
            .background(Color.clear.sheet(isPresented: $show) { GuideView(guide: guide) })
            .onAppear {
                let key = "ioskit.guide." + guide.key
                if !UserDefaults.standard.bool(forKey: key) {
                    UserDefaults.standard.set(true, forKey: key)
                    show = true
                }
            }
    }
}

extension View {
    func toolGuide(_ guide: ToolGuide) -> some View { modifier(FirstRunGuide(guide: guide)) }
}
