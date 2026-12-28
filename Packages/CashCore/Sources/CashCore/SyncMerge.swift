import Foundation

public struct SyncMerge: Sendable {
    public let apply: [SyncChange]
    /// Sheet state at the pull cursor. Advance only after the entire upload commits.
    public let base: [SyncRecord]
    public let upload: [SyncChange]
    public let needsRebuild: Bool

    /// Keep the last occurrence of each key in journal order, including deletions.
    public static func latest(_ changes: [SyncChange]) -> [SyncChange] {
        var seen = Set<SyncKey>()
        let latest = changes.reversed().filter { seen.insert($0.key).inserted }
        return Array(latest.reversed())
    }

    /// Local and base are complete snapshots. Pass only the latest remote change per key after the cursor.
    public init(base: [SyncRecord], local: [SyncRecord], remote: [SyncChange]) throws {
        try self.init(base: base, local: local, remote: remote, joining: false)
    }

    /// Pass the latest changes from a complete pull starting at zero.
    public static func join(local: [SyncRecord], remote: [SyncChange]) throws -> Self {
        try Self(base: [], local: local, remote: remote, joining: true)
    }

    private init(base: [SyncRecord], local: [SyncRecord], remote: [SyncChange], joining: Bool) throws {
        let old = try Self.index(base)
        let here = try Self.index(local)
        var sheet = old
        var changed = Set<SyncKey>()
        for change in remote {
            try change.key.validate()
            guard changed.insert(change.key).inserted else { throw SyncError.duplicate(change.key) }
            sheet[change.key] = change.record
        }

        var apply: [SyncChange] = []
        var upload: [SyncChange] = []
        var localNotices = false
        var remoteNotices = false
        let keys = Set(old.keys).union(here.keys).union(changed)
        // The old app can delete a card without knowing its history. Resolve the parent
        // before considering even unchanged children or a concurrent addition.
        var assets = Set<String>()
        for key in keys where key.kind == .asset {
            let present: Bool
            if joining { present = sheet[key] != nil }
            else if old[key] != nil { present = here[key] != nil && sheet[key] != nil }
            else { present = sheet[key] != nil || (here[key] != nil && !changed.contains(key)) }
            if present { assets.insert(key.id) }
        }
        for key in keys where key.kind.isKnown {
            let before = old[key]
            let there = sheet[key]
            var current = here[key]
            var relink = false
            // A missing target materializes as nil. Preserve the ID unless this
            // device actually had the target and could have detached it.
            for (name, kind) in key.kind.links {
                guard case .string(let id)? = before?.fields[name], current != nil,
                      current?.fields[name] == nil || current?.fields[name] == .null else { continue }
                // Selecting the other recurring target explicitly replaces the missing one.
                if key.kind == .recurring,
                   case .string(_)? = current?.fields[name == "asset" ? "credit" : "asset"] { continue }
                let target = SyncKey(kind: kind, id: id)
                if old[target] == nil {
                    current?.fields[name] = .string(id)
                    if sheet[target] != nil || here[target] != nil { relink = true }
                }
            }

            if key.kind == .assetFlow || key.kind == .assetDay {
                if current == nil && there == nil { continue }
                guard let owner = (current ?? there ?? before)?.fields["assetKey"],
                      case .string(let id) = owner, !id.isEmpty,
                      [current, there, before].compactMap({ $0 }).allSatisfy({ $0.fields["assetKey"] == owner })
                else { throw SyncError.invalidRecord }
                if !assets.contains(id) {
                    if current != nil { apply.append(.delete(key)) }
                    if !joining && there != nil { upload.append(.delete(key)) }
                    continue
                }
            }
            if !relink && current == before && there == before { continue }
            let result: SyncRecord?
            if joining {
                result = there
            } else {
                if key.kind == .notice {
                    if !Self.sameContent(current, before) { localNotices = true }
                    if !Self.sameContent(there, before) { remoteNotices = true }
                }
                result = try Self.resolve(key, base: before, local: current, sheet: there,
                                          deleted: changed.contains(key) && there == nil)
            }
            let change = result.map(SyncChange.upsert) ?? .delete(key)
            if relink || !Self.sameContent(current, result) { apply.append(change) }
            if result != there { upload.append(change) }
        }
        self.apply = apply.sorted { $0.key.precedes($1.key) }
        self.base = sheet.values.sorted { $0.key.precedes($1.key) }
        self.upload = upload.sorted { $0.key.precedes($1.key) }
        needsRebuild = (localNotices && remoteNotices) || apply.contains { $0.key.kind == .notice }
    }

    // Compared only within one key. An older device cannot materialize newer fields.
    private static func sameContent(_ a: SyncRecord?, _ b: SyncRecord?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.kind.groups.allSatisfy { group in
            group.allSatisfy { a.fields[$0] == b.fields[$0] }
        }
    }

    private static func index(_ rows: [SyncRecord]) throws -> [SyncKey: SyncRecord] {
        var result: [SyncKey: SyncRecord] = [:]
        for row in rows {
            try row.key.validate()
            guard result.updateValue(row, forKey: row.key) == nil else { throw SyncError.duplicate(row.key) }
        }
        return result
    }

    /// Nil remote means unchanged. A deletion must be explicit, even for a concurrent creation.
    public static func record(base: SyncRecord?, local: SyncRecord?, remote: SyncChange?) throws -> SyncRecord? {
        guard let key = base?.key ?? local?.key ?? remote?.key else { return nil }
        try key.validate()
        guard [base?.key, local?.key, remote?.key].allSatisfy({ $0 == nil || $0 == key }) else {
            throw SyncError.invalidRecord
        }
        return try resolve(key, base: base, local: local, sheet: remote == nil ? base : remote?.record,
                           deleted: remote != nil && remote?.record == nil)
    }

    private static func resolve(_ key: SyncKey, base: SyncRecord?, local: SyncRecord?,
                                sheet: SyncRecord?, deleted: Bool) throws -> SyncRecord? {
        guard key.kind.isKnown else { return sheet }
        if key.kind == .day { return sheet ?? local }
        if key.kind == .assetDay {
            guard let local, let sheet else { return sheet ?? local }
            let left = local.fields["readAt"]?.dateValue ?? .distantPast
            let right = sheet.fields["readAt"]?.dateValue ?? .distantPast
            return left > right ? local : sheet
        }
        if deleted || (base != nil && local == nil) { return nil }
        guard let local, !sameContent(local, base) else { return sheet }
        guard var merged = sheet else { return local }
        let before = base?.fields ?? [:]
        let here = local.fields
        let there = merged.fields
        // A manual completion owns the entire notice, including the memo and template metadata.
        let completion = key.kind == .notice && here["isManual"] != there["isManual"]
        if completion && there["isManual"] == .bool(true) { return merged }
        let keepLocal = completion && here["isManual"] == .bool(true)
        // Clearing the bill for a schedule edit must not overwrite a concurrent balance correction.
        let scheduleEdit = key.kind == .credit && (here["dueDay"] != before["dueDay"] ||
            here["statementDay"] != before["statementDay"])
        let cleared = scheduleEdit && here["billed"] == nil && here["typed"] == before["typed"]
            && here["typedAt"] == before["typedAt"]
        var reading = there
        // Start from the Sheet so a field this version cannot express is never overwritten.
        for group in key.kind.groups where keepLocal || group.contains(where: { here[$0] != before[$0] }) {
            if group.contains("billed") {
                if cleared { continue }
                reading = here
            }
            for name in group { merged.fields[name] = here[name] }
        }
        if key.kind == .credit, reading["dueDay"] != merged.fields["dueDay"] ||
            reading["statementDay"] != merged.fields["statementDay"] {
            merged.fields["billed"] = nil
        }
        if key.kind == .recurring {
            let past = try handled(before["handled"])
            let left = try handled(here["handled"])
            let right = try handled(there["handled"])
            let days = left.union(right).subtracting(past.subtracting(left.intersection(right)))
            if days == right {
                merged.fields["handled"] = there["handled"]
            } else {
                merged.fields["handled"] = .array(days.sorted().map(SyncValue.integer))
            }
        }
        if key.kind == .credit, !sameContent(sheet, base),
           let a = here["updatedAt"], let b = there["updatedAt"] {
            guard let left = a.dateValue, let right = b.dateValue else { throw SyncError.invalidRecord }
            merged.fields["updatedAt"] = left > right ? a : b
        }
        return merged
    }

    private static func handled(_ value: SyncValue?) throws -> Set<Int64> {
        guard let value else { return [] }
        guard case .array(let items) = value else { throw SyncError.invalidRecord }
        return try Set(items.map { item -> Int64 in
            guard case .integer(let day) = item else { throw SyncError.invalidRecord }
            return day
        })
    }
}

private extension SyncKind {
    var links: [String: Self] {
        switch self {
        case .notice: return ["card": .asset, "otherCard": .asset, "credit": .credit]
        case .recurring: return ["asset": .asset, "credit": .credit]
        default: return [:]
        }
    }

    static let schema: [Self: [[String]]] = [
        .category: [["name"], ["direction"]],
        .asset: [["amount", "updatedAt", "holdingsData", "holdingsUpdatedAt", "usesGoldTrades"], ["name"],
                 ["colorIndex", "sortOrder"], ["isAutomatic"], ["walletRole"]],
        .credit: [["typed", "typedAt", "billed"],
                  ["dueDateKey", "dueDay", "statementDay", "settledStatement", "installment", "planData"], ["limit"],
                  ["remindersOn", "reminderDays", "hour", "minute"], ["paymentsAreSpending", "spendingCategoryID"],
                  ["updatedAt"], ["name"], ["note"], ["rawKind"], ["createdAt"], ["colorIndex"]],
        .notice: [["receivedAt", "amount", "direction", "processed", "reviewReason", "isManual", "isHistoryOnly",
                   "balance", "accountLast4", "arrivedAt", "repeatGroup", "countedByUser", "matchesEntry",
                   "possibleDuplicate", "credit", "isDetachedCardEntry", "creditAt", "isCreditOpening",
                   "transferKind", "card", "enteredAt", "coveredAt", "cardDelta", "otherCard", "otherEnteredAt", "joinID"],
                  ["categoryID", "categoryName"], ["memo"],
                  ["source", "title", "subtitle", "body", "templateVersion", "missingTemplate"]],
        .rule: [["words"], ["source"], ["direction"], ["categoryID"]],
        .budget: [["limit"], ["categoryID"]],
        .recurring: [["content"], ["amount"], ["direction"], ["categoryID"], ["asset", "credit"],
                     ["day"], ["everyMonths"], ["startKey"], ["endKey"], ["handled"]],
        .gold: [["entryOrder"], ["isBuy"], ["code"], ["quantity"], ["pricePerChi"], ["date"], ["note"]],
        .gap: [["key"], ["entryID"]],
        .day: [["assets"], ["debts"], ["lent"], ["overpaid"]],
        .assetFlow: [["assetKey", "date", "amount", "before", "isOpening", "isPurchase"]],
        .assetDay: [["assetKey", "day", "value", "holdingsData", "readAt"]],
        .summary: [["enabled"]]
    ]

    var groups: [[String]] { Self.schema[self] ?? [] }
}
