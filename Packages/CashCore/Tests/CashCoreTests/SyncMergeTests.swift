import CashCore
import Foundation
import XCTest

final class SyncMergeTests: XCTestCase {
    private func row(_ kind: SyncKind, _ fields: [String: SyncValue], id: String = "a") -> SyncRecord {
        SyncRecord(kind: kind, id: id, fields: fields)
    }

    func testHistoryFollowsAssetDeletionInEitherOrderEvenForConcurrentAdditions() throws {
        let asset = row(.asset, ["name": .string("Quỹ mẫu")])
        let flow = row(.assetFlow, ["assetKey": .string("a"), "amount": .integer(40)])
        let day = row(.assetDay, ["assetKey": .string("a"), "value": .integer(55)])
        let additions = [flow, day].map(SyncChange.upsert)
        let deleted = [flow, day].map { SyncChange.delete($0.key) }
        let remote = try SyncMerge(base: [asset], local: [asset, flow, day], remote: [.delete(asset.key)])
        XCTAssertEqual(remote.apply, [.delete(asset.key)] + deleted)
        XCTAssertTrue(remote.upload.isEmpty)
        let local = try SyncMerge(base: [asset], local: [], remote: additions)
        XCTAssertTrue(local.apply.isEmpty)
        XCTAssertEqual(local.upload, [.delete(asset.key)] + deleted)
        let joined = try SyncMerge.join(local: [], remote: additions + [.delete(asset.key)])
        XCTAssertTrue(joined.apply.isEmpty)
        XCTAssertTrue(joined.upload.isEmpty)
        XCTAssertEqual(try SyncMerge(base: joined.base, local: [], remote: []).upload, deleted)
    }

    func testLatestReadingWinsWholeAssetCloseAndSheetWinsTies() throws {
        let asset = row(.asset, [:])
        var mine = row(.assetDay, ["assetKey": .string("a"), "value": .integer(55), "holdingsData": .null])
        var peer = row(.assetDay, ["assetKey": .string("a"), "value": .integer(50), "holdingsData": .string("AQ==")])
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        mine.fields["readAt"] = .date(time)
        peer.fields["readAt"] = .date(time.addingTimeInterval(-1))
        XCTAssertEqual(try SyncMerge.record(base: nil, local: mine, remote: .upsert(peer)), mine)
        XCTAssertEqual(try SyncMerge.record(base: nil, local: peer, remote: .upsert(mine)), mine)
        peer.fields["readAt"] = .date(time)
        let plan = try SyncMerge(base: [asset], local: [asset, mine], remote: [.upsert(peer)])
        XCTAssertEqual(plan.apply, [.upsert(peer)])
        XCTAssertTrue(plan.upload.isEmpty)
        XCTAssertTrue(try SyncMerge(base: plan.base, local: [asset, peer], remote: []).upload.isEmpty)
    }

    func testLegacyPeerPreservesBothHistoryKindsAcrossJoinAndEdit() throws {
        let asset = row(.asset, ["name": .string("Quỹ mẫu")])
        let kinds: [SyncKind] = [.assetFlow, .assetDay]
        let unknown = try kinds.map { kind -> SyncRecord in
            let bytes = try row(kind, ["assetKey": .string("a"), "value": .integer(55)]).encoded()
            var decoded = try SyncRecord(decoding: bytes)
            XCTAssertEqual(decoded.kind, kind)
            // Simulate the old order table, where neither string was registered.
            decoded = row(SyncKind(rawValue: "future-" + kind.rawValue), decoded.fields)
            return decoded
        }
        let join = try SyncMerge.join(local: [asset], remote: ([asset] + unknown).map(SyncChange.upsert))
        XCTAssertTrue(join.apply.isEmpty && join.upload.isEmpty)
        let edit = try SyncMerge(base: join.base, local: [], remote: [])
        XCTAssertEqual(edit.upload, [.delete(asset.key)])
        XCTAssertTrue(edit.apply.isEmpty)
        XCTAssertEqual(Set(edit.base.map(\.key)), Set(([asset] + unknown).map(\.key)))
    }

    func testConcurrentLimitAndScheduleEditsRoundTripAndMergeWithRename() throws {
        let base = row(.credit, ["limit": .integer(100), "dueDay": .integer(15), "statementDay": .integer(5)])
        var schedule = base
        schedule.fields["dueDay"] = .integer(20)
        var limit = base
        limit.fields["limit"] = .integer(200)
        for (local, peer) in [(limit, schedule), (schedule, limit)] {
            let merged = try XCTUnwrap(SyncMerge.record(base: base, local: local, remote: .upsert(peer)))
            let expectedJSON = #"{"fields":{"dueDay":20,"limit":200,"statementDay":5},"id":"a","kind":"credit","v":1}"#
            XCTAssertEqual(try merged.encoded(), Data(expectedJSON.utf8))
            let decoded = try SyncRecord(decoding: merged.encoded())
            XCTAssertEqual(decoded.fields, ["limit": .integer(200), "dueDay": .integer(20), "statementDay": .integer(5)])
            var renamed = peer
            renamed.fields["name"] = .string("Thẻ mẫu")
            var expected = decoded
            expected.fields["name"] = .string("Thẻ mẫu")
            XCTAssertEqual(try SyncMerge.record(base: peer, local: renamed, remote: .upsert(decoded)), expected)
        }
    }

    func testHeldCreditPaymentUsesExistingNoticeFields() throws {
        let base = row(.notice, ["credit": .string("a"), "amount": .integer(50), "isManual": .bool(true),
                                 "direction": .string(Direction.outgoing.rawValue), "possibleDuplicate": .bool(false),
                                 "transferKind": .string(Transfer.payDebt.rawValue)])
        var held = base
        held.fields["possibleDuplicate"] = .bool(true)
        var edited = base
        edited.fields["memo"] = .string("Kỳ đầu")
        let legacy = #"{"fields":{"amount":50,"credit":"a","direction":"outgoing","isManual":true,"possibleDuplicate":true,"transferKind":"Trả nợ"},"id":"a","kind":"notice","v":1}"#
        XCTAssertEqual(try held.encoded(), Data(legacy.utf8))
        let decoded = try SyncRecord(decoding: held.encoded())
        let merged = try XCTUnwrap(SyncMerge.record(base: base, local: edited, remote: .upsert(decoded)))
        edited.fields["possibleDuplicate"] = .bool(true)
        XCTAssertEqual(merged, edited)
        XCTAssertEqual(try SyncRecord(decoding: merged.encoded()), edited)
    }

    func testOldCreditAndBilledCreditMergeAsOneBalance() throws {
        let old = row(.credit, ["typed": .integer(900), "typedAt": .double(1)])
        XCTAssertNil(try SyncRecord(decoding: old.encoded()).fields["billed"])
        var scan = old
        scan.fields["typedAt"] = .double(2)
        scan.fields["billed"] = .integer(100)
        XCTAssertEqual(try SyncRecord(decoding: scan.encoded()), scan)
        var renamed = old
        renamed.fields["name"] = .string("Thẻ")
        let merged = try SyncMerge.record(base: old, local: renamed, remote: .upsert(scan))
        XCTAssertEqual(merged?.fields["billed"], .integer(100))
        XCTAssertEqual(merged?.fields["name"], .string("Thẻ"))
        var manual = old
        manual.fields["typed"] = .integer(800)
        let result = try SyncMerge.record(base: old, local: manual, remote: .upsert(scan))
        XCTAssertNil(result?.fields["billed"])
        // A 1.6 peer passes the unknown object through unchanged on a manual edit.
        let wire = try String(decoding: scan.encoded(), as: UTF8.self)
        let edited = wire.replacingOccurrences(of: #""typed":900"#, with: #""typed":800"#)
        let received = try SyncRecord(decoding: Data(edited.utf8))
        XCTAssertEqual(received.fields["typed"], .integer(800))
        XCTAssertNil(received.fields["billed"])
    }

    func testLatestKeepsFinalChangesInJournalOrderBeforeMergeOrJoin() throws {
        let asset = row(.asset, ["amount": .integer(1)])
        let notice = row(.notice, [:])
        let updated = row(.asset, ["amount": .integer(2)])
        let journal: [SyncChange] = [.upsert(asset), .upsert(notice), .delete(asset.key),
                                     .delete(notice.key), .upsert(updated)]
        XCTAssertThrowsError(try SyncMerge(base: [], local: [], remote: journal)) {
            XCTAssertEqual($0 as? SyncError, .duplicate(asset.key))
        }
        let latest = SyncMerge.latest(journal)
        XCTAssertEqual(latest, [.delete(notice.key), .upsert(updated)])
        let plan = try SyncMerge(base: [notice], local: [notice], remote: latest)
        XCTAssertEqual(plan.base, [updated])
        XCTAssertTrue(plan.upload.isEmpty)
        XCTAssertEqual(try SyncMerge.join(local: [], remote: latest).base, [updated])
        XCTAssertTrue(SyncMerge.latest([]).isEmpty)
    }

    func testLocalRetryDoesNotOverwriteRemoteHandCompletion() throws {
        let base = row(.notice, [
            "processed": .bool(true), "reviewReason": .string("Chưa có mẫu thông báo MoMo."),
            "isManual": .bool(false), "amount": .null, "templateVersion": .integer(0)
        ])
        var typed = base
        typed.fields["reviewReason"] = .null
        typed.fields["isManual"] = .bool(true)
        typed.fields["amount"] = .integer(40_000)
        typed.fields["memo"] = .string("Nhập tay")
        var retried = base
        retried.fields["reviewReason"] = .null
        retried.fields["amount"] = .integer(50_000)
        retried.fields["templateVersion"] = .integer(1)
        retried.fields["memo"] = .string("Mẫu")
        retried.fields["possibleDuplicate"] = .bool(true)
        for (local, remote) in [(typed, retried), (retried, typed)] {
            XCTAssertEqual(try SyncMerge.record(base: base, local: local, remote: .upsert(remote)), typed)
            let merge = try SyncMerge(base: [base], local: [local], remote: [.upsert(remote)])
            XCTAssertEqual(merge.apply, local == typed ? [] : [.upsert(typed)])
            XCTAssertEqual(merge.upload, remote == typed ? [] : [.upsert(typed)])
        }
        var other = typed
        other.fields["amount"] = .integer(60_000)
        XCTAssertEqual(try SyncMerge.record(base: base, local: other, remote: .upsert(typed)), other)
    }

    func testWholeSetTracksOnlyWhatTheSheetHasConfirmed() throws {
        let old = row(.asset, ["amount": .integer(5), "name": .string("A")])
        var local = old
        local.fields["amount"] = .integer(7)
        var remote = old
        remote.fields["name"] = .string("B")
        var merged = remote
        merged.fields["amount"] = .integer(7)
        let here = row(.notice, ["memo": .string("Chợ")])
        let there = row(.notice, ["memo": .string("Vé")], id: "b")
        let plan = try SyncMerge(base: [old], local: [local, here], remote: [.upsert(there), .upsert(remote)])
        XCTAssertEqual(plan.apply, [.upsert(merged), .upsert(there)])
        XCTAssertEqual(plan.base, [remote, there])
        XCTAssertEqual(plan.upload, [.upsert(merged), .upsert(here)])
        XCTAssertTrue(plan.needsRebuild)
        let retry = try SyncMerge(base: plan.base, local: [merged, here, there], remote: [])
        XCTAssertFalse(retry.needsRebuild)
        XCTAssertEqual(retry.upload, plan.upload)
        XCTAssertTrue(retry.apply.isEmpty)
    }

    func testEveryMemberMovesWithItsGroupAndLeavesOtherGroupsAlone() throws {
        let groups: [(SyncKind, [[String]])] = [
            (.notice, [
                ["receivedAt", "arrivedAt", "amount", "direction", "processed", "reviewReason", "isManual",
                 "isHistoryOnly", "balance", "accountLast4", "repeatGroup", "countedByUser", "matchesEntry",
                 "possibleDuplicate", "credit", "isDetachedCardEntry", "creditAt", "isCreditOpening",
                 "transferKind", "card", "enteredAt", "coveredAt", "cardDelta", "otherCard", "otherEnteredAt", "joinID"],
                ["categoryID", "categoryName"], ["memo"],
                ["source", "title", "subtitle", "body", "templateVersion", "missingTemplate"]
            ]),
            (.asset, [["amount", "updatedAt", "holdingsData", "holdingsUpdatedAt", "usesGoldTrades"], ["name"],
                      ["colorIndex", "sortOrder"], ["walletRole"], ["isAutomatic"]]),
            (.credit, [["typed", "typedAt", "billed"],
                       ["dueDateKey", "dueDay", "statementDay", "settledStatement", "installment", "planData"], ["limit"],
                       ["remindersOn", "reminderDays", "hour", "minute"],
                       ["paymentsAreSpending", "spendingCategoryID"], ["name"], ["note"], ["colorIndex"],
                       ["rawKind"], ["createdAt"]]),
            (.category, [["name"], ["direction"]]),
            (.budget, [["categoryID"], ["limit"]]),
            (.rule, [["words"], ["source"], ["direction"], ["categoryID"]]),
            (.recurring, [["content"], ["amount"], ["direction"], ["categoryID"], ["asset", "credit"],
                          ["day"], ["everyMonths"], ["startKey"], ["endKey"]]),
            (.gap, [["key"], ["entryID"]]),
            (.gold, [["entryOrder"], ["isBuy"], ["code"], ["quantity"], ["pricePerChi"], ["date"], ["note"]]),
            (.summary, [["enabled"]])
        ]
        for (kind, partitions) in groups {
            let fields = partitions.flatMap { $0 }
            let old = row(kind, Dictionary(uniqueKeysWithValues: fields.map { ($0, SyncValue.integer(0)) }))
            let remote = row(kind, old.fields.mapValues { _ in .integer(2) })
            for group in partitions {
                for edited in group {
                    var local = old
                    local.fields[edited] = .integer(1)
                    var expected = remote
                    for key in group { expected.fields[key] = local.fields[key] }
                    if kind == .credit, group.contains("billed") || group.contains("dueDay") {
                        // These groups now come from different schedules.
                        expected.fields["billed"] = nil
                    }
                    let actual = try SyncMerge.record(base: old, local: local, remote: .upsert(remote))
                    XCTAssertEqual(actual, expected, edited)
                }
            }
        }
    }

    func testSingleFieldChangesClearValuesAndConcurrentCreation() throws {
        let old = row(.gold, ["note": .string("A"), "pricePerChi": .integer(2)])
        let local = row(.gold, ["pricePerChi": .integer(2)])
        let remote = row(.gold, ["note": .string("A"), "pricePerChi": .integer(3)])
        let result = try SyncMerge.record(base: old, local: local, remote: .upsert(remote))
        XCTAssertEqual(result?.fields, ["pricePerChi": .integer(3)])
        XCTAssertEqual(try SyncMerge.record(base: old, local: old, remote: .upsert(remote)), remote)
        XCTAssertEqual(try SyncMerge.record(base: old, local: local, remote: nil), local)
        let first = row(.notice, ["memo": .string("A")])
        let second = row(.notice, ["body": .string("B")])
        let created = try SyncMerge.record(base: nil, local: first, remote: .upsert(second))
        XCTAssertEqual(created?.fields, ["memo": .string("A"), "body": .string("B")])
        let equal = try SyncMerge(base: [old], local: [remote], remote: [.upsert(remote)])
        XCTAssertTrue(equal.upload.isEmpty)
        XCTAssertTrue(equal.apply.isEmpty)
    }

    func testDeletionBeatsEditInEitherDirection() throws {
        let old = row(.notice, ["amount": .integer(3)])
        let edit = row(.notice, ["amount": .integer(4)])
        let deletedHere = try SyncMerge(base: [old], local: [], remote: [.upsert(edit)])
        XCTAssertEqual(deletedHere.upload, [.delete(old.key)])
        XCTAssertEqual(deletedHere.base, [edit])
        XCTAssertTrue(deletedHere.apply.isEmpty)
        XCTAssertTrue(deletedHere.needsRebuild)
        let deletedThere = try SyncMerge(base: [old], local: [edit], remote: [.delete(old.key)])
        XCTAssertEqual(deletedThere.apply, [.delete(old.key)])
        XCTAssertTrue(deletedThere.base.isEmpty)
        XCTAssertTrue(deletedThere.upload.isEmpty)
        XCTAssertTrue(deletedThere.needsRebuild)
        let both = try SyncMerge(base: [old], local: [], remote: [.delete(old.key)])
        XCTAssertTrue(both.upload.isEmpty)
        XCTAssertTrue(both.apply.isEmpty)
        XCTAssertNil(try SyncMerge.record(base: nil, local: edit, remote: .delete(old.key)))
        XCTAssertTrue(try SyncMerge(base: [old], local: [old], remote: [.delete(old.key)]).needsRebuild)
    }

    func testDayUsesSheetWheneverPresent() throws {
        let old = row(.day, ["assets": .integer(1)])
        let local = row(.day, ["assets": .integer(2)])
        let remote = row(.day, ["assets": .integer(3)])
        XCTAssertEqual(try SyncMerge.record(base: old, local: nil, remote: nil), old)
        XCTAssertEqual(try SyncMerge.record(base: old, local: local, remote: nil), old)
        XCTAssertEqual(try SyncMerge.record(base: nil, local: local, remote: .upsert(remote)), remote)
        XCTAssertEqual(try SyncMerge(base: [old], local: [local], remote: [.delete(old.key)]).upload, [.upsert(local)])
        XCTAssertEqual(try SyncMerge(base: [], local: [local], remote: []).upload, [.upsert(local)])
    }

    func testRecurringChoosesOneTargetEvenWhenThePreviousTargetWasMissing() throws {
        let empty = row(.recurring, [:])
        let asset = row(.recurring, ["asset": .string("a")])
        let credit = row(.recurring, ["credit": .string("c")])
        for (local, remote) in [(asset, credit), (credit, asset)] {
            let conflict = try SyncMerge(base: [empty], local: [local], remote: [.upsert(remote)])
            XCTAssertEqual(conflict.upload, [.upsert(local)])
            let switched = try SyncMerge(base: [remote], local: [local], remote: [])
            XCTAssertEqual(switched.upload, [.upsert(local)])
            let unresolved = try SyncMerge(base: [remote], local: [empty], remote: [])
            XCTAssertTrue(unresolved.upload.isEmpty)
        }
    }

    func testHandledAddsBothAndRemovesOnlyBaseMembersEitherSideRemoved() throws {
        func recurring(_ days: [Int64]) -> SyncRecord {
            row(.recurring, ["handled": .array(days.map(SyncValue.integer))])
        }
        let result = try SyncMerge.record(base: recurring([1, 2, 3]), local: recurring([2, 3, 5, 5]),
                                          remote: .upsert(recurring([4, 3, 1])))
        XCTAssertEqual(result, recurring([3, 4, 5]))
        XCTAssertEqual(try SyncMerge.record(base: nil, local: recurring([5]), remote: .upsert(recurring([4]))),
                       recurring([4, 5]))
        let reordered = try SyncMerge(base: [recurring([1, 2])], local: [recurring([2, 1])], remote: [])
        XCTAssertTrue(reordered.upload.isEmpty)
        let bad = row(.recurring, ["handled": .array([.bool(false)])])
        XCTAssertThrowsError(try SyncMerge.record(base: recurring([1]), local: bad, remote: .upsert(recurring([2]))))
    }

    func testCreditTakesLaterDateRegardlessOfWinner() throws {
        let old = row(.credit, ["updatedAt": .double(1)])
        let early = row(.credit, ["updatedAt": .double(2), "typed": .integer(3)])
        let late = row(.credit, ["updatedAt": .double(2.01), "typed": .integer(4)])
        for (local, remote) in [(early, late), (late, early)] {
            let result = try SyncMerge.record(base: old, local: local, remote: .upsert(remote))
            XCTAssertEqual(result?.fields["updatedAt"], .double(2.01))
            XCTAssertEqual(result?.fields["typed"], local.fields["typed"])
        }
    }

    func testUnknownDataBelongsToSheetAndCannotCauseRebuild() throws {
        let future = row(.init(rawValue: "future"), ["x": .integer(3)])
        let old = row(.notice, ["memo": .string("A"), "future": .bool(true)])
        let local = row(.notice, ["memo": .string("B")])
        var remote = old
        remote.fields["future"] = .object(["x": .null])
        var expected = remote
        expected.fields["memo"] = .string("B")
        let plan = try SyncMerge(base: [old, future], local: [local], remote: [.upsert(remote)])
        XCTAssertTrue(plan.apply.isEmpty)
        XCTAssertEqual(plan.upload, [.upsert(expected)])
        XCTAssertFalse(plan.needsRebuild)
        XCTAssertTrue(plan.base.contains(future))
        var stale = expected
        stale.fields["future"] = .bool(true)
        let quiet = try SyncMerge(base: [expected], local: [stale], remote: [.upsert(future)])
        XCTAssertTrue(quiet.upload.isEmpty)
        XCTAssertTrue(quiet.apply.isEmpty)
        XCTAssertTrue(quiet.base.contains(future))
    }

    func testMissingTargetDoesNotEraseLinkAndCanArriveLater() throws {
        let linked = row(.notice, ["card": .string("a"), "amount": .integer(2)])
        let local = row(.notice, ["card": .null, "amount": .integer(3)])
        var expected = linked
        expected.fields["amount"] = .integer(3)
        let plan = try SyncMerge(base: [linked], local: [local], remote: [])
        XCTAssertEqual(plan.upload, [.upsert(expected)])
        XCTAssertTrue(plan.apply.isEmpty)
        let asset = row(.asset, ["name": .string("A")])
        let arriving = try SyncMerge(base: [linked], local: [local], remote: [.upsert(asset)])
        XCTAssertEqual(arriving.apply, [.upsert(asset), .upsert(expected)])
        let createdHere = try SyncMerge(base: [linked], local: [local, asset], remote: [])
        XCTAssertEqual(createdHere.apply, [.upsert(expected)])
        XCTAssertEqual(createdHere.upload, [.upsert(asset), .upsert(expected)])
        let detached = try SyncMerge(base: [linked, asset], local: [local], remote: [])
        XCTAssertEqual(detached.upload, [.delete(asset.key), .upsert(local)])
    }

    func testJoinReplacesKnownRowsAndRetainsUnknownBaseWithoutUploading() throws {
        let first = row(.notice, [:])
        let second = row(.notice, [:], id: "b")
        let updated = row(.notice, ["memo": .string("A")])
        let asset = row(.asset, [:])
        let future = row(.init(rawValue: "future"), [:])
        let plan = try SyncMerge.join(local: [first, second], remote: [
            .upsert(updated), .upsert(future), .upsert(asset), .delete(second.key)
        ])
        XCTAssertEqual(plan.apply, [.upsert(asset), .upsert(updated), .delete(second.key)])
        XCTAssertEqual(plan.base, [asset, updated, future])
        XCTAssertTrue(plan.upload.isEmpty)
        XCTAssertTrue(plan.needsRebuild)
        XCTAssertEqual(try SyncMerge.join(local: [first], remote: []).apply, [.delete(first.key)])
    }

    func testDuplicateAndMismatchedKeysStopMerge() {
        let a = row(.asset, [:])
        let b = row(.credit, [:])
        XCTAssertThrowsError(try SyncMerge(base: [a, a], local: [], remote: []))
        XCTAssertThrowsError(try SyncMerge(base: [], local: [a, a], remote: []))
        XCTAssertThrowsError(try SyncMerge.join(local: [], remote: [.upsert(a), .delete(a.key)]))
        XCTAssertThrowsError(try SyncMerge.record(base: a, local: b, remote: nil))
    }
}
