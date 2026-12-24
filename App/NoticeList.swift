import CashCore
import SwiftData
import SwiftUI

struct NoticeList: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var records: [StoredNotice] = []
    @State private var toDelete: StoredNotice?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List(records) { record in
                NavigationLink {
                    NoticeDetail(record: record)
                } label: {
                    NoticeSummary(record: record)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("Xóa") { toDelete = record }
                        .tint(.red)
                }
            }
            .overlay {
                if records.isEmpty && errorMessage == nil {
                    ContentUnavailableView("Chưa có thông báo", systemImage: "tray",
                        description: Text("Trên iOS 27, mở Phím tắt, tạo tự động hóa Thông báo cho từng ứng dụng ngân hàng và thêm tác vụ Ghi thông báo giao dịch."))
                }
            }
            .navigationTitle("Giao dịch")
            .onAppear(perform: reload)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NoticeStore.didChange)) { _ in reload() }
            .confirmationDialog("Xóa thông báo này?", isPresented: hasDeletion, titleVisibility: .visible,
                                presenting: toDelete) { record in
                Button("Xóa thông báo", role: .destructive) {
                    do { try NoticeStore.delete(record, in: context) }
                    catch { errorMessage = error.localizedDescription }
                }
                Button("Hủy", role: .cancel) {}
            } message: { _ in
                Text("Thông báo gốc và kết quả phân tích sẽ bị xóa khỏi iPhone.")
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var hasDeletion: Binding<Bool> {
        Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } })
    }

    private var hasError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func reload() {
        do {
            records = try context.fetch(FetchDescriptor<StoredNotice>(
                sortBy: [SortDescriptor(\.receivedAt, order: .reverse)]))
        } catch {
            errorMessage = "Không đọc được danh sách thông báo."
        }
    }
}

private struct NoticeSummary: View {
    let record: StoredNotice

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let amount = record.amount {
                let sign = record.direction == Direction.outgoing.rawValue ? "−" : "+"
                Text(verbatim: sign + amount.formatted(.number.locale(Locale(identifier: "vi_VN"))) + " VND")
                    .font(.headline)
            }
            Text(verbatim: record.sourceName)
            Text(record.receivedAt, format: .dateTime.day().month().year().hour().minute())
                .font(.subheadline).foregroundStyle(.secondary)
            if let memo = record.memo, !memo.isEmpty {
                Text(verbatim: memo).lineLimit(2)
            } else if record.amount == nil && !record.title.isEmpty {
                Text(verbatim: record.title).lineLimit(2)
            }
            if !record.processed || record.reviewReason != nil {
                Label("Cần xem lại", systemImage: "exclamationmark.circle")
            }
            if record.possibleDuplicate {
                Label("Có thể trùng", systemImage: "doc.on.doc")
            }
        }
    }
}

private struct NoticeDetail: View {
    @Environment(\.modelContext) private var context
    let record: StoredNotice
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section("Giao dịch") {
                NoticeSummary(record: record)
                if let reason = record.reviewReason { Text(reason) }
                if !record.processed {
                    Text("Thông báo gốc đã lưu, đang chờ phân tích.")
                    Button("Phân tích lại") {
                        do {
                            try NoticeStore.process(record, in: context)
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    if let errorMessage { Text(errorMessage) }
                }
            }
            Section("Tiêu đề") { rawText(record.title) }
            Section("Phụ đề") { rawText(record.subtitle) }
            Section("Nội dung gốc") { rawText(record.body) }
        }
        .navigationTitle("Chi tiết")
    }

    private func rawText(_ text: String) -> some View {
        Text(verbatim: text.isEmpty ? "(Trống)" : text).textSelection(.enabled)
    }
}
