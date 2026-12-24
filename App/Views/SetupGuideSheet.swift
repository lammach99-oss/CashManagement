import SwiftUI

struct SetupGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private static let steps: [String] = [
        "Mở Phím tắt, vào Tự động hóa, tạo tự động hóa mới và chọn Thông báo.",
        "Chọn ứng dụng ngân hàng, rồi chọn Chạy ngay.",
        "Thêm tác vụ Ghi thông báo giao dịch.",
        "Đặt Nguồn là Techcombank hoặc MoMo. Gắn Tiêu đề, Phụ đề và Nội dung với thông tin tương ứng của thông báo.",
        "Trong phần thông tin của phím tắt, mở Quyền riêng tư và cho phép chạy khi máy khóa."
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("iPhone không cho ứng dụng đọc thông báo của ứng dụng khác. Phím tắt sẽ chuyển thông báo ngân hàng vào sổ này, ngay trên máy của bạn.")
                        .font(.body)
                }
                .listRowBackground(LedgerColors.surface)

                Section {
                    ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                        GuideStepRow(number: index + 1, text: step)
                    }
                } header: {
                    Text("Thực hiện một lần cho mỗi ngân hàng")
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
                                .font(.body.weight(.semibold))
                            Spacer()
                            Image(systemName: "arrow.up.forward")
                                .font(.footnote.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                } footer: {
                    Text("MoMo hiện chỉ lưu thông báo gốc, chưa tự đọc số tiền.")
                }
                .listRowBackground(LedgerColors.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .navigationTitle("Kết nối ngân hàng")
            .navigationBarTitleDisplayMode(.inline)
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

private struct GuideStepRow: View {
    @ScaledMetric(relativeTo: .footnote) private var badgeSize: CGFloat = 24
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(number)")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(LedgerColors.accent)
                .frame(width: badgeSize, height: badgeSize)
                .background(LedgerColors.accent.opacity(0.12), in: Circle())
                .accessibilityHidden(true)

            Text(text)
                .font(.body)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bước \(number): \(text)")
    }
}
