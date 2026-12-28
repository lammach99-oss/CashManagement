import CashCore
import SwiftData
import SwiftUI

struct BudgetsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var budgets: [BudgetSnapshot] = []
    @State private var categories: [SpendingCategory] = []
    @State private var formTarget: BudgetFormTarget?
    @State private var errorMessage: String?

    private var totalBudget: BudgetSnapshot? {
        budgets.first { $0.category == nil }
    }

    private var categoryBudgets: [BudgetSnapshot] {
        budgets.filter { $0.category != nil }
    }

    private var unsetCategories: [SpendingCategory] {
        let usedIDs = Set(categoryBudgets.compactMap { $0.category?.id })
        return categories.filter { !usedIDs.contains($0.id) }
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        List {
            Section {
                totalRow
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
            }

            if !categoryBudgets.isEmpty {
                Section {
                    ForEach(categoryBudgets) { snapshot in
                        categoryBudgetRow(snapshot)
                            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                            .listRowSeparatorTint(LedgerColors.separator)
                            .listRowBackground(LedgerColors.canvas)
                    }
                } header: {
                    Text("Theo danh mục")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(LedgerColors.accent)
                        .textCase(nil)
                }
            }

            if !unsetCategories.isEmpty {
                Section {
                    ForEach(unsetCategories) { category in
                        unsetCategoryRow(category)
                            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                            .listRowSeparatorTint(LedgerColors.separator)
                            .listRowBackground(LedgerColors.canvas)
                    }
                } header: {
                    Text("Danh mục chưa đặt")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(LedgerColors.accent)
                        .textCase(nil)
                }
            }

            Text("Ngân sách là mức chi hằng tháng áp dụng cho mọi tháng, nhắc khi đạt 80% và khi vượt mức.")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 20, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(LedgerColors.canvas)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
        .clearsBottomBar()
        .navigationTitle("Ngân sách")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $formTarget) { target in
            BudgetFormSheet(target: target)
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onLedgerRefresh { reload() }
    }

    private var totalRow: some View {
        Button {
            if let totalBudget {
                formTarget = BudgetFormTarget(snapshot: totalBudget)
            } else {
                formTarget = BudgetFormTarget(categoryID: nil, name: "Tổng chi", existingLimit: nil)
            }
        } label: {
            budgetRowLayout(
                category: nil,
                name: "Tổng chi",
                state: totalBudget?.state
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(budgetAccessibilityLabel(name: "Tổng chi", state: totalBudget?.state))
        .accessibilityHint(totalBudget == nil ? "Chạm để đặt ngân sách" : "Chạm để sửa ngân sách")
    }

    private func categoryBudgetRow(_ snapshot: BudgetSnapshot) -> some View {
        Button {
            formTarget = BudgetFormTarget(snapshot: snapshot)
        } label: {
            budgetRowLayout(
                category: snapshot.category,
                name: snapshot.name,
                state: snapshot.state
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(budgetAccessibilityLabel(name: snapshot.name, state: snapshot.state))
        .accessibilityHint("Chạm để sửa ngân sách")
    }

    private func unsetCategoryRow(_ category: SpendingCategory) -> some View {
        Button {
            formTarget = BudgetFormTarget(category: category)
        } label: {
            HStack(spacing: 12) {
                CategoryIcon(
                    categoryID: category.id,
                    symbol: category.symbol,
                    placement: .none,
                    size: 24
                )

                Text(verbatim: category.name)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .symbolVariant(.none)
                    .font(AppFont.caption)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(category.name), chưa đặt ngân sách")
        .accessibilityHint("Chạm để đặt ngân sách")
    }

    @ViewBuilder
    private func budgetRowLayout(
        category: SpendingCategory?,
        name: String,
        state: BudgetState?
    ) -> some View {
        let limitText = state.map { LedgerFormat.displayAmount($0.limit) } ?? "Chưa đặt"
        let limitColor: Color = state == nil ? LedgerColors.secondaryText : .primary

        HStack(spacing: 12) {
            if let category {
                CategoryIcon(
                    categoryID: category.id,
                    symbol: category.symbol,
                    placement: .none,
                    size: 24
                )
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name)
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(verbatim: limitText)
                        .font(AppFont.tableStrong)
                        .monospacedDigit()
                        .foregroundStyle(limitColor)
                        .fixedSize(horizontal: false, vertical: true)

                    if let state {
                        usageSubtitle(state)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name)
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let state {
                        usageSubtitle(state)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: limitText)
                    .font(AppFont.tableStrong)
                    .monospacedDigit()
                    .foregroundStyle(limitColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)
            }

            Image(systemName: "chevron.right")
                .symbolVariant(.none)
                .font(AppFont.caption)
                .foregroundStyle(LedgerColors.secondaryText)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func usageSubtitle(_ state: BudgetState) -> some View {
        let text: String
        let color: Color
        switch state.level {
        case .ok:
            text = "Tháng này đã dùng \(state.percent)%"
            color = LedgerColors.secondaryText
        case .near:
            text = "Tháng này đã dùng \(state.percent)%"
            color = LedgerColors.attention
        case .over:
            let over = Int64(clamping: Int128(state.spent) - Int128(state.limit))
            text = "Tháng này vượt \(LedgerFormat.displayPlainAmount(over))"
            color = LedgerColors.moneyOut
        }
        return Text(verbatim: text)
            .font(AppFont.label)
            .monospacedDigit()
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func budgetAccessibilityLabel(name: String, state: BudgetState?) -> String {
        guard let state else {
            return "\(name), chưa đặt ngân sách"
        }
        let limitSpoken = LedgerFormat.spoken(LedgerFormat.displayAmount(state.limit))
        switch state.level {
        case .ok:
            return "\(name), mức \(limitSpoken) mỗi tháng, tháng này đã dùng \(state.percent) phần trăm"
        case .near:
            return "\(name), mức \(limitSpoken) mỗi tháng, tháng này đã dùng \(state.percent) phần trăm, sắp hết ngân sách"
        case .over:
            if LedgerFormat.hidesAmounts {
                return "\(name), \(LedgerFormat.maskedAmountSpoken), tháng này vượt ngân sách, đã dùng \(state.percent) phần trăm"
            }
            let over = Int64(clamping: Int128(state.spent) - Int128(state.limit))
            return "\(name), mức \(limitSpoken) mỗi tháng, tháng này vượt \(LedgerFormat.unsignedAmount(over))"
        }
    }

    @MainActor
    private func reload() {
        do {
            budgets = try BudgetStore.load(month: Date(), in: context)
            categories = try EntryStore.categories(.outgoing, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
