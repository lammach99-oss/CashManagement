import CashCore
import Photos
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
        let covered = AppLock.shared.isLocked || AppLock.shared.isCovered
        content
            .opacity(covered ? 0 : 1)
            .accessibilityHidden(covered)
            .disabled(covered)
    }

    @ViewBuilder private var content: some View {
        switch reading {
        case .notices(let items):
            NoticePageSheet(notices: items)
        case .payment:
            QuickEntrySheet(target: target)
        case .debt(let owed, let limit, let toPay, let due):
            DebtConfirmation(owed: owed, limit: limit, toPay: toPay, due: due, capturedAt: target.capture?.capturedAt)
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
                            .foregroundStyle(LedgerColors.secondaryText)
                    } actions: {
                        Button { manualEntry = true } label: { Text("Nhập giao dịch").tapArea() }
                        Button { manualCredit = true } label: { Text("Nhập dư nợ").tapArea() }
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

private extension Text {
    func tapArea() -> some View { frame(minHeight: 44).contentShape(Rectangle()) }
}

struct CardScreenshotSheet: View {
    @Environment(\.dismiss) private var dismiss
    let creditID: PersistentIdentifier
    @State private var photo: PhotosPickerItem?
    @State private var issue: ScreenCaptureError?
    @State private var failure: String?
    @State private var capture: ScreenCapture?

    var body: some View {
        let covered = AppLock.shared.isLocked || AppLock.shared.isCovered
        ZStack {
            if case .debt(let owed, let limit, let toPay, let due)? = capture?.reading {
                DebtConfirmation(owed: owed, limit: limit, toPay: toPay, due: due, capturedAt: capture?.capturedAt,
                                 initialCreditID: creditID, chooseAnother: {
                    issue = .choose
                    capture = nil
                })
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
                            PhotosPicker(selection: $photo, matching: .images, photoLibrary: .shared()) {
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
            if capture == nil, failure == nil, issue == nil || photo != nil {
                await read(photo)
            }
        }
    }

    private func explanation(_ issue: ScreenCaptureError) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(issue.localizedDescription).font(AppFont.body)
            if issue == .noRecent {
                Text("Trong ứng dụng ngân hàng hoặc ví, nhấn cùng lúc nút sườn và nút tăng âm lượng để chụp màn hình. Quay lại thẻ và nhấn “Cập nhật từ ảnh chụp”.")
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
                capture = try await ScreenCapture.recognize(item)
            } else {
                capture = try await ScreenCapture.latestScreenshot()
            }
            try Task.checkCancellation()
            try ScreenCapture.requireAvailable()
            if let problem = capture.cardIssue { throw problem }
            switch capture.reading {
            case .debt: self.capture = capture
            case .notices: throw ScreenCaptureError.notices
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

    private enum Field: Hashable { case name, amount, limit, bill }
    @FocusState private var focus: Field?
    @State private var cards: [CreditSnapshot] = []
    @State private var selection = ScreenCardChoice.unselected
    @State private var name = ""
    @State private var amount = ""
    @State private var ceiling = ""
    @State private var bill = ""
    @State private var date = Date()
    @State private var editedDate = false
    @State private var editedLimit = false
    @State private var loaded = false
    @State private var error: String?

    private var selected: CreditSnapshot? { cards.first { $0.id == selection.id } }
    private var calendar: Calendar { LedgerFormat.calendar }
    private var memory: ScreenCardMemory {
        ScreenCardMemory(hasLimit: limit != nil, defaults: owed != nil && !BackupEnvironment.demo ? .standard : nil)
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
                        if let capturedAt {
                            Text("Ảnh chụp \(LedgerFormat.detailDateTime(capturedAt, calendar: calendar))")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                        if let chooseAnother {
                            Button(action: chooseAnother) { Text("Chọn ảnh khác").tapArea() }
                        }
                        let stacked = size.isAccessibilitySize
                        let row = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                        row {
                            Text("Thẻ").font(AppFont.rowTitle).accessibilityHidden(true)
                            if !stacked { Spacer() }
                            Picker("Thẻ tín dụng", selection: $selection) {
                                Text("Chọn thẻ").tag(ScreenCardChoice.unselected)
                                ForEach(cards) { card in
                                    Text(card.name).tag(ScreenCardChoice.existing(card.id))
                                }
                                Text("Thêm thẻ mới").tag(ScreenCardChoice.new)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            // The menu keeps its own inset. Line its text up with the amounts below.
                            .padding(stacked ? .leading : .trailing, -12)
                            .onChange(of: selection) { _, _ in fillDefaults() }
                        }
                        .frame(minHeight: 44)
                        if !selection.canSave {
                            Text("Chọn thẻ của ảnh này để lưu.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                        if let selected {
                            let previous = LedgerFormat.unsignedAmount(selected.status.owed)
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
                        money("Dư nợ mới", $amount, .amount)
                        Divider()
                        money("Hạn mức", $ceiling, .limit)
                        if let saved = selected?.limit, let limit, saved != limit {
                            let old = LedgerFormat.unsignedAmount(saved)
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
                        if selection.canSave, !bill.isEmpty,
                           !Credit.isCurrentDue(date, schedule: schedule, now: Date(), calendar: calendar) {
                            Text("Số cần trả trên ảnh thuộc kỳ khác nên không được lưu.")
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
                    Button("Lưu") { save() }.disabled(!loaded || !selection.canSave)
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
        let displayed = Binding<String>(get: {
            if focus != field, let number = Int64(value.wrappedValue) { return LedgerFormat.plainAmount(number) }
            return value.wrappedValue
        }, set: { text in
            if field == .limit { editedLimit = true }
            value.wrappedValue = text
        })
        return layout {
            Text(title).font(AppFont.rowTitle).fixedSize(horizontal: !stacked, vertical: true)
            TextField("Nhập số tiền", text: displayed)
                .focused($focus, equals: field)
                .keyboardType(.numberPad)
                .multilineTextAlignment(stacked ? .leading : .trailing)
                .font(AppFont.strong)
                .monospacedDigit()
                .frame(minHeight: 44)
                .accessibilityLabel(title)
                .accessibilityValue(displayed.wrappedValue)
        }
    }

    private func load() {
        do {
            try ScreenCapture.requireAvailable()
            cards = try EntryStore.creditCards(in: context)
            selection = try memory.choice(startingFrom: initialCreditID, among: cards, in: context)
            amount = owed.map { String($0) } ?? ""
            bill = toPay.map { String($0) } ?? ""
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
            let id = try CreditStore.save(draft, editing: selection.id, screenDue: date, in: context)
            memory.record(id, in: context)
            loaded = false
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
