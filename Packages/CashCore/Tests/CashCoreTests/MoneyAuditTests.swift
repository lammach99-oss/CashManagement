import CashCore
import Foundation
import XCTest

extension PostingTests {
    private func owed(_ book: Book, _ id: String, kind: CreditKind = .loan,
                      typed: Int64 = 500, at anchor: Double = 0) -> Int64 {
        let movements = book.rows.values.filter { $0.creditID == id }.compactMap {
            $0.item.creditEntry(for: kind, since: $0.creditAt ?? $0.date, isOpening: $0.isOpening)
        }
        return Credit.status(typed: typed, typedAt: time(anchor), createdAt: time(anchor),
                             terms: CreditTerms(kind: kind, schedule: .none), entries: movements,
                             settledStatement: nil, now: now, calendar: Calendar(identifier: .gregorian)).owed
    }

    private func figures(_ book: Book) -> PeriodFigures<String> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return PeriodFigures(book.rows.values.map(\.item), period: .month, start: time(0), calendar: calendar)
    }

    func testEarlierRepeatKeepsLinkedPaymentAndPromotesItOnlyOnDeletion() throws {
        var book = Book()
        try book.apply(.notice(notice("paid", 36_300, 100, balance: 900)), now: now)
        try book.apply(.link("paid", .init("loan", kind: .loan)), now: now)
        try book.apply(.notice(notice("late", 36_060, 100, balance: 900)), now: now)
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.rows["paid"]?.possibleDuplicate, false)
        XCTAssertEqual(book.rows["late"]?.possibleDuplicate, true)
        XCTAssertNil(book.rows["late"]?.creditID)
        XCTAssertEqual(owed(book, "loan"), 400)
        XCTAssertEqual(figures(book).totals.outgoing, 0)
        try book.apply(.delete("paid"), now: now)
        XCTAssertEqual(owed(book, "loan"), 400)
    }

    func testLinkedRepeatOwnsPaymentAsSoonAsManualExpenseIsDeleted() throws {
        var book = Book()
        try book.apply(.entry(entry("expense", 10, 100)), now: now)
        try book.apply(.notice(notice("a", 20, 100, balance: 900)), now: now)
        try book.apply(.notice(notice("b", 30, 100, balance: 900)), now: now)
        XCTAssertEqual(book.rows["a"]?.matchesEntry, true)
        try book.apply(.link("b", .init("loan", kind: .loan)), now: now)
        try book.apply(.delete("expense"), now: now)
        XCTAssertEqual(book.rows["a"]?.possibleDuplicate, true)
        XCTAssertEqual(book.rows["b"]?.possibleDuplicate, false)
        XCTAssertEqual(owed(book, "loan"), 400)
        XCTAssertEqual(figures(book).totals.outgoing, 0)

        let saved = book.rows
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.rows, saved)
        try book.apply(.notice(notice("week", 20 + 7 * 86_400, 100, balance: 800)), now: now)
        XCTAssertEqual(book.rows["a"], saved["a"])
        XCTAssertEqual(book.rows["b"], saved["b"])
        XCTAssertEqual(owed(book, "loan"), 400)
    }

    func testReleasedPaymentFollowsOriginalWhenEarlierPlainRepeatArrivedLate() throws {
        var book = Book()
        try book.apply(.notice(notice("paid", 30, 100, balance: 900)), now: now)
        try book.apply(.entry(entry("payment", 31, 100), payment: .init("loan", kind: .loan)), now: now)
        try book.apply(.notice(notice("early", 20, 100, balance: 900)), now: now)
        XCTAssertEqual(book.rows["paid"]?.matchesEntry, true)
        try book.apply(.delete("payment"), now: now)
        XCTAssertEqual(owed(book, "loan"), 400)
        let saved = book.rows
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.rows, saved)
    }

    func testEarlierRepeatKeepsMarkedJoinedAndMatchedOwners() throws {
        var book = Book(cards: wallets())
        try book.apply(.notice(notice("bank", 36_300, 100, balance: 900)), now: now)
        let late = notice("late", 36_060, 100, balance: 900)
        var matched = book
        try matched.apply(.entry(entry("typed", 36_300, 100, card: "bank")), now: now)
        try matched.apply(.notice(late), now: now)
        XCTAssertEqual(matched.rows["bank"]?.matchesEntry, true)
        XCTAssertEqual(matched.rows["late"]?.matchesEntry, false)
        XCTAssertEqual(matched.wallet("bank")?.amount, 900)

        try book.apply(.mark("bank", other: "cash"), now: now)
        var joined = book
        try book.apply(.notice(late), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 600)
        XCTAssertEqual(figures(book).totals.outgoing, 0)
        try joined.apply(.notice(notice("cash", 36_300, 100, .incoming, source: .momo)), now: now)
        try joined.apply(.join("bank", "cash"), now: now)
        try joined.apply(.notice(late), now: now)
        XCTAssertEqual(joined.rows["bank"]?.possibleDuplicate, false)
        XCTAssertEqual(joined.rows["late"]?.possibleDuplicate, true)
        XCTAssertEqual(joined.wallet("cash")?.amount, 600)
        XCTAssertEqual(figures(joined).totals.outgoing, 0)
    }
}

extension PostingTests {
    func testGapEditNeverPostsAndCannotChangeCardOrBecomeAMove() throws {
        var gap = entry("gap", 20, 250, card: "bank")
        gap.isHistoryOnly = true
        var book = Book(rows: [notice("start", 10, 1_000, .incoming, balance: 1_000),
                               notice("end", 30, 100, balance: 650), gap], cards: wallets())
        var edit = entry("gap", 20, 200, card: "bank")
        try book.apply(.entry(edit), now: now)
        XCTAssertEqual(book.wallet("bank")?.amount, 650)
        XCTAssertNil(book.rows["gap"]?.enteredAt)
        XCTAssertEqual(book.rows["gap"]?.delta, 0)
        edit.card = "cash"
        XCTAssertThrowsError(try book.apply(.entry(edit), now: now))
        XCTAssertEqual(book.rows["gap"]?.card, "bank")
        XCTAssertEqual(book.wallet("cash")?.amount, 500)
        XCTAssertEqual(book.rows["gap"]?.isHistoryOnly, true)
        edit.card = "bank"
        edit.otherCard = "cash"
        XCTAssertThrowsError(try book.apply(.entry(edit), now: now))
        try book.apply(.delete("gap"), now: now)
        XCTAssertEqual(book.wallet("bank")?.amount, 650)
        XCTAssertEqual(book.wallet("cash")?.amount, 500)
    }

    func testGapWithSameAmountNeverHidesARealDebit() throws {
        var gap = entry("gap", 20, 100, card: "bank")
        gap.isHistoryOnly = true
        var book = Book(rows: [notice("start", 10, 1_000, .incoming, balance: 1_000),
                               notice("end", 30, 100, balance: 800), gap], cards: wallets())
        try book.apply(.entry(entry("gap", 20, 100, card: "bank")), now: now)
        XCTAssertTrue(book.warnings.isEmpty)
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.rows["end"]?.possibleDuplicate, false)
        XCTAssertEqual(figures(book).totals.outgoing, 200)
        try book.apply(.delete("gap"), now: now)
        XCTAssertEqual(figures(book).totals.outgoing, 100)
        XCTAssertEqual(book.wallet("bank")?.amount, 800)
    }
}

extension PostingTests {
    func testDetachedPurchaseCannotHideAnotherCardsRepayment() throws {
        var book = Book(creditBalances: ["a": (0, time(0)), "b": (500, time(0))])
        var purchase = entry("buy", 10, 100)
        purchase.creditKind = .card
        purchase.creditID = "a"
        try book.apply(.entry(purchase), now: now)
        try book.apply(.notice(notice("paid", 20, 100, balance: 900)), now: now)
        try book.apply(.link("paid", .init("b", kind: .card)), now: now)
        XCTAssertEqual(owed(book, "b", kind: .card), 400)
        try book.apply(.removeCredit("a"), now: now)
        XCTAssertNil(book.rows["buy"]?.creditID)
        XCTAssertEqual(owed(book, "b", kind: .card), 400)
        try book.apply(.entry(entry("buy", 10, 100)), now: now)
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.rows["paid"]?.matchesEntry, false)
        XCTAssertEqual(owed(book, "b", kind: .card), 400)
    }

    func testDeletingCardPreservesImplicitRefundAndBudget() throws {
        var book = Book(creditBalances: ["a": (0, time(0))])
        for var row in [entry("buy", 10, 100), entry("refund", 20, 40, .incoming)] {
            row.creditKind = .card
            row.creditID = "a"
            try book.apply(.entry(row), now: now)
        }
        XCTAssertEqual(figures(book).totals.outgoing, 60)
        try book.apply(.removeCredit("a"), now: now)
        XCTAssertEqual(book.rows["refund"]?.categoryID, "hoan-tien")
        XCTAssertEqual(book.rows["refund"]?.categoryName, "Hoàn tiền")
        XCTAssertEqual(figures(book).totals.outgoing, 60)
        XCTAssertEqual(figures(book).totals.incoming, 0)
        XCTAssertEqual(figures(book).budget(limit: 100)?.spent, 60)
    }
}

extension PostingTests {
    func testUnlinkRestoresBankSourceBeforeMarkingMove() throws {
        var book = Book(cards: wallets())
        try book.apply(.notice(notice("bank", 10, 100, balance: 900)), now: now)
        let payment = entry("paid", 11, 100, card: "cash")
        try book.apply(.entry(payment, payment: .init("loan", kind: .loan)), now: now)
        XCTAssertEqual(book.warnings, [.duplicate("bank")])
        try book.apply(.delete("paid"), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 400)
        try book.apply(.link("bank", nil), now: now)
        XCTAssertNil(book.rows["bank"]?.card)
        XCTAssertNil(book.rows["bank"]?.enteredAt)
        XCTAssertNil(book.rows["bank"]?.coveredAt)
        XCTAssertEqual(book.rows["bank"]?.delta, 0)
        XCTAssertEqual(book.wallet("cash")?.amount, 500)
        try book.apply(.mark("bank", other: "cash"), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 600)
        XCTAssertEqual(book.wallet("bank")?.amount, 900)
    }
}

extension PostingTests {
    func testDeletingPaymentKeepsDebtReducedOnAlreadyLinkedNotice() throws {
        var book = Book(cards: wallets())
        let loan = Book.Link("loan", kind: .loan)
        try book.apply(.notice(notice("debit", 10, 100, balance: 900)), now: time(10))
        let payment = entry("payment", 30, 100, card: "bank")
        try book.apply(.entry(payment, payment: loan), now: time(40))
        try book.apply(.link("debit", loan), now: now)
        XCTAssertEqual(owed(book, "loan", at: 20), 400)
        try book.apply(.delete("payment"), now: now)
        XCTAssertEqual(book.rows["debit"]?.creditAt, time(40))
        XCTAssertEqual(book.rows["debit"]?.isOpening, false)
        XCTAssertEqual(owed(book, "loan", at: 20), 400)
    }

    func testDeletingOpeningKeepsEffectiveCreditDateOnAlreadyLinkedNotice() throws {
        var book = Book(cards: wallets())
        let loan = Book.Link("loan", kind: .loan)
        try book.apply(.notice(notice("deposit", 35_700, 500, .incoming, balance: 1_500)), now: now)
        var opening = entry("opening", 36_000, 500, .incoming, card: "bank")
        opening.isOpening = true
        try book.apply(.entry(opening, payment: loan), now: time(36_000))
        try book.apply(.link("deposit", loan), now: now)
        XCTAssertEqual(book.rows["deposit"]?.matchesEntry, true)
        try book.apply(.delete("opening"), now: now)
        XCTAssertEqual(book.rows["deposit"]?.creditAt, time(36_000))
        XCTAssertEqual(book.rows["deposit"]?.isOpening, true)
        XCTAssertEqual(owed(book, "loan", typed: 0, at: 35_999.999), 500)
    }

    func testRepeatPromotionKeepsFoodBudget() throws {
        var book = Book()
        var first = notice("first", 10, 100, balance: 900)
        first.categoryID = "an-uong"
        first.categoryName = "Ăn uống"
        try book.apply(.notice(first), now: now)
        try book.apply(.notice(notice("repeat", 20, 100, balance: 900)), now: now)
        try book.apply(.delete("first"), now: now)
        XCTAssertEqual(book.rows["repeat"]?.categoryName, "Ăn uống")
        XCTAssertEqual(figures(book).budget(limit: 150, categoryID: "an-uong")?.spent, 100)
    }
}

extension PostingTests {
    func testReversedBurstUsesUniqueFinalBalanceAndLatestReceipt() throws {
        var book = Book(cards: wallets())
        for var row in [notice("end", 10, 20, .incoming, balance: 130),
                        notice("middle", 20, 10, .incoming, balance: 110),
                        notice("start", 30, 5, .incoming, balance: 100)] {
            row.account = "mist"
            try book.apply(.notice(row), now: now)
        }
        XCTAssertEqual(book.wallet("bank")?.amount, 130)
        XCTAssertEqual(book.bank?.date, time(30))

        var unrelated = notice("other", 5, 7, .incoming, balance: 200)
        unrelated.account = "mist"
        try book.apply(.notice(unrelated), now: now)
        XCTAssertEqual(book.bank?.amount, 100)
    }

    func testBankUsesOnlyUniqueReverseContinuityWithinWindow() throws {
        func bank(_ delay: Double, amount: Int64 = 10, direction: Direction = .incoming) throws -> Book {
            var first = notice("first", 36_000, 15, .incoming, balance: 115)
            var second = notice("second", 36_000 + delay, amount, direction, balance: 100)
            first.account = "mist"
            second.account = "mist"
            var book = Book(cards: wallets())
            try book.apply(.notice(second), now: now)
            try book.apply(.notice(first), now: now)
            return book
        }
        let book = try bank(300)
        XCTAssertEqual(book.wallet("bank")?.amount, 115)
        XCTAssertEqual(book.bank?.date, time(36_300))
        XCTAssertEqual(try bank(600).bank?.amount, 115)
        XCTAssertEqual(try bank(601).bank?.amount, 100)
        XCTAssertEqual(try bank(300, amount: 15, direction: .outgoing).bank?.amount, 100)
    }
}

extension PostingTests {
    func testSameDateCreditDraftKeepsCoverageAcrossPreviewWarningsAndSave() throws {
        var base = Book(cards: wallets())
        try base.apply(.notice(notice("debit", 35_940, 100, balance: 900)), now: now)
        var cash = entry("expense", 36_000, 100, card: "cash")
        cash.syncID = "8"
        try base.apply(.entry(cash), now: now)

        for opening in [false, true] {
            let draft = LedgerDraft<String>(date: time(36_000), syncID: "1")
            func submit(_ draft: LedgerDraft<String>) throws -> Book {
                let value = draft.creditEntry(direction: .outgoing, amount: 100, card: .asset("bank"),
                                              creditID: opening ? nil : "loan")
                XCTAssertEqual(value.isCreditOpening, opening)
                var row = entry("draft", 36_000, try XCTUnwrap(value.amount), card: "bank")
                row.date = value.date
                row.syncID = value.syncID
                row.isOpening = value.isCreditOpening
                var book = base
                let link = Book.Link("loan", kind: opening ? .lent : .loan)
                try book.apply(.entry(row, payment: link), now: now)
                return book
            }
            let preview = try submit(draft)
            XCTAssertEqual(preview.preview, .remaining(900))
            XCTAssertEqual(try submit(draft).warnings, [.duplicate("debit")])
            XCTAssertEqual(try submit(draft).wallet("bank")?.amount, 900)
            XCTAssertEqual(try submit(.init(date: time(36_000), syncID: "F")).wallet("bank")?.amount, 800)
        }
    }
}

extension PostingTests {
    func testRefundReturnsAfterUnmarkAndUnjoin() throws {
        var book = Book(cards: wallets())
        try book.apply(.entry(entry("buy", 10, 100)), now: now)
        var refund = notice("refund", 20, 40, .incoming, balance: 940)
        refund.categoryID = "hoan-tien"
        refund.categoryName = "Hoàn tiền"
        try book.apply(.notice(refund), now: now)
        XCTAssertEqual(figures(book).totals.outgoing, 60)
        try book.apply(.mark("refund", other: "cash"), now: now)
        XCTAssertNil(book.rows["refund"]?.item.categoryID)
        XCTAssertEqual(figures(book).budget(limit: 100)?.spent, 100)
        try book.apply(.unmark("refund"), now: now)
        XCTAssertEqual(figures(book).totals.outgoing, 60)
        XCTAssertEqual(figures(book).totals.incoming, 0)

        var peer = notice("peer", 21, 40, source: .momo)
        peer.categoryID = "an-uong"
        try book.apply(.notice(peer), now: now)
        try book.apply(.join("refund", "peer"), now: now)
        XCTAssertNil(book.rows["refund"]?.item.categoryID)
        XCTAssertNil(book.rows["peer"]?.item.categoryID)
        XCTAssertEqual(figures(book).budget(limit: 100, categoryID: "an-uong")?.spent, 0)
        try book.apply(.unmark("peer"), now: now)
        XCTAssertEqual(book.rows["peer"]?.item.categoryID, "an-uong")
        XCTAssertEqual(book.rows["refund"]?.categoryName, "Hoàn tiền")
        XCTAssertEqual(figures(book).totals.refunds, 40)
        XCTAssertEqual(figures(book).totals.incoming, 0)
    }

    func testMoveHidesSavedCategoryFromFiltersSearchTitleAndSheet() throws {
        var row = LedgerRow(id: "refund", receivedAt: now, sourceName: "mist")
        row.processed = true
        row.amount = 40
        row.direction = .incoming
        row.categoryID = "hoan-tien"
        row.categoryName = "Hoàn tiền"
        row.transfer = .betweenCards
        let query = LedgerQuery(category: .id("hoan-tien"))
        XCTAssertFalse(query.matches(row, hidingAmounts: false))
        XCTAssertFalse(LedgerQuery(category: .uncategorized).matches(row, hidingAmounts: false))
        XCTAssertFalse(LedgerQuery(text: "hoan tien").matches(row, hidingAmounts: false))
        XCTAssertNil(row.categoryName)
        XCTAssertEqual(row.rowTitle(hidingAmounts: false), Transfer.betweenCards.rawValue)
        let payload = SheetNotice(id: row.id, bank: row.sourceName, item: row.ledgerItem,
                                  memo: nil, category: row.categoryName)
        let data = try JSONEncoder().encode(payload)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(fields["category"] as? String, Transfer.betweenCards.rawValue)
        row.transfer = nil
        XCTAssertTrue(query.matches(row, hidingAmounts: false))
        XCTAssertEqual(row.categoryName, "Hoàn tiền")
    }
}

extension PostingTests {
    func testUndoingExplicitCountReturnsPlainRepeatsToArrivalOrder() throws {
        var book = Book()
        try book.apply(.notice(notice("a", 36_300, 100, balance: 900)), now: now)
        try book.apply(.notice(notice("b", 36_360, 100, balance: 900)), now: now)
        try book.apply(.count("b", true), now: now)
        try book.apply(.notice(notice("late", 36_060, 100, balance: 900)), now: now)
        XCTAssertEqual(book.rows["b"]?.item.isCounted, true)
        XCTAssertEqual(book.rows["a"]?.possibleDuplicate, true)
        try book.apply(.count("b", false), now: now)
        XCTAssertEqual(book.rows["late"]?.item.isCounted, true)
        XCTAssertEqual(book.rows["b"]?.possibleDuplicate, true)
        XCTAssertEqual(figures(book).totals.outgoing, 100)
    }
}
