import CashCore
import Foundation
import SwiftData

@Model
final class StoredSyncBase {
    var kind: String
    var id: String
    var body: Data

    init(_ record: SyncRecord, body: Data) {
        kind = record.kind.rawValue
        id = record.id
        self.body = body
    }

    var key: SyncKey { SyncKey(kind: SyncKind(rawValue: kind), id: id) }
}

extension StoredSyncBase {
    // Older peers kept these records in the base but never materialised them.
    // Once imported, an absent opening really does mean the user removed it.
    static let historyMarker = "local.assetHistory"

    @MainActor static func markHistory(in context: ModelContext) throws {
        let kind = historyMarker
        let query = FetchDescriptor<StoredSyncBase>(predicate: #Predicate { $0.kind == kind })
        if try context.fetchCount(query) == 0 {
            let marker = SyncRecord(kind: SyncKind(rawValue: kind), id: "1", fields: [:])
            context.insert(StoredSyncBase(marker, body: try marker.encoded()))
        }
    }
}

@Model
final class StoredSyncState {
    var epoch: String?
    var starting: String?
    var cursor = 0
    var uploadIDs: [String] = []
    var visiblePending = false
    var startID: String?
    var message: String?
    var lastSuccess: Date?
    var version: Int?
    var failure: String?
    var history = false
    var again = false

    init() {}

    func appendMessage(_ line: String) {
        var lines = message?.components(separatedBy: "\n") ?? []
        guard !lines.contains(line) else { return }
        lines.append(line)
        message = lines.joined(separator: "\n")
    }

    @MainActor static func read(in context: ModelContext) throws -> StoredSyncState? {
        let rows = try context.fetch(FetchDescriptor<StoredSyncState>())
        guard rows.count <= 1 else { throw SyncError.invalidRecord }
        return rows.first
    }

    @MainActor static func clear(in context: ModelContext) throws {
        for row in try context.fetch(FetchDescriptor<StoredSyncBase>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<StoredSyncState>()) { context.delete(row) }
    }
}

private protocol FieldValue {
    var value: SyncValue { get }
    static func read(_ value: SyncValue) throws -> Self
}

extension String: FieldValue {
    fileprivate var value: SyncValue { .string(self) }
    fileprivate static func read(_ value: SyncValue) throws -> Self {
        guard case .string(let s) = value else { throw SyncError.invalidRecord }
        return s
    }
}

extension Int64: FieldValue {
    fileprivate var value: SyncValue { .integer(self) }
    fileprivate static func read(_ value: SyncValue) throws -> Self {
        guard case .integer(let n) = value else { throw SyncError.invalidRecord }
        return n
    }
}

extension Int: FieldValue {
    fileprivate var value: SyncValue { .integer(Int64(self)) }
    fileprivate static func read(_ value: SyncValue) throws -> Self {
        guard let n = try Int(exactly: Int64.read(value)) else { throw SyncError.invalidRecord }
        return n
    }
}

extension Bool: FieldValue {
    fileprivate var value: SyncValue { .bool(self) }
    fileprivate static func read(_ value: SyncValue) throws -> Self {
        guard case .bool(let b) = value else { throw SyncError.invalidRecord }
        return b
    }
}

extension Date: FieldValue {
    fileprivate var value: SyncValue { .date(self) }
    fileprivate static func read(_ value: SyncValue) throws -> Self {
        guard let date = value.dateValue else { throw SyncError.invalidRecord }
        return date
    }
}

extension Data: FieldValue {
    fileprivate var value: SyncValue { .data(self) }
    fileprivate static func read(_ value: SyncValue) throws -> Self {
        guard let data = value.dataValue else { throw SyncError.invalidRecord }
        return data
    }
}

extension Optional: FieldValue where Wrapped: FieldValue {
    fileprivate var value: SyncValue { self?.value ?? .null }
    fileprivate static func read(_ value: SyncValue) throws -> Self {
        if value == .null { return nil }
        return try Wrapped.read(value)
    }
}

extension Array: FieldValue where Element: FieldValue {
    fileprivate var value: SyncValue { .array(map(\.value)) }
    fileprivate static func read(_ value: SyncValue) throws -> Self {
        guard case .array(let items) = value else { throw SyncError.invalidRecord }
        return try items.map(Element.read)
    }
}

private struct Field<T> {
    let name: String
    let get: (T) -> SyncValue
    let set: (T, SyncValue) throws -> Void

    init<V: FieldValue>(_ name: String, _ path: ReferenceWritableKeyPath<T, V>) {
        self.name = name
        get = { $0[keyPath: path].value }
        set = { $0[keyPath: path] = try V.read($1) }
    }

    init<U>(_ name: String, _ path: ReferenceWritableKeyPath<T, U?>,
            id: @escaping (U) -> String?, find: @escaping (String) -> U?) {
        self.name = name
        get = { $0[keyPath: path].flatMap(id).value }
        set = { $0[keyPath: path] = try Optional<String>.read($1).flatMap(find) }
    }
}

@MainActor
final class SyncRecords {
    private let context: ModelContext
    private(set) var local = [SyncRecord]()
    private var writers = [SyncKind: (SyncChange) throws -> Void]()
    private final class Links {
        var assets = [String: StoredAsset]()
        var credits = [String: StoredCredit]()
    }

    init(_ context: ModelContext) throws {
        self.context = context
        let links = Links()
        try register(StoredCategory.self, .category, id: { $0.key }, other: ["key"], make: {
            StoredCategory(SpendingCategory(id: $0, name: "", direction: .outgoing, symbol: "tag"))
        }, fields: [.init("name", \.name), .init("direction", \.direction)])

        try register(StoredAsset.self, .asset, id: { $0.syncKey }, other: ["syncKey", "entries", "otherEntries", "preferences"],
                     make: { id in
            let row = StoredAsset(name: "", colorIndex: 0, sortOrder: 0)
            row.syncKey = id
            return row
        }, fields: [
            .init("name", \.name), .init("isAutomatic", \.isAutomatic), .init("walletRole", \.walletRole),
            .init("amount", \.amount), .init("updatedAt", \.updatedAt), .init("holdingsData", \.holdingsData),
            .init("holdingsUpdatedAt", \.holdingsUpdatedAt), .init("usesGoldTrades", \.usesGoldTrades),
            .init("colorIndex", \.colorIndex), .init("sortOrder", \.sortOrder)
        ], index: { links.assets[$0] = $1 }, removing: {
            try RecurringStore.deletingCard(.asset($0.persistentModelID), in: context)
            try AssetPerformanceStore.deleteHistory(of: $0, in: context)
            for row in $0.entries ?? [] { row.card = nil }
            for row in $0.otherEntries ?? [] { row.otherCard = nil }
        })

        try register(StoredCredit.self, .credit, id: { $0.reminderID }, other: ["reminderID", "entries"], make: { id in
            let row = StoredCredit(kind: .loan, name: "", colorIndex: 0, now: Date())
            row.reminderID = id
            return row
        }, fields: [
            .init("rawKind", \.rawKind), .init("name", \.name), .init("typed", \.typed), .init("billed", \.billed),
            .init("typedAt", \.typedAt), .init("createdAt", \.createdAt), .init("updatedAt", \.updatedAt),
            .init("dueDateKey", \.dueDateKey), .init("dueDay", \.dueDay), .init("statementDay", \.statementDay),
            .init("settledStatement", \.settledStatement), .init("limit", \.limit),
            .init("installment", \.installment), .init("planData", \.planData),
            .init("paymentsAreSpending", \.paymentsAreSpending), .init("spendingCategoryID", \.spendingCategoryID),
            .init("note", \.note), .init("remindersOn", \.remindersOn), .init("reminderDays", \.reminderDays),
            .init("hour", \.hour), .init("minute", \.minute), .init("colorIndex", \.colorIndex)
        ], index: { links.credits[$0] = $1 }, removing: {
            try RecurringStore.deletingCard(.credit($0.persistentModelID), in: context)
            try PostingSession.stage(.removeCredit($0.reminderID), in: context)
        })

        try register(StoredNotice.self, .notice, id: { $0.syncID }, other: ["syncID"], make: { id in
            let row = StoredNotice(manualAt: Date())
            row.syncID = id
            return row
        }, fields: [
            .init("source", \.source), .init("title", \.title), .init("subtitle", \.subtitle), .init("body", \.body),
            .init("receivedAt", \.receivedAt), .init("arrivedAt", \.arrivedAt),
            .init("templateVersion", \.templateVersion), .init("missingTemplate", \.missingTemplate),
            .init("processed", \.processed), .init("direction", \.direction), .init("amount", \.amount),
            .init("balance", \.balance), .init("accountLast4", \.accountLast4), .init("memo", \.memo),
            .init("reviewReason", \.reviewReason), .init("possibleDuplicate", \.possibleDuplicate),
            .init("repeatGroup", \.repeatGroup), .init("countedByUser", \.countedByUser),
            .init("matchesEntry", \.matchesEntry), .init("categoryID", \.categoryID),
            .init("categoryName", \.categoryName), .init("enteredAt", \.enteredAt), .init("coveredAt", \.coveredAt),
            .init("card", \.card, id: { $0.syncKey }, find: { links.assets[$0] }),
            .init("otherCard", \.otherCard, id: { $0.syncKey }, find: { links.assets[$0] }),
            .init("otherEnteredAt", \.otherEnteredAt), .init("joinID", \.joinID), .init("cardDelta", \.cardDelta),
            .init("credit", \.credit, id: { $0.reminderID }, find: { links.credits[$0] }),
            .init("isDetachedCardEntry", \.isDetachedCardEntry), .init("creditAt", \.creditAt),
            .init("isCreditOpening", \.isCreditOpening), .init("transferKind", \.transferKind),
            .init("isManual", \.isManual), .init("isHistoryOnly", \.isHistoryOnly)
        ], removing: { row in
            if let id = row.syncID { context.insert(PendingSheetDeletion(id)) }
        })

        try register(StoredCategoryRule.self, .rule, id: { $0.key }, other: ["key"], make: {
            StoredCategoryRule(CategoryRule(id: $0, words: [], source: "", direction: .outgoing, categoryID: ""))
        }, fields: [.init("words", \.words), .init("source", \.source), .init("direction", \.direction),
                    .init("categoryID", \.categoryID)])

        try register(StoredBudget.self, .budget, id: { $0.categoryID ?? "total" }, other: ["warnedMonth", "nearLimits", "overLimits"],
                     make: { _ in StoredBudget(categoryID: nil) },
                     fields: [.init("limit", \.limit), .init("categoryID", \.categoryID)])

        try register(StoredRecurring.self, .recurring, id: { $0.key }, other: ["key"], make: { id in
            let row = StoredRecurring()
            row.key = id
            return row
        }, fields: [
            .init("content", \.content), .init("amount", \.amount), .init("direction", \.direction),
            .init("categoryID", \.categoryID), .init("day", \.day), .init("everyMonths", \.everyMonths),
            .init("startKey", \.startKey), .init("endKey", \.endKey), .init("handled", \.handled),
            .init("asset", \.asset, id: { $0.syncKey }, find: { links.assets[$0] }),
            .init("credit", \.credit, id: { $0.reminderID }, find: { links.credits[$0] })
        ])

        try register(StoredGoldTrade.self, .gold, id: { $0.syncID }, other: ["syncID"], make: Self.goldRow,
                     fields: Self.goldFields, removing: { context.insert(PendingGoldDeletion($0.syncID)) })

        try register(StoredIgnoredGap.self, .gap, id: { $0.key + "|" + ($0.entryID ?? "") }, other: [],
                     make: { _ in StoredIgnoredGap("") }, fields: [.init("key", \.key), .init("entryID", \.entryID)])

        let calendar = LedgerFormat.vietnamCalendar
        let today = calendar.startOfDay(for: Date())
        try register(DailyTotal.self, .day, id: { String(Credit.dayKey($0.day, calendar: calendar)) }, other: ["day"], make: { id in
            guard let n = Int(id), let day = Credit.date(forDay: n, calendar: calendar), day < today else {
                throw SyncError.invalidRecord
            }
            return DailyTotal(day: day, totals: CreditTotals(debts: 0, lent: 0, assets: 0))
        }, fields: [.init("assets", \.assets), .init("debts", \.debts),
                    .init("lent", \.lent), .init("overpaid", \.overpaid)], include: { $0.day < today })

        try register(StoredAssetFlow.self, .assetFlow, id: { row in
            guard UUID(uuidString: row.key) != nil, !row.assetKey.isEmpty, row.amount != 0,
                  (-Portfolio.maximumAmount...Portfolio.maximumAmount).contains(row.amount),
                  !row.isPurchase || row.isOpening,
                  !row.isOpening || (row.amount > 0 && row.key == StoredAssetFlow.openingKey(row.assetKey))
            else { return nil }
            return row.key
        }, other: ["key"], make: { id in
            StoredAssetFlow(key: id, assetKey: "", date: today, amount: 0)
        }, fields: [.init("assetKey", \.assetKey), .init("date", \.date), .init("amount", \.amount),
                    .init("before", \.before), .init("isOpening", \.isOpening), .init("isPurchase", \.isPurchase)])

        try register(StoredAssetDay.self, .assetDay, id: { row in
            guard !row.assetKey.isEmpty, row.day < today, row.day == calendar.startOfDay(for: row.day) else { return nil }
            return row.assetKey + "|" + String(Credit.dayKey(row.day, calendar: calendar))
        }, other: [], make: { _ in
            StoredAssetDay(assetKey: "", day: today, value: 0)
        }, fields: [.init("assetKey", \.assetKey), .init("day", \.day), .init("value", \.value),
                    .init("holdingsData", \.holdingsData), .init("readAt", \.readAt)], include: { $0.day < today })

        try register(StoredSummaryPreference.self, .summary, id: { _ in "summary" }, other: [], make: { _ in StoredSummaryPreference() },
                     fields: [.init("enabled", \.enabled)])
    }

    static func importLegacyHistory(for assets: [StoredAsset], in context: ModelContext) throws {
        let marker = StoredSyncBase.historyMarker
        guard try context.fetchCount(FetchDescriptor<StoredSyncBase>(predicate: #Predicate { $0.kind == marker })) == 0
        else { return }
        let flow = SyncKind.assetFlow.rawValue, day = SyncKind.assetDay.rawValue
        let rows = try context.fetch(FetchDescriptor<StoredSyncBase>(predicate: #Predicate {
            $0.kind == flow || $0.kind == day
        }))
        guard !rows.isEmpty else { return }
        let keys = Set(assets.compactMap(\.syncKey))
        let records = try SyncRecords(context)
        for row in rows {
            let record = try SyncRecord(decoding: row.body)
            guard record.key == row.key, case .string(let key)? = record.fields["assetKey"],
                  let write = records.writers[record.kind] else { throw SyncError.invalidRecord }
            if keys.contains(key) { try write(.upsert(record)) }
        }
        try StoredSyncBase.markHistory(in: context)
    }

    private static let goldFields: [Field<StoredGoldTrade>] = [
        .init("entryOrder", \.entryOrder), .init("isBuy", \.isBuy), .init("code", \.code),
        .init("quantity", \.quantity), .init("pricePerChi", \.pricePerChi), .init("date", \.date), .init("note", \.note)
    ]

    private static func goldRow(_ id: String) -> StoredGoldTrade {
        StoredGoldTrade(GoldTrade(id: id, isBuy: true, kind: .sjc, chi: 0, pricePerChi: 0,
                                  date: Date(), order: 0, note: ""))
    }

    private static func fill<T>(_ row: T, from record: SyncRecord, fields: [Field<T>]) throws {
        for field in fields {
            if record.fields[field.name] == nil,
               (record.kind == .credit && field.name == "billed") ||
               (record.kind == .asset && field.name == "holdingsUpdatedAt") {
                try field.set(row, .null)
                continue
            }
            guard let value = record.fields[field.name] else { throw SyncError.invalidRecord }
            try field.set(row, value)
        }
    }

    private func register<T: PersistentModel>(_ model: T.Type, _ kind: SyncKind, id: @escaping (T) -> String?, other: [String],
        make: @escaping (String) throws -> T, fields: [Field<T>], include: (T) -> Bool = { _ in true },
        index: @escaping (String, T) -> Void = { _, _ in }, removing: @escaping (T) throws -> Void = { _ in }) throws {
        // Every persistent property must be mapped or explicitly accounted for.
        let properties = fields.map(\.name) + other
        let name = Schema.entityName(for: T.self)
        guard let entity = context.container.schema.entities.first(where: { $0.name == name }),
              Set(properties).count == properties.count,
              Set(entity.attributes.map(\.name)).union(entity.relationships.map(\.name)) == Set(properties)
        else { throw SyncError.invalidRecord }
        var rows = [String: T]()
        for row in try context.fetch(FetchDescriptor<T>()) where include(row) {
            guard let key = id(row) else { throw SyncError.invalidRecord }
            guard rows.updateValue(row, forKey: key) == nil else { throw SyncError.duplicate(.init(kind: kind, id: key)) }
            index(key, row)
            var values = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.get(row)) })
            if kind == .credit, values["billed"] == .null { values["billed"] = nil }
            if kind == .asset, values["holdingsUpdatedAt"] == .null { values["holdingsUpdatedAt"] = nil }
            local.append(SyncRecord(kind: kind, id: key, fields: values))
        }
        writers[kind] = { [context] change in
            let key = change.key.id
            if let record = change.record {
                let row = try rows[key] ?? make(key)
                if rows[key] == nil { context.insert(row) }
                try Self.fill(row, from: record, fields: fields)
                guard id(row) == key else { throw SyncError.invalidRecord }
                index(key, row)
            } else if let row = rows[key], !row.isDeleted {
                try removing(row)
                context.delete(row)
            }
        }
    }

    private static func trade(_ record: SyncRecord) throws -> GoldTrade {
        let row = goldRow(record.id)
        try fill(row, from: record, fields: goldFields)
        return try row.trade()
    }

    private func goldFallback(_ plan: SyncMerge, state: StoredSyncState) throws -> [SyncChange]? {
        let outgoing = plan.upload.filter { $0.key.kind == .gold }
        let sheet = plan.base.filter { $0.kind == .gold }
        var proposed = Dictionary(uniqueKeysWithValues: sheet.map { ($0.key, $0) })
        for change in outgoing { proposed[change.key] = change.record }
        do {
            _ = try GoldTrades.ledger(proposed.values.map(Self.trade), prices: [:])
            return nil
        } catch GoldTradeError.oversold {
            _ = try GoldTrades.ledger(sheet.map(Self.trade), prices: [:])
            let dropped = try outgoing.map { change -> String in
                guard let record = change.record ?? sheet.first(where: { $0.key == change.key }) else {
                    throw SyncError.invalidRecord
                }
                let trade = try Self.trade(record)
                let day = Prices.calendar.dateComponents([.day, .month, .year], from: trade.date)
                let action = change.record == nil ? "xóa" : trade.isBuy ? "mua" : "bán"
                let kind = trade.kind == .sjc ? "SJC" : "nhẫn 9999"
                return "\(day.day ?? 0)/\(day.month ?? 0)/\(day.year ?? 0) \(action) \(trade.chi) chỉ \(kind)"
            }
            let message = "Đã giữ sổ vàng trên Google Sheet vì số bán vượt số đang có. Thay đổi bị bỏ qua: "
                + dropped.joined(separator: ", ") + "."
            state.appendMessage(message)
            return try SyncMerge.join(local: local.filter { $0.kind == .gold }, remote: sheet.map(SyncChange.upsert)).apply
        }
    }

    func apply(_ plan: SyncMerge, prior: [SyncRecord], state: StoredSyncState) throws {
        var changes = plan.apply
        if let fallback = try goldFallback(plan, state: state) {
            changes.removeAll { $0.key.kind == .gold }
            changes += fallback
        }
        // A join or a discarded local gold deletion can bring back a previously removed ID.
        let live = Set(changes.compactMap { $0.record?.key })
        for row in try context.fetch(FetchDescriptor<PendingSheetDeletion>())
            where live.contains(SyncKey(kind: .notice, id: row.syncID)) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<PendingGoldDeletion>())
            where live.contains(SyncKey(kind: .gold, id: row.syncID)) { context.delete(row) }
        let checkBalance = plan.needsRebuild || changes.contains {
            $0.key.kind == .asset || $0.key.kind == .notice || ($0.key.kind == .credit && $0.record == nil)
        }
        let negative = checkBalance ? try negativeCards().map(\.syncKey) : []
        // Removing a credit rematches bank notices. Discard obsolete entries first.
        let deletions = changes.filter { $0.record == nil }
        let ordered = changes.filter { $0.record != nil }
            + deletions.filter { $0.key.kind == .notice }
            + deletions.filter { $0.key.kind != .notice }
        for change in ordered {
            guard let write = writers[change.key.kind] else { throw SyncError.invalidRecord }
            try write(change)
        }
        try detachDeletedCredits(changes, prior: prior)
        try reconcileCards(state: state)
        if plan.needsRebuild {
            try flagConcurrentEntries(prior: prior, sheet: plan.base)
            try PostingSession.stage(.rebuild, in: context)
        }
        try cleanCategories()
        if checkBalance {
            for card in try negativeCards() where !negative.contains(card.syncKey) {
                state.appendMessage("Sau khi gộp hai máy, thẻ \(card.name) bị trừ quá số đang có. Hãy kiểm tra số dư của thẻ này.")
            }
        }
    }

    private func negativeCards() throws -> [StoredAsset] {
        let bank = try AssetStore.bankBalance(in: context)
        return try context.fetch(FetchDescriptor<StoredAsset>()).filter {
            $0.selectableForEntry && $0.wallet(bank: bank).isNegative
        }
    }

    // A credit deleted here has no SwiftData relationship left to pass to removeCredit.
    private func detachDeletedCredits(_ changes: [SyncChange], prior: [SyncRecord]) throws {
        guard changes.contains(where: { $0.key.kind == .notice && $0.record != nil }) else { return }
        let current = Set(local.lazy.filter { $0.kind == .credit }.map(\.id))
        let deleted = prior.filter { $0.kind == .credit && !current.contains($0.id) }
        guard !deleted.isEmpty else { return }
        var links = [String: Money.Link]()
        for change in changes where change.key.kind == .notice {
            guard case .string(let id)? = change.record?.fields["credit"],
                  let old = deleted.first(where: { $0.id == id }) else { continue }
            guard case .string(let raw)? = old.fields["rawKind"], let kind = CreditKind(rawValue: raw)
            else { throw SyncError.invalidRecord }
            links[change.key.id] = Money.Link(id, kind: kind)
        }
        guard !links.isEmpty else { return }
        var session = try PostingSession(in: context, removedCredits: links)
        for id in Set(links.values.map(\.id)).sorted() { try session.propose(.removeCredit(id)) }
        session.apply(in: context)
    }

    private func cleanCategories() throws {
        let categories = try context.fetch(FetchDescriptor<StoredCategory>())
        let valid = Set(categories.map(\.key)).union(Categories.builtIn.map(\.id))
        func missing(_ id: String?) -> Bool { id.map { !valid.contains($0) } ?? false }
        for row in try context.fetch(FetchDescriptor<StoredNotice>()) where missing(row.categoryID) {
            row.categoryID = nil
            row.categoryName = nil
        }
        for row in try context.fetch(FetchDescriptor<StoredCredit>()) where missing(row.spendingCategoryID) {
            row.spendingCategoryID = nil
        }
        for row in try context.fetch(FetchDescriptor<StoredRecurring>()) where missing(row.categoryID) {
            row.categoryID = nil
        }
        for row in try context.fetch(FetchDescriptor<StoredBudget>()) where missing(row.categoryID) {
            context.delete(row)
        }
        for row in try context.fetch(FetchDescriptor<StoredCategoryRule>()) where missing(row.categoryID) {
            context.delete(row)
        }
    }

    private func reconcileCards(state: StoredSyncState) throws {
        let assets = try context.fetch(FetchDescriptor<StoredAsset>())
            .sorted { ($0.syncKey ?? "") < ($1.syncKey ?? "") }
        for card in assets where card.role == .cash && !card.selectableForEntry {
            card.walletRole = ""
            state.appendMessage("Thẻ \(card.name) đang lưu số lượng nên không nhận thông báo MoMo.")
        }
        let cards = assets.filter(\.usesGoldTrades)
        if cards.isEmpty, try context.fetchCount(FetchDescriptor<StoredGoldTrade>()) > 0 {
            try GoldTradeStore.linkCard(in: context)
        }
        for row in cards.dropFirst() {
            if (row.entries ?? []).isEmpty && (row.otherEntries ?? []).isEmpty {
                try RecurringStore.deletingCard(.asset(row.persistentModelID), in: context)
                try AssetPerformanceStore.deleteHistory(of: row, in: context)
                context.delete(row)
            } else {
                row.usesGoldTrades = false
                row.holdingsData = nil
                row.holdingsUpdatedAt = nil
                row.amount = 0
            }
        }
    }

    // Posting matches bank notifications. Compare new manual purchases and credit movements across devices.
    private func flagConcurrentEntries(prior: [SyncRecord], sheet: [SyncRecord]) throws {
        func ids(_ records: [SyncRecord]) -> Set<String> {
            Set(records.filter { $0.kind == .notice }.map(\.id))
        }
        let old = ids(prior), here = ids(local), there = ids(sheet)
        let mine = here.subtracting(old).subtracting(there)
        let theirs = there.subtracting(old).subtracting(here)
        guard !mine.isEmpty, !theirs.isEmpty else { return }
        func movement(_ row: StoredNotice) -> String? {
            // A loan repayment recorded as spending has no transfer label.
            if row.credit?.kind == .loan, row.direction == Direction.outgoing.rawValue {
                return Transfer.payDebt.rawValue
            }
            return row.transferKind
        }
        let purchases = try context.fetch(FetchDescriptor<StoredNotice>()).filter {
            $0.isManual && !$0.isHistoryOnly && !$0.countedByUser && !$0.possibleDuplicate &&
            $0.amount != nil && ($0.credit != nil || ($0.transferKind == nil && $0.direction == Direction.outgoing.rawValue))
        }.sorted {
            if $0.receivedAt != $1.receivedAt { return $0.receivedAt < $1.receivedAt }
            return ($0.syncID ?? "") < ($1.syncID ?? "")
        }
        var candidates = Dictionary(grouping: purchases.filter { theirs.contains($0.syncID ?? "") }, by: \.amount)
        for row in purchases where mine.contains(row.syncID ?? "") {
            if let match = candidates[row.amount]?.firstIndex(where: {
                $0.direction == row.direction && movement($0) == movement(row) &&
                $0.card === row.card && $0.otherCard === row.otherCard && $0.credit === row.credit &&
                $0.isCreditOpening == row.isCreditOpening && $0.memo == row.memo &&
                abs($0.receivedAt.timeIntervalSince(row.receivedAt)) <= 60
            }) {
                let peer = candidates[row.amount]?.remove(at: match)
                // Keep the copy that agrees with the merged loan setting, whichever device synced first.
                var held = row
                if let peer, let loan = row.credit, loan.kind == .loan, row.transferKind != peer.transferKind,
                   (row.transferKind == nil) == loan.paymentsAreSpending { held = peer }
                held.possibleDuplicate = true
                held.coveredAt = nil
            }
        }
    }
}
