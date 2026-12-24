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
    static var pending: Bool {
        !BackupEnvironment.demo && (exists(next) || exists(live.appendingPathComponent(marker)))
    }

    static var previousDate: Date? {
        guard !BackupEnvironment.demo, exists(previous.appendingPathComponent(name)) else { return nil }
        return try? previous.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) }

    // Publish a complete directory with a single rename. The marker travels with the
    // candidate until SwiftData has successfully opened it in its final location.
    static func stage(_ data: Data?, replacing current: ModelContext) throws {
        guard !BackupEnvironment.demo, !exists(next) else { throw BackupError.storage }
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
            try reconcile(current: current, restored: container.mainContext)
            // Include migrations and deletion records even if still in the probe WAL.
            try BackupArchive.snapshot(from: probe, to: destination)
        }
        try BackupArchive.check(destination)
        try Data().write(to: candidate.appendingPathComponent(marker), options: .completeFileProtection)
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
        try restored.save()
    }

    private static func recoverMoves() throws {
        if !exists(live) {
            let fallback = exists(previous) ? previous : older
            if exists(fallback) { try files.moveItem(at: fallback, to: live) }
        }
        if !exists(previous), exists(older) { try files.moveItem(at: older, to: previous) }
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
        guard exists(next) || exists(installed) else {
            if exists(older) { try? files.removeItem(at: older) }
            return try openLive(live)
        }
        // A protected candidate must survive a launch while the phone is locked.
        guard UIApplication.shared.isProtectedDataAvailable else { throw BackupError.storage }
        do {
            if exists(next) {
                guard exists(store), exists(next.appendingPathComponent(marker)) else { throw BackupError.storage }
                try BackupArchive.check(next.appendingPathComponent(name))
                if exists(older) { try files.removeItem(at: older) }
                if exists(previous) { try files.moveItem(at: previous, to: older) }
                try files.moveItem(at: live, to: previous)
                try files.moveItem(at: next, to: live)
            }
            guard exists(store), exists(previous.appendingPathComponent(name)) else { throw BackupError.storage }
            try BackupArchive.check(store)
            try files.setAttributes([.modificationDate: Date()], ofItemAtPath: previous.path)
            let container = try openLive(live)
            try files.removeItem(at: installed)
            if exists(older) { try? files.removeItem(at: older) }
            BackupStore.changed()
            return container
        } catch {
            if exists(installed), exists(previous.appendingPathComponent(name)) {
                try files.moveItem(at: live, to: next)
            }
            try recoverMoves()
            guard exists(store) else { throw BackupError.storage }
            if exists(next) { try files.removeItem(at: next) }
            throw error
        }
    }
}
