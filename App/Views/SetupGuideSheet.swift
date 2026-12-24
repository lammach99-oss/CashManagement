import SwiftUI

struct SetupGuideSheet: View {
    var embedded: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private static let steps: [String] = [
        "Mở Phím tắt, vào Tự động hóa, tạo tự động hóa mới và chọn Thông báo.",
        "Chọn ứng dụng ngân hàng, rồi chọn Chạy ngay.",
        "Thêm tác vụ Ghi thông báo giao dịch.",
        "Đặt Nguồn là Techcombank hoặc MoMo. Gắn Tiêu đề, Phụ đề và Nội dung với thông tin tương ứng của thông báo.",
        "Trong phần thông tin của phím tắt, mở Quyền riêng tư và cho phép chạy khi máy khóa."
    ]

    private static let quickEntrySteps: [String] = [
        "Nút Tác vụ: vào Cài đặt → Nút Tác vụ → Phím tắt, chọn Ghi giao dịch nhanh để nhập mà không cần mở ứng dụng (hoặc Nhập giao dịch nhanh để mở thẳng biểu mẫu).",
        "Màn hình chính: mở ứng dụng Phím tắt, tạo phím tắt với tác vụ Ghi giao dịch nhanh rồi chọn Thêm vào Màn hình chính.",
        "Bạn có thể đặt sẵn thẻ ví hoặc danh mục trong Phím tắt để bỏ qua bước hỏi lại."
    ]

    var body: some View {
        if embedded {
            guideListContent
        } else {
            NavigationStack {
                guideListContent
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Xong") {
                                dismiss()
                            }
                        }
                    }
            }
        }
    }

    private var guideListContent: some View {
        List {
            Section {
                Text(SheetSync.shared.status != .disconnected
                     ? "iPhone không cho ứng dụng đọc thông báo của ứng dụng khác. Phím tắt sẽ chuyển thông báo ngân hàng vào sổ này trên máy của bạn; các giao dịch đã đọc sẽ được đồng bộ sang Google Sheet."
                     : "iPhone không cho ứng dụng đọc thông báo của ứng dụng khác. Phím tắt sẽ chuyển thông báo ngân hàng vào sổ này, ngay trên máy của bạn.")
                    .font(AppFont.body)
            }
            .listRowBackground(LedgerColors.surface)

            Section {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    GuideStepRow(number: index + 1, text: step)
                }
            } header: {
                Text("Thực hiện một lần cho mỗi ngân hàng")
                    .font(AppFont.labelStrong)
                    .textCase(nil)
            }
            .listRowBackground(LedgerColors.surface)

            Section {
                ForEach(Array(Self.quickEntrySteps.enumerated()), id: \.offset) { index, step in
                    GuideStepRow(number: index + 1, text: step)
                }
            } header: {
                Text("Nhập nhanh")
                    .font(AppFont.labelStrong)
                    .textCase(nil)
            }
            .listRowBackground(LedgerColors.surface)

            Section {
                Button {
                    if let url = URL(string: "shortcuts://") {
                        openURL(url)
                    }
                } label: {
                    HStack {
                        Text("Mở Phím tắt")
                            .font(AppFont.strong)
                        Spacer()
                        Image(systemName: "arrow.up.forward")
                            .font(AppFont.labelStrong)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
            } footer: {
                Text("MoMo hiện chỉ lưu thông báo gốc, chưa tự đọc số tiền.")
                    .font(AppFont.label)
            }
            .listRowBackground(LedgerColors.surface)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .navigationTitle("Kết nối ngân hàng")
        .navigationBarTitleDisplayMode(.inline)
    }
}
