import CashCore
import SwiftData
import SwiftUI

struct InstallmentCalculatorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let editingID: PersistentIdentifier?
    let demoPrefill: Bool
    let onSaved: @MainActor () -> Void

    private static let monthPresets = [3, 6, 9, 12, 18, 24]

    @State private var priceText = ""
    @State private var cashPriceText = ""
    @State private var downPaymentText = ""
    @State private var months = 12
    @State private var customMonthsText = ""
    @State private var isUsingCustomMonths = false
    @State private var rateText = "0"
    @State private var method: InterestMethod = .flat
    @State private var upfrontMode: UpfrontFeeMode = .amount
    @State private var upfrontFeeText = ""
    @State private var monthlyFeeText = ""
    @State private var showSchedule = false
    @State private var barFilled = false
    @State private var showingSaveSheet = false
    @State private var savedFromChild = false
    @State private var existingDraft: CreditDraft?
    @State private var loadError: String?
    @State private var didLoad = false
    @FocusState private var focusedField: CalcField?

    enum UpfrontFeeMode: Hashable, CaseIterable {
        case amount
        case percent

        var title: String {
            switch self {
            case .amount: return "₫"
            case .percent: return "%"
            }
        }
    }

    private enum CalcField: Hashable {
        case price
        case cashPrice
        case downPayment
        case customMonths
        case rate
        case upfrontFee
        case monthlyFee
    }

    init(
        editingID: PersistentIdentifier? = nil,
        demoPrefill: Bool = false,
        onSaved: @escaping @MainActor () -> Void = {}
    ) {
        self.editingID = editingID
        self.demoPrefill = demoPrefill
        self.onSaved = onSaved
    }

    private var isEditing: Bool {
        editingID != nil
    }

    private var effectiveMonths: Int? {
        if isUsingCustomMonths {
            let trimmed = customMonthsText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let value = Int(trimmed) else { return nil }
            return value
        }
        return months
    }

    private var currentEvaluation: Evaluation {
        let trimmedPrice = priceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrice.isEmpty else {
            return .empty
        }
        guard let price = CreditFormat.parseAmount(trimmedPrice, allowZero: false) else {
            return .error(CreditFormat.installmentProblemMessage(.price))
        }

        let cashPrice: Int64
        let trimmedCash = cashPriceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCash.isEmpty {
            cashPrice = price
        } else if let parsed = CreditFormat.parseAmount(trimmedCash, allowZero: false) {
            cashPrice = parsed
        } else {
            return .error(CreditFormat.installmentProblemMessage(.cashPrice))
        }

        let downPayment: Int64
        let trimmedDown = downPaymentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedDown.isEmpty {
            downPayment = 0
        } else if let parsed = CreditFormat.parseAmount(trimmedDown, allowZero: true) {
            downPayment = parsed
        } else {
            return .error(CreditFormat.installmentProblemMessage(.downPayment))
        }

        guard let effectiveMonths else {
            return .error(CreditFormat.installmentProblemMessage(.months))
        }

        let monthlyRate: Decimal
        let trimmedRate = rateText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedRate.isEmpty {
            monthlyRate = 0
        } else if let parsed = CreditFormat.parseDecimal(trimmedRate) {
            monthlyRate = parsed
        } else {
            return .error(CreditFormat.installmentProblemMessage(.rate))
        }

        let upfront: UpfrontFee
        let trimmedUpfront = upfrontFeeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedUpfront.isEmpty {
            upfront = .amount(0)
        } else {
            switch upfrontMode {
            case .amount:
                guard let value = CreditFormat.parseAmount(trimmedUpfront, allowZero: true) else {
                    return .error(CreditFormat.installmentProblemMessage(.fee))
                }
                upfront = .amount(value)
            case .percent:
                guard let percent = CreditFormat.parseDecimal(trimmedUpfront) else {
                    return .error(CreditFormat.installmentProblemMessage(.fee))
                }
                upfront = .percent(percent)
            }
        }

        let monthlyFee: Int64
        let trimmedMonthlyFee = monthlyFeeText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedMonthlyFee.isEmpty {
            monthlyFee = 0
        } else if let value = CreditFormat.parseAmount(trimmedMonthlyFee, allowZero: true) {
            monthlyFee = value
        } else {
            return .error(CreditFormat.installmentProblemMessage(.fee))
        }

        let plan = InstallmentPlan(
            price: price,
            cashPrice: cashPrice,
            downPayment: downPayment,
            months: effectiveMonths,
            monthlyRate: monthlyRate,
            method: method,
            upfrontFee: upfront,
            monthlyFee: monthlyFee
        )
        switch plan.result() {
        case .success(let result):
            return .valid(plan, result)
        case .failure(let problem):
            return .error(CreditFormat.installmentProblemMessage(problem))
        }
    }

    private enum Evaluation: Equatable {
        case empty
        case error(String)
        case valid(InstallmentPlan, InstallmentResult)

        var validPair: (plan: InstallmentPlan, result: InstallmentResult)? {
            if case .valid(let plan, let result) = self {
                return (plan, result)
            }
            return nil
        }

        var errorText: String? {
            if case .error(let message) = self {
                return message
            }
            return nil
        }
    }

    var body: some View {
        let evaluation = currentEvaluation

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let loadError {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .accessibilityHidden(true)
                            Text(verbatim: loadError)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(AppFont.labelMedium)
                        .foregroundStyle(LedgerColors.moneyOut)
                    }

                    itemCard

                    installmentCard

                    if let errorText = evaluation.errorText {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .accessibilityHidden(true)
                            Text(verbatim: errorText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(AppFont.labelMedium)
                        .foregroundStyle(LedgerColors.moneyOut)
                        .padding(.horizontal, 4)
                    }

                    if let valid = evaluation.validPair {
                        comparisonSection(plan: valid.plan, result: valid.result)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                stickyResultBar(evaluation: evaluation)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(isEditing ? "Sửa khoản trả góp" : "Tính trả góp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Xong") {
                        focusedField = nil
                    }
                }
            }
            .sheet(isPresented: $showingSaveSheet, onDismiss: {
                if savedFromChild {
                    savedFromChild = false
                    onSaved()
                    dismiss()
                }
            }) {
                if let valid = evaluation.validPair {
                    InstallmentSaveSheet(
                        plan: valid.plan,
                        result: valid.result,
                        editingID: editingID,
                        existingDraft: existingDraft
                    ) {
                        savedFromChild = true
                    }
                }
            }
        }
        .onAppear {
            loadInitialState()
            if !barFilled {
                if reduceMotion {
                    barFilled = true
                } else {
                    withAnimation(.easeOut(duration: 0.32)) {
                        barFilled = true
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    // MARK: - Card 1: Món hàng

    private var itemCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Món hàng")
                .font(AppFont.strong)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            amountRow(
                title: "Giá mua",
                placeholder: "12.000.000",
                text: $priceText,
                field: .price
            )

            Divider()

            amountRow(
                title: "Giá khi trả thẳng",
                placeholder: "Bằng giá mua",
                text: $cashPriceText,
                field: .cashPrice
            )

            Divider()

            amountRow(
                title: "Trả trước",
                placeholder: "0",
                text: $downPaymentText,
                field: .downPayment
            )
        }
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    // MARK: - Card 2: Trả góp

    private var installmentCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Trả góp")
                .font(AppFont.strong)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            monthsSection

            Divider()

            rateRow

            Divider()

            methodSection

            Divider()

            upfrontFeeSection

            Divider()

            amountRow(
                title: "Phí mỗi tháng",
                placeholder: "0",
                text: $monthlyFeeText,
                field: .monthlyFee
            )
        }
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private var monthsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Số tháng")
                .font(AppFont.labelStrong)
                .foregroundStyle(.secondary)

            ChipFlowLayout(spacing: 8) {
                ForEach(Self.monthPresets, id: \.self) { preset in
                    let isSelected = !isUsingCustomMonths && months == preset
                    Button {
                        focusedField = nil
                        isUsingCustomMonths = false
                        months = preset
                    } label: {
                        Text(verbatim: "\(preset) tháng")
                            .font(isSelected ? AppFont.labelStrong : AppFont.label)
                            .monospacedDigit()
                            .foregroundStyle(isSelected ? LedgerColors.onAccent : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(minHeight: 44)
                            .background(
                                isSelected ? LedgerColors.accent : LedgerColors.canvas,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.88))
                    .accessibilityLabel("\(preset) tháng")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }

                Button {
                    isUsingCustomMonths = true
                    if customMonthsText.isEmpty {
                        customMonthsText = String(months)
                    }
                    focusedField = .customMonths
                } label: {
                    Text("Khác")
                        .font(isUsingCustomMonths ? AppFont.labelStrong : AppFont.label)
                        .foregroundStyle(isUsingCustomMonths ? LedgerColors.onAccent : .primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .background(
                            isUsingCustomMonths ? LedgerColors.accent : LedgerColors.canvas,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.88))
                .accessibilityLabel("Nhập số tháng khác")
                .accessibilityAddTraits(isUsingCustomMonths ? .isSelected : [])
            }

            if isUsingCustomMonths {
                HStack(spacing: 10) {
                    Text("Nhập số tháng (1–120)")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    TextField("12", text: $customMonthsText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .font(AppFont.strong)
                        .monospacedDigit()
                        .focused($focusedField, equals: .customMonths)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(width: 92)
                        .background(
                            LedgerColors.canvas,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .accessibilityLabel("Số tháng trả góp")
                }
            }
        }
    }

    @ViewBuilder
    private var rateRow: some View {
        let field = TextField("0", text: $rateText)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: .rate)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.canvas,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .accessibilityLabel("Lãi suất mỗi tháng theo phần trăm")

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text("Lãi suất mỗi tháng (%)")
                    .font(AppFont.labelStrong)
                    .foregroundStyle(.secondary)
                field
            }
        } else {
            HStack(spacing: 12) {
                Text("Lãi suất mỗi tháng (%)")
                    .font(AppFont.labelStrong)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                field
                    .frame(maxWidth: 110)
            }
        }
    }

    private var methodSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cách tính lãi")
                .font(AppFont.labelStrong)
                .foregroundStyle(.secondary)

            methodRow(
                option: .flat,
                title: "Trên nợ gốc ban đầu",
                explanation: "Tính lãi trên toàn bộ số tiền vay suốt các kỳ."
            )

            methodRow(
                option: .reducing,
                title: "Trên dư nợ giảm dần",
                explanation: "Lãi giảm dần theo phần gốc còn lại mỗi tháng."
            )
        }
    }

    private func methodRow(
        option: InterestMethod,
        title: String,
        explanation: String
    ) -> some View {
        let isSelected = method == option
        return Button {
            focusedField = nil
            method = option
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(AppFont.body)
                    .foregroundStyle(isSelected ? LedgerColors.accent : .secondary)
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: explanation)
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .frame(minHeight: 48)
            .background(
                isSelected ? LedgerColors.accent.opacity(0.10) : LedgerColors.canvas,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(LedgerColors.accent, lineWidth: 1.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(explanation)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var upfrontFeeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Phí ban đầu")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.secondary)
                    upfrontModeToggle
                    upfrontField(alignment: .leading)
                }
            } else {
                HStack(spacing: 10) {
                    Text("Phí ban đầu")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    upfrontModeToggle

                    upfrontField(alignment: .trailing)
                        .frame(maxWidth: 130)
                }
            }
        }
    }

    private var upfrontModeToggle: some View {
        HStack(spacing: 2) {
            ForEach(UpfrontFeeMode.allCases, id: \.self) { mode in
                let isSelected = upfrontMode == mode
                Button {
                    guard upfrontMode != mode else { return }
                    upfrontMode = mode
                    upfrontFeeText = ""
                } label: {
                    Text(mode.title)
                        .font(AppFont.labelStrong)
                        .foregroundStyle(isSelected ? LedgerColors.onAccent : .primary)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(
                            isSelected ? LedgerColors.accent : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode == .amount ? "Phí ban đầu theo đồng" : "Phí ban đầu theo phần trăm")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(
            LedgerColors.segmentTrack,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func upfrontField(alignment: TextAlignment) -> some View {
        TextField("0", text: $upfrontFeeText)
            .keyboardType(upfrontMode == .percent ? .decimalPad : .numberPad)
            .multilineTextAlignment(alignment)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: .upfrontFee)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.canvas,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .accessibilityLabel(upfrontMode == .percent ? "Phí ban đầu theo phần trăm" : "Phí ban đầu theo đồng")
            .onChange(of: focusedField) { oldValue, newValue in
                guard upfrontMode == .amount else { return }
                if newValue == .upfrontFee {
                    if let value = CreditFormat.parseAmount(upfrontFeeText, allowZero: true) {
                        upfrontFeeText = String(value)
                    }
                } else if oldValue == .upfrontFee {
                    if let value = CreditFormat.parseAmount(upfrontFeeText, allowZero: true) {
                        upfrontFeeText = LedgerFormat.plainAmount(value)
                    }
                }
            }
    }

    @ViewBuilder
    private func amountRow(
        title: String,
        placeholder: String,
        text: Binding<String>,
        field: CalcField
    ) -> some View {
        let input = TextField(placeholder, text: text)
            .keyboardType(.numberPad)
            .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: field)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.canvas,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .onChange(of: focusedField) { oldValue, newValue in
                if newValue == field {
                    if let value = CreditFormat.parseAmount(text.wrappedValue, allowZero: true) {
                        text.wrappedValue = String(value)
                    }
                } else if oldValue == field {
                    if let value = CreditFormat.parseAmount(text.wrappedValue, allowZero: true) {
                        text.wrappedValue = LedgerFormat.plainAmount(value)
                    }
                }
            }

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title)
                    .font(AppFont.labelStrong)
                    .foregroundStyle(.secondary)
                input
            }
        } else {
            HStack(spacing: 12) {
                Text(verbatim: title)
                    .font(AppFont.labelStrong)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                input
                    .frame(maxWidth: 165)
            }
        }
    }

    // MARK: - Comparison & Result Section

    @ViewBuilder
    private func comparisonSection(plan: InstallmentPlan, result: InstallmentResult) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                totalComparisonCard(
                    title: "Trả thẳng",
                    amount: plan.cashPrice,
                    color: .primary
                )
                totalComparisonCard(
                    title: "Trả góp",
                    amount: result.total,
                    color: result.difference > 0 ? LedgerColors.moneyOut : LedgerColors.moneyIn
                )
            }
        } else {
            HStack(spacing: 10) {
                totalComparisonCard(
                    title: "Trả thẳng",
                    amount: plan.cashPrice,
                    color: .primary
                )
                totalComparisonCard(
                    title: "Trả góp",
                    amount: result.total,
                    color: result.difference > 0 ? LedgerColors.moneyOut : LedgerColors.moneyIn
                )
            }
        }

        breakdownCard(result: result)

        scheduleCard(result: result)
    }

    private func totalComparisonCard(title: String, amount: Int64, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(AppFont.labelMedium)
                .foregroundStyle(.secondary)
            AmountText(value: LedgerFormat.unsignedAmount(amount))
                .font(AppFont.cardAmount)
                .foregroundStyle(color)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: amount)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) tổng cộng \(LedgerFormat.unsignedAmount(amount)).")
    }

    private func breakdownCard(result: InstallmentResult) -> some View {
        let diffHeadline: String
        let diffColor: Color
        if result.difference > 0 {
            let pct = CreditFormat.decimalText(result.differencePercent, maxFractionDigits: 1)
            diffHeadline = "Trả thêm \(LedgerFormat.unsignedAmount(result.difference)) (\(pct)%)"
            diffColor = LedgerColors.moneyOut
        } else if result.difference < 0 {
            let pct = CreditFormat.decimalText(-result.differencePercent, maxFractionDigits: 1)
            diffHeadline = "Rẻ hơn \(LedgerFormat.unsignedAmount(-result.difference)) (\(pct)%)"
            diffColor = LedgerColors.moneyIn
        } else {
            diffHeadline = "Bằng giá trả thẳng (0\u{00A0}₫)"
            diffColor = LedgerColors.moneyIn
        }

        let costSum = result.totalInterest + result.totalFees
        let interestShare: CGFloat = costSum > 0 ? CGFloat(result.totalInterest) / CGFloat(costSum) : 0
        let feeShare: CGFloat = costSum > 0 ? CGFloat(result.totalFees) / CGFloat(costSum) : 0

        return VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: diffHeadline)
                .font(AppFont.strong)
                .monospacedDigit()
                .foregroundStyle(diffColor)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: diffHeadline)

            if costSum > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    GeometryReader { proxy in
                        let totalWidth = barFilled ? proxy.size.width : 0
                        let gap: CGFloat = (result.totalInterest > 0 && result.totalFees > 0) ? 3 : 0
                        let usable = max(0, totalWidth - gap)
                        let interestWidth = result.totalInterest > 0 ? max(4, usable * interestShare) : 0
                        let feeWidth = result.totalFees > 0 ? max(4, usable - interestWidth) : 0

                        HStack(spacing: gap) {
                            if result.totalInterest > 0 {
                                Capsule()
                                    .fill(LedgerColors.categoryBar(1))
                                    .frame(width: min(usable, interestWidth))
                            }
                            if result.totalFees > 0 {
                                Capsule()
                                    .fill(LedgerColors.categoryBar(2))
                                    .frame(width: min(usable, feeWidth))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 8)
                    .accessibilityHidden(true)

                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 6) {
                            costLegend(color: LedgerColors.categoryBar(1), title: "Lãi", amount: result.totalInterest)
                            costLegend(color: LedgerColors.categoryBar(2), title: "Phí", amount: result.totalFees)
                        }
                    } else {
                        HStack(spacing: 16) {
                            costLegend(color: LedgerColors.categoryBar(1), title: "Lãi", amount: result.totalInterest)
                            costLegend(color: LedgerColors.categoryBar(2), title: "Phí", amount: result.totalFees)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Trong đó lãi là \(LedgerFormat.unsignedAmount(result.totalInterest)) và phí là \(LedgerFormat.unsignedAmount(result.totalFees)).")
            }

            if let effectiveRate = result.effectiveMonthlyRate {
                Divider()
                let rateFormatted = CreditFormat.decimalText(effectiveRate, maxFractionDigits: 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "Lãi thật \(rateFormatted)%/tháng")
                        .font(AppFont.strong)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Đây là mức lãi thực tế tính trên dư nợ giảm dần khi đã gộp cả lãi và mọi loại phí.")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Lãi thật \(rateFormatted) phần trăm mỗi tháng. Đây là mức lãi thực tế tính trên dư nợ giảm dần khi đã gộp cả lãi và mọi loại phí.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func costLegend(color: Color, title: String, amount: Int64) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(verbatim: "\(title): \(LedgerFormat.unsignedAmount(amount))")
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func scheduleCard(result: InstallmentResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DisclosureGroup(
                "Lịch trả từng kỳ (\(result.periods.count) kỳ)",
                isExpanded: $showSchedule
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(result.periods.enumerated()), id: \.element.number) { index, period in
                        InstallmentPeriodRow(period: period, allowsMasking: false)
                        if index < result.periods.count - 1 {
                            Divider()
                        }
                    }
                }
                .padding(.top, 6)
            }
            .font(AppFont.strong)
        }
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    // MARK: - Sticky Bottom Result Bar

    private func stickyResultBar(evaluation: Evaluation) -> some View {
        let monthlyText = evaluation.validPair.map { LedgerFormat.unsignedAmount($0.result.monthlyPayment) } ?? "\u{2013}"
        let isValid = evaluation.validPair != nil

        return VStack(spacing: 0) {
            Divider()

            VStack(alignment: .leading, spacing: 10) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mỗi tháng")
                            .font(AppFont.labelMedium)
                            .foregroundStyle(.secondary)
                        AmountText(value: monthlyText)
                            .font(AppFont.hero)
                            .foregroundStyle(isValid ? .primary : .secondary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: monthlyText)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Mỗi tháng trả \(monthlyText).")
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Mỗi tháng")
                            .font(AppFont.strong)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        AmountText(value: monthlyText)
                            .font(AppFont.hero)
                            .foregroundStyle(isValid ? .primary : .secondary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: monthlyText)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Mỗi tháng trả \(monthlyText).")
                }

                if focusedField == nil {
                    Button {
                        showingSaveSheet = true
                    } label: {
                        Text(isEditing ? "Lưu thay đổi" : "Lưu thành khoản trả góp")
                            .font(AppFont.strong)
                            .foregroundStyle(LedgerColors.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48)
                            .background(
                                isValid ? LedgerColors.action : LedgerColors.action.opacity(0.45),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                    }
                    .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
                    .disabled(!isValid)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(LedgerColors.surface)
        }
    }

    // MARK: - Initial Loading

    @MainActor
    private func loadInitialState() {
        guard !didLoad else { return }
        didLoad = true

        if let editingID {
            do {
                let draft = try CreditStore.draft(for: editingID, in: context)
                existingDraft = draft
                if let plan = draft.plan {
                    apply(plan: plan)
                }
            } catch {
                loadError = error.localizedDescription
            }
        } else if demoPrefill {
            let demoPlan = InstallmentPlan(
                price: 12_000_000,
                cashPrice: 12_000_000,
                downPayment: 0,
                months: 12,
                monthlyRate: Decimal(5) / 10,
                method: .flat,
                upfrontFee: .amount(240_000),
                monthlyFee: 12_000
            )
            apply(plan: demoPlan)
        }
    }

    private func apply(plan: InstallmentPlan) {
        priceText = LedgerFormat.plainAmount(plan.price)
        cashPriceText = plan.cashPrice == plan.price ? "" : LedgerFormat.plainAmount(plan.cashPrice)
        downPaymentText = plan.downPayment > 0 ? LedgerFormat.plainAmount(plan.downPayment) : ""
        if Self.monthPresets.contains(plan.months) {
            months = plan.months
            isUsingCustomMonths = false
            customMonthsText = ""
        } else {
            months = plan.months
            isUsingCustomMonths = true
            customMonthsText = String(plan.months)
        }
        rateText = CreditFormat.editableDecimal(plan.monthlyRate)
        method = plan.method
        switch plan.upfrontFee {
        case .amount(let value):
            upfrontMode = .amount
            upfrontFeeText = value > 0 ? LedgerFormat.plainAmount(value) : ""
        case .percent(let percent):
            upfrontMode = .percent
            upfrontFeeText = CreditFormat.editableDecimal(percent)
        }
        monthlyFeeText = plan.monthlyFee > 0 ? LedgerFormat.plainAmount(plan.monthlyFee) : ""
    }
}

// MARK: - Save Sheet ("Lưu thành khoản trả góp")

private struct InstallmentSaveSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let plan: InstallmentPlan
    let result: InstallmentResult
    let editingID: PersistentIdentifier?
    let existingDraft: CreditDraft?
    let onSaved: @MainActor () -> Void

    @State private var name = ""
    @State private var firstDueDate = Date()
    @State private var paidPeriods = 0
    @State private var paymentsAreSpending = true
    @State private var spendingCategoryID: String?
    @State private var outgoingCategories: [SpendingCategory] = []
    @State private var showingCategoryPicker = false
    @State private var remindersOn = true
    @State private var daysBefore: Set<Int> = [3, 1, 0]
    @State private var reminderHour = 9
    @State private var reminderMinute = 0
    @State private var note = ""
    @State private var errorMessage: String?
    @State private var didLoad = false

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var maxPaidPeriods: Int {
        editingID == nil ? max(0, plan.months - 1) : plan.months
    }

    private var clampedPaidPeriods: Int {
        min(max(0, paidPeriods), maxPaidPeriods)
    }

    private var openAmount: Int64 {
        let previous = try? existingDraft?.plan?.result().get()
        return result.open(afterPaid: clampedPaidPeriods, previous: previous, owed: existingDraft?.amount)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        summaryCard

                        detailsCard

                        LoanSpendingQuestionCard(
                            paymentsAreSpending: $paymentsAreSpending,
                            spendingCategoryID: $spendingCategoryID,
                            categories: outgoingCategories,
                            onPickCategory: {
                                showingCategoryPicker = true
                            }
                        )

                        CreditRemindersCard(
                            remindersOn: $remindersOn,
                            daysBefore: $daysBefore,
                            hour: $reminderHour,
                            minute: $reminderMinute
                        )

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Ghi chú (không bắt buộc)")
                                .font(AppFont.labelStrong)
                                .foregroundStyle(.secondary)
                            TextField("Thêm ghi chú…", text: $note, axis: .vertical)
                                .font(AppFont.body)
                                .lineLimit(1...3)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    LedgerColors.canvas,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                        }
                        .padding(16)
                        .background(
                            LedgerColors.surface,
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )

                        if let errorMessage {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .accessibilityHidden(true)
                                Text(verbatim: errorMessage)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(AppFont.labelMedium)
                            .foregroundStyle(LedgerColors.moneyOut)
                            .padding(.horizontal, 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)

                Button {
                    savePlan()
                } label: {
                    Text(editingID == nil ? "Lưu khoản trả góp" : "Lưu thay đổi")
                        .font(AppFont.strong)
                        .foregroundStyle(LedgerColors.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50)
                        .background(
                            trimmedName.isEmpty ? LedgerColors.action.opacity(0.45) : LedgerColors.action,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
                .disabled(trimmedName.isEmpty)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 14)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(editingID == nil ? "Lưu thành khoản trả góp" : "Cập nhật khoản trả góp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showingCategoryPicker) {
                CategoryPickerSheet(
                    direction: .outgoing,
                    selectedID: spendingCategoryID
                ) { pickedID in
                    spendingCategoryID = pickedID
                    outgoingCategories = (try? EntryStore.categories(.outgoing, in: context)) ?? outgoingCategories
                }
            }
        }
        .onAppear {
            loadInitialState()
        }
        .presentationDetents([.large])
    }

    private var summaryCard: some View {
        let amount = openAmount
        let remainingPeriods = plan.months - result.paidPeriods(owed: amount)
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: "Mỗi tháng \(LedgerFormat.unsignedAmount(result.monthlyPayment))")
                .font(AppFont.strong)
                .monospacedDigit()
                .foregroundStyle(.primary)
            Text(verbatim: "Còn lại \(LedgerFormat.unsignedAmount(amount)) (\(remainingPeriods)/\(plan.months) kỳ)")
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mỗi tháng \(LedgerFormat.unsignedAmount(result.monthlyPayment)), còn lại \(LedgerFormat.unsignedAmount(amount)), \(remainingPeriods) trên \(plan.months) kỳ.")
    }

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tên khoản trả góp")
                    .font(AppFont.labelStrong)
                    .foregroundStyle(.secondary)
                TextField("Ví dụ: Trả góp Laptop", text: $name)
                    .font(AppFont.body)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        LedgerColors.canvas,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .onChange(of: name) { _, _ in errorMessage = nil }
            }

            Divider()

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ngày trả kỳ đầu tiên")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.secondary)
                    DatePicker("Ngày trả kỳ đầu tiên", selection: $firstDueDate, displayedComponents: .date)
                        .datePickerStyle(.compact)
                        .labelsHidden()
                }
            } else {
                HStack(spacing: 12) {
                    Text("Ngày trả kỳ đầu tiên")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    DatePicker("Ngày trả kỳ đầu tiên", selection: $firstDueDate, displayedComponents: .date)
                        .datePickerStyle(.compact)
                        .labelsHidden()
                }
            }

            Divider()

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "Số kỳ đã trả: \(clampedPaidPeriods)/\(plan.months)")
                        .font(AppFont.labelStrong)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper(
                        "Số kỳ đã trả",
                        value: $paidPeriods,
                        in: 0...maxPaidPeriods
                    )
                    .labelsHidden()
                }
            } else {
                HStack(spacing: 12) {
                    Text("Số kỳ đã trả")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(verbatim: "\(clampedPaidPeriods)/\(plan.months)")
                        .font(AppFont.strong)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Stepper(
                        "Số kỳ đã trả",
                        value: $paidPeriods,
                        in: 0...maxPaidPeriods
                    )
                    .labelsHidden()
                }
            }
        }
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    @MainActor
    private func loadInitialState() {
        guard !didLoad else { return }
        didLoad = true
        outgoingCategories = (try? EntryStore.categories(.outgoing, in: context)) ?? Categories.builtIn

        if let existing = existingDraft {
            name = existing.name
            paidPeriods = min(max(0, existing.paidPeriods), maxPaidPeriods)
            paymentsAreSpending = existing.paymentsAreSpending
            spendingCategoryID = existing.spendingCategoryID
            remindersOn = existing.remindersOn
            daysBefore = existing.daysBefore
            reminderHour = existing.hour
            reminderMinute = existing.minute
            note = existing.note
            if let date = existing.firstDue {
                firstDueDate = date
            } else if case .monthly(let day, _) = existing.schedule {
                firstDueDate = LedgerFormat.calendar.nextDate(after: Date(), matching: DateComponents(day: day),
                                                             matchingPolicy: .strict) ?? Date()
            }
        } else {
            paymentsAreSpending = true // Default for a saved plan: "Chưa"
            spendingCategoryID = "mua-sam"
            firstDueDate = LedgerFormat.calendar.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        }
    }

    @MainActor
    private func savePlan() {
        let calendar = LedgerFormat.calendar
        let dueDay = calendar.component(.day, from: firstDueDate)

        var draft = CreditDraft(kind: .loan)
        draft.name = trimmedName
        draft.plan = plan
        draft.firstDue = firstDueDate
        draft.originalPaidPeriods = existingDraft?.paidPeriods
        draft.paidPeriods = clampedPaidPeriods
        draft.amount = openAmount
        draft.installment = result.monthlyPayment
        draft.schedule = .monthly(dueDay: dueDay, statementDay: nil)
        draft.paymentsAreSpending = paymentsAreSpending
        draft.spendingCategoryID = paymentsAreSpending ? spendingCategoryID : nil
        draft.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.remindersOn = remindersOn
        draft.daysBefore = daysBefore
        draft.hour = reminderHour
        draft.minute = reminderMinute

        do {
            try CreditStore.save(draft, editing: editingID, in: context)
            if draft.remindersOn {
                Task { await CreditReminders.shared.requestPermissionIfNeeded() }
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
