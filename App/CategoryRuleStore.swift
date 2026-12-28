import CashCore
import Foundation
import SwiftData

@Model
final class StoredCategoryRule {
    var key = ""
    var words: [String] = []
    var source = ""
    var direction = ""
    var categoryID = ""

    init(_ rule: CategoryRule) {
        key = rule.id
        words = rule.words.sorted()
        source = rule.source
        direction = rule.direction.rawValue
        categoryID = rule.categoryID
    }

    var rule: CategoryRule? {
        guard let direction = Direction(rawValue: direction) else { return nil }
        return CategoryRule(id: key, words: words, source: source, direction: direction, categoryID: categoryID)
    }
}

struct CategorySuggestion: Identifiable {
    let id: PersistentIdentifier
    let words: [String]
    let target: SpendingCategory
    fileprivate let candidates: Set<PersistentIdentifier>
    var earlierCount: Int { candidates.count }
}

@MainActor
enum CategoryRuleStore {
    static func load(in context: ModelContext) throws -> [CategoryRule] {
        try context.fetch(FetchDescriptor<StoredCategoryRule>()).compactMap(\.rule).sorted {
            $0.words.sorted().lexicographicallyPrecedes($1.words.sorted())
        }
    }

    private static func eligible(_ row: StoredNotice) -> Bool {
        !row.isManual && row.processed && row.reviewReason == nil && row.transferKind == nil && row.memo != nil
    }

    private static func assign(_ category: SpendingCategory, to row: StoredNotice) {
        row.categoryID = category.id
        row.categoryName = category.name
        if var posting = row.postingRow {
            posting.categoryFromRule = true
            row.repeatGroup = posting.group
        }
    }

    static func apply(to rows: [StoredNotice], in context: ModelContext) throws {
        let rules = try load(in: context)
        guard !rules.isEmpty else { return }
        for row in rows where eligible(row) && row.categoryID == nil && row.categoryName == nil {
            guard let direction = row.direction.flatMap(Direction.init(rawValue:)),
                  let id = CategoryRule.categoryID(memo: row.memo ?? "", source: row.source, direction: direction,
                                                   rules: rules),
                  let target = try EntryStore.resolveCategory(id, direction: direction, in: context) else { continue }
            assign(target, to: row)
        }
    }

    private struct Proposal {
        let suggestion: CategorySuggestion
        let rule: CategoryRule
        let replaced: [StoredCategoryRule]
        let earlier: [StoredNotice]
    }

    private static func proposal(for id: PersistentIdentifier, accepting: CategorySuggestion? = nil,
                                 in context: ModelContext) throws -> Proposal? {
        let row = try EntryStore.record(id, in: context)
        guard eligible(row), let memo = row.memo, let direction = row.direction.flatMap(Direction.init(rawValue:)),
              let target = try EntryStore.resolveCategory(row.categoryID, direction: direction, in: context)
        else { return nil }
        let source = row.source, date = row.receivedAt
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.source == source && $0.receivedAt < date
        })
        let earlier = try context.fetch(query).filter {
            eligible($0) && $0.direction == row.direction && ($0.categoryName == nil || $0.categoryID != nil)
        }
        let inputs = earlier.map { CategoryRule.Row(memo: $0.memo ?? "", direction: direction, categoryID: $0.categoryID) }
        // Keep the words the user saw. A newer manual choice can narrow the backfill.
        guard let words = accepting?.words ?? CategoryRule.suggest(memo: memo, categoryID: target.id, earlier: inputs)
        else { return nil }
        let stored = try context.fetch(FetchDescriptor<StoredCategoryRule>())
        let rules = stored.compactMap(\.rule)
        let rule = CategoryRule(id: UUID().uuidString, words: words, source: source,
                                direction: direction, categoryID: target.id)
        let retained = Set(rule.replacing(in: rules).map(\.id))
        let replaced = stored.filter { !retained.contains($0.key) }
        guard !replaced.contains(where: { $0.categoryID == target.id }) else { return nil }
        let matches = rule.backfillIndices(in: inputs, rules: rules).map { earlier[$0] }
        let suggestion = CategorySuggestion(id: id, words: words, target: target,
                                            candidates: Set(matches.map(\.persistentModelID)))
        return Proposal(suggestion: suggestion, rule: rule, replaced: replaced, earlier: matches)
    }

    static func suggestion(for id: PersistentIdentifier, in context: ModelContext) throws -> CategorySuggestion? {
        try proposal(for: id, in: context)?.suggestion
    }

    static func accept(_ suggestion: CategorySuggestion, fillEarlier: Bool, in context: ModelContext) throws {
        guard let proposal = try proposal(for: suggestion.id, accepting: suggestion, in: context),
              proposal.suggestion.target == suggestion.target
        else { throw EntryError.unavailable }
        try AfterSave.begin(in: context)
        for old in proposal.replaced { context.delete(old) }
        context.insert(StoredCategoryRule(proposal.rule))
        if fillEarlier {
            for row in proposal.earlier where suggestion.candidates.contains(row.persistentModelID) {
                assign(suggestion.target, to: row)
            }
        }
        try AfterSave.commit(in: context)
    }

    static func delete(id: String, in context: ModelContext) throws {
        let query = FetchDescriptor<StoredCategoryRule>(predicate: #Predicate { $0.key == id })
        guard let rule = try context.fetch(query).first else { throw EntryError.unavailable }
        try AfterSave.begin(in: context)
        context.delete(rule)
        try AfterSave.commit(in: context)
    }

    static func deletionMessage(for category: SpendingCategory, in context: ModelContext) -> String {
        let id = category.id
        let budgets = try? context.fetchCount(FetchDescriptor<StoredBudget>(predicate: #Predicate { $0.categoryID == id }))
        let rules = try? context.fetchCount(FetchDescriptor<StoredCategoryRule>(predicate: #Predicate { $0.categoryID == id }))
        let recurring = try? context.fetchCount(FetchDescriptor<StoredRecurring>(predicate: #Predicate { $0.categoryID == id }))
        func count(_ number: Int?, _ name: String) -> String {
            guard let number, number > 0 else { return name }
            return "\(number) \(name)"
        }
        let removed = [count(budgets, "ngân sách"), count(rules, "quy tắc tự động")].joined(separator: " và ")
        let cleared = count(recurring, "khoản lặp lại")
        return "Xóa ngay “\(category.name)” cùng \(removed) liên quan. Giao dịch, \(cleared) và khoản vay liên quan sẽ chuyển về Chưa phân loại."
    }

    static func deletingCategory(_ id: String, in context: ModelContext) throws {
        try AfterSave.begin(in: context)
        try AfterSave.attempt(in: context) {
            for rule in try context.fetch(FetchDescriptor<StoredCategoryRule>()) where rule.categoryID == id {
                context.delete(rule)
            }
            for budget in try context.fetch(FetchDescriptor<StoredBudget>()) where budget.categoryID == id {
                context.delete(budget)
            }
            for template in try context.fetch(FetchDescriptor<StoredRecurring>()) where template.categoryID == id {
                template.categoryID = nil
            }
        }
    }
}
