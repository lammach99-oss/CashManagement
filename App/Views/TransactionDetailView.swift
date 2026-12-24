import CashCore
import SwiftData
import SwiftUI

struct TransactionDetailView: View {
    @Environment(\.dismiss) private var dismiss

    let latestSnapshot: NoticeSnapshot?
    let calendar: Calendar
    let onReprocess: @MainActor (PersistentIdentifier) throws -> Void
    let onDelete: @MainActor (PersistentIdentifier) throws -> Void

    @State private var displaySnapshot: NoticeSnapshot
    @State private var showRawNotice: Bool
    @State private var reprocessError: String?
    @State private var confirmingDelete = false
    @State private var deleteError: String?

    init(
        initialSnapshot: NoticeSnapshot,
        latestSnapshot: NoticeSnapshot?,
        calendar: Calendar,
        onReprocess: @escaping @MainActor (PersistentIdentifier) throws -> Void,
        onDelete: @escaping @MainActor (PersistentIdentifier) throws -> Void
    ) {
        self.latestSnapshot = latestSnapshot
        self.calendar = calendar
        self.onReprocess = onReprocess
        self.onDelete = onDelete
        _displaySnapshot = State(initialValue: initialSnapshot)
        _showRawNotice = State(initialValue: initialSnapshot.needsReview)
    }

    var body: some View {
        List {
            DetailAmountHeader(snapshot: displaySnapshot)

            if displaySnapshot.needsAttention {
                DetailAttentionSection(
                    snapshot: displaySnapshot,
                    reprocessError: reprocessError,
                    onReprocess: handleReprocess
                )
            }

            DetailInfoSection(snapshot: displaySnapshot, calendar: calendar)

            DetailRawNoticeSection(
                snapshot: displaySnapshot,
                isExpanded: $showRawNotice
            )

            Section {
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    Text("Xóa giao dịch")
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
            }
            .listRowBackground(LedgerColors.surface)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .navigationTitle("Chi tiết")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: latestSnapshot) { _, updated in
            // Keep the last copied snapshot if the record was deleted so the pop transition stays safe.
            if let updated {
                displaySnapshot = updated
            }
        }
        .confirmationDialog(
            "Xóa thông báo này?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Xóa thông báo", role: .destructive) {
                handleDelete()
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text(SheetSync.shared.status != .disconnected
                 ? "Thông báo gốc và kết quả phân tích sẽ bị xóa khỏi iPhone và cập nhật trong Google Sheet."
                 : "Thông báo gốc và kết quả phân tích sẽ bị xóa khỏi iPhone.")
        }
        .alert("Lỗi dữ liệu", isPresented: hasDeleteError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    private var hasDeleteError: Binding<Bool> {
        Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )
    }

    @MainActor
    private func handleReprocess() {
        do {
            try onReprocess(displaySnapshot.id)
            reprocessError = nil
        } catch {
            reprocessError = error.localizedDescription
        }
    }

    @MainActor
    private func handleDelete() {
        do {
            try onDelete(displaySnapshot.id)
            dismiss()
        } catch {
            deleteError = error.localizedDescription
        }
    }
}

private struct DetailAmountHeader: View {
    let snapshot: NoticeSnapshot

    var body: some View {
        Section {
            VStack(spacing: 6) {
                if let amount = snapshot.amount, let direction = snapshot.direction {
                    AmountText(value: LedgerFormat.signedAmount(amount, direction: direction))
                        .font(AppFont.hero)
                        .foregroundStyle(direction == .incoming ? LedgerColors.moneyIn : LedgerColors.moneyOut)
                        .multilineTextAlignment(.center)

                    Text(direction == .incoming ? "Tiền vào" : "Tiền ra")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Chưa đọc được số tiền")
                        .font(AppFont.heading)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
    }
}

private struct DetailAttentionSection: View {
    let snapshot: NoticeSnapshot
    let reprocessError: String?
    let onReprocess: @MainActor () -> Void

    var body: some View {
        Section {
            if !snapshot.processed {
                AttentionMessageRow(
                    symbol: "exclamationmark.circle",
                    title: "Đã lưu thông báo gốc, chưa phân tích xong.",
                    detail: nil
                )

                Button("Phân tích lại") {
                    onReprocess()
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

                if let reprocessError {
                    Label(reprocessError, systemImage: "exclamationmark.triangle")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.attention)
                }
            }

            if let reason = snapshot.reviewReason {
                AttentionMessageRow(
                    symbol: "exclamationmark.circle",
                    title: reason,
                    detail: "Thông báo gốc vẫn được lưu đầy đủ."
                )
            }

            if snapshot.possibleDuplicate {
                AttentionMessageRow(
                    symbol: "doc.on.doc",
                    title: "Có thể trùng",
                    detail: "Giống hệt một thông báo khác trong vòng 10 phút nên chưa được tính vào tổng. Nếu đây là thông báo lặp, bạn có thể xóa."
                )
            }
        }
        .listRowBackground(LedgerColors.surface)
    }
}

private struct AttentionMessageRow: View {
    let symbol: String
    let title: String
    let detail: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(AppFont.body)
                .foregroundStyle(LedgerColors.attention)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(AppFont.body)
                    .foregroundStyle(.primary)
                if let detail {
                    Text(detail)
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct DetailInfoSection: View {
    let snapshot: NoticeSnapshot
    let calendar: Calendar

    var body: some View {
        Section {
            if !snapshot.sourceName.isEmpty {
                LabeledContent("Ngân hàng", value: snapshot.sourceName)
            }

            LabeledContent("Thời gian", value: LedgerFormat.detailDateTime(snapshot.receivedAt, calendar: calendar))

            if let last4 = snapshot.accountLast4, !last4.isEmpty {
                LabeledContent("Tài khoản") {
                    Text(verbatim: "•••• \(last4)")
                        .monospacedDigit()
                }
            }

            if let balance = snapshot.balance {
                let amount = AmountText(value: LedgerFormat.balanceAmount(balance))
                ViewThatFits(in: .horizontal) {
                    LabeledContent("Số dư sau giao dịch") {
                        amount
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Số dư sau giao dịch")
                        amount.foregroundStyle(.secondary)
                    }
                }
            }

            if let memo = snapshot.trimmedMemo {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nội dung")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                    Text(verbatim: memo)
                        .font(AppFont.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Thông tin")
                .font(AppFont.labelStrong)
                .textCase(nil)
        }
        .listRowBackground(LedgerColors.surface)
    }
}

private struct DetailRawNoticeSection: View {
    let snapshot: NoticeSnapshot
    @Binding var isExpanded: Bool

    var body: some View {
        Section {
            DisclosureGroup("Thông báo gốc", isExpanded: $isExpanded) {
                RawNoticeField(label: "Tiêu đề", value: snapshot.title)
                RawNoticeField(label: "Phụ đề", value: snapshot.subtitle)
                RawNoticeField(label: "Nội dung", value: snapshot.body)
            }
        }
        .listRowBackground(LedgerColors.surface)
    }
}

private struct RawNoticeField: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(AppFont.label)
                .foregroundStyle(.secondary)
            Text(verbatim: value.isEmpty ? "(Trống)" : value)
                .font(AppFont.body)
                .foregroundStyle(value.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}
