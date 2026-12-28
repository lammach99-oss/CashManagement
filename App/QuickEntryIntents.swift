import AppIntents
import CashCore
import Foundation
import SwiftData

struct OpenQuickEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "Nhập giao dịch nhanh"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if try BackupStore.shared.captureBlocked { throw BackupStore.shared.writeError ?? NoticeError.restorePending }
        let router = QuickEntryRouter.shared
        if case .new = router.target?.mode { return .result() }
        router.shortcutPending = true
        return .result()
    }
}

struct QuickEntryShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: RecordQuickEntryIntent(), phrases: ["Ghi giao dịch nhanh với \(.applicationName)"],
                    shortTitle: "Ghi giao dịch nhanh", systemImageName: "plus.circle")
        AppShortcut(intent: OpenQuickEntryIntent(), phrases: ["Nhập giao dịch nhanh trong \(.applicationName)"],
                    shortTitle: "Nhập giao dịch nhanh", systemImageName: "square.and.pencil")
    }
}

enum QuickDirection: String, AppEnum {
    case outgoing, incoming

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Loại giao dịch"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .outgoing: "Chi", .incoming: "Thu"
    ]

    var value: Direction { self == .outgoing ? .outgoing : .incoming }
}

struct QuickCategory: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Danh mục"
    static var defaultQuery: QuickCategoryQuery { QuickCategoryQuery() }
    let id: String
    let name: String
    let kind: String
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(kind)")
    }
}

struct QuickCategoryQuery: EntityQuery {
    @IntentParameterDependency<RecordQuickEntryIntent>(\.$direction) var intent

    @MainActor
    private func options(_ direction: QuickDirection?) throws -> [QuickCategory] {
        if try BackupStore.shared.captureBlocked { return [] }
        let context = try NoticeStore.container().mainContext
        var rows = [QuickCategory(id: "none", name: "Chưa phân loại", kind: "")]
        for kind in [QuickDirection.outgoing, .incoming] where direction == nil || kind == direction {
            rows += try EntryStore.categories(kind.value, in: context).map {
                QuickCategory(id: $0.id, name: $0.name, kind: kind == .outgoing ? "Chi" : "Thu")
            }
        }
        return rows
    }

    func entities(for identifiers: [String]) async throws -> [QuickCategory] {
        try await options(nil).filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [QuickCategory] {
        try await options(intent?.direction)
    }
}

struct QuickCard: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Ví"
    static let defaultQuery = QuickCardQuery()
    let id: String
    let name: String
    let choice: CardChoice
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct QuickCardQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [QuickCard] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [QuickCard] {
        if try BackupStore.shared.captureBlocked { return [] }
        let context = try NoticeStore.container().mainContext
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let cards = try EntryStore.cards(in: context).map { asset in
            QuickCard(id: try encoder.encode(asset.id).base64EncodedString(),
                      name: asset.name, choice: .asset(asset.id))
        }
        let credits = try EntryStore.creditCards(in: context).map { credit in
            QuickCard(id: "credit." + (try encoder.encode(credit.id).base64EncodedString()),
                      name: credit.name, choice: .credit(credit.id))
        }
        return cards + credits + [QuickCard(id: "none", name: "Chỉ ghi lại", choice: .none)]
    }
}

struct RecordQuickEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "Ghi giao dịch nhanh"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Loại giao dịch") var direction: QuickDirection?
    @Parameter(title: "Số tiền (đồng)") var amount: Int?
    @Parameter(title: "Danh mục") var category: QuickCategory?
    @Parameter(title: "Nội dung") var content: String?
    @Parameter(title: "Ví") var card: QuickCard?

    @MainActor
    private var restoreDialog: IntentDialog {
        if BackupStore.shared.restoreState == .preparing {
            return "Đang khôi phục dữ liệu. Hãy đợi khôi phục xong rồi ghi lại."
        }
        return "Hãy đóng hẳn và mở lại ứng dụng để khôi phục dữ liệu rồi ghi lại."
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if try BackupStore.shared.captureBlocked {
            return .result(dialog: restoreDialog)
        }
        if direction == nil { direction = try await $direction.requestValue("Chi hay thu?") }
        if amount == nil { amount = try await $amount.requestValue("Bao nhiêu đồng?") }
        if let amount, !(1...Portfolio.maximumAmount).contains(Int64(amount)) { throw EntryError.amount }
        if category == nil { category = try await $category.requestValue("Chọn danh mục nào?") }
        if content == nil {
            let answer = try await $content.requestValue("Nội dung gì? Nói “Bỏ qua” nếu muốn để trống.")
            content = answer.caseInsensitiveCompare("Bỏ qua") == .orderedSame ? "" : answer
        }
        if card == nil { card = try await $card.requestValue("Dùng ví nào?") }
        if try BackupStore.shared.captureBlocked {
            return .result(dialog: restoreDialog)
        }
        guard let direction, let amount, let category, let card else { throw EntryError.unavailable }

        let context = try NoticeStore.container().mainContext
        let draft = EntryDraft(direction: direction.value, amount: Int64(amount),
                               categoryID: category.id == "none" ? nil : category.id,
                               content: content ?? "",
                               card: card.choice)
        let money = LedgerFormat.unsignedAmount(Int64(amount))
        var accepted: [EntryWarning] = []
        // A bank notification can change either warning while the system dialog is open.
        while true {
            let warnings = try EntryStore.warnings(for: draft, editing: nil, in: context)
            guard let next = warnings.first(where: { !accepted.contains($0) }) else { break }
            switch next {
            case .possibleDuplicate(let existing):
                if !AppLock.shared.maySpeakAmounts {
                    try await requestConfirmation(dialog: "Có thể trùng với giao dịch đã ghi. Vẫn lưu?")
                    break
                }
                try await requestConfirmation(dialog: "Có thể trùng với giao dịch \(money) từ \(existing.sourceName). Vẫn lưu?")
            case .released:
                break
            case .notEnough(let name, let balance):
                if !AppLock.shared.maySpeakAmounts {
                    try await requestConfirmation(dialog: "Ví không đủ tiền. Vẫn lưu và dùng hết số dư?")
                    break
                }
                let available = LedgerFormat.unsignedAmount(balance)
                try await requestConfirmation(dialog: "\(name) chỉ còn \(available). Vẫn lưu và đưa số dư về 0 đồng?")
            }
            if try BackupStore.shared.captureBlocked {
                return .result(dialog: restoreDialog)
            }
            accepted.append(next)
        }
        let asset: StoredAsset?
        let credit: StoredCredit?
        if case .asset(let id) = card.choice {
            let query = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.persistentModelID == id })
            guard let found = try context.fetch(query).first else { throw AssetError.missing }
            asset = found
        } else {
            asset = nil
        }
        if case .credit(let id) = card.choice {
            credit = try CreditStore.find(id, in: context)
        } else {
            credit = nil
        }
        let bank = asset?.isAutomatic == true ? try AssetStore.bankBalance(in: context) : nil
        try EntryStore.save(draft, editing: nil, accepting: accepted, in: context)
        let verb = direction == .outgoing ? "chi" : "thu"
        let summary: String
        if let credit {
            summary = "\(credit.name) nợ \(LedgerFormat.unsignedAmount(credit.status(now: Date()).owed))"
        } else if let asset {
            summary = "\(asset.name) còn \(LedgerFormat.unsignedAmount(asset.wallet(bank: bank).amount))"
        } else {
            summary = "Ví giữ nguyên"
        }
        await AfterSave.finishCapture()
        guard AppLock.shared.maySpeakAmounts else { return .result(dialog: "Đã ghi giao dịch.") }
        return .result(dialog: "Đã ghi \(verb) \(money). \(summary).")
    }
}
