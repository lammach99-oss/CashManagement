import Foundation
import XCTest
@testable import CashCore

final class MomoAudit2Tests: XCTestCase {
    private typealias Book = Posting<String>
    private typealias Row = Book.Row
    private let sender = String(repeating: "0", count: 10)

    private func at(_ seconds: Int) -> Date {
        Date(timeIntervalSince1970: 1_800_000_000 + Double(seconds))
    }

    private var now: Date { at(100_000) }

    private func book(_ rows: [Row] = [], anchor: Int = 0, cash: Int64 = 200_000) -> Book {
        Book(rows: rows, cards: [
            .init(id: "bank", role: .automatic, typed: 500_000, updatedAt: at(0)),
            .init(id: "cash", role: .cash, typed: cash, updatedAt: at(anchor))
        ], confirmedSenders: [sender])
    }

    private func parse(_ input: BankNotice) throws -> Transaction {
        guard case let .parsed(tx) = BankParser.parse(input) else { throw Book.Failure.unavailable }
        return tx
    }

    private func row(_ id: String, _ second: Int, _ source: BankSource, _ title: String, _ body: String) throws -> Row {
        let input = BankNotice(source: source, title: title, subtitle: "", body: body, receivedAt: at(second))
        let tx = try parse(input)
        var value = Row(id: id, date: at(second), amount: tx.amount, direction: tx.direction)
        value.syncID = id
        value.notice = input
        value.arrivedAt = at(second)
        value.account = tx.accountLast4
        value.balance = tx.balance
        return value
    }

    private func debit(_ id: String = "d", _ second: Int = 10) throws -> Row {
        let text = "NAP VI MOMO 000 50000 VND 01/01/2026 10:00:00"
        return try row(id, second, .techcombank, "- VND 50,000", "Số dư: VND 450,000\n" + text)
    }

    private func credit(_ id: String = "c") throws -> Row {
        try row(id, 10, .techcombank, "+ VND 50,000",
                "TK: 0000\nSố dư: VND 550,000\n1-\(sender)-X chuyen tien qua MoMo")
    }

    private func topUp() throws -> Row {
        try row("t", 20, .momo, "Nạp tiền thành công",
                "Quý Khách đã nạp thành công số tiền 50.000 ₫ từ Ngân hàng Techcombank vào Ví MoMo.")
    }

    private func sent(_ id: String = "s", _ second: Int = 20, suffix: String = "0000") throws -> Row {
        try row(id, second, .momo, "Chuyển tiền thành công",
                "Bạn đã chuyển thành công số tiền 50.000 đ đến X (Techcombank), số tài khoản ***\(suffix).")
    }

    private func shop(_ id: String, _ second: Int) throws -> Row {
        try row(id, second, .momo, "Thanh toán X thành công",
                "Bạn đã thực hiện thanh toán thành công cho X với số tiền 50.000đ. Nhấn để kiểm tra giao dịch ngay bạn nhé.")
    }

    private func manual(move: Bool) -> Row {
        var r = Row(id: "typed", date: at(20), amount: 50_000, direction: .outgoing)
        r.syncID = r.id
        r.card = move ? "bank" : "cash"
        if move { r.otherCard = "cash" }
        return r
    }

    private func rebuild(_ ledger: inout Book) throws {
        try ledger.apply(.rebuild, now: now)
        let once = ledger.rows
        try ledger.apply(.rebuild, now: now)
        XCTAssertTrue(ledger.rows == once)
    }

    func testUpgradeBatchOf100ConsumesOneTypedTwinExactlyOnce() throws {
        var ledger = book(cash: 6_000_000)
        try ledger.apply(.entry(manual(move: false)), now: at(20))
        let batch = try (0..<100).map { try shop("shop\($0)", 20 + $0) }
        try ledger.apply(.notices(batch), now: now)
        try ledger.apply(.notices(batch), now: now)
        try rebuild(&ledger)
        XCTAssertEqual(ledger.rows.values.filter(\.matchesEntry).count, 1)
        XCTAssertEqual(ledger.rows.values.filter { $0.item.isCounted }.count, 100)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 1_000_000)
    }

    func testConfirmedCreditDoesNotHideTransferToDifferentAccount() throws {
        let c = try credit()
        let unrelated = try sent("other", 11, suffix: "1111")
        let own = try sent("own", 12)
        for order in [[c, unrelated, own], [c, own, unrelated], [own, unrelated, c],
                      [own, c, unrelated], [unrelated, c, own], [unrelated, own, c]] {
            var ledger = book()
            for item in order { try ledger.apply(.notice(item), now: now) }
            try rebuild(&ledger)
            XCTAssertEqual(ledger.rows["other"]?.item.isCounted, true)
            XCTAssertEqual(ledger.rows["own"]?.possibleDuplicate, true)
        }
        // A transfer started inside the app may have no MoMo notice at all.
        var ledger = book()
        try ledger.apply(.notices([c, unrelated]), now: now)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 100_000)
    }

    func testDeleteJoinedDebitReassignsHoldBeforeReturning() throws {
        var ledger = book()
        try ledger.apply(.notices([credit(), sent(), sent("copy", 21)]), now: now)
        try ledger.apply(.join("c", "s"), now: now)
        try ledger.apply(.delete("s"), now: now)
        let saved = ledger.wallet("cash")?.amount
        XCTAssertEqual(saved, 150_000)
        XCTAssertEqual(ledger.rows["copy"]?.possibleDuplicate, true)
        try rebuild(&ledger)
        XCTAssertEqual(saved, ledger.wallet("cash")?.amount)
    }

    func testArrivalOrderCannotMoveCreditAcrossTypedBalance() throws {
        let early = try debit("early", 10)
        let late = try debit("late", 20)
        for order in [[early, late], [late, early]] {
            var ledger = book(anchor: 15, cash: 250_000)
            for item in order { try ledger.apply(.notice(item), now: now) }
            try rebuild(&ledger)
            XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
            XCTAssertEqual(ledger.rows.values.first { $0.transfer != nil }?.otherEnteredAt, at(10))
        }
    }

    func testDelayedExactReplayDoesNotPostTwiceOrDefeatUndo() throws {
        for undo in [false, true] {
            var ledger = book()
            try ledger.apply(.notice(debit()), now: now)
            if undo { try ledger.apply(.unmark("d"), now: now) }
            try ledger.apply(.notice(debit("replayed", 611)), now: now)
            try ledger.apply(.notice(debit("nextDay", 90_000)), now: now)
            try rebuild(&ledger)
            XCTAssertEqual(ledger.wallet("cash")?.amount, undo ? 200_000 : 250_000)
        }
    }

    func testExactReplayWithoutBalanceDoesNotPostTwice() throws {
        var ledger = book()
        for (id, second) in [("first", 10), ("again", 11)] {
            let r = try row(id, second, .techcombank, "- VND 50,000",
                            "NAP VI MOMO 000 50000 VND 01/01/2026 10:00:00")
            try ledger.apply(.notice(r), now: now)
        }
        try rebuild(&ledger)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
    }

    func testDeletingTypedMoveReleasesExactBankTopUpAsMove() throws {
        var ledger = book()
        try ledger.apply(.entry(manual(move: true)), now: at(20))
        try ledger.apply(.notice(debit()), now: now)
        XCTAssertEqual(ledger.rows["d"]?.matchesEntry, true)
        try ledger.apply(.delete("typed"), now: now)
        try rebuild(&ledger)
        XCTAssertEqual(ledger.rows["d"]?.transfer, .betweenCards)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
    }

    func testIndependentTypedMoveAndAutomaticMoveDoNotPostTwiceOnMerge() throws {
        var a = book(), b = book()
        try a.apply(.entry(manual(move: true)), now: at(20))
        try b.apply(.notice(debit()), now: now)
        var merged = book(Array(a.rows.values) + Array(b.rows.values))
        try rebuild(&merged)
        XCTAssertEqual(merged.rows["d"]?.matchesEntry, true)
        XCTAssertEqual(merged.wallet("cash")?.amount, 250_000)
        XCTAssertEqual(merged.wallet("bank")?.amount, 450_000)
    }

    func testBankAfterExplicitCountJoinsInsteadOfCreditingCashAgain() throws {
        var ledger = book()
        try ledger.apply(.notice(topUp()), now: now)
        try ledger.apply(.count("t", true), now: now)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
        try ledger.apply(.notice(debit("d", 900)), now: now)
        XCTAssertEqual(ledger.rows["t"]?.countedByUser, true)
        XCTAssertNotNil(ledger.rows["d"]?.joinID)
        XCTAssertEqual(ledger.rows["d"]?.joinID, ledger.rows["t"]?.joinID)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
    }

    func testCountJoinAndUndoRestoreTheExplicitCount() throws {
        var ledger = book()
        try ledger.apply(.notice(topUp()), now: now)
        try ledger.apply(.count("t", true), now: now)
        try ledger.apply(.notice(debit()), now: now)
        XCTAssertNotNil(ledger.rows["d"]?.joinID)
        try rebuild(&ledger)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
        try ledger.apply(.unmark("t"), now: now)
        try rebuild(&ledger)
        XCTAssertEqual(ledger.rows["t"]?.countedByUser, true)
        XCTAssertNil(ledger.rows["d"]?.joinID)
        XCTAssertNil(ledger.rows["t"]?.joinID)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
        try ledger.apply(.count("t", false), now: now)
        XCTAssertEqual(ledger.rows["t"]?.possibleDuplicate, true)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 200_000)
    }

    func testCountedTopUpsJoinNearestBankOnceThrough24Hours() throws {
        for gap in [86_400, 86_401] {
            var ledger = book()
            try ledger.apply(.notices([debit("d", 20 + gap), topUp()]), now: now)
            try ledger.apply(.count("t", true), now: now)
            try rebuild(&ledger)
            XCTAssertEqual(ledger.rows["t"]?.joinID != nil, gap == 86_400)
            XCTAssertEqual(ledger.wallet("cash")?.amount, gap == 86_400 ? 250_000 : 300_000)
        }
        var ledger = book()
        try ledger.apply(.notice(topUp()), now: now)
        try ledger.apply(.count("t", true), now: now)
        let far = try row("a", 100, .techcombank, "- VND 50,000", "NAP VI MOMO 001 50000 VND 01/01/2026 10:01:00")
        try ledger.apply(.notices([far, debit()]), now: now)
        try rebuild(&ledger)
        XCTAssertNil(ledger.rows["a"]?.joinID)
        XCTAssertNotNil(ledger.rows["t"]?.joinID)
        XCTAssertEqual(ledger.rows["t"]?.joinID, ledger.rows["d"]?.joinID)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 300_000)
    }

    func testRebuildPairsIndependentCountWithMoveButDoesNotMarkLegacyBankRows() throws {
        var phone = book(), tablet = book()
        try phone.apply(.notice(debit()), now: now)
        try tablet.apply(.notice(topUp()), now: now)
        try tablet.apply(.count("t", true), now: now)
        var merged = book(Array(tablet.rows.values) + Array(phone.rows.values))
        try rebuild(&merged)
        XCTAssertNotNil(merged.rows["d"]?.joinID)
        XCTAssertEqual(merged.wallet("cash")?.amount, 250_000)
        var legacy = book([try debit(), try credit()])
        try rebuild(&legacy)
        XCTAssertTrue(legacy.rows.values.allSatisfy { $0.transfer == nil })
    }

    func testTypedAfterAutomaticMoveMatchesAndReleases() throws {
        var ledger = book()
        try ledger.apply(.notice(debit()), now: now)
        try ledger.apply(.entry(manual(move: true)), now: at(20))
        XCTAssertTrue(ledger.warnings.contains(.duplicate("d")))
        try rebuild(&ledger)
        XCTAssertEqual(ledger.rows["d"]?.matchesEntry, true)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
        XCTAssertEqual(ledger.wallet("bank")?.amount, 450_000)
        try ledger.apply(.delete("typed"), now: now)
        XCTAssertEqual(ledger.rows["d"]?.transfer, .betweenCards)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
    }

    func testCountedReceiptAndTypedMoveCoverTheSameDepositInEveryOrder() throws {
        for order in ["dbt", "dtb", "bdt", "btd", "tdb", "tbd"] {
            var ledger = book()
            for step in order {
                switch step {
                case "d": try ledger.apply(.notice(debit()), now: now)
                case "b": try ledger.apply(.entry(manual(move: true)), now: at(20))
                default:
                    try ledger.apply(.notice(topUp()), now: now)
                    try ledger.apply(.count("t", true), now: now)
                }
            }
            try rebuild(&ledger)
            XCTAssertEqual(ledger.rows["d"]?.matchesEntry, true)
            XCTAssertNotNil(ledger.rows["t"]?.joinID)
            XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
            XCTAssertEqual(ledger.wallet("bank")?.amount, 450_000)
        }
    }

    func testUnknownAccountCanCoverOneTransferAndFullAccountUsesItsSuffix() throws {
        let masked = try sent("masked", 20, suffix: "1111")
        let unknown = try row("c", 10, .techcombank, "+ VND 50,000", "1-\(sender)-X chuyen tien qua MoMo")
        var ledger = book()
        try ledger.apply(.notices([unknown, masked]), now: now)
        XCTAssertEqual(ledger.rows["masked"]?.possibleDuplicate, true)
        let input = try row("full", 20, .momo, "Chuyển tiền thành công",
                            "Bạn đã chuyển thành công số tiền 50.000 đ đến X (Techcombank), số tài khoản 000000001111.")
        XCTAssertEqual(try parse(XCTUnwrap(input.notice)).walletEvent, .sentToBank("1111"))
    }

    func testOrphanedReceiptRevertsToItsOwnCountChoice() throws {
        for counted in [false, true] {
            var ledger = book()
            try ledger.apply(.notices([debit(), topUp()]), now: now)
            if counted { try ledger.apply(.count("t", true), now: now) }
            else { try ledger.apply(.join("d", "t"), now: now) }
            var remote = book([try XCTUnwrap(ledger.rows["t"])])
            try ledger.apply(.delete("d"), now: now)
            try rebuild(&remote)
            XCTAssertTrue(ledger.rows == remote.rows)
            XCTAssertNil(ledger.rows["t"]?.joinID)
            XCTAssertEqual(ledger.rows["t"]?.possibleDuplicate, !counted)
            XCTAssertEqual(ledger.wallet("cash")?.amount, counted ? 250_000 : 200_000)
        }
    }

    func testConfirmedSenderRematchesAfterDeletingManualCredit() throws {
        var ledger = book()
        let entry = Row(id: "manual", date: at(10), amount: 50_000, direction: .incoming)
        try ledger.apply(.entry(entry), now: at(10))
        try ledger.apply(.notice(credit()), now: now)
        XCTAssertEqual(ledger.rows["c"]?.matchesEntry, true)
        try ledger.apply(.delete("manual"), now: now)
        XCTAssertEqual(ledger.rows["c"]?.otherCard, "cash")
        XCTAssertEqual(ledger.wallet("cash")?.amount, 150_000)
    }

    // Project only the notice fields used in these conflicts.
    private func wireNotice(_ r: Row) -> SyncRecord {
        SyncRecord(kind: .notice, id: r.id, fields: [
            "isManual": .bool(r.notice == nil), "processed": .bool(true),
            "source": .string(r.notice?.source.rawValue ?? "manual"),
            "title": .string(r.notice?.title ?? ""), "body": .string(r.notice?.body ?? ""),
            "amount": .integer(r.amount), "direction": .string(r.direction.rawValue),
            "possibleDuplicate": .bool(r.possibleDuplicate), "matchesEntry": .bool(r.matchesEntry),
            "countedByUser": .bool(r.countedByUser), "repeatGroup": r.group.map(SyncValue.string) ?? .null,
            "categoryID": r.categoryID.map(SyncValue.string) ?? .null,
            "transferKind": r.transfer.map { .string($0.rawValue) } ?? .null,
            "card": r.card.map(SyncValue.string) ?? .null, "cardDelta": .integer(r.delta),
            "enteredAt": r.enteredAt.map(SyncValue.date) ?? .null,
            "otherCard": r.otherCard.map(SyncValue.string) ?? .null,
            "otherEnteredAt": r.otherEnteredAt.map(SyncValue.date) ?? .null,
            "joinID": r.joinID.map(SyncValue.string) ?? .null
        ])
    }

    func testLegacyRecountCannotReleaseHeldTopUpOnPullOrJoin() throws {
        var ledger = book()
        try ledger.apply(.notices([debit(), topUp()]), now: now)
        let base = ledger.rows.values.map(wireNotice)
        var legacy = try XCTUnwrap(ledger.rows["t"])
        XCTAssertTrue(legacy.possibleDuplicate)
        legacy.possibleDuplicate = false
        let pull = try SyncMerge(base: base, local: base, remote: [.upsert(wireNotice(legacy))])
        let d = try XCTUnwrap(ledger.rows["d"])
        let join = try SyncMerge.join(local: [], remote: [.upsert(wireNotice(d)), .upsert(wireNotice(legacy))])
        for plan in [pull, join] {
            var result = ledger
            if let change = plan.apply.first(where: { $0.key.id == "t" }),
               change.record?.fields["possibleDuplicate"] == .bool(false) {
                result = book([d, legacy])
            }
            XCTAssertTrue(plan.needsRebuild)
            try rebuild(&result)
            let fixed = result.rows.values.map(wireNotice)
            let upload = try SyncMerge(base: plan.base, local: fixed, remote: []).upload
            XCTAssertEqual(upload, [.upsert(try XCTUnwrap(base.first { $0.id == "t" }))])
            let retry = try SyncMerge(base: plan.base, local: fixed, remote: upload)
            XCTAssertTrue(retry.upload.isEmpty)
            XCTAssertTrue(retry.apply.isEmpty)
            XCTAssertEqual(result.wallet("cash")?.amount, 250_000)
            XCTAssertEqual(result.rows["t"]?.possibleDuplicate, true)
        }
    }

    func testConcurrentJoinAndBankDeletionCannotLeaveSilentOrphan() throws {
        var a = book()
        try a.apply(.notices([credit(), sent()]), now: now)
        let base = a.rows.values.map(wireNotice)
        var b = a
        try a.apply(.join("c", "s"), now: now)
        try b.apply(.delete("c"), now: now)
        let push = try SyncMerge(base: base, local: b.rows.values.map(wireNotice), remote: [])
        let pull = try SyncMerge(base: base, local: a.rows.values.map(wireNotice), remote: push.upload)
        var rows = a.rows
        for change in pull.apply {
            if change.record == nil {
                rows[change.key.id] = nil
            } else if let replacement = b.rows[change.key.id], change.record == wireNotice(replacement) {
                rows[change.key.id] = replacement
            } else {
                return XCTFail("Check merged notice projection")
            }
        }
        var merged = book(Array(rows.values))
        try rebuild(&merged)
        XCTAssertNil(merged.rows["s"]?.joinID)
        XCTAssertEqual(merged.wallet("cash")?.amount, 150_000)
    }

    func testManualCompletionWinsWithoutLeavingJoinedBankAndSecondCredit() throws {
        var phone = book()
        try phone.apply(.notice(debit()), now: now)
        let bank = try XCTUnwrap(phone.rows["d"])
        let original = try topUp()
        var raw = wireNotice(original)
        raw.fields["amount"] = .null
        raw.fields["direction"] = .null
        raw.fields["missingTemplate"] = .bool(true)
        raw.fields["reviewReason"] = .string(BankSource.momo.profile.noTemplateMessage)
        let base = [wireNotice(bank), raw]
        try phone.apply(.notice(original), now: now)
        try phone.apply(.join("d", "t"), now: now)
        var tablet = book([bank])
        var typed = Row(id: "t", date: at(20), amount: 50_000, direction: .incoming)
        typed.syncID = "t"
        typed.card = "cash"
        try tablet.apply(.entry(typed), now: at(20))
        let completion = try XCTUnwrap(tablet.rows["t"])
        var completed = raw
        for key in ["amount", "direction", "isManual", "card", "enteredAt", "cardDelta"] {
            completed.fields[key] = wireNotice(completion).fields[key]
        }
        completed.fields["reviewReason"] = .null
        let plan = try SyncMerge(base: base, local: phone.rows.values.map(wireNotice), remote: [.upsert(completed)])
        XCTAssertTrue(plan.apply.contains(.upsert(completed)))
        var survivor = try XCTUnwrap(phone.rows["d"])
        if let change = plan.apply.first(where: { $0.key.id == "d" }) {
            guard change.record == wireNotice(bank) else { return XCTFail("Check bank conflict resolution") }
            survivor = bank
        }
        var merged = book([survivor, completion])
        try rebuild(&merged)
        XCTAssertNil(merged.rows["d"]?.joinID)
        XCTAssertEqual(merged.wallet("cash")?.amount, 250_000)
        XCTAssertEqual(merged.rows["t"]?.possibleDuplicate, true)
    }

    func testParenthesizedContactDoesNotReachMemoOrVisibleSheet() throws {
        let contact = "(0000) 000 000 và 0000+000+000"
        let r = try row("receipt", 20, .momo, "Nhận tiền chuyển khoản từ VND-TGTT-X",
                        "Số tiền 50.000 ₫, kèm lời nhắn: \"Liên hệ \(contact)\".")
        let tx = try parse(XCTUnwrap(r.notice))
        let payload = SheetNotice(id: r.id, bank: "MoMo", item: r.item, memo: tx.description)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        let memo = try XCTUnwrap(fields["memo"] as? String)
        for number in contact.components(separatedBy: " và ") {
            XCTAssertFalse(tx.description.contains(number))
            XCTAssertFalse(memo.contains(number))
        }
    }

    func testRestoreReplayAfterPersistFailureDoesNotPostAgain() throws {
        var queue = RestoreInbox()
        let input = try XCTUnwrap(topUp().notice)
        try queue.append(input)
        var ledger = book()
        try ledger.apply(.notice(debit()), now: now)
        func save(_ id: String, _ notice: BankNotice) throws {
            let r = try row(id, 20, notice.source, notice.title, notice.body)
            try ledger.apply(.notice(r), now: now)
        }
        XCTAssertThrowsError(try queue.replay(record: save, persist: { _ in throw Book.Failure.unavailable }))
        try queue.replay(record: save, persist: { _ in })
        try rebuild(&ledger)
        XCTAssertTrue(queue.isEmpty)
        XCTAssertEqual(ledger.rows.count, 2)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 250_000)
    }

    func testFiveThousandSameAmountPaymentsRebuildTwice() throws {
        let template = try shop("sample", 20)
        let input = try XCTUnwrap(template.notice)
        let rows: [Row] = (0..<5000).map { n in
            var r = Row(id: "shop\(n)", date: at(n + 1), amount: template.amount, direction: .outgoing)
            r.syncID = r.id
            r.notice = BankNotice(source: input.source, title: input.title, subtitle: input.subtitle,
                                  body: input.body, receivedAt: r.date)
            r.arrivedAt = r.date
            return r
        }
        var ledger = book(cash: 300_000_000)
        try ledger.apply(.notices(rows), now: now)
        try rebuild(&ledger)
        XCTAssertEqual(ledger.rows.values.filter { $0.item.isCounted }.count, 5000)
        XCTAssertEqual(ledger.wallet("cash")?.amount, 50_000_000)
    }
}
