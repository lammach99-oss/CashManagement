#if DEBUG
import CashCore
import Foundation
import JavaScriptCore
import SwiftData

@MainActor
enum SyncCheck {
    private static var step = "load Apps Script"

    static func run() async {
        do {
            try await check()
            FileHandle.standardError.write(Data("demo-ready\n".utf8))
        } catch {
            FileHandle.standardError.write(Data("syncCheck failed: \(step)\n".utf8))
            exit(1)
        }
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
        step = name
        guard try condition() else { throw SyncError.invalidRecord }
    }

    private static func contents(_ context: ModelContext) throws -> [SyncKey: Data] {
        var rows = [SyncKey: Data]()
        for row in try SyncRecords(context).local {
            guard try rows.updateValue(row.encoded(), forKey: row.key) == nil else { throw SyncError.duplicate(row.key) }
        }
        return rows
    }

    private static func check() async throws {
        let script = try Script()
        let phone = try DemoScreen.goldTrades.makeContainer()
        let pad = try DemoScreen.empty.makeContainer()
        let a = phone.mainContext, b = pad.mainContext
        let first = SheetSync(store: phone, transport: script.send)
        let second = SheetSync(store: pad, transport: script.send)
        let password = UUID().uuidString
        step = "prepare all record kinds"
        try seed(a)
        try await first.device.turnOn(password: password)
        guard let epoch = try StoredSyncState.read(in: a)?.epoch else { throw SyncError.invalidRecord }
        let cipher = try first.keys.cipher(for: epoch)
        let example = SyncChange.delete(SyncKey(kind: .notice, id: UUID().uuidString))
        let sealed = try cipher.seal(example, sequence: 1)
        try expect(try cipher.open(sequence: 1, body: sealed) == example, "authenticated round trip")
        try expect((try? cipher.open(sequence: 2, body: sealed)) == nil, "moved ciphertext rejected")
        let replacement = SyncCipher(epoch: UUID().uuidString, key: cipher.key)
        try expect((try? replacement.open(sequence: 1, body: sealed)) == nil, "other epoch rejected")
        let original = try contents(a)
        try expect(Set(original.keys.map(\.kind)).count == 11, "all eleven kinds")
        let writes = script.writes
        try await second.connect(code: "https://script.google.com/macros/s/demo/exec#" + UUID().uuidString)
        second.device = DeviceSync(sheet: second)
        try expect(second.device.state == .join && !second.waitingForRestore, "join offered")
        do {
            try await second.device.join(password: UUID().uuidString, replacingLocalData: false)
            try expect(false, "wrong password accepted")
        } catch SheetSyncError.password {}
        try expect(script.writes == writes && !second.device.isOn, "no writes before join")
        step = "join iPad"
        script.duringPull = {
            b.insert(StoredSummaryPreference())
            try b.save()
        }
        do {
            try await second.device.join(password: password, replacingLocalData: true)
            try expect(false, "join erased a concurrent save")
        } catch SheetSyncError.confirmation {}
        try expect(try b.fetchCount(FetchDescriptor<StoredSummaryPreference>()) == 1 && !second.device.isOn,
                   "concurrent save retained")
        for row in try b.fetch(FetchDescriptor<StoredSummaryPreference>()) { b.delete(row) }
        try b.save()
        try await second.device.join(password: password, replacingLocalData: false)
        try expect(try contents(b) == original, "initial records equal")
        try expect(try MissingNoticeStore.gaps(in: b).map(\.id).sorted() == MissingNoticeStore.gaps(in: a).map(\.id).sorted(),
                   "gap decisions portable")
        do {
            try RestoreFiles.requireSyncOff(in: a)
            try expect(false, "restore allowed while on")
        } catch SheetSyncError.turnOff {}

        func converge(_ name: String) async throws {
            step = name
            try await first.device.syncNow()
            try await second.device.syncNow()
            try await first.device.syncNow()
            try expect(try contents(a) == contents(b), name)
        }
        let cardA = try asset("Sổ mẫu", in: a)
        let cardB = try asset("Sổ mẫu", in: b)
        let originalID = cardA.persistentModelID
        let unchanged = try StoredSyncState.read(in: a)?.cursor
        cardA.name = "Bản nháp"
        do {
            try await first.device.syncNow()
            try expect(false, "unsaved edit accepted")
        } catch SheetSyncError.unsaved {}
        try expect(try a.hasChanges && cardA.name == "Bản nháp" && StoredSyncState.read(in: a)?.cursor == unchanged,
                   "unsaved edit preserved")
        a.rollback()
        let purchase = try add(701, "Vé tàu", card: cardA, in: a)
        try add(809, "Bánh", card: cardB, in: b)
        try await converge("offline purchases")
        try expect(cardA.wallet(bank: nil).amount == 98_490 && cardB.wallet(bank: nil).amount == 98_490,
                   "both entries posted")
        let other = try notice("Vé tàu", in: b)
        purchase.memo = "Vé sáng"
        other.memo = "Vé chiều"
        try AssetStore.setAmount(103_000, id: cardA.persistentModelID, in: a)
        try AssetStore.setAmount(105_000, id: cardB.persistentModelID, in: b)
        try await converge("edit against edit")
        try expect(purchase.memo == "Vé chiều" && cardA.amount == 105_000 && originalID == cardA.persistentModelID,
                   "later typed amount and edit win in place")
        purchase.memo = "Vé tối"
        try a.save()
        try NoticeStore.delete(other, in: b)
        try await converge("edit against delete")
        try expect(try a.fetch(FetchDescriptor<StoredNotice>()).allSatisfy { $0.memo != "Vé tối" },
                   "deleted edit absent")
        try expect(try !a.fetch(FetchDescriptor<PendingSheetDeletion>()).isEmpty, "notice deletion queued")

        let spare = try asset("Thẻ phụ", in: b)
        try AssetStore.delete(id: asset("Thẻ phụ", in: a).persistentModelID, in: a)
        try add(211, "Gửi xe", card: spare, in: b)
        try await converge("card deleted during posting")
        try expect(try notice("Gửi xe", in: a).card == nil, "posted entry survives without card")

        guard let debtA = try a.fetch(FetchDescriptor<StoredCredit>()).first,
              let debtB = try b.fetch(FetchDescriptor<StoredCredit>()).first else { throw SyncError.invalidRecord }
        try CreditStore.delete(id: debtA.persistentModelID, in: a)
        let move = CreditMoveDraft(creditID: debtB.persistentModelID, transfer: .payDebt, amount: 310,
                                   card: .asset(cardB.persistentModelID), note: "Trả một phần")
        try CreditStore.record(move, accepting: [], in: b)
        try await converge("credit deleted during payment")
        let paid = try notice("Trả một phần", in: a)
        try expect(paid.credit == nil && paid.creditAt == nil && paid.amount == 310, "payment detached")

        try add(517, "Cốc giấy", card: cardA, in: a)
        try add(517, "Cốc giấy", card: cardB, in: b)
        try await converge("same purchase entered twice")
        for context in [a, b] {
            let pair = try context.fetch(FetchDescriptor<StoredNotice>()).filter { $0.memo == "Cốc giấy" }
            try expect(pair.count == 2 && pair.filter(\.possibleDuplicate).count == 1, "one possible duplicate")
        }
        let sale = GoldTradeDraft(isBuy: false, kind: .sjc, chi: 4, pricePerChi: 12_000_000, date: Date(), note: "")
        for context in [a, b] { try GoldTradeStore.save(sale, editing: nil, in: context) }
        try await converge("oversold gold")
        try expect(try GoldTradeStore.ledger(in: a) == GoldTradeStore.ledger(in: b), "valid gold ledger")
        try expect(second.device.goldMessage?.contains("4 chỉ SJC") == true, "dropped sale message")
        guard let sold = try GoldTradeStore.trades(in: a).first(where: { !$0.isBuy && $0.chi == 4 }) else {
            throw SyncError.invalidRecord
        }
        try GoldTradeStore.delete(id: sold.id, in: a)
        try await converge("remote gold deletion")
        try expect(try b.fetch(FetchDescriptor<PendingGoldDeletion>()).contains { $0.syncID == sold.id },
                   "gold deletion queued")

        for i in 0...1 {
            let left = try RecurringStore.waiting(in: a).first
            let right = try RecurringStore.waiting(in: b).first
            guard let left, let right, left.id == right.id else { throw SyncError.invalidRecord }
            try RecurringStore.record(left.id, entry: left.entry, in: a)
            if i == 0 { try RecurringStore.record(right.id, entry: right.entry, in: b) }
            else { try RecurringStore.skip(right.id, in: b) }
            try await converge(i == 0 ? "same recurring month" : "record against skip")
            try expect(try a.fetch(FetchDescriptor<StoredNotice>()).filter { $0.memo == "Vé tháng" }.count == i + 1,
                       "one entry per month")
        }

        try await consistency(a, b, converge: converge)
        step = "recurring ID collision"
        try checkRecurringCollision()
        step = "lost reply"
        cardA.name = "Sổ mới"
        try a.save()
        script.loseCommit = true
        do {
            try await first.device.syncNow()
            try expect(false, "commit reply should be lost")
        } catch SheetSyncError.network {}
        first.device = DeviceSync(sheet: first)
        try expect(try first.device.isOn && StoredSyncState.read(in: a)?.uploadID != nil, "upload ID persisted")
        try await second.device.syncNow()
        try expect(cardB.name == "Sổ mới", "lost upload visible to peer")
        cardB.name = "Sổ cuối"
        try b.save()
        try await second.device.syncNow()
        try await first.device.syncNow()
        try expect(cardA.name == "Sổ cuối", "peer edit after lost reply survives")
        let quiet = script.pushes
        try await converge("quiet cycles")
        try expect(quiet == script.pushes, "no quiet uploads")
        let visible = script.writes
        await first.poll()
        try expect(visible == script.writes, "quiet poll only pulls")
        second.device = DeviceSync(sheet: second)
        try expect(second.device.goldMessage != nil && second.device.lastSuccess != nil, "offline restart status")

        step = "interrupted multi-call upload"
        let before = try contents(b)
        // Force both the upload and the following pull across page boundaries.
        for i in 0...1000 {
            let suffix = (0..<36).map { _ in UUID().uuidString }.joined()
            a.insert(StoredIgnoredGap("demo-\(i)-" + suffix))
        }
        try a.save()
        script.cut = true
        do {
            try await first.device.syncNow()
            try expect(false, "staged call should be cut")
        } catch SheetSyncError.network {}
        try expect(!script.cut, "first nonfinal call staged")
        try await second.device.syncNow()
        try expect(try contents(b) == before, "uncommitted rows invisible")
        guard let behind = script.visible else { throw SyncError.invalidRecord }
        let priorPushes = script.pushes
        script.afterStage = {
            cardB.name = "Sổ chung"
            try b.save()
            try await second.device.syncNow()
        }
        try await first.device.syncNow()
        try expect(cardA.name == "Sổ chung" && script.pushes >= priorPushes + 5, "stale upload pulled and resealed")
        let refused = try await script.send(behind)
        try expect(!refused.ok && refused.code == "stale", "behind visible write refused")
        let pages = script.pulls
        try await second.device.syncNow()
        try expect(script.pulls >= pages + 2, "read all pull pages")
        try expect(try contents(a) == contents(b), "multi-call retry complete")
        for gap in try a.fetch(FetchDescriptor<StoredIgnoredGap>()) where gap.key.hasPrefix("demo-") { a.delete(gap) }
        try a.save()
        try await converge("gap removals")

        step = "migration and replacement"
        let directory = try BackupArchive.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("notices.store")
        try Legacy15.create(url)
        let migrated = try NoticeStore.openStore(at: url)
        let old = migrated.mainContext
        try expect(try old.fetch(FetchDescriptor<StoredAsset>()).first?.syncKey != nil && !old.hasChanges,
                   "1.5 card key filled and saved")
        let oldIDs = try old.fetch(FetchDescriptor<StoredNotice>()).compactMap(\.syncID)
        let oldGap = try old.fetch(FetchDescriptor<StoredIgnoredGap>()).first?.key ?? ""
        try expect(oldIDs.count == 2 && oldIDs.allSatisfy { oldGap.contains($0) }, "1.5 gap rewritten")
        let third = SheetSync(store: migrated, transport: script.send)
        try await third.connect(code: "https://script.google.com/macros/s/demo/exec#" + UUID().uuidString)
        do {
            try await third.device.join(password: password, replacingLocalData: false)
            try expect(false, "unconfirmed join")
        } catch SheetSyncError.confirmation {}
        try await third.device.join(password: password, replacingLocalData: true)
        try expect(try contents(old) == contents(a), "1.5 store joined")
        step = "backup strips journal metadata"
        let backupPassword = UUID().uuidString
        let key = try BackupKey.derive(backupPassword)
        let sealedBackup = try BackupArchive.seal(store: url, key: key)
        let copy = directory.appendingPathComponent("copy.store")
        try BackupArchive.open(sealedBackup, password: backupPassword).write(to: copy)
        let restored = try NoticeStore.openStore(at: copy)
        try expect(try contents(restored.mainContext) == contents(old) &&
                   restored.mainContext.fetchCount(FetchDescriptor<StoredSyncBase>()) == 0 &&
                   StoredSyncState.read(in: restored.mainContext) == nil &&
                   old.fetchCount(FetchDescriptor<StoredSyncBase>()) > 0, "only snapshot loses sync rows")
        let newPassword = UUID().uuidString
        var joinedDuringStart = false
        try second.device.leave()
        // Force another multi-call start and join from the still-committed old journal.
        for i in 0...1000 { a.insert(StoredIgnoredGap("replacement-\(i)")) }
        try a.save()
        script.afterStage = {
            try await second.device.join(password: password, replacingLocalData: true)
            joinedDuringStart = try contents(b) == contents(old)
        }
        try await first.device.takeOver(password: newPassword)
        try expect(joinedDuringStart, "join during staged replacement sees old history")
        await second.sync()
        try expect(second.device.state == .joinAgain, "epoch change requires rejoin")
        await third.sync()
        try expect(third.device.state == .joinAgain, "other peer detects replacement")
        try await second.device.join(password: newPassword, replacingLocalData: true)
        try expect(try contents(a) == contents(b), "replacement rejoined")
        step = "damaged or missing journal"
        for remove in [false, true] {
            try script.damage(remove: remove)
            do {
                try await first.device.syncNow()
                try expect(false, "damaged history accepted")
            } catch SheetSyncError.syncLayout {}
            try expect(first.device.state == .failed(SheetSyncError.syncLayout.localizedDescription), "damage explained")
            try await first.device.takeOver(password: newPassword)
            try expect(first.device.isOn, "takeover repairs history")
        }
        script.loseCommit = true
        do {
            try await first.device.takeOver(password: password)
            try expect(false, "lost replacement reply expected")
        } catch SheetSyncError.network {}
        first.device = DeviceSync(sheet: first)
        try await first.device.syncNow()
        try expect(try StoredSyncState.read(in: a)?.starting == nil && first.device.isOn, "start recovered by header")
        let kept = try contents(a)
        try first.device.leave()
        let priorWrites = script.writes
        do {
            try await first.device.syncNow()
            try expect(false, "left device wrote to a linked sheet")
        } catch SheetSyncError.syncOn {}
        try expect(script.writes == priorWrites, "no visible writes after leaving")
        try expect(try contents(a) == kept && !first.device.isOn && a.fetchCount(FetchDescriptor<StoredSyncBase>()) == 0,
                   "leave forgets base only")
    }

    private static func asset(_ name: String, in context: ModelContext) throws -> StoredAsset {
        guard let row = try context.fetch(FetchDescriptor<StoredAsset>()).first(where: { $0.name == name })
        else { throw SyncError.invalidRecord }
        return row
    }

    private static func notice(_ memo: String, in context: ModelContext) throws -> StoredNotice {
        guard let row = try context.fetch(FetchDescriptor<StoredNotice>()).first(where: { $0.memo == memo })
        else { throw SyncError.invalidRecord }
        return row
    }

    @discardableResult
    private static func add(_ amount: Int64, _ memo: String, card: StoredAsset, in context: ModelContext) throws -> StoredNotice {
        let draft = EntryDraft(amount: amount, content: memo, card: .asset(card.persistentModelID))
        let id = try EntryStore.save(draft, editing: nil, accepting: [], in: context)
        return try EntryStore.record(id, in: context)
    }

    private static func seed(_ context: ModelContext) throws {
        let id = try AssetStore.add(name: "Sổ mẫu", in: context)
        let spare = try AssetStore.add(name: "Thẻ phụ", in: context)
        try AssetStore.setAmount(100_000, id: id, in: context)
        try AssetStore.setAmount(1_000, id: spare, in: context)
        let category = try EntryStore.addCategory(name: "Vật liệu mẫu", direction: .outgoing, in: context)
        let credit = CreditDraft(kind: .loan, name: "Khoản mẫu", amount: 2_000, paymentsAreSpending: true,
                                 spendingCategoryID: category.id, remindersOn: false)
        try CreditStore.save(credit, editing: nil, in: context)
        try BudgetStore.set(limit: 5_000, categoryID: category.id, in: context)
        let calendar = LedgerFormat.calendar
        let start = Report.shift(Ledger.month(of: Date(), calendar: calendar), by: -1, period: .month, calendar: calendar)
        let draft = EntryDraft(amount: 727, categoryID: category.id, content: "Vé tháng", card: .asset(id))
        try RecurringStore.save(RecurringDraft(entry: draft, day: 1, start: start), editing: nil, in: context)
        try MonthlySummary.setEnabled(false, in: context)
        context.insert(StoredCategoryRule(CategoryRule(id: UUID().uuidString, words: ["MẪU"], source: "demo",
                                                       direction: .outgoing, categoryID: category.id)))
        try context.save()
        DailyTotal.record(in: context, now: Date().addingTimeInterval(-172_800))
        try FeatureDemo.seedGap(in: context)
        guard let gap = try MissingNoticeStore.gaps(in: context).first(where: { $0.difference == -250_000 }) else {
            throw SyncError.invalidRecord
        }
        try MissingNoticeStore.ignore(gap, in: context)
    }

    private static func checkRecurringCollision() throws {
        let container = try DemoScreen.empty.makeContainer()
        let context = container.mainContext
        let start = Ledger.month(of: Date(), calendar: LedgerFormat.calendar)
        let draft = RecurringDraft(entry: EntryDraft(amount: 404, content: "Vé mẫu"), day: 1, start: start)
        try RecurringStore.save(draft, editing: nil, in: context)
        guard let due = try RecurringStore.waiting(in: context).first,
              let rule = try context.fetch(FetchDescriptor<StoredRecurring>()).first else { throw SyncError.invalidRecord }
        func record() throws -> StoredNotice {
            let id = try RecurringStore.record(due.id, entry: due.entry, in: context)
            return try EntryStore.record(id, in: context)
        }
        let original = try record()
        guard let key = original.syncID, UUID(uuidString: key) != nil else { throw SyncError.invalidRecord }
        rule.handled = []
        try context.save()
        let reused = try record()
        try expect(reused.syncID != key, "existing occurrence ID protected")
        try NoticeStore.delete(original, in: context)
        rule.handled = []
        try context.save()
        let afterDelete = try record()
        try expect(afterDelete.syncID != key && afterDelete.syncID != reused.syncID, "pending occurrence ID protected")
    }

    private static func consistency(_ a: ModelContext, _ b: ModelContext,
                                    converge: (String) async throws -> Void) async throws {
        step = "remote category deletion"
        guard let category = try a.fetch(FetchDescriptor<StoredCategory>()).first else { throw SyncError.invalidRecord }
        let id = category.key
        try EntryStore.deleteCategory(id: id, in: a)
        let draft = EntryDraft(amount: 661, categoryID: id, content: "Vải mẫu")
        try EntryStore.save(draft, editing: nil, accepting: [], in: b)
        try CreditStore.save(CreditDraft(kind: .loan, name: "Khoản phụ", amount: 940,
                                         paymentsAreSpending: true, spendingCategoryID: id, remindersOn: false),
                             editing: nil, in: b)
        try BudgetStore.set(limit: 7_000, categoryID: id, in: b)
        try await converge("remote category deletion")
        for context in [a, b] {
            try expect(try context.fetch(FetchDescriptor<StoredNotice>()).allSatisfy { $0.categoryID != id } &&
                       context.fetch(FetchDescriptor<StoredRecurring>()).allSatisfy { $0.categoryID != id } &&
                       context.fetch(FetchDescriptor<StoredCredit>()).allSatisfy { $0.spendingCategoryID != id } &&
                       context.fetchCount(FetchDescriptor<StoredCategoryRule>()) == 0 &&
                       context.fetchCount(FetchDescriptor<StoredBudget>()) == 0, "category cleanup")
        }
        step = "gold card conflict"
        let extra = StoredAsset(name: "Vàng phụ", colorIndex: 1, sortOrder: 31)
        extra.syncKey = "zz-empty"
        extra.usesGoldTrades = true
        a.insert(extra)
        let used = StoredAsset(name: "Vàng khác", colorIndex: 1, sortOrder: 32)
        used.syncKey = "zz-used"
        used.amount = 1_000
        used.updatedAt = Date().addingTimeInterval(-60)
        b.insert(used)
        try b.save()
        try add(119, "Phí mẫu", card: used, in: b)
        used.usesGoldTrades = true
        for card in try b.fetch(FetchDescriptor<StoredAsset>()) where card !== used && card.usesGoldTrades {
            card.usesGoldTrades = false
        }
        let winner = StoredAsset(name: "Vàng mới", colorIndex: 2, sortOrder: 33)
        winner.syncKey = "00-gold"
        winner.usesGoldTrades = true
        for card in try a.fetch(FetchDescriptor<StoredAsset>()) where card.usesGoldTrades && card !== extra {
            card.usesGoldTrades = false
        }
        a.insert(winner)
        try a.save()
        try b.save()
        try await converge("gold card conflict")
        let assets = try a.fetch(FetchDescriptor<StoredAsset>())
        try expect(assets.filter(\.usesGoldTrades).count == 1 && winner.usesGoldTrades &&
                   !assets.contains { $0.syncKey == "zz-empty" }
                   && !used.usesGoldTrades && used.amount == 0, "one gold card and retained posting")
        let isolated = try DemoScreen.empty.makeContainer()
        let context = isolated.mainContext
        _ = try AssetStore.load(in: context)
        try AssetStore.rename("Quỹ dự phòng", id: asset("Vàng", in: context).persistentModelID, in: context)
        let trade = GoldTradeDraft(isBuy: true, kind: .ring, chi: 1, pricePerChi: 1_000, date: Date(), note: "")
        try GoldTradeStore.save(trade, editing: nil, in: context)
        try expect(try asset("Vàng", in: context).syncKey == "gold-book", "automatic gold card key")
    }

    @MainActor
    private final class Script {
        private let js: JSContext
        var writes = 0
        var pushes = 0
        var pulls = 0
        var visible: VisibleWrite?
        var cut = false
        var loseCommit = false
        var duringPull: (@MainActor () throws -> Void)?
        var afterStage: (@MainActor () async throws -> Void)?

        init() throws {
            guard let root = ProcessInfo.processInfo.environment["SYNC_SOURCES"], let js = JSContext() else {
                throw SheetSyncError.response
            }
            self.js = js
            for file in ["mock.js", "Code.gs"] {
                let url = URL(fileURLWithPath: root).appendingPathComponent(file)
                js.evaluateScript(try String(contentsOf: url, encoding: .utf8))
                guard js.exception == nil else { throw SheetSyncError.response }
            }
            js.evaluateScript("""
                connectPhone();
                function submit(text) {
                    const input = JSON.parse(text);
                    input.token = PropertiesService.getScriptProperties().getProperty('token');
                    return doPost({postData:{contents:JSON.stringify(input)}}).text;
                }
                """)
            guard js.exception == nil else { throw SheetSyncError.response }
        }

        func send(_ request: any Encodable) async throws -> SheetSync.Reply {
            let text = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
            guard let output = js.objectForKeyedSubscript("submit")?.call(withArguments: [text])?.toString(),
                  js.exception == nil else { throw SheetSyncError.response }
            let result = try JSONDecoder().decode(SheetSync.Reply.self, from: Data(output.utf8))
            if (request as? SyncRequest)?.action == "syncPull" {
                pulls += 1
                let hook = duringPull
                duringPull = nil
                try hook?()
            }
            if let push = request as? SyncRequest, push.action == "syncPush" {
                pushes += 1
                writes += 1
                if result.ok && push.done == false {
                    if cut { cut = false; throw SheetSyncError.network }
                    let hook = afterStage
                    afterStage = nil
                    try await hook?()
                }
                if result.ok && push.done == true && loseCommit {
                    loseCommit = false
                    throw SheetSyncError.network
                }
            } else if let payload = request as? VisibleWrite {
                visible = payload
                writes += 1
            } else if request is SheetPayload { writes += 1 }
            return result
        }

        func damage(remove: Bool) throws {
            js.evaluateScript("""
                (() => {
                    const book = SpreadsheetApp.getActiveSpreadsheet();
                    const tab = book.getSheetByName('Đồng bộ');
                    if (\(remove)) book.deleteSheet(tab);
                    else tab.getRange(1, 1).setValues([['?']]);
                })()
                """)
            guard js.exception == nil else { throw SyncError.invalidRecord }
        }
    }
}

// Freeze the 1.5 relationship graph, without syncKey or the two new entities.
private enum Legacy15 {
    @Model final class StoredAsset {
        @Relationship(deleteRule: .nullify, inverse: \StoredNotice.card) var entries: [StoredNotice]?
        @Relationship(deleteRule: .nullify, inverse: \StoredNotice.otherCard) var otherEntries: [StoredNotice]?
        @Relationship(deleteRule: .nullify, inverse: \EntryPreference.lastCard) var preferences: [EntryPreference]?
        var name: String
        var isAutomatic: Bool
        var walletRole: String?
        var amount: Int64 = 0
        var updatedAt: Date?
        var holdingsData: Data?
        var usesGoldTrades: Bool = false
        var colorIndex: Int
        var sortOrder: Int

        init() {
            name = "Ví mẫu"
            walletRole = ""
            isAutomatic = false
            colorIndex = 0
            sortOrder = 1
        }
    }

    @Model final class StoredNotice {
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

        init(_ date: Date) {
            source = "manual"
            isManual = true
            processed = true
            title = ""
            subtitle = ""
            body = ""
            receivedAt = date
            direction = "outgoing"
            amount = 200
        }
    }

    @Model final class StoredCredit {
        @Relationship(deleteRule: .nullify, inverse: \StoredNotice.credit) var entries: [StoredNotice]?
        var reminderID: String
        var rawKind: String
        var name: String
        var typed: Int64 = 0
        var typedAt: Date
        var createdAt: Date
        var updatedAt: Date
        var dueDateKey: Int?
        var dueDay: Int?
        var statementDay: Int?
        var settledStatement: Int?
        var limit: Int64?
        var installment: Int64?
        var planData: Data?
        var paymentsAreSpending = false
        var spendingCategoryID: String?
        var note = ""
        var remindersOn = true
        var reminderDays: [Int] = []
        var hour = 9
        var minute = 0
        var colorIndex: Int

        init(kind: CreditKind, name: String, colorIndex: Int, now: Date) {
            reminderID = UUID().uuidString
            rawKind = kind.rawValue
            self.name = name
            self.colorIndex = colorIndex
            createdAt = now
            typedAt = now
            updatedAt = now
        }
    }

    @Model final class EntryPreference {
        var lastCard: StoredAsset?

        init() {}
    }

    @Model final class StoredRecurring {
        var key = ""
        var content = ""
        var amount: Int64?
        var direction = ""
        var categoryID: String?
        var asset: StoredAsset?
        var credit: StoredCredit?
        var day = 1
        var everyMonths = 1
        var startKey = 0
        var endKey: Int?
        var handled: [Int] = []

        init() {
            key = UUID().uuidString
        }
    }

    @MainActor static func create(_ url: URL) throws {
        try autoreleasepool {
            let schema = Schema([StoredNotice.self, StoredAsset.self, PendingSheetDeletion.self,
                                 StoredGoldDay.self, StoredCoinPrice.self, StoredGoldTrade.self, PendingGoldDeletion.self,
                                 StoredCategory.self, EntryPreference.self, StoredCredit.self, DailyTotal.self,
                                 StoredBudget.self, StoredCategoryRule.self, StoredIgnoredGap.self,
                                 StoredRecurring.self, StoredSummaryPreference.self])
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(container)
            let asset = StoredAsset()
            let rows = [StoredNotice(Date().addingTimeInterval(-3600)), StoredNotice(Date())]
            context.insert(asset)
            for row in rows {
                context.insert(row)
                row.card = asset
            }
            try context.save()
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let ids = try rows.map { try encoder.encode($0.persistentModelID).base64EncodedString() }
            context.insert(StoredIgnoredGap((["demo"] + ids).map { "\($0.utf8.count):\($0)" }.joined()))
            try context.save()
        }
    }
}
#endif
