import CashCore
import SwiftData
import SwiftUI

struct CapitalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let id: PersistentIdentifier
    private let coins: Bool
    private let existing: Bool
    private let guidance: String
    private let initialAmount: Int64?
    private let initialDate: Date
    @State private var entry: AmountEntry
    @State private var purchaseDate: Date
    @State private var amounts = SheetAmounts()
    @State private var confirmingRemoval = false
    @State private var errorMessage: String?

    static func guidance(for history: AssetHistory) -> String {
        guard history.kind == .coins else { return "Số tiền bạn đã bỏ vào đến hôm nay." }
        return history.hasMovements
            ? "Chỉ nhập tiền mua ban đầu. Các lần mua bán sau đó đã được ghi riêng."
            : "Nhập tiền mua ban đầu và ngày mua."
    }

    init(id: PersistentIdentifier, history: AssetHistory) {
        guidance = Self.guidance(for: history)
        self.id = id
        coins = history.kind == .coins
        existing = history.capital != nil
        // Typed capital starts over today. Coin flows are replayed from the original purchase.
        let amount = history.kind == .coins ? history.capital?.amount : history.performance.summary.capital
        initialAmount = amount
        let date = history.capital?.date ?? Prices.calendar.startOfDay(for: Date())
        initialDate = date
        _purchaseDate = State(initialValue: date)
        var input = AmountEntry()
        if let amount, (0...Portfolio.maximumAmount).contains(amount) {
            for digit in String(amount) { input.append(String(digit)) }
        }
        _entry = State(initialValue: input)
    }

    private var edited: Bool {
        entry.value != initialAmount || (coins && purchaseDate != initialDate)
    }

    private var datePicker: some View {
        DatePicker("Ngày mua", selection: $purchaseDate, in: ...Date(), displayedComponents: .date)
            .environment(\.timeZone, Prices.calendar.timeZone)
            .environment(\.locale, LedgerFormat.locale)
            .font(AppFont.rowTitle)
            .frame(minHeight: 44)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let text = entry.value.map { amounts.amount($0) } ?? "–"
                    AmountText(value: text, smallerCurrency: true)
                        .font(AppFont.hero)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(LedgerFormat.spoken("Vốn, \(text)"))

                    Text(verbatim: guidance)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    if coins {
                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Ngày mua").font(AppFont.rowTitle).accessibilityHidden(true)
                                datePicker.labelsHidden()
                            }
                        } else {
                            datePicker
                        }
                    }
                    if existing {
                        Button(role: .destructive) { confirmingRemoval = true } label: {
                            Text("Xóa vốn")
                                .font(AppFont.rowTitle)
                                .foregroundStyle(LedgerColors.destructive)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .confirmationDialog("Xóa vốn?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                            Button("Xóa vốn", role: .destructive) { save(removing: true) }
                            Button("Hủy", role: .cancel) {}
                        }
                    }
                    if let errorMessage {
                        Text(verbatim: errorMessage)
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.moneyOut)
                    }

                    AmountKeypad(onKey: { entry.append($0) }, onDelete: { entry.deleteLast() })
                        .disabled(amounts.hidden)
                    Button { save(removing: false) } label: { SheetActionLabel(title: "Lưu") }
                        .buttonStyle(TactilePressStyle())
                        .disabled(amounts.hidden || !edited || (entry.value ?? 0) <= 0)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .readableColumn()
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle("Vốn")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { amounts.button }
            }
        }
        .interactiveDismissDisabled(edited)
        .holdsSync()
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(coins ? 620 : 550), .large])
    }

    private func save(removing: Bool) {
        do {
            if removing {
                try AssetPerformanceStore.removeCapital(for: id, in: context)
            } else if let amount = entry.value {
                try AssetPerformanceStore.setCapital(amount, date: coins ? purchaseDate : nil, for: id, in: context)
            } else {
                return
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
