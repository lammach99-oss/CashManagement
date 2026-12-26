import CashCore
import PhotosUI
import SwiftData
import SwiftUI

struct ScreenReadingSheet: View {
    @Environment(\.dismiss) private var dismiss
    let target: QuickEntryTarget
    let reading: ScreenReading?
    @State private var manualEntry = false
    @State private var manualCredit = false

    var body: some View {
        switch reading {
        case .payment:
            QuickEntrySheet(target: target)
        case .debt(let owed, let limit, let toPay, let due):
            DebtConfirmation(owed: owed, limit: limit, toPay: toPay, due: due)
        case nil:
            if manualEntry {
                QuickEntrySheet(target: QuickEntryTarget(mode: .new))
            } else if manualCredit {
                DebtConfirmation(owed: nil, limit: nil, toPay: nil, due: nil)
            } else {
                NavigationStack {
                    ContentUnavailableView {
                        Label("Không đọc được ảnh", systemImage: "text.viewfinder")
                    } description: {
                        Text("Không xác định được giao dịch hoặc dư nợ. Bạn có thể nhập tay.")
                    } actions: {
                        Button("Nhập giao dịch") { manualEntry = true }
                            .frame(minHeight: 44)
                        Button("Nhập dư nợ") { manualCredit = true }
                            .frame(minHeight: 44)
                    }
                    .background(LedgerColors.canvas)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Đóng") { dismiss() }
                        }
                    }
                }
            }
        }
    }
}

struct CardScreenshotSheet: View {
    @Environment(\.dismiss) private var dismiss
    let creditID: PersistentIdentifier
    @State private var photo: PhotosPickerItem?
    @State private var issue: ScreenCaptureError?
    @State private var failure: String?
    @State private var reading: ScreenReading?

    var body: some View {
        let covered = AppLock.shared.isLocked || AppLock.shared.isCovered
        ZStack {
            if case .debt(let owed, let limit, let toPay, let due)? = reading {
                DebtConfirmation(owed: owed, limit: limit, toPay: toPay, due: due, initialCreditID: creditID)
            } else {
                NavigationStack {
                    VStack(alignment: .leading, spacing: 12) {
                        if let failure {
                            Text(failure).padding(20)
                        } else if let issue {
                            ViewThatFits(in: .vertical) {
                                explanation(issue).fixedSize(horizontal: false, vertical: true)
                                ScrollView { explanation(issue) }
                            }
                            .padding(.horizontal, 20)
                            PhotosPicker(selection: $photo, matching: .images) {
                                Text("Chọn ảnh dư nợ")
                            }
                            .photosPickerStyle(.inline)
                            .frame(minHeight: 160)
                        } else {
                            ProgressView("Đang đọc ảnh…")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .background(LedgerColors.canvas)
                    .navigationTitle("Cập nhật từ ảnh chụp")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Đóng") { dismiss() }
                        }
                    }
                }
            }
        }
        // Keep the picker and draft alive while the system prompt or the lock covers this window.
        .opacity(covered ? 0 : 1)
        .accessibilityHidden(covered)
        .disabled(covered)
        .task(id: photo) {
            if reading == nil, failure == nil, issue == nil || photo != nil {
                await read(photo)
            }
        }
    }

    private func explanation(_ issue: ScreenCaptureError) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(issue.localizedDescription).font(AppFont.body)
            if issue == .noRecent {
                Text("Trong ứng dụng cho vay, nhấn cùng lúc nút sườn và nút tăng âm lượng để chụp màn hình. Quay lại thẻ và nhấn “Cập nhật từ ảnh chụp”.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
        }
    }

    private func read(_ item: PhotosPickerItem?) async {
        issue = nil
        do {
            try ScreenCapture.requireAvailable()
            let capture: ScreenCapture
            if let item {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    throw ScreenCaptureError.unavailable
                }
                capture = await ScreenCapture.recognize(data)
            } else {
                capture = try await ScreenCapture.latestScreenshot()
            }
            try Task.checkCancellation()
            try ScreenCapture.requireAvailable()
            if let problem = capture.cardIssue { throw problem }
            switch capture.reading {
            case .debt: reading = capture.reading
            case .payment: throw ScreenCaptureError.receipt
            case nil: throw ScreenCaptureError.unreadable
            }
        } catch let error as ScreenCaptureError {
            issue = error
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
        }
        photo = nil
    }
}

private struct DebtConfirmation: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var size
    let owed: Int64?
    let limit: Int64?
    let toPay: Int64?
    let due: Date?
    var initialCreditID: PersistentIdentifier?

    private enum Field: Hashable { case name, amount, limit, bill }
    @FocusState private var focus: Field?
    @State private var cards: [CreditSnapshot] = []
    @State private var selection: PersistentIdentifier?
    @State private var name = ""
    @State private var amount = ""
    @State private var ceiling = ""
    @State private var bill = ""
    @State private var date = Date()
    @State private var loaded = false
    @State private var error: String?

    private var selected: CreditSnapshot? { cards.first { $0.id == selection } }
    private var calendar: Calendar { LedgerFormat.calendar }
    private var preference: String {
        "screen.credit." + EntryStore.stableID(limit == nil ? "two columns" : "available and limit")
    }

    private var cycleDue: Date? {
        let now = Date()
        let terms = CreditTerms(kind: .card, schedule: schedule)
        return Credit.status(typed: 0, typedAt: now, createdAt: now, terms: terms, entries: [],
                             settledStatement: nil, now: now, calendar: calendar).due
    }

    private var schedule: CreditSchedule {
        let day = calendar.component(.day, from: date)
        if let selected, case .monthly(let prior, let close) = selected.schedule {
            if calendar.isDate(calendar.monthlyDate(day: prior, in: date), inSameDayAs: date) {
                return selected.schedule
            }
            return .monthly(dueDay: day, statementDay: close)
        }
        return .monthly(dueDay: day, statementDay: nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if loaded {
                    VStack(alignment: .leading, spacing: 12) {
                        if !cards.isEmpty {
                            Picker("Thẻ tín dụng", selection: $selection) {
                                ForEach(cards) { card in
                                    Text(card.name).tag(Optional(card.id))
                                }
                                Text("Thêm thẻ mới").tag(nil as PersistentIdentifier?)
                            }
                            .pickerStyle(.menu)
                            .frame(minHeight: 44)
                            .onChange(of: selection) { _, _ in fill() }
                        }
                        if let selected {
                            let previous = LedgerFormat.displayAmount(selected.status.owed)
                            Text("Dư nợ hiện tại: \(previous)")
                                .font(AppFont.body)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .accessibilityLabel(LedgerFormat.spoken("Dư nợ hiện tại, \(previous)"))
                        } else {
                            Text("Thêm thẻ mới").font(AppFont.sectionHeading)
                            TextField("Tên thẻ", text: $name)
                                .focused($focus, equals: .name)
                                .frame(minHeight: 44)
                        }
                        Divider()
                        money("Dư nợ mới", $amount, .amount)
                        Divider()
                        money("Hạn mức", $ceiling, .limit)
                        if let saved = selected?.limit, let limit, saved != limit {
                            let old = LedgerFormat.displayAmount(saved)
                            let message = "Hạn mức trên ảnh khác hạn mức đã lưu (\(old)). Hãy kiểm tra lại thẻ."
                            Text(message)
                                .font(AppFont.strong)
                                .accessibilityLabel(LedgerFormat.spoken(message))
                        }
                        Divider()
                        money("Cần trả kỳ này", $bill, .bill)
                        if bill.isEmpty {
                            Text("Để trống nếu cần trả toàn bộ dư nợ.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                        Divider()
                        DatePicker("Ngày đến hạn", selection: $date, displayedComponents: .date)
                            .font(AppFont.rowTitle)
                            .frame(minHeight: 44)
                        if let selected, selected.schedule != schedule {
                            Text("Lịch cũ: \(CreditFormat.scheduleSummary(selected.schedule, calendar: calendar))")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                        Text("Khi lưu: \(CreditFormat.scheduleSummary(schedule, calendar: calendar))")
                            .font(AppFont.body)
                        if let cycleDue, !calendar.isDate(date, inSameDayAs: cycleDue) {
                            Text("Hạn kỳ hiện tại là \(LedgerFormat.dayMonthYear(cycleDue, calendar: calendar)). Hãy kiểm tra ngày trên ảnh.")
                                .font(AppFont.strong)
                        }
                    }
                    .padding(20)
                }
            }
            .readableColumn()
            .scrollDismissesKeyboard(.interactively)
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(owed == nil ? "Nhập dư nợ" : "Kiểm tra dư nợ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { save() }.disabled(!loaded)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Xong") { focus = nil }
                }
            }
        }
        .holdsSync()
        .alert("Hãy kiểm tra lại", isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { error = nil } }
        )) {
            Button("Đóng", role: .cancel) { if !loaded { dismiss() } }
        } message: {
            Text(error ?? "")
        }
        .onAppear { if !loaded { load() } }
    }

    private func money(_ title: String, _ value: Binding<String>, _ field: Field) -> some View {
        let stacked = size.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        let masked = LedgerFormat.hidesAmounts && focus != field && !value.wrappedValue.isEmpty
        let displayed = Binding<String>(get: {
            if masked { return "" }
            if focus != field, let number = Int64(value.wrappedValue) { return LedgerFormat.plainAmount(number) }
            return value.wrappedValue
        }, set: { text in
            if field == .amount, text != amount { bill = "" }
            value.wrappedValue = text
        })
        return layout {
            Text(title).font(AppFont.rowTitle).fixedSize(horizontal: !stacked, vertical: true)
            TextField(masked ? LedgerFormat.maskedAmount : "Nhập số tiền", text: displayed)
                .focused($focus, equals: field)
                .keyboardType(.numberPad)
                .multilineTextAlignment(stacked ? .leading : .trailing)
                .font(AppFont.strong)
                .monospacedDigit()
                .frame(minHeight: 44)
                .accessibilityLabel(title)
                .accessibilityValue(masked ? LedgerFormat.maskedAmountSpoken : displayed.wrappedValue)
        }
    }

    private func load() {
        do {
            try ScreenCapture.requireAvailable()
            cards = try EntryStore.creditCards(in: context)
            if let initialCreditID {
                guard cards.contains(where: { $0.id == initialCreditID }) else { throw CreditError.missing }
                selection = initialCreditID
            } else if owed != nil, !BackupEnvironment.demo,
                      let last = UserDefaults.standard.string(forKey: preference),
                      let match = try cards.first(where: { try CreditStore.find($0.id, in: context).reminderID == last }) {
                selection = match.id
            } else {
                selection = cards.first?.id
            }
            fill()
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func fill() {
        focus = nil
        error = nil
        amount = owed.map { String($0) } ?? ""
        ceiling = (limit ?? selected?.limit).map { String($0) } ?? ""
        bill = toPay.map { String($0) } ?? ""
        date = due ?? selected?.status.due ?? Date()
    }

    private func save() {
        focus = nil
        do {
            try ScreenCapture.requireAvailable()
            guard let amount = Int64(amount), (0...Portfolio.maximumAmount).contains(amount),
                  ceiling.isEmpty || Int64(ceiling) != nil, bill.isEmpty || Int64(bill) != nil else {
                throw CreditError.amount
            }
            var draft: CreditDraft
            if let selected {
                draft = try CreditStore.draft(for: selected.id, in: context)
                guard draft.amount == selected.status.owed, draft.limit == selected.limit,
                      draft.schedule == selected.schedule, draft.billed == selected.billed else {
                    error = "Dư nợ hoặc lịch trả đã thay đổi. Hãy mở lại ảnh để kiểm tra."
                    return
                }
            } else {
                draft = CreditDraft(kind: .card, name: name, remindersOn: false)
            }
            draft.amount = amount
            draft.limit = Int64(ceiling)
            draft.billed = Int64(bill)
            draft.schedule = schedule
            let id = try CreditStore.save(draft, editing: selection, fromScreen: true, in: context)
            if owed != nil, !BackupEnvironment.demo, let card = try? CreditStore.find(id, in: context) {
                UserDefaults.standard.set(card.reminderID, forKey: preference)
            }
            loaded = false
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
