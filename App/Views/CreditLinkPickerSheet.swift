import CashCore
import SwiftData
import SwiftUI

struct CreditLinkPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let noticeID: PersistentIdentifier
    let selectedCreditID: PersistentIdentifier?

    @State private var pendingCreditID: PersistentIdentifier?
    @State private var confirmingSpending = false
    @State private var choices: [CreditSnapshot] = []
    @State private var errorMessage: String?
    @State private var direction: Direction?
    @State private var categories: [SpendingCategory] = []
    @State private var categoryID: String?
    @State private var hasCategory = false
    @State private var covered: Set<PersistentIdentifier> = []

    private func effect(for credit: CreditSnapshot) -> String {
        let move = direction.flatMap { Transfer.move(for: credit.kind, direction: $0) }
        let spending = move?.isSpending(for: credit.kind, paymentsAreSpending: credit.paymentsAreSpending) == true
        let category = spending ? categories.first { $0.id == credit.spendingCategoryID } : nil
        var text = spending ? "Tính vào chi tiêu, \(category?.name ?? "Chưa phân loại")"
            : "Chuyển tiền, không tính vào thu nhập hay chi tiêu"
        guard credit.id != selectedCreditID else { return text }
        if hasCategory && (category == nil || categoryID != category?.id) {
            text += category == nil ? ". Gắn sẽ xóa danh mục hiện tại" : ". Gắn sẽ thay danh mục hiện tại"
            text += ". Bỏ gắn không khôi phục danh mục cũ"
        }
        if covered.contains(credit.id) {
            text += ". Giao dịch có trước hoặc cùng lúc nhập số dư nên số nợ không đổi"
        }
        return text
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    select(nil)
                } label: {
                    HStack(spacing: 12) {
                        CategoryIcon(
                            categoryID: nil,
                            symbol: "xmark",
                            caption: "Không",
                            placement: .beside,
                            size: 24,
                            isSelected: selectedCreditID == nil,
                            captionFont: selectedCreditID == nil ? AppFont.strong : AppFont.rowTitle,
                            captionColor: selectedCreditID == nil ? LedgerColors.accent : LedgerColors.secondaryText
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if selectedCreditID == nil {
                            Image(systemName: "checkmark")
                                .symbolVariant(.none)
                                .font(AppFont.labelStrong)
                                .foregroundStyle(LedgerColors.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Không gắn khoản tín dụng")
                .accessibilityAddTraits(selectedCreditID == nil ? .isSelected : [])
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

                Section {
                    if choices.isEmpty {
                        Text("Chưa có khoản tín dụng phù hợp để gắn.")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                            .listRowSeparator(.hidden)
                            .listRowBackground(LedgerColors.canvas)
                    } else {
                        ForEach(choices) { credit in
                            let isSelected = selectedCreditID == credit.id
                            Button {
                                select(credit.id)
                            } label: {
                                HStack(alignment: .center, spacing: 12) {
                                    IconTile(
                                        symbol: CreditFormat.kindSymbol(credit.kind),
                                        size: 24,
                                        tint: isSelected ? LedgerColors.accent : .primary,
                                        isSelected: isSelected
                                    )

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: credit.name)
                                            .font(isSelected ? AppFont.strong : AppFont.rowTitle)
                                            .foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(verbatim: "\(CreditFormat.kindShortTitle(credit.kind)), \(CreditFormat.owedPlainText(credit.status.owed))")
                                            .font(AppFont.label)
                                            .monospacedDigit()
                                            .foregroundStyle(LedgerColors.secondaryText)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(verbatim: effect(for: credit))
                                            .font(AppFont.caption)
                                            .foregroundStyle(LedgerColors.secondaryText)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .symbolVariant(.none)
                                            .font(AppFont.labelStrong)
                                            .foregroundStyle(LedgerColors.accent)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(.vertical, 4)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(LedgerFormat.spoken("\(credit.name), \(CreditFormat.kindShortTitle(credit.kind)), \(CreditFormat.owedText(credit.status.owed)). \(effect(for: credit))."))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                            .listRowSeparatorTint(LedgerColors.separator)
                            .listRowBackground(LedgerColors.canvas)
                        }
                    }
                } header: {
                    Text("Khoản tín dụng phù hợp")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(LedgerColors.accent)
                        .textCase(nil)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .readableColumn()
            .navigationTitle("Khoản tín dụng")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
            }
            .alert("Tính khoản này vào tổng?", isPresented: $confirmingSpending) {
                Button("Gắn và tính") {
                    select(pendingCreditID, confirmed: true)
                    pendingCreditID = nil
                }
                Button("Hủy", role: .cancel) { pendingCreditID = nil }
            } message: {
                Text("Có khoản đang được xem là trùng nên chưa tính. Nếu tiếp tục, khoản đó sẽ được tính và có thể làm thay đổi số dư hoặc dư nợ.")
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onLedgerRefresh { loadChoices() }
        .holdsSync()
        .presentationDetents([.medium, .large])
    }

    private func select(_ id: PersistentIdentifier?, confirmed: Bool = false) {
        do {
            try CreditStore.link(notice: noticeID, to: id, confirmed: confirmed, in: context)
            dismiss()
        } catch EntryError.confirm {
            pendingCreditID = id
            confirmingSpending = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func loadChoices() {
        do {
            let row = try EntryStore.record(noticeID, in: context)
            direction = row.direction.flatMap(Direction.init(rawValue:))
            categoryID = row.categoryID
            hasCategory = row.categoryID != nil || row.categoryName != nil
            let credits = try context.fetch(FetchDescriptor<StoredCredit>())
            covered = Set(credits.filter { row.receivedAt <= $0.typedAt }.map(\.persistentModelID))
            categories = try EntryStore.categories(.outgoing, in: context)
            choices = try CreditStore.choices(forNotice: noticeID, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
