import CashCore
import Photos
import PhotosUI
import SwiftData
import SwiftUI

struct ScreenReadingSheet: View {
    @Environment(\.dismiss) private var dismiss
    let target: QuickEntryTarget
    let reading: ScreenReading?
    private enum Fallback { case entry, credit, balance }
    @State private var fallback: Fallback?

    var body: some View {
        let covered = AppLock.shared.isLocked || AppLock.shared.isCovered
        content
            .opacity(covered ? 0 : 1)
            .accessibilityHidden(covered)
            .disabled(covered)
    }

    private var manualDebt: some View {
        Button { fallback = .credit } label: { Text("Nhập dư nợ").tapArea() }
    }

    @ViewBuilder private var content: some View {
        switch reading {
        case .notices(let items):
            NoticePageSheet(notices: items)
        case .payment:
            QuickEntrySheet(target: target)
        case .debt(let owed, let limit, let toPay, let due):
            DebtConfirmation(owed: owed, limit: limit, toPay: toPay, due: due, capturedAt: target.capture?.capturedAt)
        case .balance(let amount):
            BalanceConfirmation(value: amount, capturedAt: target.capture?.capturedAt, fromMoMo: true)
        case nil:
            if fallback == .entry {
                QuickEntrySheet(target: QuickEntryTarget(mode: .new))
            } else if fallback == .credit {
                DebtConfirmation(owed: nil, limit: nil, toPay: nil, due: nil)
            } else if fallback == .balance, let capture = target.capture {
                AmountChoices(capture: capture)
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(spacing: 12) {
                            Label("Không đọc được ảnh", systemImage: "text.viewfinder")
                                .font(AppFont.sectionHeading)
                                .accessibilityAddTraits(.isHeader)
                            let debt = target.capture?.cardIssue == .debt
                            Text(debt ? "Đây là trang dư nợ nhưng chưa đọc đủ số. Bạn có thể nhập tay."
                                      : "Không xác định được giao dịch, dư nợ hoặc số dư. Bạn có thể nhập tay.")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(LedgerColors.secondaryText)
                            if debt { manualDebt }
                            Button { fallback = .entry } label: { Text("Nhập giao dịch").tapArea() }
                            if !debt { manualDebt }
                            if let capture = target.capture {
                                if !capture.amounts.isEmpty {
                                    Button { fallback = .balance } label: { Text("Cập nhật số dư").tapArea() }
                                }
                                RecognizedText(lines: capture.recognizedLines)
                            }
                        }
                        .padding(20)
                    }
                    .readableColumn()
                    #if DEBUG
                    .onAppear { if DemoScreen.current == .balancePick { fallback = .balance } }
                    #endif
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

private extension Text {
    func tapArea() -> some View { frame(minHeight: 44).contentShape(Rectangle()) }
}

private struct RecognizedText: View {
    let lines: [String]

    var body: some View {
        if !lines.isEmpty {
            DisclosureGroup {
                Text(verbatim: LedgerFormat.hidesAmounts ? LedgerFormat.hiddenRawNoticeText : lines.joined(separator: "\n"))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("Xem chữ đọc được").tapArea()
            }
            .font(AppFont.label)
            .foregroundStyle(LedgerColors.secondaryText)
        }
    }
}

struct CardScreenshotButton: View {
    enum Card {
        case credit(PersistentIdentifier), wallet(PersistentIdentifier)

        var isWallet: Bool {
            if case .wallet = self { return true }
            return false
        }
    }

    let card: Card
    @State private var showing = false

    var body: some View {
        CardActionRow(title: "Cập nhật từ ảnh chụp", symbol: "photo") { showing = true }
            .sheet(isPresented: $showing) { CardScreenshotSheet(card: card) }
    }
}

private struct CardScreenshotSheet: View {
    @Environment(\.dismiss) private var dismiss
    let card: CardScreenshotButton.Card
    @State private var lines: [String] = []
    @State private var photo: PhotosPickerItem?
    @State private var issue: ScreenCaptureError?
    @State private var failure: String?
    @State private var capture: ScreenCapture?

    var body: some View {
        let covered = AppLock.shared.isLocked || AppLock.shared.isCovered
        ZStack {
            if let capture, case .wallet(let id) = card {
                if case .balance(let amount)? = capture.reading {
                    BalanceConfirmation(value: amount, capturedAt: capture.capturedAt, fromMoMo: true,
                                        initialID: id, chooseAnother: chooseAnother)
                } else {
                    AmountChoices(capture: capture, initialID: id, chooseAnother: chooseAnother)
                }
            } else if case .credit(let id) = card,
                      case .debt(let owed, let limit, let toPay, let due)? = capture?.reading {
                DebtConfirmation(owed: owed, limit: limit, toPay: toPay, due: due, capturedAt: capture?.capturedAt,
                                 initialCreditID: id, chooseAnother: chooseAnother)
            } else {
                NavigationStack {
                    VStack(alignment: .leading, spacing: 12) {
                        if let failure {
                            Text(failure).padding(20)
                        } else if let issue {
                            Group {
                                if issue == .unreadable {
                                    ScrollView { explanation(issue) }
                                } else {
                                    ViewThatFits(in: .vertical) {
                                        explanation(issue).fixedSize(horizontal: false, vertical: true)
                                        ScrollView { explanation(issue) }
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                            PhotosPicker(selection: $photo, matching: .images, photoLibrary: .shared()) {
                                Text(card.isWallet ? "Chọn ảnh số dư" : "Chọn ảnh dư nợ")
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
            if capture == nil, failure == nil, issue == nil || photo != nil {
                await read(photo)
            }
        }
    }

    private func chooseAnother() {
        issue = .choose
        capture = nil
    }

    private func explanation(_ issue: ScreenCaptureError) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if issue == .unreadable {
                Text("Không đọc được ảnh").font(AppFont.sectionHeading).accessibilityAddTraits(.isHeader)
            }
            Text(issue.message(wallet: card.isWallet)).font(AppFont.body)
            if issue == .unreadable { RecognizedText(lines: lines) }
            if issue == .noRecent {
                Text("Trong ứng dụng ngân hàng hoặc ví, nhấn cùng lúc nút sườn và nút tăng âm lượng để chụp màn hình. Quay lại thẻ và nhấn “Cập nhật từ ảnh chụp”.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
        }
    }

    private func read(_ item: PhotosPickerItem?) async {
        issue = nil
        lines = []
        do {
            try ScreenCapture.requireAvailable()
            let capture: ScreenCapture
            if let item {
                capture = try await ScreenCapture.recognize(item)
            } else {
                capture = try await ScreenCapture.latestScreenshot()
            }
            try Task.checkCancellation()
            try ScreenCapture.requireAvailable()
            if let problem = capture.cardIssue, card.isWallet || problem != .debt { throw problem }
            switch capture.reading {
            case .debt:
                if card.isWallet { throw ScreenCaptureError.debt }
            case .balance:
                if !card.isWallet { throw ScreenCaptureError.balance }
            case .notices: throw ScreenCaptureError.notices
            case .payment: throw ScreenCaptureError.receipt
            case nil:
                guard card.isWallet, !capture.amounts.isEmpty else {
                    lines = capture.recognizedLines
                    throw ScreenCaptureError.unreadable
                }
            }
            self.capture = capture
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

enum ScreenCardChoice: Hashable {
    case unselected, existing(PersistentIdentifier), new

    var canSave: Bool { self != .unselected }
    var id: PersistentIdentifier? {
        if case .existing(let id) = self { return id }
        return nil
    }
}

@MainActor
struct ScreenCardMemory {
    private let defaults: UserDefaults?
    private let key: String

    init(hasLimit: Bool, defaults: UserDefaults?) {
        self.defaults = hasLimit ? defaults : nil
        key = "screen.credit." + EntryStore.stableID("available and limit")
    }

    func choice(startingFrom id: PersistentIdentifier?, among cards: [CreditSnapshot],
                in context: ModelContext) throws -> ScreenCardChoice {
        if let id {
            guard cards.contains(where: { $0.id == id }) else { throw CreditError.missing }
            return .existing(id)
        }
        guard let saved = defaults?.stringArray(forKey: key), saved.count == 1,
              let remembered = saved.first else { return .unselected }
        let query = FetchDescriptor<StoredCredit>(predicate: #Predicate { $0.reminderID == remembered })
        let matches = try context.fetch(query)
        guard matches.count == 1, let match = matches.first,
              cards.contains(where: { $0.id == match.persistentModelID }) else { return .unselected }
        return .existing(match.persistentModelID)
    }

    func record(_ id: PersistentIdentifier, in context: ModelContext) {
        guard let defaults else { return }
        // A single ID means exclusive use. An empty array stays ambiguous, as do legacy last-choice strings.
        guard let savedID = try? CreditStore.find(id, in: context).reminderID,
              defaults.object(forKey: key) == nil || defaults.stringArray(forKey: key) == [savedID] else {
            defaults.set([String](), forKey: key)
            return
        }
        defaults.set([savedID], forKey: key)
    }
}

private struct ConfirmationPage<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let capturedAt: Date?
    var backTitle = "Chọn ảnh khác"
    let chooseAnother: (() -> Void)?
    let loaded: Bool
    let canSave: Bool
    @Binding var error: String?
    let save: () -> Void
    let finishEditing: () -> Void
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        NavigationStack {
            ScrollView {
                if loaded {
                    VStack(alignment: .leading, spacing: 12) {
                        if let capturedAt {
                            Text("Ảnh chụp \(LedgerFormat.detailDateTime(capturedAt, calendar: LedgerFormat.calendar))")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                        if let chooseAnother {
                            Button(action: chooseAnother) { Text(backTitle).tapArea() }
                        }
                        fields()
                    }
                    .padding(20)
                }
            }
            .readableColumn()
            .scrollDismissesKeyboard(.interactively)
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { save() }.disabled(!loaded || !canSave)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Xong") { finishEditing() }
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
    }
}

private enum ConfirmationField: Hashable { case name, amount, limit, bill }

private struct ConfirmationMoney: View {
    @Environment(\.dynamicTypeSize) private var size
    let title: String
    @Binding var value: String
    let field: ConfirmationField
    let focus: FocusState<ConfirmationField?>.Binding
    var edited: (() -> Void)?

    var body: some View {
        let stacked = size.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        let hidden = LedgerFormat.hidesAmounts
        let displayed = Binding<String>(get: {
            if !hidden, focus.wrappedValue != field, let number = Int64(value) {
                return LedgerFormat.plainAmount(number)
            }
            return value
        }, set: { text in
            edited?()
            value = text
        })
        layout {
            Text(title).font(AppFont.rowTitle).fixedSize(horizontal: !stacked, vertical: true)
            Group {
                if hidden {
                    SecureField("Nhập số tiền", text: displayed)
                } else {
                    TextField("Nhập số tiền", text: displayed)
                }
            }
            .focused(focus, equals: field)
            .keyboardType(.numberPad)
            .multilineTextAlignment(stacked ? .leading : .trailing)
            .font(AppFont.strong)
            .monospacedDigit()
            .frame(minHeight: 44)
            .accessibilityLabel(title)
            .accessibilityValue(hidden ? LedgerFormat.maskedAmountSpoken : displayed.wrappedValue)
        }
    }
}

private struct ConfirmationPicker<Options: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    let title: String
    @Binding var selection: ScreenCardChoice
    @ViewBuilder let options: () -> Options

    var body: some View {
        let stacked = size.isAccessibilitySize
        let row = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        row {
            Text("Thẻ").font(AppFont.rowTitle).accessibilityHidden(true)
            if !stacked { Spacer() }
            Picker(title, selection: $selection) {
                Text("Chọn thẻ").tag(ScreenCardChoice.unselected)
                options()
            }
            .labelsHidden()
            .pickerStyle(.menu)
            // The menu keeps its own inset. Line its text up with the amounts below.
            .padding(stacked ? .leading : .trailing, -12)
        }
        .frame(minHeight: 44)
        if !selection.canSave {
            Text("Chọn thẻ của ảnh này để lưu.")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
        }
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
    var capturedAt: Date?
    var initialCreditID: PersistentIdentifier?
    var chooseAnother: (() -> Void)?

    @FocusState private var focus: ConfirmationField?
    @State private var cards: [CreditSnapshot] = []
    @State private var selection = ScreenCardChoice.unselected
    @State private var name = ""
    @State private var amount = ""
    @State private var ceiling = ""
    @State private var bill = ""
    @State private var date = Date()
    @State private var editedDate = false
    @State private var editedLimit = false
    @State private var editedBill = false
    @State private var loaded = false
    @State private var error: String?

    private var selected: CreditSnapshot? { cards.first { $0.id == selection.id } }
    private var calendar: Calendar { LedgerFormat.calendar }
    private var memory: ScreenCardMemory {
        ScreenCardMemory(hasLimit: limit != nil, defaults: owed != nil && !BackupEnvironment.demo ? .standard : nil)
    }

    private var keepBill: Bool {
        owed != nil && toPay == nil && !editedBill && selected != nil
    }

    private var schedule: CreditSchedule {
        if owed != nil, due == nil, !editedDate, let selected { return selected.schedule }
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
        ConfirmationPage(title: owed == nil ? "Nhập dư nợ" : "Kiểm tra dư nợ", capturedAt: capturedAt,
                         chooseAnother: chooseAnother, loaded: loaded, canSave: selection.canSave,
                         error: $error, save: save, finishEditing: { focus = nil }) {
            ConfirmationPicker(title: "Thẻ tín dụng", selection: $selection) {
                ForEach(cards) { card in
                    Text(card.name).tag(ScreenCardChoice.existing(card.id))
                }
                Text("Thêm thẻ mới").tag(ScreenCardChoice.new)
            }
            .onChange(of: selection) { _, _ in
                if owed != nil, toPay == nil { editedBill = false }
                if owed != nil, due == nil { editedDate = false }
                fillDefaults()
            }
            if let selected {
                let previous = LedgerFormat.displayAmount(selected.status.owed)
                Text("Dư nợ hiện tại: \(previous)")
                    .font(AppFont.body)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .accessibilityLabel(LedgerFormat.spoken("Dư nợ hiện tại, \(previous)"))
            } else if selection == .new {
                TextField("Tên thẻ", text: $name)
                    .focused($focus, equals: .name)
                    .frame(minHeight: 44)
            }
            Divider()
            ConfirmationMoney(title: "Dư nợ mới", value: $amount, field: .amount, focus: $focus)
            Divider()
            ConfirmationMoney(title: "Hạn mức", value: $ceiling, field: .limit, focus: $focus) {
                editedLimit = true
            }
            if let saved = selected?.limit, let limit, saved != limit {
                let old = LedgerFormat.displayAmount(saved)
                let message = "Hạn mức trên ảnh khác hạn mức đã lưu (\(old)). Hãy kiểm tra lại thẻ."
                Text(message)
                    .font(AppFont.strong)
                    .accessibilityLabel(LedgerFormat.spoken(message))
            }
            Divider()
            if owed != nil, toPay == nil {
                Text("Không đọc được số cần trả trên ảnh.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            ConfirmationMoney(title: "Cần trả kỳ này", value: $bill, field: .bill, focus: $focus) {
                editedBill = true
            }
            if bill.isEmpty {
                Text("Để trống nếu cần trả toàn bộ dư nợ.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            Divider()
            if owed != nil, due == nil {
                Text("Không đọc được ngày đến hạn trên ảnh. Hãy kiểm tra ngày bên dưới.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            let stacked = size.isAccessibilitySize
            let row = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            row {
                Text("Ngày đến hạn").font(AppFont.rowTitle).accessibilityHidden(true)
                if !stacked { Spacer() }
                DatePicker("Ngày đến hạn", selection: Binding(get: { date }, set: {
                    date = $0
                    editedDate = true
                }), displayedComponents: .date)
                    .labelsHidden()
            }
            .frame(minHeight: 44)
            if let selected, selected.schedule != schedule {
                Text("Lịch cũ: \(CreditFormat.scheduleSummary(selected.schedule, calendar: calendar))")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            Text("Khi lưu: \(CreditFormat.scheduleSummary(schedule, calendar: calendar))")
                .font(AppFont.body)
            if selection.canSave, !keepBill, !bill.isEmpty,
               !Credit.isCurrentDue(date, schedule: schedule, now: Date(), calendar: calendar) {
                Text("Số cần trả trên ảnh thuộc kỳ khác nên không được lưu.")
                    .font(AppFont.strong)
            }
        }
        .onAppear { if !loaded { load() } }
    }

    private func load() {
        do {
            try ScreenCapture.requireAvailable()
            cards = try EntryStore.creditCards(in: context)
            selection = try memory.choice(startingFrom: initialCreditID, among: cards, in: context)
            amount = owed.map { String($0) } ?? ""
            fillDefaults()
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func fillDefaults() {
        focus = nil
        error = nil
        if !editedLimit { ceiling = (limit ?? selected?.limit).map { String($0) } ?? "" }
        if !editedDate { date = due ?? selected?.status.due ?? Date() }
        if !editedBill {
            bill = toPay.map { String($0) } ?? ""
            if keepBill, let selected, selected.billed != nil {
                switch selected.status.state {
                case .toPay(let remaining, _): bill = String(remaining)
                case .settled, .nothingDue: bill = "0"
                case .notYet, .open: break
                }
            }
        }
    }

    private func save() {
        guard loaded, selection.canSave else { return }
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
            } else if selection == .new {
                draft = CreditDraft(kind: .card, name: name, remindersOn: false)
            } else {
                throw CreditError.missing
            }
            draft.amount = amount
            draft.limit = Int64(ceiling)
            draft.billed = Int64(bill)
            draft.schedule = schedule
            if keepBill, let selected, selected.billed != nil, schedule != selected.schedule {
                error = "Lịch trả đã thay đổi. Hãy nhập lại số cần trả kỳ này hoặc xóa số cũ."
                return
            }
            // The ordinary edit path retains the active bill after payments without resetting its anchor twice.
            let id = try CreditStore.save(draft, editing: selection.id, screenDue: keepBill ? nil : date, in: context)
            memory.record(id, in: context)
            loaded = false
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct AmountChoices: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    let capture: ScreenCapture
    var initialID: PersistentIdentifier?
    var chooseAnother: (() -> Void)?
    @State private var chosen: Int64?

    var body: some View {
        if let chosen {
            BalanceConfirmation(value: chosen, capturedAt: capture.capturedAt, fromMoMo: false,
                                initialID: initialID, backTitle: "Chọn số khác",
                                chooseAnother: { self.chosen = nil })
        } else {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Chọn số dư đúng trên ảnh")
                            .font(AppFont.sectionHeading)
                            .accessibilityAddTraits(.isHeader)
                        if let chooseAnother {
                            Button(action: chooseAnother) { Text("Chọn ảnh khác").tapArea() }
                        }
                        ForEach(capture.amounts.indices, id: \.self) { index in
                            Divider()
                            choice(capture.amounts[index])
                        }
                    }
                    .padding(20)
                }
                .readableColumn()
                .background(LedgerColors.canvas.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Hủy") { dismiss() }
                    }
                }
            }
        }
    }

    private func choice(_ choice: ScreenReading.Amount) -> some View {
        let stacked = size.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        let label = choice.label.map(LedgerFormat.displayNote)
        let amount = LedgerFormat.displayAmount(choice.value)
        return Button { chosen = choice.value } label: {
            layout {
                if let label {
                    Text(verbatim: label).font(AppFont.rowTitle).fixedSize(horizontal: false, vertical: true)
                    if !stacked { Spacer() }
                }
                Text(amount).font(AppFont.strong).monospacedDigit().layoutPriority(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LedgerFormat.spoken([label, amount].compactMap { $0 }.joined(separator: ", ")))
    }
}

private struct BalanceConfirmation: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let value: Int64
    let capturedAt: Date?
    let fromMoMo: Bool
    var initialID: PersistentIdentifier?
    var backTitle = "Chọn ảnh khác"
    var chooseAnother: (() -> Void)?

    // Without a capture time the balance stands from when it was read, so a payment that arrives meanwhile still counts.
    @State private var openedAt = Date()
    @FocusState private var focus: ConfirmationField?
    @State private var cards: [AssetSnapshot] = []
    @State private var selection = ScreenCardChoice.unselected
    @State private var amount = ""
    @State private var loaded = false
    @State private var error: String?
    @State private var preview: WalletBalance?
    @State private var issue: String?

    private var selected: AssetSnapshot? { cards.first { $0.id == selection.id } }
    private var asOf: Date { min(capturedAt ?? openedAt, openedAt) }

    var body: some View {
        ConfirmationPage(title: "Kiểm tra số dư", capturedAt: capturedAt, backTitle: backTitle, chooseAnother: chooseAnother,
                         loaded: loaded, canSave: selected != nil && preview != nil,
                         error: $error, save: save, finishEditing: { focus = nil }) {
            if asOf == openedAt {
                Text("Không xác định được giờ chụp. Số dư được tính từ lúc mở ảnh này.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            if initialID == nil {
                ConfirmationPicker(title: "Thẻ tài sản", selection: $selection) {
                    ForEach(cards) { card in
                        Text(card.name).tag(ScreenCardChoice.existing(card.id))
                    }
                }
            } else if let selected {
                Text(selected.name).font(AppFont.rowTitle)
            }
            if let selected {
                let current = "Số dư hiện tại: \(LedgerFormat.displayAmount(selected.amount))"
                Text(current)
                    .font(AppFont.body)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .accessibilityLabel(LedgerFormat.spoken(current))
            }
            Divider()
            ConfirmationMoney(title: "Số dư mới", value: $amount, field: .amount, focus: $focus)
            if let issue {
                Text(issue).font(AppFont.strong)
            } else if let preview, preview.entryCount > 0 {
                let text = "Có \(preview.entryCount) giao dịch sau lúc chụp, số dư sau khi lưu: \(LedgerFormat.displayAmount(preview.amount))"
                Text(text).font(AppFont.body).accessibilityLabel(LedgerFormat.spoken(text))
            }
        }
        .onLedgerRefresh(load)
        .onChange(of: selection) { _, _ in updatePreview() }
        .onChange(of: amount) { _, _ in updatePreview() }
    }

    private func load() {
        do {
            try ScreenCapture.requireAvailable()
            cards = try EntryStore.cards(in: context)
            if !loaded {
                amount = String(value)
                if let initialID {
                    selection = .existing(initialID)
                } else if fromMoMo {
                    let roles = cards.filter { $0.role == .cash }
                    let matches = roles.isEmpty ? cards.filter { $0.name.lowercased().contains("momo") } : roles
                    if matches.count == 1, let card = matches.first { selection = .existing(card.id) }
                }
            }
            if selection.canSave, selected == nil { throw AssetError.missing }
            loaded = true
            updatePreview()
        } catch {
            loaded = false
            self.error = error.localizedDescription
        }
    }

    private func updatePreview() {
        issue = nil
        preview = nil
        guard let selected else { return }
        do {
            guard let value = Int64(amount), (0...Portfolio.maximumAmount).contains(value) else {
                throw AssetError.invalidAmount
            }
            preview = try AssetStore.pictureBalance(value, id: selected.id, asOf: asOf, in: context)
        } catch {
            issue = error.localizedDescription
        }
    }

    private func save() {
        guard loaded, let selected, let preview, let value = Int64(amount) else { return }
        focus = nil
        do {
            try ScreenCapture.requireAvailable()
            let fresh = try AssetStore.pictureBalance(value, id: selected.id, asOf: asOf, in: context)
            guard preview.entryCount == fresh.entryCount, preview.amount == fresh.amount,
                  try EntryStore.cards(in: context).first(where: { $0.id == selected.id }) == selected else {
                load()
                error = "Số dư hoặc giao dịch đã thay đổi. Hãy kiểm tra lại trước khi lưu."
                return
            }
            try AssetStore.setAmount(value, id: selected.id, asOf: asOf, fromMoMo: fromMoMo, in: context)
            loaded = false
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
