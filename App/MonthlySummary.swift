import CashCore
import Foundation
import SwiftData

@Model
final class StoredSummaryPreference {
    var enabled = true

    init() {}
}

@MainActor
enum MonthlySummary {
    static func isEnabled(in context: ModelContext) throws -> Bool {
        try context.fetch(FetchDescriptor<StoredSummaryPreference>()).first?.enabled ?? true
    }

    static func setEnabled(_ enabled: Bool, in context: ModelContext) throws {
        let preference = try context.fetch(FetchDescriptor<StoredSummaryPreference>()).first ?? StoredSummaryPreference()
        if preference.modelContext == nil { context.insert(preference) }
        preference.enabled = enabled
        try EntryStore.commit(in: context)
        if enabled { Task { await Reminders.shared.requestPermissionIfNeeded() } }
    }
}
