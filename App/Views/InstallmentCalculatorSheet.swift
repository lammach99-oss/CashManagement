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
    let onSaved: @MainActor (CreditKind) -> Void
    @State private var revealed = false
    @State private var initialInputs: [AnyHashable] = []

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
        onSaved: @escaping @MainActor (CreditKind) -> Void = { _ in }
    ) {
        self.editingID = editingID
        self.demoPrefill = demoPrefill
        self.onSaved = onSaved
    }

    private var isEditing: Bool {
        editingID != nil
    }

    private var masked: Bool { isEditing && LedgerFormat.hidesAmounts && !revealed }

    private var inputs: [AnyHashable] {
        [priceText, cashPriceText, downPaymentText, months, customMonthsText, isUsingCustomMonths,
         rateText, method, upfrontMode, upfrontFeeText, monthlyFeeText]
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
        let price = CreditFormat.parseAmount(trimmedPrice, allowZero: false)
        if !trimmedPrice.isEmpty && price == nil {
            return .error("Giá mua. " + CreditFormat.amountHint(allowZero: false))
        }

        let cashPrice: Int64?
        let trimmedCash = cashPriceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCash.isEmpty {
            cashPrice = price
        } else if let parsed = CreditFormat.parseAmount(trimmedCash, allowZero: false) {
            cashPrice = parsed
        } else {
            return .error("Giá trả thẳng. " + CreditFormat.amountHint(allowZero: false))
        }

        let downPayment: Int64
        let trimmedDown = downPaymentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedDown.isEmpty {
            downPayment = 0
        } else if let parsed = CreditFormat.parseAmount(trimmedDown, allowZero: true) {
            downPayment = parsed
        } else {
            return .error("Trả trước. " + CreditFormat.amountHint(allowZero: true))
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
                    return .error("Phí ban đầu. " + CreditFormat.amountHint(allowZero: true))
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
            return .error("Phí mỗi tháng. " + CreditFormat.amountHint(allowZero: true))
        }

        guard let price, let cashPrice else { return .empty }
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
                VStack(alignment: .leading, spacing: 20) {
                    if let loadError {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "exclamationmark.circle")
                                .symbolVariant(.none)
                                .accessibilityHidden(true)
                            Text(verbatim: loadError)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(AppFont.labelMedium)
                        .foregroundStyle(LedgerColors.moneyOut)
                    }

                    if masked {
                        Button("Hiện số") { revealed = true }
                            .font(AppFont.strong)
                            .frame(minHeight: 44)
                    } else {
                        comparisonHero(evaluation: evaluation)
                    }

                    itemGroup

                    hairline

                    installmentGroup

                    if let valid = evaluation.validPair {
                        hairline
                        scheduleGroup(result: valid.result)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .readableColumn()
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                stickyBottomBar(evaluation: evaluation)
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
                    dismiss()
                }
            }) {
                if let valid = evaluation.validPair {
                    InstallmentSaveSheet(
                        plan: valid.plan,
                        result: valid.result,
                        editingID: editingID,
                        existingDraft: existingDraft,
                        revealed: $revealed
                    ) {
                        savedFromChild = true
                        onSaved(.loan)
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
                    withAnimation(.easeOut(duration: 0.28)) {
                        barFilled = true
                    }
                }
            }
        }
        .interactiveDismissDisabled(didLoad && initialInputs != inputs)
        .holdsSync()
        .presentationDetents([.large])
    }

    // MARK: - Hero Comparison

    @ViewBuilder
    private func comparisonHero(evaluation: Evaluation) -> some View {
        switch evaluation {
        case .valid(let plan, let result):
            validComparisonHero(plan: plan, result: result)

        case .error(let message):
            VStack(alignment: .leading, spacing: 6) {
                AmountText(value: "\u{2013}")
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.secondaryText)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                        .symbolVariant(.none)
                        .accessibilityHidden(true)
                    Text(verbatim: message)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.moneyOut)

                hairline
                    .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .empty:
            VStack(alignment: .leading, spacing: 4) {
                AmountText(value: "\u{2013}")
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.secondaryText)

                Text("Nhập giá mua để so sánh trả thẳng và trả góp.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                hairline
                    .padding(.top, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func validComparisonHero(plan: InstallmentPlan, result: InstallmentResult) -> some View {
        let heroValue: String
        let heroColor: Color
        let comparisonCaption: String
        if result.difference > 0 {
            let pct = CreditFormat.decimalText(result.differencePercent, maxFractionDigits: 1)
            heroValue = "+\(LedgerFormat.unsignedAmount(result.difference))"
            heroColor = LedgerColors.moneyOut
            comparisonCaption = "Trả góp đắt hơn trả thẳng \(pct)%"
        } else if result.difference < 0 {
            let pct = CreditFormat.decimalText(-result.differencePercent, maxFractionDigits: 1)
            heroValue = LedgerFormat.unsignedAmount(-result.difference)
            heroColor = LedgerColors.moneyIn
            comparisonCaption = "Trả góp rẻ hơn trả thẳng \(pct)%"
        } else {
            heroValue = LedgerFormat.unsignedAmount(0)
            heroColor = LedgerColors.moneyIn
            comparisonCaption = "Bằng giá trả thẳng"
        }

        let costSum = result.totalInterest + result.totalFees
        let interestShare: CGFloat = costSum > 0 ? CGFloat(result.totalInterest) / CGFloat(costSum) : 0

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                AmountText(value: heroValue, smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(heroColor)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: heroValue)

                Text(verbatim: comparisonCaption)
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            VStack(spacing: 0) {
                hairline

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        comparisonColumn(title: "Trả thẳng", amount: plan.cashPrice, color: .primary)
                        hairline
                        comparisonColumn(
                            title: "Trả góp",
                            amount: result.total,
                            color: result.difference > 0 ? LedgerColors.moneyOut : LedgerColors.moneyIn
                        )
                    }
                    .padding(.vertical, 10)
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        comparisonColumn(title: "Trả thẳng", amount: plan.cashPrice, color: .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 12)

                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(width: 0.5)

                        comparisonColumn(
                            title: "Trả góp",
                            amount: result.total,
                            color: result.difference > 0 ? LedgerColors.moneyOut : LedgerColors.moneyIn
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                    }
                    .padding(.vertical, 10)
                }

                hairline
            }

            VStack(alignment: .leading, spacing: 10) {
                if let effectiveRate = result.effectiveMonthlyRate {
                    let rateFormatted = CreditFormat.decimalText(effectiveRate, maxFractionDigits: 2)
                    VStack(alignment: .leading, spacing: 3) {
                        metricLine(
                            label: "Lãi thật",
                            value: "\(rateFormatted)%/tháng"
                        )
                        Text("Tính trên dư nợ giảm dần khi đã gộp cả lãi và mọi loại phí.")
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Lãi thật \(rateFormatted) phần trăm mỗi tháng. Tính trên dư nợ giảm dần khi đã gộp cả lãi và mọi loại phí.")
                }

                if costSum > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        GeometryReader { proxy in
                            let totalWidth = barFilled ? proxy.size.width : 0
                            let gap: CGFloat = (result.totalInterest > 0 && result.totalFees > 0) ? 3 : 0
                            let usable = max(0, totalWidth - gap)
                            let interestWidth = result.totalInterest > 0 ? max(4, usable * interestShare) : 0
                            let feeWidth = result.totalFees > 0 ? max(4, usable - interestWidth) : 0

                            HStack(spacing: gap) {
                                if result.totalInterest > 0 {
                                    Capsule()
                                        .fill(LedgerColors.accent)
                                        .frame(width: min(usable, interestWidth))
                                }
                                if result.totalFees > 0 {
                                    Capsule()
                                        .fill(LedgerColors.secondaryText)
                                        .frame(width: min(usable, feeWidth))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)

                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 4) {
                                costLegend(color: LedgerColors.accent, title: "Lãi", amount: result.totalInterest)
                                costLegend(color: LedgerColors.secondaryText, title: "Phí", amount: result.totalFees)
                            }
                        } else {
                            HStack(spacing: 16) {
                                costLegend(color: LedgerColors.accent, title: "Lãi", amount: result.totalInterest)
                                costLegend(color: LedgerColors.secondaryText, title: "Phí", amount: result.totalFees)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Trong đó lãi là \(LedgerFormat.unsignedAmount(result.totalInterest)) và phí là \(LedgerFormat.unsignedAmount(result.totalFees)).")
                }
            }

            hairline
        }
    }

    private func comparisonColumn(title: String, amount: Int64, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            AmountText(value: LedgerFormat.plainAmount(amount))
                .font(AppFont.heading)
                .foregroundStyle(color)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: amount)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) tổng cộng \(LedgerFormat.unsignedAmount(amount)).")
    }

    @ViewBuilder
    private func metricLine(label: String, value: String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: label)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                AmountText(value: value)
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: label)
                    .font(AppFont.body)
                    .foregroundStyle(LedgerColors.secondaryText)
                Spacer(minLength: 8)
                AmountText(value: value)
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
            }
        }
    }

    private func costLegend(color: Color, title: String, amount: Int64) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(verbatim: "\(title) \(LedgerFormat.plainAmount(amount))")
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Group 1: Món hàng

    private var itemGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Món hàng")
                .font(AppFont.sectionHeading)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            amountRow(
                title: "Giá mua",
                placeholder: "12.000.000",
                text: $priceText,
                field: .price
            )

            hairline

            amountRow(
                title: "Giá khi trả thẳng",
                placeholder: "Bằng giá mua",
                text: $cashPriceText,
                field: .cashPrice
            )

            hairline

            amountRow(
                title: "Trả trước",
                placeholder: "0",
                text: $downPaymentText,
                field: .downPayment
            )
        }
    }

    // MARK: - Group 2: Trả góp

    private var installmentGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Trả góp")
                .font(AppFont.sectionHeading)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            if !masked {
                monthsSection
                hairline
                rateRow
            }

            hairline

            methodSection

            hairline

            upfrontFeeSection

            hairline

            amountRow(
                title: "Phí mỗi tháng",
                placeholder: "0",
                text: $monthlyFeeText,
                field: .monthlyFee
            )
        }
    }

    private var monthsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Số tháng")
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)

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
                                isSelected ? LedgerColors.accent : LedgerColors.controlFill,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                            isUsingCustomMonths ? LedgerColors.accent : LedgerColors.controlFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.88))
                .accessibilityLabel("Nhập số tháng khác")
                .accessibilityAddTraits(isUsingCustomMonths ? .isSelected : [])
            }

            if isUsingCustomMonths {
                HStack(spacing: 10) {
                    Text("Nhập số tháng (1–120)")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                    Spacer(minLength: 8)
                    TextField("12", text: $customMonthsText, prompt: CreditFormat.prompt("12"))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .font(AppFont.strong)
                        .monospacedDigit()
                        .focused($focusedField, equals: .customMonths)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(width: 92)
                        .background(
                            LedgerColors.controlFill,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .accessibilityLabel("Số tháng trả góp")
                }
            }
        }
    }

    @ViewBuilder
    private var rateRow: some View {
        let field = TextField("0", text: $rateText, prompt: CreditFormat.prompt("0"))
            .keyboardType(.decimalPad)
            .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: .rate)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.controlFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .accessibilityLabel("Lãi suất mỗi tháng theo phần trăm")

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text("Lãi suất mỗi tháng (%)")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                field
            }
        } else {
            HStack(spacing: 12) {
                Text("Lãi suất mỗi tháng (%)")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                field
                    .frame(maxWidth: 110)
            }
        }
    }

    private var methodSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cách tính lãi")
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)

            Picker("Cách tính lãi", selection: $method) {
                Text("Nợ gốc ban đầu").tag(InterestMethod.flat)
                Text("Dư nợ giảm dần").tag(InterestMethod.reducing)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: method) { _, _ in
                focusedField = nil
            }

            Text(method == .flat
                 ? "Tính lãi trên toàn bộ số tiền vay suốt các kỳ."
                 : "Lãi giảm dần theo phần gốc còn lại mỗi tháng.")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var upfrontFeeSection: some View {
        let modeBinding = Binding<UpfrontFeeMode>(
            get: { upfrontMode },
            set: { newMode in
                guard upfrontMode != newMode else { return }
                upfrontMode = newMode
                upfrontFeeText = ""
            }
        )

        let modePicker = Picker("Đơn vị phí ban đầu", selection: modeBinding) {
            ForEach(UpfrontFeeMode.allCases, id: \.self) { option in
                Text(option.title).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()

        return VStack(alignment: .leading, spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Phí ban đầu")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                    modePicker
                    upfrontField(alignment: .leading)
                }
            } else {
                HStack(spacing: 10) {
                    Text("Phí ban đầu")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    modePicker
                        .frame(width: 96)

                    upfrontField(alignment: .trailing)
                        .frame(maxWidth: 130)
                }
            }
        }
    }

    private func upfrontField(alignment: TextAlignment) -> some View {
        let hidden = masked && focusedField != .upfrontFee && !upfrontFeeText.isEmpty
        let hint = hidden ? LedgerFormat.maskedAmount : "0"
        return TextField("Phí ban đầu", text: hidden ? .constant("") : $upfrontFeeText, prompt: CreditFormat.prompt(hint))
            .accessibilityValue(hidden ? LedgerFormat.maskedAmountSpoken : upfrontFeeText)
            .keyboardType(upfrontMode == .percent ? .decimalPad : .numberPad)
            .multilineTextAlignment(alignment)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: .upfrontFee)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.controlFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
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
        let hidden = masked && focusedField != field && !text.wrappedValue.isEmpty
        let hint = hidden ? LedgerFormat.maskedAmount : placeholder
        let input = TextField(title, text: hidden ? .constant("") : text, prompt: CreditFormat.prompt(hint))
            .accessibilityValue(hidden ? LedgerFormat.maskedAmountSpoken : text.wrappedValue)
            .keyboardType(.numberPad)
            .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: field)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.controlFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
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
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                input
            }
        } else {
            HStack(spacing: 12) {
                Text(verbatim: title)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                input
                    .frame(maxWidth: 165)
            }
        }
    }

    private func scheduleGroup(result: InstallmentResult) -> some View {
        DisclosureGroup(
            masked ? "Lịch trả từng kỳ" : "Lịch trả từng kỳ (\(result.periods.count) kỳ)",
            isExpanded: $showSchedule
        ) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(result.periods.enumerated()), id: \.element.number) { index, period in
                    InstallmentPeriodRow(period: period, allowsMasking: masked)
                        .padding(.vertical, 6)
                    if index < result.periods.count - 1 {
                        hairline
                    }
                }
            }
            .padding(.top, 6)
        }
        .font(AppFont.sectionHeading)
        .foregroundStyle(.primary)
    }

    // MARK: - Sticky Bottom Bar

    private func stickyBottomBar(evaluation: Evaluation) -> some View {
        let monthlyText = evaluation.validPair.map {
            masked ? LedgerFormat.maskedAmount : LedgerFormat.unsignedAmount($0.result.monthlyPayment)
        } ?? "\u{2013}"
        let isValid = evaluation.validPair != nil && loadError == nil

        return VStack(spacing: 0) {
            hairline

            VStack(alignment: .leading, spacing: 10) {
                if let message = loadError ?? evaluation.errorText {
                    Text(verbatim: message)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.moneyOut)
                        .fixedSize(horizontal: false, vertical: true)
                } else if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mỗi tháng")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                        AmountText(value: monthlyText)
                            .font(AppFont.heading)
                            .foregroundStyle(isValid ? .primary : LedgerColors.secondaryText)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: monthlyText)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(LedgerFormat.spoken("Mỗi tháng trả \(monthlyText)."))
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Mỗi tháng")
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.secondaryText)
                        Spacer(minLength: 8)
                        AmountText(value: monthlyText)
                            .font(AppFont.heading)
                            .foregroundStyle(isValid ? .primary : LedgerColors.secondaryText)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: monthlyText)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(LedgerFormat.spoken("Mỗi tháng trả \(monthlyText)."))
                }

                if focusedField == nil {
                    Button {
                        showingSaveSheet = true
                    } label: {
                        Text(isEditing ? "Lưu thay đổi" : "Lưu thành khoản trả góp")
                            .font(AppFont.strong)
                            .foregroundStyle(LedgerColors.onAccent)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(
                                isValid ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                    }
                    .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
                    .disabled(!isValid)
                }
            }
            .frame(maxWidth: ReadableColumn.maxWidth)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(LedgerColors.canvas)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(LedgerColors.separator)
            .frame(height: 0.5)
    }

    // MARK: - Initial Loading

    @MainActor
    private func loadInitialState() {
        guard !didLoad else { return }
        didLoad = true
        defer { initialInputs = inputs }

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
    @Binding var revealed: Bool
    @State private var initialInputs: [AnyHashable] = []
    @State private var repaymentCount = 0
    @State private var confirmingRepayments = false
    let onSaved: @MainActor () -> Void

    @FocusState private var editingName: Bool
    @FocusState private var editingNote: Bool
    @State private var name = ""
    @State private var firstDueDate = Date()
    @State private var paidPeriods = 0
    @State private var paymentsAreSpending = true
    @State private var spendingCategoryID: String?
    @State private var outgoingCategories: [SpendingCategory] = Categories.builtIn
    @State private var showingCategoryPicker = false
    @State private var remindersOn = true
    @State private var daysBefore: Set<Int> = [3, 1, 0]
    @State private var reminderHour = 9
    @State private var reminderMinute = 0
    @State private var note = ""
    @State private var errorMessage: String?
    @State private var didLoad = false

    private var masked: Bool { editingID != nil && LedgerFormat.hidesAmounts && !revealed }

    private var inputs: [AnyHashable] {
        [name, firstDueDate, paidPeriods, paymentsAreSpending, spendingCategoryID ?? "",
         remindersOn, daysBefore, reminderHour, reminderMinute, note]
    }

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
                    VStack(alignment: .leading, spacing: 18) {
                        if masked {
                            Button("Hiện số") { revealed = true }
                                .font(AppFont.strong)
                                .frame(minHeight: 44)
                        } else {
                            summaryHeader
                        }

                        hairline

                        detailsGroup

                        hairline

                        LoanSpendingQuestionCard(
                            paymentsAreSpending: $paymentsAreSpending,
                            spendingCategoryID: $spendingCategoryID,
                            categories: outgoingCategories,
                            onPickCategory: {
                                showingCategoryPicker = true
                            }
                        )

                        hairline

                        CreditRemindersCard(
                            remindersOn: $remindersOn,
                            daysBefore: $daysBefore,
                            hour: $reminderHour,
                            minute: $reminderMinute
                        )

                        hairline

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Ghi chú (không bắt buộc)")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                            TextField("Thêm ghi chú…", text: protectedText($note, focused: editingNote),
                                      prompt: CreditFormat.prompt("Thêm ghi chú…"), axis: .vertical)
                                .focused($editingNote)
                                .font(AppFont.body)
                                .lineLimit(1...3)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    LedgerColors.controlFill,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                        }

                        if let errorMessage {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "exclamationmark.circle")
                                    .symbolVariant(.none)
                                    .accessibilityHidden(true)
                                Text(verbatim: errorMessage)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(AppFont.labelMedium)
                            .foregroundStyle(LedgerColors.moneyOut)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                }
                .readableColumn()
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)

                Button {
                    savePlan()
                } label: {
                    Text(editingID == nil ? "Lưu khoản trả góp" : "Lưu thay đổi")
                        .font(AppFont.strong)
                        .foregroundStyle(LedgerColors.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            trimmedName.isEmpty ? LedgerColors.action.opacity(0.4) : LedgerColors.action,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
                .disabled(trimmedName.isEmpty)
                .confirmationDialog("Cập nhật các lần trả cũ?", isPresented: $confirmingRepayments, titleVisibility: .visible) {
                    Button("Cập nhật") { savePlan(confirmedCount: repaymentCount) }
                    Button("Hủy", role: .cancel) {}
                } message: {
                    Text(CreditFormat.repaymentMessage(repaymentCount))
                }
                .frame(maxWidth: ReadableColumn.maxWidth)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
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
                }
            }
        }
        .onLedgerRefresh {
            outgoingCategories = (try? EntryStore.categories(.outgoing, in: context)) ?? outgoingCategories
            loadInitialState()
        }
        .interactiveDismissDisabled(didLoad && inputs != initialInputs)
        .holdsSync()
        .presentationDetents([.large])
    }

    private func protectedText(_ text: Binding<String>, focused: Bool) -> Binding<String> {
        guard masked && !focused else { return text }
        return .constant(LedgerFormat.displayNote(text.wrappedValue))
    }

    private var summaryHeader: some View {
        let amount = openAmount
        let remainingPeriods = plan.months - result.paidPeriods(owed: amount)
        return VStack(alignment: .leading, spacing: 4) {
            AmountText(value: LedgerFormat.unsignedAmount(result.monthlyPayment), smallerCurrency: true)
                .font(AppFont.hero)
                .foregroundStyle(.primary)
            Text(verbatim: "Mỗi tháng, còn lại \(LedgerFormat.plainAmount(amount)) (\(remainingPeriods)/\(plan.months) kỳ)")
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mỗi tháng \(LedgerFormat.unsignedAmount(result.monthlyPayment)), còn lại \(LedgerFormat.unsignedAmount(amount)), \(remainingPeriods) trên \(plan.months) kỳ.")
    }

    private var detailsGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Tên khoản trả góp")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                TextField("Ví dụ: Trả góp Laptop", text: protectedText($name, focused: editingName),
                          prompt: CreditFormat.prompt("Ví dụ: Trả góp Laptop"))
                    .focused($editingName)
                    .font(AppFont.body)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        LedgerColors.controlFill,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .onChange(of: name) { _, _ in errorMessage = nil }
            }

            hairline

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ngày trả kỳ đầu tiên")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                    DatePicker("Ngày trả kỳ đầu tiên", selection: $firstDueDate, displayedComponents: .date)
                        .datePickerStyle(.compact)
                        .labelsHidden()
                }
            } else {
                HStack(spacing: 12) {
                    Text("Ngày trả kỳ đầu tiên")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    DatePicker("Ngày trả kỳ đầu tiên", selection: $firstDueDate, displayedComponents: .date)
                        .datePickerStyle(.compact)
                        .labelsHidden()
                }
                .frame(minHeight: 44)
            }

            hairline

            if masked {
                Text("Đã ẩn số kỳ đã trả")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "Số kỳ đã trả: \(clampedPaidPeriods)/\(plan.months)")
                        .font(AppFont.rowTitle)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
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
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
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
                .frame(minHeight: 44)
            }
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(LedgerColors.separator)
            .frame(height: 0.5)
    }

    @MainActor
    private func loadInitialState() {
        guard !didLoad else { return }
        didLoad = true
        defer { initialInputs = inputs }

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
                firstDueDate = LedgerFormat.calendar.nextDate(
                    after: Date(),
                    matching: DateComponents(day: day),
                    matchingPolicy: .strict
                ) ?? Date()
            }
        } else {
            paymentsAreSpending = true // Default for a saved plan: "Chưa"
            spendingCategoryID = "mua-sam"
            firstDueDate = LedgerFormat.calendar.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        }
    }

    @MainActor
    private func savePlan(confirmedCount: Int? = nil) {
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
            if let count = try draft.changedRepayments(editing: editingID, in: context), count != confirmedCount {
                repaymentCount = count
                confirmingRepayments = true
                return
            }
            try CreditStore.save(draft, editing: editingID, in: context)
            if draft.remindersOn {
                Task { await Reminders.shared.requestPermissionIfNeeded() }
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
