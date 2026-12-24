import AppIntents
import CashCore
import Foundation
import SwiftData

struct OpenQuickEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "Nhập giao dịch nhanh"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickEntryRouter.shared.openNew()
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
        if BackupStore.shared.captureBlocked { return [] }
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
    let assetID: PersistentIdentifier?
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct QuickCardQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [QuickCard] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    @MainActor
    func suggestedEntities() async throws -> [QuickCard] {
        if BackupStore.shared.captureBlocked { return [] }
        let context = try NoticeStore.container().mainContext
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let cards = try EntryStore.cards(in: context).map { asset in
            QuickCard(id: try encoder.encode(asset.id).base64EncodedString(),
                      name: asset.name, assetID: asset.id)
        }
        return cards + [QuickCard(id: "none", name: "Chỉ ghi lại", assetID: nil)]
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
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if BackupStore.shared.captureBlocked {
            return .result(dialog: "Hãy đóng hẳn và mở lại ứng dụng để khôi phục dữ liệu rồi ghi lại.")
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
        if BackupStore.shared.captureBlocked {
            return .result(dialog: "Hãy đóng hẳn và mở lại ứng dụng để khôi phục dữ liệu rồi ghi lại.")
        }
        guard let direction, let amount, let category, let card else { throw EntryError.unavailable }

        let context = try NoticeStore.container().mainContext
        let draft = EntryDraft(direction: direction.value, amount: Int64(amount),
                               categoryID: category.id == "none" ? nil : category.id,
                               content: content ?? "",
                               card: card.assetID.map(CardChoice.asset) ?? .none)
        let money = LedgerFormat.unsignedAmount(Int64(amount))
        var accepted: [EntryWarning] = []
        // A bank notification can change either warning while the system dialog is open.
        while true {
            let warnings = try EntryStore.warnings(for: draft, editing: nil, in: context)
            guard let next = warnings.first(where: { !accepted.contains($0) }) else { break }
            switch next {
            case .possibleDuplicate(let existing):
                try await requestConfirmation(dialog: "Có thể trùng với giao dịch \(money) từ \(existing.sourceName). Vẫn lưu?")
            case .notEnough(let name, let balance):
                let available = LedgerFormat.unsignedAmount(balance)
                try await requestConfirmation(dialog: "\(name) chỉ còn \(available). Vẫn lưu và đưa số dư về 0 đồng?")
            }
            if BackupStore.shared.captureBlocked {
                return .result(dialog: "Hãy đóng hẳn và mở lại ứng dụng để khôi phục dữ liệu rồi ghi lại.")
            }
            accepted.append(next)
        }
        let asset = try card.assetID.map { id in
            let query = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.persistentModelID == id })
            guard let asset = try context.fetch(query).first else { throw AssetError.missing }
            return asset
        }
        try EntryStore.save(draft, editing: nil, accepting: accepted, in: context)
        let verb = direction == .outgoing ? "chi" : "thu"
        let summary = asset.map { "\($0.name) còn \(LedgerFormat.unsignedAmount($0.amount))" } ?? "Ví giữ nguyên"
        await SheetSync.shared.syncAfterCapture()
        return .result(dialog: "Đã ghi \(verb) \(money). \(summary).")
    }
}
