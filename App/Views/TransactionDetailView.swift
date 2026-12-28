import CashCore
import SwiftData
import SwiftUI

struct TransactionDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let calendar: Calendar
    let onReprocess: @MainActor (PersistentIdentifier) throws -> Void
    let onDelete: @MainActor (PersistentIdentifier) throws -> Void

    @State private var displaySnapshot: NoticeSnapshot
    @State private var showRawNotice: Bool
    @State private var reprocessError: String?
    @State private var showingCategoryPicker = false
    @State private var pendingCategorySuggestion: CategorySuggestion?
    @State private var countingCategoryID: String?
    @State private var confirmingCategory = false
    @State private var isHistoryOnly = false
    @State private var activeCategorySuggestion: CategorySuggestion?
    @State private var showingCreditLinkPicker = false
    @State private var showingMovePicker = false
    @State private var quickEntryTarget: QuickEntryTarget?
    @State private var confirmingDelete = false
    @State private var actionError: String?

    init(
        initialSnapshot: NoticeSnapshot,
        calendar: Calendar,
        onReprocess: @escaping @MainActor (PersistentIdentifier) throws -> Void,
        onDelete: @escaping @MainActor (PersistentIdentifier) throws -> Void
    ) {
        self.calendar = calendar
        self.onReprocess = onReprocess
        self.onDelete = onDelete
        _displaySnapshot = State(initialValue: initialSnapshot)
        _showRawNotice = State(initialValue: initialSnapshot.needsReview)
    }

    private var hasRawNotice: Bool {
        !displaySnapshot.isManual
            || !displaySnapshot.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !displaySnapshot.subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !displaySnapshot.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasActionError: Binding<Bool> {
        Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )
    }

    var body: some View {
        List {
            DetailAmountHeader(snapshot: displaySnapshot)

            if displaySnapshot.needsAttention || displaySnapshot.countedByUser {
                DetailAttentionSection(
                    snapshot: displaySnapshot,
                    reprocessError: reprocessError,
                    onReprocess: handleReprocess,
                    onCompleteReview: {
                        quickEntryTarget = QuickEntryTarget(mode: .review(displaySnapshot))
                    },
                    onCountDuplicate: handleCountDuplicate
                )
            }

            DetailInfoSection(
                snapshot: displaySnapshot,
                isHistoryOnly: isHistoryOnly,
                calendar: calendar,
                onPickCategory: {
                    showingCategoryPicker = true
                },
                onPickCreditLink: {
                    showingCreditLinkPicker = true
                },
                onPickMove: {
                    showingMovePicker = true
                }
            )

            if hasRawNotice {
                DetailRawNoticeSection(
                    snapshot: displaySnapshot,
                    isExpanded: $showRawNotice
                )
            }

            Section {
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    Text("Xóa giao dịch")
                        .font(AppFont.rowTitle)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .confirmationDialog(
                    displaySnapshot.isManual ? "Xóa giao dịch này?" : "Xóa thông báo này?",
                    isPresented: $confirmingDelete,
                    titleVisibility: .visible
                ) {
                    Button(displaySnapshot.isManual ? "Xóa giao dịch" : "Xóa thông báo", role: .destructive) {
                        handleDelete()
                    }
                    Button("Hủy", role: .cancel) {}
                } message: {
                    if displaySnapshot.isManual {
                        Text(SheetSync.shared.status != .disconnected
                             ? "Giao dịch này sẽ bị xóa khỏi máy này và cập nhật trong Google Sheet."
                             : "Giao dịch này sẽ bị xóa khỏi máy này.")
                    } else {
                        Text(SheetSync.shared.status != .disconnected
                             ? "Thông báo gốc và kết quả phân tích sẽ bị xóa khỏi máy này và cập nhật trong Google Sheet."
                             : "Thông báo gốc và kết quả phân tích sẽ bị xóa khỏi máy này.")
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
        .clearsBottomBar()
        .navigationTitle("Chi tiết")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if displaySnapshot.isManual && displaySnapshot.transfer == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Sửa") {
                        quickEntryTarget = QuickEntryTarget(mode: .edit(displaySnapshot.id))
                    }
                }
            }
        }
        .sheet(isPresented: $showingCategoryPicker, onDismiss: {
            if countingCategoryID != nil { confirmingCategory = true }
            if let suggestion = pendingCategorySuggestion {
                pendingCategorySuggestion = nil
                activeCategorySuggestion = suggestion
            }
        }) {
            if let direction = displaySnapshot.direction {
                CategoryPickerSheet(
                    direction: direction,
                    selectedID: displaySnapshot.categoryID,
                    onSelect: handleSetCategory
                )
            }
        }
        .sheet(item: $activeCategorySuggestion) { suggestion in
            CategorySuggestionSheet(suggestion: suggestion)
        }
        .sheet(isPresented: $showingCreditLinkPicker) {
            CreditLinkPickerSheet(
                noticeID: displaySnapshot.id,
                selectedCreditID: displaySnapshot.creditID,
                onSelect: handleLinkCredit
            )
        }
        .sheet(isPresented: $showingMovePicker) {
            MovePickerSheet(
                noticeID: displaySnapshot.id,
                calendar: calendar
            )
        }
        .holdsSync(while: confirmingDelete || confirmingCategory)
        .alert("Tính khoản này vào chi tiêu?", isPresented: $confirmingCategory) {
            Button("Chọn danh mục và tính") {
                if let id = countingCategoryID { applyCategory(id) }
                countingCategoryID = nil
            }
            Button("Hủy", role: .cancel) { countingCategoryID = nil }
        } message: {
            Text("Khoản này đang được xem là trùng nên chưa tính. Khi có danh mục, khoản sẽ vào Chi tiêu và có thể trừ vào thẻ.")
        }
        .onLedgerRefresh { refreshLocalSnapshot() }
        .sheet(item: $quickEntryTarget) { target in
            QuickEntrySheet(target: target)
        }
        .alert("Lỗi dữ liệu", isPresented: hasActionError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    @MainActor
    private func handleReprocess() {
        do {
            try onReprocess(displaySnapshot.id)
            reprocessError = nil
        } catch {
            reprocessError = error.localizedDescription
        }
    }

    @MainActor
    private func handleSetCategory(_ categoryID: String?) {
        do {
            if try EntryStore.wouldCountAfterCategory(categoryID, id: displaySnapshot.id, in: context) {
                countingCategoryID = categoryID
                return
            }
        } catch {
            actionError = error.localizedDescription
            return
        }
        applyCategory(categoryID)
    }

    @MainActor
    private func applyCategory(_ categoryID: String?) {
        do {
            try EntryStore.setCategory(categoryID, id: displaySnapshot.id, in: context)
            if categoryID != nil && !displaySnapshot.isManual {
                pendingCategorySuggestion = try? CategoryRuleStore.suggestion(for: displaySnapshot.id, in: context)
            } else {
                pendingCategorySuggestion = nil
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    @MainActor
    private func handleLinkCredit(_ creditID: PersistentIdentifier?) {
        do {
            try CreditStore.link(notice: displaySnapshot.id, to: creditID, in: context)
        } catch {
            actionError = error.localizedDescription
        }
    }

    @MainActor
    private func handleCountDuplicate(_ counted: Bool) {
        do {
            try EntryStore.countDuplicate(id: displaySnapshot.id, counted: counted, in: context)
        } catch {
            actionError = error.localizedDescription
        }
    }

    @MainActor
    private func handleDelete() {
        do {
            try onDelete(displaySnapshot.id)
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }

    @MainActor
    private func refreshLocalSnapshot() {
        do {
            guard let record = try NoticeSnapshotQueries.fetchRecord(id: displaySnapshot.id, in: context) else {
                dismiss()
                return
            }
            displaySnapshot = NoticeSnapshot(record)
            isHistoryOnly = record.isHistoryOnly
        } catch { return }
    }
}

private struct DetailAmountHeader: View {
    let snapshot: NoticeSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let amount = snapshot.amount, let direction = snapshot.direction {
                if let transferCaption = CreditFormat.transferCaption(for: snapshot) {
                    AmountText(
                        value: LedgerFormat.signedAmount(amount, direction: direction),
                        smallerCurrency: true
                    )
                    .font(AppFont.hero)
                    .foregroundStyle(.primary)

                    CategoryIcon(
                        categoryID: nil,
                        symbol: "arrow.left.arrow.right",
                        caption: transferCaption,
                        placement: .beside,
                        size: 20,
                        captionFont: AppFont.label,
                        captionColor: LedgerColors.secondaryText
                    )
                } else {
                    AmountText(
                        value: LedgerFormat.signedAmount(amount, direction: direction),
                        smallerCurrency: true
                    )
                    .font(AppFont.hero)
                    .foregroundStyle(direction == .incoming ? LedgerColors.moneyIn : LedgerColors.moneyOut)

                    Text(direction == .incoming ? "Tiền vào" : "Tiền ra")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                }
            } else {
                Text("Chưa đọc được số tiền")
                    .font(AppFont.heading)
                    .foregroundStyle(.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 14, trailing: 20))
        .listRowSeparatorTint(LedgerColors.separator)
        .listRowBackground(LedgerColors.canvas)
    }
}

private struct DetailAttentionSection: View {
    let snapshot: NoticeSnapshot
    let reprocessError: String?
    let onReprocess: @MainActor () -> Void
    let onCompleteReview: () -> Void
    let onCountDuplicate: @MainActor (Bool) -> Void
    @State private var confirmingCount = false

    var body: some View {
        Section {
            if !snapshot.processed {
                AttentionMessageRow(
                    symbol: "exclamationmark.circle",
                    color: LedgerColors.attention,
                    title: "Đã lưu thông báo gốc, chưa phân tích xong.",
                    detail: nil
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

                actionRow("Phân tích lại", symbol: "arrow.clockwise", action: onReprocess)

                if let reprocessError {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                            .symbolVariant(.none)
                            .accessibilityHidden(true)
                        Text(verbatim: reprocessError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.moneyOut)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                }
            }

            if let reason = snapshot.reviewReason {
                AttentionMessageRow(
                    symbol: "exclamationmark.circle",
                    color: LedgerColors.attention,
                    title: reason,
                    detail: "Thông báo gốc vẫn được lưu đầy đủ."
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            if snapshot.needsReview {
                actionRow("Nhập số tiền", symbol: "pencil", action: onCompleteReview)
            }

            if snapshot.possibleDuplicate {
                let fromMoMo = !snapshot.isManual && !snapshot.matchesEntry && snapshot.sourceName == BankSource.momo.profile.name
                let topUp = fromMoMo && snapshot.direction == .incoming
                AttentionMessageRow(
                    symbol: "doc.on.doc",
                    color: LedgerColors.secondaryText,
                    title: topUp ? "Nạp tiền từ Techcombank" : (fromMoMo ? "Đã tính theo thông báo Techcombank" : "Có thể trùng"),
                    detail: topUp
                        ? "Ứng dụng chỉ tính khoản nạp theo thông báo Techcombank. Nếu thiếu thông báo đó, bạn có thể chọn Tính giao dịch này."
                        : "Nếu đây là giao dịch riêng, chọn Tính giao dịch này để tính vào tổng."
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

                if let amount = snapshot.amount, let direction = snapshot.direction {
                    actionRow("Tính giao dịch này", symbol: "plus.circle") {
                        confirmingCount = true
                    }
                    .holdsSync(while: confirmingCount)
                    .confirmationDialog(
                        "Tính giao dịch này?",
                        isPresented: $confirmingCount,
                        titleVisibility: .visible
                    ) {
                        Button("Tính giao dịch này") { onCountDuplicate(true) }
                        Button("Hủy", role: .cancel) {}
                    } message: {
                        let value = LedgerFormat.signedAmount(amount, direction: direction)
                        Text("Khoản \(value) sẽ được tính riêng và có thể làm thay đổi số dư thẻ. Nếu trùng, bạn sẽ tính khoản này hai lần.")
                    }
                }
            } else if snapshot.countedByUser {
                actionRow("Không tính giao dịch này", symbol: "minus.circle") {
                    onCountDuplicate(false)
                }
            }
        }
    }

    private func actionRow(_ title: String, symbol: String, action: @escaping @MainActor () -> Void) -> some View {
        Button {
            action()
        } label: {
            Label(title, systemImage: symbol)
                .symbolVariant(.none)
                .labelStyle(.titleAndIcon)
        }
        .font(AppFont.strong)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
        .listRowSeparatorTint(LedgerColors.separator)
        .listRowBackground(LedgerColors.canvas)
    }
}

private struct AttentionMessageRow: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .symbolVariant(.none)
                .font(AppFont.body)
                .foregroundStyle(color)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                if let detail {
                    Text(detail)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct DetailInfoSection: View {
    @ScaledMetric(relativeTo: .body) private var categoryIconSize: CGFloat = 22
    let snapshot: NoticeSnapshot
    let isHistoryOnly: Bool
    let calendar: Calendar
    let onPickCategory: () -> Void
    let onPickCreditLink: () -> Void
    let onPickMove: () -> Void

    private var canLinkBankNotice: Bool {
        !snapshot.isManual && snapshot.isParsed && !snapshot.needsReview
    }

    private var canManageMove: Bool {
        canLinkBankNotice
            && snapshot.creditID == nil
            && (!snapshot.possibleDuplicate || snapshot.transfer == .betweenCards)
            && (snapshot.transfer == nil || snapshot.transfer == .betweenCards)
    }

    private var moveRowValue: String {
        guard snapshot.transfer == .betweenCards else { return "Không" }
        if snapshot.joined { return "Đã ghép" }
        if let otherCardName = snapshot.otherCardName, !otherCardName.isEmpty {
            return otherCardName
        }
        return Transfer.betweenCards.rawValue
    }

    var body: some View {
        Section {
            if snapshot.direction != nil && snapshot.transfer == nil {
                let displayCategory = (snapshot.categoryName?.isEmpty == false)
                    ? snapshot.categoryName
                    : nil
                Button(action: onPickCategory) {
                    LabeledContent {
                        HStack(spacing: 6) {
                            CategoryIcon(
                                categoryID: displayCategory == nil ? nil : snapshot.categoryID,
                                caption: displayCategory ?? "Chưa phân loại",
                                placement: .beside,
                                size: categoryIconSize,
                                captionFont: AppFont.body,
                                captionColor: displayCategory == nil ? LedgerColors.secondaryText : .primary
                            )
                            Image(systemName: "chevron.right")
                                .symbolVariant(.none)
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .accessibilityHidden(true)
                        }
                    } label: {
                        Text("Danh mục")
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.secondaryText)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Chạm để chọn hoặc bỏ danh mục")
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            if canLinkBankNotice && snapshot.transfer != .betweenCards {
                let linkedText = CreditFormat.transferCaption(for: snapshot)
                    ?? snapshot.creditName
                    ?? "Không"
                Button(action: onPickCreditLink) {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Text(verbatim: linkedText)
                                .font(AppFont.body)
                                .foregroundStyle(snapshot.creditID == nil ? LedgerColors.secondaryText : .primary)
                            Image(systemName: "chevron.right")
                                .symbolVariant(.none)
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .accessibilityHidden(true)
                        }
                    } label: {
                        Text("Khoản tín dụng")
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.secondaryText)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Khoản tín dụng: \(linkedText)")
                .accessibilityHint("Chạm để gắn hoặc bỏ gắn khoản tín dụng")
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            } else if snapshot.transfer != .betweenCards,
                      let transferCaption = CreditFormat.transferCaption(for: snapshot) {
                infoRow(label: "Khoản tín dụng", value: transferCaption)
            } else if let creditName = snapshot.creditName, !creditName.isEmpty {
                infoRow(label: "Thẻ tín dụng", value: creditName)
            }

            if canManageMove {
                let isMove = snapshot.transfer == .betweenCards
                Button(action: onPickMove) {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Text(verbatim: moveRowValue)
                                .font(AppFont.body)
                                .foregroundStyle(isMove ? .primary : LedgerColors.secondaryText)
                                .valueAlignment()
                            Image(systemName: "chevron.right")
                                .symbolVariant(.none)
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .accessibilityHidden(true)
                        }
                    } label: {
                        Text("Chuyển giữa các thẻ")
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.secondaryText)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Chuyển giữa các thẻ: \(moveRowValue)")
                .accessibilityHint("Chạm để đánh dấu hoặc bỏ đánh dấu chuyển giữa các thẻ")
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            if isHistoryOnly {
                infoRow(label: "Thẻ", value: "Chỉ bổ sung lịch sử, không đổi số dư")
            }

            if !snapshot.sourceName.isEmpty {
                let isWallet = snapshot.sourceName == BankSource.momo.profile.name
                infoRow(label: snapshot.isManual || isWallet ? "Nguồn" : "Ngân hàng", value: snapshot.sourceName)
            }

            if snapshot.isManual && snapshot.transfer == .betweenCards {
                if let cardName = snapshot.cardName, !cardName.isEmpty {
                    infoRow(label: "Từ thẻ", value: cardName)
                }
                if let otherCardName = snapshot.otherCardName, !otherCardName.isEmpty {
                    infoRow(label: "Đến thẻ", value: otherCardName)
                }
            } else if let cardName = snapshot.cardName, !cardName.isEmpty {
                infoRow(label: "Thẻ ví", value: cardName)
            }

            infoRow(label: "Thời gian", value: LedgerFormat.detailDateTime(snapshot.receivedAt, calendar: calendar))

            if let last4 = snapshot.accountLast4, !last4.isEmpty {
                infoRow(label: "Tài khoản", value: "•••• \(last4)")
            }

            if let balance = snapshot.balance {
                let amount = AmountText(value: LedgerFormat.netPlainAmount(balance))
                    .font(AppFont.body)
                    .foregroundStyle(.primary)
                ViewThatFits(in: .horizontal) {
                    LabeledContent {
                        amount
                    } label: {
                        Text("Số dư sau giao dịch")
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.secondaryText)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Số dư sau giao dịch")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                        amount
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(LedgerFormat.spoken("Số dư sau giao dịch, \(LedgerFormat.balanceAmount(balance))"))
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }

            if let memo = snapshot.trimmedMemo.map(LedgerFormat.displayNote) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nội dung")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                    Text(verbatim: memo)
                        .accessibilityLabel(LedgerFormat.spoken(memo))
                        .font(AppFont.body)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 2)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }
        } header: {
            Text("Thông tin")
                .font(AppFont.sectionHeading)
                .foregroundStyle(.primary)
                .textCase(nil)
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
                .font(AppFont.body)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .valueAlignment()
        } label: {
            Text(verbatim: label)
                .font(AppFont.body)
                .foregroundStyle(LedgerColors.secondaryText)
        }
        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
        .listRowSeparatorTint(LedgerColors.separator)
        .listRowBackground(LedgerColors.canvas)
    }
}

private struct DetailRawNoticeSection: View {
    let snapshot: NoticeSnapshot
    @Binding var isExpanded: Bool

    var body: some View {
        Section {
            DisclosureGroup("Thông báo gốc", isExpanded: $isExpanded) {
                if LedgerFormat.hidesAmounts {
                    Text(LedgerFormat.hiddenRawNoticeText)
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                } else {
                    RawNoticeField(label: "Tiêu đề", value: snapshot.title)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                    RawNoticeField(label: "Phụ đề", value: snapshot.subtitle)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                    RawNoticeField(label: "Nội dung", value: snapshot.body)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                }
            }
            .font(AppFont.rowTitle)
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }
}

private struct RawNoticeField: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            Text(verbatim: value.isEmpty ? "(Trống)" : value)
                .font(AppFont.body)
                .foregroundStyle(value.isEmpty ? LedgerColors.secondaryText : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}
