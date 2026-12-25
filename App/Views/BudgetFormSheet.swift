import CashCore
import SwiftData
import SwiftUI

struct BudgetFormTarget: Identifiable, Hashable {
    let categoryID: String?
    let name: String
    let existingLimit: Int64?

    var id: String { categoryID ?? "__total__" }

    init(categoryID: String?, name: String, existingLimit: Int64?) {
        self.categoryID = categoryID
        self.name = name
        self.existingLimit = existingLimit
    }

    init(snapshot: BudgetSnapshot) {
        self.categoryID = snapshot.category?.id
        self.name = snapshot.name
        self.existingLimit = snapshot.state.limit
    }

    init(category: SpendingCategory) {
        self.categoryID = category.id
        self.name = category.name
        self.existingLimit = nil
    }
}

struct BudgetFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let target: BudgetFormTarget

    private let initialExpression: AmountExpression
    @State private var expression: AmountExpression
    @State private var showingRemoveConfirm = false
    @State private var errorMessage: String?

    init(target: BudgetFormTarget) {
        self.target = target
        let initial: AmountExpression
        if let limit = target.existingLimit, (1...Portfolio.maximumAmount).contains(limit) {
            initial = AmountExpression(limit)
        } else {
            initial = AmountExpression()
        }
        self.initialExpression = initial
        _expression = State(initialValue: initial)
    }

    private var canSave: Bool {
        guard expression.problem == nil, let amount = expression.value else { return false }
        return (1...Portfolio.maximumAmount).contains(amount)
    }

    private var hasUnsavedChanges: Bool {
        expression != initialExpression
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 20) {
                        VStack(spacing: 4) {
                            Text(verbatim: target.name)
                                .font(AppFont.sectionHeading)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)

                            Text("Giới hạn chi tiêu mỗi tháng")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 12)

                        BudgetAmountDisplay(
                            name: target.name,
                            expression: expression,
                            masksUnchangedAmount: target.existingLimit != nil && !hasUnsavedChanges && LedgerFormat.hidesAmounts,
                            reduceMotion: reduceMotion
                        )
                        .padding(.vertical, 8)

                        if target.existingLimit != nil {
                            Button(role: .destructive) {
                                showingRemoveConfirm = true
                            } label: {
                                Text("Bỏ ngân sách")
                                    .font(AppFont.rowTitle)
                                    .foregroundStyle(LedgerColors.destructive)
                                    .frame(minHeight: 44)
                                    .padding(.horizontal, 12)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                }
                .scrollBounceBehavior(.basedOnSize)

                VStack(spacing: 10) {
                    CalculatorKeypad(
                        keyHeight: dynamicTypeSize.isAccessibilitySize ? 52 : 44,
                        operationsEnabled: expression.canAppendOperation,
                        onKey: { key in expression.append(key) },
                        onOperation: { op in expression.append(op) },
                        onDelete: { expression.deleteLast() },
                        onClear: { expression.clear() }
                    )

                    saveButton
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 12)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(target.existingLimit == nil ? "Đặt ngân sách" : "Sửa ngân sách")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
            }
            .confirmationDialog(
                "Bỏ ngân sách \u{201C}\(target.name)\u{201D}?",
                isPresented: $showingRemoveConfirm,
                titleVisibility: .visible
            ) {
                Button("Bỏ ngân sách", role: .destructive) {
                    handleRemove()
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Ngân sách hằng tháng cho \(target.name) sẽ bị xóa.")
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    private var saveButton: some View {
        Button {
            handleSave()
        } label: {
            Text("Lưu")
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.onAccent)
                .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50)
                .background(
                    canSave ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
        .disabled(!canSave)
    }

    @MainActor
    private func handleSave() {
        guard expression.problem == nil,
              let amount = expression.value,
              (1...Portfolio.maximumAmount).contains(amount) else { return }
        do {
            try BudgetStore.set(limit: amount, categoryID: target.categoryID, in: context)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func handleRemove() {
        do {
            try BudgetStore.remove(categoryID: target.categoryID, in: context)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct BudgetAmountDisplay: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let name: String
    let expression: AmountExpression
    let masksUnchangedAmount: Bool
    let reduceMotion: Bool

    private var problemMessage: String? {
        guard let problem = expression.problem else { return nil }
        switch problem {
        case .divisionByZero: return "Không chia được cho 0"
        case .negative: return "Kết quả nhỏ hơn 0"
        case .tooLarge: return "Số quá lớn"
        }
    }

    private var displayValue: String {
        if masksUnchangedAmount {
            return LedgerFormat.maskedAmount
        }
        if expression.problem != nil {
            return "\u{2013}"
        }
        if let value = expression.value, value > 0 {
            return LedgerFormat.unsignedAmount(value)
        }
        return LedgerFormat.unsignedAmount(0)
    }

    private var heroColor: Color {
        if masksUnchangedAmount {
            return .primary
        }
        if expression.problem != nil {
            return LedgerColors.secondaryText
        }
        if let value = expression.value, value > 0 {
            return .primary
        }
        return LedgerColors.secondaryText.opacity(0.6)
    }

    private var accessibilityValueText: String {
        if masksUnchangedAmount {
            return LedgerFormat.maskedAmountSpoken
        }
        guard expression.isCalculation else {
            return problemMessage ?? displayValue
        }
        let operatorWords: [String: String] = [
            AmountExpression.Operation.add.symbol: "cộng",
            AmountExpression.Operation.subtract.symbol: "trừ",
            AmountExpression.Operation.multiply.symbol: "nhân",
            AmountExpression.Operation.divide.symbol: "chia"
        ]
        let tokens = expression.text(LedgerFormat.plainAmount)
            .split(separator: " ")
            .map(String.init)
        let hasPendingOperation = tokens.last.map { operatorWords[$0] != nil } ?? false
        let spokenExpression = tokens.map { operatorWords[$0] ?? $0 }.joined(separator: " ")

        var parts = [spokenExpression, problemMessage ?? displayValue]
        if hasPendingOperation {
            parts.append("đang chờ số tiếp theo")
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(spacing: 4) {
            if let problemMessage {
                Text(verbatim: problemMessage)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.moneyOut)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center)
            } else if expression.isCalculation {
                Text(verbatim: expression.text(LedgerFormat.plainAmount))
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.expressionText)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .truncationMode(.head)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center)
            }

            AmountText(value: displayValue, smallerCurrency: true)
                .font(AppFont.hero)
                .foregroundStyle(heroColor)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: displayValue)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mức ngân sách \(name)")
        .accessibilityValue(accessibilityValueText)
    }
}
