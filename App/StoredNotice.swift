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
    var cardDelta: Int64 = 0
    var credit: StoredCredit?
    var creditAt: Date?
    var isCreditOpening = false
    var transferKind: String?

    // Hand-completed bank notices retain their original source and raw fields.
    var isManual = false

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
        switch BankSource(rawValue: source) {
        case .techcombank: return "Techcombank"
        case .momo: return "MoMo"
        case nil: return source == "manual" ? "Nhập tay" : source
        }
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
