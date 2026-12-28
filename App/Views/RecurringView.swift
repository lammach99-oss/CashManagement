import CashCore
import SwiftData
import SwiftUI

struct RecurringView: View {
    @Environment(\.modelContext) private var context

    @State private var snapshots: [RecurringSnapshot] = []
    @State private var categoryNames: [String: String] = [:]
    @State private var referenceNow = Date()
    @State private var formTarget: RecurringFormTarget?
    @State private var pendingDeletion: RecurringSnapshot?
    @State private var errorMessage: String?
    @State private var recordingOccurrence: RecurringOccurrence?

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        Group {
            if snapshots.isEmpty {
                if errorMessage == nil {
                    emptyView
                } else {
                    LedgerColors.canvas.ignoresSafeArea()
                }
            } else {
                listView
            }
        }
        .navigationTitle("Khoản lặp lại")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    formTarget = .add
                } label: {
                    Image(systemName: "plus")
                        .symbolVariant(.none)
                }
                .accessibilityLabel("Thêm khoản lặp lại")
            }
        }
        .sheet(item: $recordingOccurrence) { occurrence in
            RecordOccurrenceSheet(occurrence: occurrence)
        }
        .sheet(item: $formTarget) { target in
            RecurringFormSheet(editing: target.editing)
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .holdsSync(while: pendingDeletion != nil)
        .onLedgerRefresh {
            reload()
        }
    }

    private var emptyView: some View {
        ContentUnavailableView {
            Text("Chưa có khoản lặp lại")
                .font(AppFont.heading)
                .foregroundStyle(.primary)
        } description: {
            Text("Lưu tiền nhà, hóa đơn hay lương hằng tháng để đến ngày chỉ cần chạm một lần là ghi xong.")
                .font(AppFont.body)
                .foregroundStyle(LedgerColors.secondaryText)
        } actions: {
            Button {
                formTarget = .add
            } label: {
                Text("Thêm khoản lặp lại")
                    .foregroundStyle(LedgerColors.onAccent)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LedgerColors.canvas.ignoresSafeArea())
    }

    private var listView: some View {
        List {
            WaitingSection { recordingOccurrence = $0 }

            Section {
                ForEach(snapshots) { snapshot in
                    let isConfirmingDelete = Binding<Bool>(
                        get: { pendingDeletion?.id == snapshot.id },
                        set: { if !$0 && pendingDeletion?.id == snapshot.id { pendingDeletion = nil } }
                    )
                    let row = RecurringTemplateRow(
                        snapshot: snapshot,
                        categoryName: snapshot.draft.entry.categoryID.flatMap { categoryNames[$0] },
                        referenceNow: referenceNow
                    )
                    Button {
                        formTarget = .edit(snapshot)
                    } label: {
                        row
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(row.voiceOverLabel)
                    .accessibilityHint("Chạm để sửa")
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Xóa") {
                            pendingDeletion = snapshot
                        }
                        .tint(LedgerColors.destructive)
                    }
                    .confirmationDialog(
                        "Xóa khoản lặp lại này?",
                        isPresented: isConfirmingDelete,
                        titleVisibility: .visible
                    ) {
                        Button("Xóa khoản lặp lại", role: .destructive) {
                            handleDelete(snapshot)
                        }
                        Button("Hủy", role: .cancel) {}
                    } message: {
                        Text("Các giao dịch đã ghi trước đó vẫn được giữ lại.")
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                }
            } header: {
                Text("Lịch lặp lại")
                    .font(AppFont.sectionHeading)
                    .foregroundStyle(LedgerColors.accent)
                    .textCase(nil)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
    }

    @MainActor
    private func reload() {
        referenceNow = Date()
        do {
            snapshots = try RecurringStore.load(in: context)
            var names: [String: String] = [:]
            for category in try EntryStore.categories(.outgoing, in: context) {
                names[category.id] = category.name
            }
            for category in try EntryStore.categories(.incoming, in: context) {
                names[category.id] = category.name
            }
            categoryNames = names
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func handleDelete(_ snapshot: RecurringSnapshot) {
        do {
            try RecurringStore.delete(id: snapshot.id, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private enum RecurringFormTarget: Identifiable {
    case add
    case edit(RecurringSnapshot)

    var id: String {
        switch self {
        case .add: return "__add__"
        case .edit(let snapshot): return snapshot.id
        }
    }

    var editing: RecurringSnapshot? {
        if case .edit(let snapshot) = self { return snapshot }
        return nil
    }
}

private struct RecurringTemplateRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let snapshot: RecurringSnapshot
    let categoryName: String?
    let referenceNow: Date

    private var displayTitle: String {
        let trimmed = snapshot.draft.entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return LedgerFormat.displayNote(trimmed)
        }
        if let categoryName, !categoryName.isEmpty {
            return categoryName
        }
        return snapshot.draft.entry.direction == .incoming ? "Tiền vào" : "Tiền ra"
    }

    private var cadenceText: String {
        if snapshot.draft.everyMonths == 1 {
            return "Ngày \(snapshot.draft.day) hằng tháng"
        }
        return "Ngày \(snapshot.draft.day), mỗi \(snapshot.draft.everyMonths) tháng"
    }

    private var subtitleText: String {
        let calendar = LedgerFormat.calendar
        if let nextDue = snapshot.nextDue {
            let formatted = calendar.isDate(nextDue, equalTo: referenceNow, toGranularity: .year)
                ? LedgerFormat.dayMonth(nextDue, calendar: calendar)
                : LedgerFormat.dayMonthYear(nextDue, calendar: calendar)
            return "\(cadenceText), kỳ tới \(formatted)"
        }
        if snapshot.waitingCount == 0 {
            return "\(cadenceText), đã kết thúc"
        }
        return cadenceText
    }

    private var spokenSubtitle: String {
        let calendar = LedgerFormat.calendar
        if let nextDue = snapshot.nextDue {
            return "\(cadenceText), kỳ tới ngày \(LedgerFormat.shortDate(nextDue, calendar: calendar))"
        }
        if snapshot.waitingCount == 0 {
            return "\(cadenceText), đã kết thúc"
        }
        return cadenceText
    }

    var voiceOverLabel: String {
        let amountPart: String
        if let amount = snapshot.draft.entry.amount {
            amountPart = LedgerFormat.signedAmount(amount, direction: snapshot.draft.entry.direction)
        } else {
            amountPart = "nhập khi ghi"
        }
        return LedgerFormat.spoken("\(displayTitle), \(spokenSubtitle), \(amountPart)")
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: displayTitle)
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(verbatim: subtitleText)
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    trailingView
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: displayTitle)
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        Text(verbatim: subtitleText)
                            .font(AppFont.label)
                            .monospacedDigit()
                            .foregroundStyle(LedgerColors.secondaryText)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    trailingView
                        .layoutPriority(1)
                }
                .frame(minHeight: 44)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var trailingView: some View {
        if let amount = snapshot.draft.entry.amount {
            AmountText(value: LedgerFormat.signedPlainAmount(amount, direction: snapshot.draft.entry.direction))
                .font(AppFont.strong)
                .foregroundStyle(snapshot.draft.entry.direction == .outgoing ? LedgerColors.moneyOut : LedgerColors.moneyIn)
        } else {
            Text("Nhập khi ghi")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
        }
    }
}
