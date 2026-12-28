import CashCore
import SwiftData
import SwiftUI

struct WaitingSection: View {
    @Environment(\.modelContext) private var context

    @State private var recordingOccurrence: RecurringOccurrence?
    @State private var pendingRecordOccurrence: RecurringOccurrence?
    @State private var pendingWarnings: [EntryWarning] = []
    @State private var showingWarningsConfirm = false
    @State private var errorMessage: String?
    @State private var saveFeedbackCount = 0

    init() {}

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        // An empty section has no row to run onAppear, so it reads the few entries here.
        let _ = AfterSave.revision
        let waiting = loadWaiting()
        let shouldShow = !waiting.items.isEmpty
            || waiting.error != nil
            || errorMessage != nil
            || recordingOccurrence != nil
            || showingWarningsConfirm

        if shouldShow {
            Section {
                if let loadError = waiting.error {
                    Text(verbatim: loadError)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.moneyOut)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                }

                ForEach(waiting.items) { occurrence in
                    let isConfirmingWarnings = Binding<Bool>(
                        get: { showingWarningsConfirm && pendingRecordOccurrence?.id == occurrence.id },
                        set: { newValue in
                            if !newValue && pendingRecordOccurrence?.id == occurrence.id {
                                // The dialog may close before its button runs, which still needs the warnings.
                                showingWarningsConfirm = false
                            }
                        }
                    )
                    WaitingOccurrenceRow(
                        occurrence: occurrence,
                        categoryName: occurrence.entry.categoryID.flatMap { waiting.categoryNames[$0] },
                        referenceNow: Date(),
                        isConfirmingWarnings: isConfirmingWarnings,
                        warningButtonTitle: CreditFormat.warningButton(pendingWarnings),
                        warningMessage: CreditFormat.warningMessage(pendingWarnings, now: Date()),
                        onRecord: { handleRecordTapped(occurrence) },
                        onConfirmWarnings: { commitRecord(occurrence, accepting: pendingWarnings) },
                        onSkip: { handleSkipTapped(occurrence) }
                    )
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                }
            } header: {
                sectionHeader
            }
        }
    }

    // Attach lifecycle and modal presenters to the single sticky header so List never duplicates them per row.
    private var sectionHeader: some View {
        Text("Chờ ghi")
            .font(AppFont.sectionHeading)
            .foregroundStyle(.primary)
            .textCase(nil)
            .holdsSync(while: showingWarningsConfirm)
            .sheet(item: $recordingOccurrence) { occurrence in
                RecordOccurrenceSheet(occurrence: occurrence)
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .sensoryFeedback(.success, trigger: saveFeedbackCount)
    }

    @MainActor
    private func loadWaiting() -> (items: [RecurringOccurrence], categoryNames: [String: String], error: String?) {
        do {
            let items = try RecurringStore.waiting(in: context)
            return (items, items.isEmpty ? [:] : loadCategoryNames(), nil)
        } catch {
            return ([], [:], error.localizedDescription)
        }
    }

    @MainActor
    private func loadCategoryNames() -> [String: String] {
        var names: [String: String] = [:]
        if let outgoing = try? EntryStore.categories(.outgoing, in: context) {
            for category in outgoing { names[category.id] = category.name }
        }
        if let incoming = try? EntryStore.categories(.incoming, in: context) {
            for category in incoming { names[category.id] = category.name }
        }
        return names
    }

    @MainActor
    private func handleRecordTapped(_ occurrence: RecurringOccurrence) {
        if occurrence.needsSheet {
            recordingOccurrence = occurrence
            return
        }
        commitRecord(occurrence, accepting: [])
    }

    @MainActor
    private func commitRecord(_ occurrence: RecurringOccurrence, accepting: [EntryWarning]) {
        do {
            try RecurringStore.record(occurrence.id, entry: occurrence.entry, accepting: accepting, in: context)
            pendingWarnings = []
            pendingRecordOccurrence = nil
            saveFeedbackCount += 1
        } catch EntryError.confirm {
            do {
                pendingWarnings = try EntryStore.warnings(for: occurrence.entry, editing: nil, in: context)
                pendingRecordOccurrence = occurrence
                Task { @MainActor in showingWarningsConfirm = true }
            } catch {
                errorMessage = error.localizedDescription
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func handleSkipTapped(_ occurrence: RecurringOccurrence) {
        do {
            try RecurringStore.skip(occurrence.id, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct WaitingOccurrenceRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var confirmingSkip = false
    let occurrence: RecurringOccurrence
    let categoryName: String?
    let referenceNow: Date
    @Binding var isConfirmingWarnings: Bool
    let warningButtonTitle: String
    let warningMessage: String
    let onRecord: () -> Void
    let onConfirmWarnings: () -> Void
    let onSkip: () -> Void

    private var displayTitle: String {
        let trimmed = occurrence.entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return LedgerFormat.displayNote(trimmed)
        }
        if let categoryName, !categoryName.isEmpty {
            return categoryName
        }
        return occurrence.entry.direction == .incoming ? "Tiền vào" : "Tiền ra"
    }

    private var dueDateText: String {
        let calendar = LedgerFormat.calendar
        let date = occurrence.entry.date
        let formatted = calendar.isDate(date, equalTo: referenceNow, toGranularity: .year)
            ? LedgerFormat.dayMonth(date, calendar: calendar)
            : LedgerFormat.dayMonthYear(date, calendar: calendar)
        return "Kỳ ngày \(formatted) · \(paymentText)"
    }

    private var paymentText: String {
        occurrence.paymentCardName ?? (occurrence.lostCard ? "Chọn thẻ khi ghi" : "Chỉ ghi lại")
    }

    private var spokenDueDate: String {
        let calendar = LedgerFormat.calendar
        let date = occurrence.entry.date
        let year = calendar.isDate(date, equalTo: referenceNow, toGranularity: .year)
            ? "" : " năm \(calendar.component(.year, from: date))"
        return "Kỳ ngày \(LedgerFormat.shortDate(date, calendar: calendar))\(year)"
    }

    private var amountText: String {
        guard let amount = occurrence.entry.amount else { return "nhập khi ghi" }
        return LedgerFormat.signedAmount(amount, direction: occurrence.entry.direction)
    }

    private var infoVoiceOverLabel: String {
        LedgerFormat.spoken("\(displayTitle), \(spokenDueDate), \(paymentText), \(amountText)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            infoSection
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(infoVoiceOverLabel)

            actionButtons
        }
    }

    @ViewBuilder
    private var infoSection: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: displayTitle)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: dueDateText)
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.secondaryText)

                amountView
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: displayTitle)
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    Text(verbatim: dueDateText)
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(LedgerColors.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                amountView
                    .layoutPriority(1)
            }
        }
    }

    @ViewBuilder
    private var amountView: some View {
        if let amount = occurrence.entry.amount {
            AmountText(value: LedgerFormat.signedPlainAmount(amount, direction: occurrence.entry.direction))
                .font(AppFont.strong)
                .foregroundStyle(occurrence.entry.direction == .outgoing ? LedgerColors.moneyOut : LedgerColors.moneyIn)
        } else {
            Text("Nhập khi ghi")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                recordButton
                skipButton
            }
        } else {
            HStack(spacing: 20) {
                recordButton
                skipButton
                Spacer(minLength: 0)
            }
        }
    }

    private var recordButton: some View {
        Button(action: onRecord) {
            Text("Ghi")
                .font(AppFont.strong)
                .foregroundStyle(.primary)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .confirmationDialog(
            "Xác nhận lưu giao dịch",
            isPresented: $isConfirmingWarnings,
            titleVisibility: .visible
        ) {
            Button(warningButtonTitle) {
                onConfirmWarnings()
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text(warningMessage)
        }
        .accessibilityLabel(LedgerFormat.spoken("Ghi \(displayTitle), \(spokenDueDate), \(paymentText)"))
    }

    private var skipButton: some View {
        Button {
            confirmingSkip = true
        } label: {
            Text("Bỏ qua kỳ này")
                .font(AppFont.labelMedium)
                .foregroundStyle(LedgerColors.secondaryText)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .holdsSync(while: confirmingSkip)
        .confirmationDialog("Bỏ qua kỳ này?", isPresented: $confirmingSkip, titleVisibility: .visible) {
            Button("Bỏ qua kỳ này", role: .destructive, action: onSkip)
            Button("Hủy", role: .cancel) {}
        } message: {
            let date = LedgerFormat.dayMonthYear(occurrence.entry.date, calendar: LedgerFormat.calendar)
            Text("\(displayTitle), kỳ ngày \(date), \(amountText). Kỳ này sẽ không hiện lại trong Chờ ghi.")
        }
        .accessibilityLabel(LedgerFormat.spoken("Bỏ qua kỳ này, \(displayTitle), \(spokenDueDate)"))
    }
}
