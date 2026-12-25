import CashCore
import Foundation
import SwiftData

@Model
final class StoredNotice {
    var syncID: String?
    var source: String
    var title: String
    var subtitle: String
    var body: String
    var receivedAt: Date
    var arrivedAt: Date?

    var templateVersion: Int?
    var missingTemplate = false
    var processed = false
    var direction: String?
    var amount: Int64?
    var balance: Int64?
    var accountLast4: String?
    var memo: String?
    var reviewReason: String?
    var possibleDuplicate = false
    var repeatGroup: String?
    var countedByUser = false
    var matchesEntry = false
    var categoryID: String?
    var categoryName: String?
    var enteredAt: Date?
    var coveredAt: Date?
    var card: StoredAsset?
    var otherCard: StoredAsset?
    var otherEnteredAt: Date?
    var joinID: String?
    var cardDelta: Int64 = 0
    var credit: StoredCredit?
    var isDetachedCardEntry = false
    var creditAt: Date?
    var isCreditOpening = false
    var transferKind: String?

    // Hand-completed bank notices retain their original source and raw fields.
    var isManual = false
    var isHistoryOnly = false

    init(manualAt date: Date) {
        syncID = UUID().uuidString
        source = "manual"
        isManual = true
        title = ""
        subtitle = ""
        body = ""
        receivedAt = date
        processed = true
    }

    init(_ notice: BankNotice) {
        syncID = UUID().uuidString
        source = notice.source.rawValue
        title = notice.title
        subtitle = notice.subtitle
        body = notice.body
        receivedAt = notice.receivedAt
        arrivedAt = notice.receivedAt
    }

    var input: BankNotice? {
        guard let bank = BankSource(rawValue: source) else { return nil }
        return BankNotice(source: bank, title: title, subtitle: subtitle, body: body, receivedAt: receivedAt)
    }

    var sourceName: String {
        BankSource(rawValue: source)?.profile.name ?? (source == "manual" ? "Nhập tay" : source)
    }

    var postingRow: Money.Row? {
        guard processed, reviewReason == nil, let amount, let direction = direction.flatMap(Direction.init(rawValue:))
        else { return nil }
        let raw = isManual ? nil : input
        guard isManual || raw != nil else { return nil }
        var row = Money.Row(id: persistentModelID, date: receivedAt, amount: amount, direction: direction)
        row.syncID = syncID
        row.notice = raw
        row.isHistoryOnly = isHistoryOnly
        row.balance = balance
        row.account = accountLast4
        row.arrivedAt = arrivedAt
        row.group = repeatGroup
        row.countedByUser = countedByUser
        row.matchesEntry = matchesEntry
        row.possibleDuplicate = possibleDuplicate
        row.categoryID = categoryID
        row.categoryName = categoryName
        row.creditID = credit?.reminderID
        row.creditKind = credit?.kind
        row.isDetachedCardEntry = isDetachedCardEntry
        row.creditAt = creditAt
        row.isOpening = isCreditOpening
        row.transfer = transferKind.flatMap(Transfer.init(rawValue:))
        row.card = card?.persistentModelID
        row.enteredAt = enteredAt
        row.coveredAt = coveredAt
        row.delta = cardDelta
        row.otherCard = otherCard?.persistentModelID
        row.otherEnteredAt = otherEnteredAt
        row.joinID = joinID
        return row
    }
}

// Saved in the same transaction as the deletion, including while offline.
@Model
final class PendingSheetDeletion {
    var syncID: String

    init(_ syncID: String) {
        self.syncID = syncID
    }
}
