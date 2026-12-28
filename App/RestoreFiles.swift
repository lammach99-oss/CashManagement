import CashCore
import CryptoKit
import Foundation
import SwiftData
import UIKit

@MainActor
enum RestoreFiles {
    private static let files = FileManager.default
    private static let support = URL.applicationSupportDirectory
    private static let live = support.appendingPathComponent("CashManagement")
    private static let next = support.appendingPathComponent("CashManagement.next")
    private static let previous = support.appendingPathComponent("CashManagement.previous")
    private static let older = support.appendingPathComponent("CashManagement.older")
    private static let marker = "restore.pending"
    private static let name = "notices.store"
    static var store: URL { live.appendingPathComponent(name) }
    private static let inboxFolder = support.appendingPathComponent("CashManagement.inbox")
    private static let inbox = inboxFolder.appendingPathComponent("notices.json")
    private static let finished = live.appendingPathComponent("restore.finished")
    // Excluded from device backups like the store itself. A defaults key would reach a new
    // phone without the store and keep the app from opening there.
    private static let hadStore = support.appendingPathComponent("CashManagement.hadStore")
    static let failedKey = "restore.installFailed"

    static func pending() throws -> Bool {
        guard !BackupEnvironment.demo else { return false }
        return try exists(next) || exists(live.appendingPathComponent(marker))
    }

    // The Sheet this store may overwrite. It lives and disappears with the store.
    private static let sheetName = "sheet.known"

    private static func sheetID(_ url: URL) -> Data { Data(SHA256.hash(data: Data(url.absoluteString.utf8))) }

    static func allowSheet(_ url: URL) throws {
        try sheetID(url).write(to: live.appendingPathComponent(sheetName),
                               options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func allowsSheet(_ url: URL) throws -> Bool {
        let file = live.appendingPathComponent(sheetName)
        return try exists(file) && Data(contentsOf: file) == sheetID(url)
    }

    static func completedConnection() throws -> UUID? { try connectionID(at: finished) }

    private static func connectionID(at url: URL) throws -> UUID? {
        guard try exists(url) else { return nil }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { return nil }
        guard let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else { throw BackupError.storage }
        return id
    }

    static func previousDate() throws -> Date? {
        guard !BackupEnvironment.demo, try exists(previous.appendingPathComponent(name)) else { return nil }
        return try previous.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func exists(_ url: URL) throws -> Bool {
        do {
            _ = try files.attributesOfItem(atPath: url.path)
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
    }

    private static func rememberStore() throws {
        var localOnly = URLResourceValues()
        localOnly.isExcludedFromBackup = true
        var marker = hadStore
        if try exists(marker) {
            try marker.setResourceValues(localOnly)
            return
        }
        var temporary = support.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: temporary) }
        try Data().write(to: temporary, options: .completeFileProtectionUntilFirstUserAuthentication)
        try temporary.setResourceValues(localOnly)
        try files.moveItem(at: temporary, to: marker)
    }

    private static func loadInbox() throws -> RestoreInbox {
        guard try exists(inbox) else { return RestoreInbox() }
        return try RestoreInbox(data: BackupArchive.read(inbox, limit: RestoreInbox.byteLimit))
    }

    private static func persist(_ data: Data) throws {
        try data.write(to: inbox, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func enqueue(_ input: BankNotice, id: UUID) throws {
        var folder = inboxFolder
        try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                  attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        var queue = try loadInbox()
        try queue.append(input, id: id)
        try persist(queue.encoded())
    }

    static func replay(in context: ModelContext) throws {
        var queue = try loadInbox()
        try queue.replay(record: { id, notice in
            try NoticeStore.record(notice, id: id, in: context)
        }, persist: { try persist($0) })
    }

    static func requireSyncOff(in context: ModelContext) throws {
        let state = try StoredSyncState.read(in: context)
        if state?.epoch != nil || state?.starting != nil { throw SheetSyncError.turnOff }
    }

    // Publish a complete directory with a single rename. The marker travels with the
    // candidate until SwiftData has successfully opened it in its final location.
    static func stage(_ data: Data?, replacing current: ModelContext) throws {
        try requireSyncOff(in: current)
        guard !BackupEnvironment.demo, try !exists(next) else { throw BackupError.storage }
        let scratch = try BackupArchive.temporaryDirectory()
        defer { try? files.removeItem(at: scratch) }
        let probe = scratch.appendingPathComponent(name)
        if let data {
            try data.write(to: probe, options: .completeFileProtection)
        } else {
            try BackupArchive.snapshot(from: previous.appendingPathComponent(name), to: probe)
        }
        var candidate = scratch.appendingPathComponent("candidate", isDirectory: true)
        try files.createDirectory(at: candidate, withIntermediateDirectories: false,
                                  attributes: [.protectionKey: FileProtectionType.complete])
        var localOnly = URLResourceValues()
        localOnly.isExcludedFromBackup = true
        try candidate.setResourceValues(localOnly)
        let destination = candidate.appendingPathComponent(name)
        try BackupArchive.check(probe)
        try autoreleasepool {
            let container: ModelContainer
            do { container = try NoticeStore.openStore(at: probe) }
            catch { throw BackupError.damaged }
            try StoredSyncState.clear(in: container.mainContext)
            try reconcile(current: current, restored: container.mainContext)
            // Include migrations and deletion records even if still in the probe WAL.
            try BackupArchive.snapshot(from: probe, to: destination)
        }
        try BackupArchive.check(destination)
        let waitingID = SheetSync.shared.waitingID?.uuidString ?? ""
        try Data(waitingID.utf8).write(to: candidate.appendingPathComponent(marker), options: .completeFileProtection)
        // A restore on this phone keeps writing to the Sheet it already used.
        let sheet = live.appendingPathComponent(sheetName)
        if try exists(sheet) {
            try Data(contentsOf: sheet).write(to: candidate.appendingPathComponent(sheetName),
                                              options: .completeFileProtectionUntilFirstUserAuthentication)
        }
        // The copy may hold fewer closes than this phone already asked for today.
        for coin in Coins.all { UserDefaults.standard.removeObject(forKey: "CoinHistory.close." + coin.id) }
        try files.moveItem(at: candidate, to: next)
    }

    // A restored row wins over a newer deletion. Only remove IDs known to this
    // installation, leaving other phones' and manually entered rows alone.
    private static func reconcile(current: ModelContext, restored: ModelContext) throws {
        func notices(_ context: ModelContext) throws -> Set<String> {
            Set(try context.fetch(FetchDescriptor<StoredNotice>()).compactMap(\.syncID))
        }
        func trades(_ context: ModelContext) throws -> Set<String> {
            Set(try context.fetch(FetchDescriptor<StoredGoldTrade>()).map(\.syncID))
        }
        func deleted(_ context: ModelContext) throws -> Set<String> {
            Set(try context.fetch(FetchDescriptor<PendingSheetDeletion>()).map(\.syncID))
        }
        func deletedGold(_ context: ModelContext) throws -> Set<String> {
            Set(try context.fetch(FetchDescriptor<PendingGoldDeletion>()).map(\.syncID))
        }
        let missing = try notices(current).union(deleted(current)).subtracting(notices(restored))
        for id in try missing.subtracting(deleted(restored)) { restored.insert(PendingSheetDeletion(id)) }
        let missingGold = try trades(current).union(deletedGold(current)).subtracting(trades(restored))
        for id in try missingGold.subtracting(deletedGold(restored)) { restored.insert(PendingGoldDeletion(id)) }
        try AfterSave.saveOnly(restored, staging: true)
    }

    private static func recoverMoves() throws {
        if try !exists(live) {
            let fallback = try exists(previous) ? previous : older
            if try exists(fallback) {
                guard try exists(fallback.appendingPathComponent(name)) else { throw BackupError.storage }
                try files.moveItem(at: fallback, to: live)
            }
        }
        if try !exists(previous), try exists(older) { try files.moveItem(at: older, to: previous) }
    }

    static func open(_ openLive: (URL) throws -> ModelContainer) throws -> ModelContainer {
        guard !BackupEnvironment.demo else { throw BackupError.storage }
        try files.createDirectory(at: support, withIntermediateDirectories: true)
        // Recover scratch files left by a terminated upload, export or validation.
        let scratch = try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)
        for item in scratch ?? [] where item.lastPathComponent.hasPrefix("SGD-") {
            if UUID(uuidString: String(item.lastPathComponent.dropFirst(4))) != nil {
                try? files.removeItem(at: item)
            }
        }
        let installed = live.appendingPathComponent(marker)
        // Recover a process exit between directory moves. Never initialize an
        // empty store over an interrupted restore.
        try recoverMoves()
        let defaults = UserDefaults.standard
        let staged = try pending()
        if try !exists(store), try !exists(installed) {
            let hasPrevious = try exists(previous) || exists(older)
            guard try RestoreState.canCreate(hadStore: exists(hadStore),
                                         previous: hasPrevious, staged: staged) else { throw BackupError.storage }
        }
        if !staged {
            let container = try openLive(live)
            try rememberStore()
            if try exists(older) { try? files.removeItem(at: older) }
            return container
        }
        // A protected candidate must survive a launch while the phone is locked.
        guard UIApplication.shared.isProtectedDataAvailable else { throw BackupError.storage }
        do {
            if try exists(next) {
                guard try exists(store), try exists(next.appendingPathComponent(marker)) else { throw BackupError.storage }
                try BackupArchive.check(next.appendingPathComponent(name))
                if try exists(older) { try files.removeItem(at: older) }
                if try exists(previous) { try files.moveItem(at: previous, to: older) }
                try files.moveItem(at: live, to: previous)
                try files.moveItem(at: next, to: live)
            }
            guard try exists(store), try exists(previous.appendingPathComponent(name)) else { throw BackupError.storage }
            try BackupArchive.check(store)
            try files.setAttributes([.modificationDate: Date()], ofItemAtPath: previous.path)
            let container = try openLive(live)
            // Commit the store and the permission for this waiting connection in one rename.
            try files.moveItem(at: installed, to: finished)
            defaults.removeObject(forKey: failedKey)
            BackupStore.changed()
            return container
        } catch {
            guard UIApplication.shared.isProtectedDataAvailable else { throw BackupError.storage }
            defaults.set(true, forKey: failedKey)
            if try exists(installed) {
                guard try exists(previous.appendingPathComponent(name)) else { throw BackupError.storage }
                try files.moveItem(at: live, to: next)
            }
            try recoverMoves()
            guard try exists(store) else { throw BackupError.storage }
            if try exists(next) { try files.removeItem(at: next) }
            return try openLive(live)
        }
    }
}
