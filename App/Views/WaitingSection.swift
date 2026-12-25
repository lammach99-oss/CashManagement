import CashCore
import SwiftData
import SwiftUI

struct WaitingSection: View {
    @Environment(\.modelContext) private var context

    @State private var items: [RecurringOccurrence] = []
    @State private var categoryNames: [String: String] = [:]
    @State private var loadedRevision: Int?
    @State private var referenceNow = Date()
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
        // Read observable signals so List re-evaluates this section even when previously empty.
        let revision = AfterSave.revision
        let openedReminder = Reminders.shared.openedRecurring
        let activeItems: [RecurringOccurrence]
        let loadError: String?
        if loadedRevision == revision {
            activeItems = items
            loadError = nil
        } else {
            do {
                activeItems = try RecurringStore.waiting(in: context)
                loadError = nil
            } catch {
                activeItems = items
                loadError = error.localizedDescription
            }
        }
        let activeCategoryNames = loadedRevision == revision ? categoryNames : loadCategoryNames()
        let shouldShow = !activeItems.isEmpty
            || loadError != nil
            || errorMessage != nil
            || recordingOccurrence != nil
            || showingWarningsConfirm
            || openedReminder != nil

        if shouldShow {
            Section {
                if let loadError, activeItems.isEmpty {
                    Text(verbatim: loadError)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.moneyOut)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                }

                ForEach(activeItems) { occurrence in
                    WaitingOccurrenceRow(
                        occurrence: occurrence,
                        categoryName: occurrence.entry.categoryID.flatMap { activeCategoryNames[$0] },
                        referenceNow: referenceNow,
                        onRecord: { handleRecordTapped(occurrence) },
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
            .onLedgerRefresh {
                reload()
                consumeOpenedRecurringIfNeeded()
            }
            .onChange(of: Reminders.shared.openedRecurring?.id) { _, _ in
                consumeOpenedRecurringIfNeeded()
            }
            .sheet(item: $recordingOccurrence) { occurrence in
                RecordOccurrenceSheet(occurrence: occurrence)
            }
            .confirmationDialog(
                "Xác nhận lưu giao dịch",
                isPresented: $showingWarningsConfirm,
                titleVisibility: .visible
            ) {
                Button(CreditFormat.warningButton(pendingWarnings)) {
                    if let target = pendingRecordOccurrence {
                        commitRecord(target, accepting: pendingWarnings)
                    }
                }
                Button("Hủy", role: .cancel) {
                    pendingWarnings = []
                    pendingRecordOccurrence = nil
                }
            } message: {
                Text(CreditFormat.warningMessage(pendingWarnings, now: referenceNow))
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .sensoryFeedback(.success, trigger: saveFeedbackCount)
    }

    @MainActor
    private func reload() {
        referenceNow = Date()
        do {
            items = try RecurringStore.waiting(in: context)
            categoryNames = loadCategoryNames()
            loadedRevision = AfterSave.revision
        } catch {
            errorMessage = error.localizedDescription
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
    private func consumeOpenedRecurringIfNeeded() {
        guard let opened = Reminders.shared.openedRecurring else { return }
        Reminders.shared.openedRecurring = nil
        recordingOccurrence = opened
    }

    @MainActor
    private func handleRecordTapped(_ occurrence: RecurringOccurrence) {
        if occurrence.entry.amount == nil {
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

    let occurrence: RecurringOccurrence
    let categoryName: String?
    let referenceNow: Date
    let onRecord: () -> Void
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
        return "Kỳ ngày \(formatted)"
    }

    private var spokenDueDate: String {
        let calendar = LedgerFormat.calendar
        let date = occurrence.entry.date
        return "Kỳ ngày \(LedgerFormat.shortDate(date, calendar: calendar))"
    }

    private var infoVoiceOverLabel: String {
        let amountPart: String
        if let amount = occurrence.entry.amount {
            amountPart = LedgerFormat.signedAmount(amount, direction: occurrence.entry.direction)
        } else {
            amountPart = "nhập khi ghi"
        }
        return LedgerFormat.spoken("\(displayTitle), \(spokenDueDate), \(amountPart)")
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
                .foregroundStyle(occurrence.entry.direction == .outgoing ? LedgerColors.moneyOut : .primary)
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
        .accessibilityLabel(LedgerFormat.spoken("Ghi \(displayTitle)"))
    }

    private var skipButton: some View {
        Button(action: onSkip) {
            Text("Bỏ qua tháng này")
                .font(AppFont.labelMedium)
                .foregroundStyle(LedgerColors.secondaryText)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(LedgerFormat.spoken("Bỏ qua tháng này cho \(displayTitle)"))
    }
}
