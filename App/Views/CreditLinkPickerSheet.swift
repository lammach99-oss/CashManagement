import CashCore
import SwiftData
import SwiftUI

struct CreditLinkPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let noticeID: PersistentIdentifier
    let selectedCreditID: PersistentIdentifier?
    let onSelect: @MainActor (PersistentIdentifier?) -> Void

    @State private var choices: [CreditSnapshot] = []
    @State private var errorMessage: String?
    @State private var direction: Direction?
    @State private var categories: [SpendingCategory] = []

    private func effect(for credit: CreditSnapshot) -> String {
        if let direction, let transfer = Transfer.move(for: credit.kind, direction: direction),
           transfer.isSpending(for: credit.kind, paymentsAreSpending: credit.paymentsAreSpending) {
            let category = categories.first { $0.id == credit.spendingCategoryID }
            return "Tính vào chi tiêu · \(category?.name ?? "Chưa phân loại")"
        }
        return "Chuyển tiền, không tính vào thu nhập hay chi tiêu"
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
                Section {
                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            CategoryIcon(
                                categoryID: nil,
                                symbol: "xmark",
                                caption: "Không",
                                placement: .beside,
                                size: 28,
                                captionFont: AppFont.body,
                                captionColor: .primary
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if selectedCreditID == nil {
                                Image(systemName: "checkmark")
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
                }
                .listRowBackground(LedgerColors.surface)

                Section {
                    if choices.isEmpty {
                        Text("Chưa có khoản tín dụng phù hợp để gắn.")
                            .font(AppFont.label)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(choices) { credit in
                            let isSelected = selectedCreditID == credit.id
                            Button {
                                onSelect(credit.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: CreditFormat.kindSymbol(credit.kind))
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(LedgerColors.onNote)
                                        .frame(width: 28, height: 28)
                                        .background(
                                            LedgerColors.note(credit.colorIndex),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .accessibilityHidden(true)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: credit.name)
                                            .font(AppFont.body)
                                            .foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(verbatim: "\(CreditFormat.kindShortTitle(credit.kind)) · \(CreditFormat.owedText(credit.status.owed))")
                                            .font(AppFont.label)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(verbatim: effect(for: credit))
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(AppFont.labelStrong)
                                            .foregroundStyle(LedgerColors.accent)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(.vertical, 2)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(LedgerFormat.spoken("\(credit.name), \(CreditFormat.kindShortTitle(credit.kind)), \(CreditFormat.owedText(credit.status.owed)). \(effect(for: credit))."))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                } header: {
                    Text("Khoản tín dụng phù hợp")
                        .font(AppFont.labelStrong)
                        .textCase(nil)
                }
                .listRowBackground(LedgerColors.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .navigationTitle("Khoản tín dụng")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onAppear {
            loadChoices()
        }
        .presentationDetents([.medium, .large])
    }

    @MainActor
    private func loadChoices() {
        do {
            direction = try EntryStore.record(noticeID, in: context).direction.flatMap(Direction.init(rawValue:))
            categories = try EntryStore.categories(.outgoing, in: context)
            choices = try CreditStore.choices(forNotice: noticeID, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
