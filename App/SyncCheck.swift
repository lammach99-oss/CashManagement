#if DEBUG
import CashCore
import Foundation
import JavaScriptCore
import SQLite3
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

    private static func checkPerformance() throws {
        step = "daily asset history"
        let store = try DemoScreen.empty.makeContainer()
        let context = store.mainContext
        let fund = try AssetStore.add(name: "Quỹ mẫu", in: context)
        let other = try AssetStore.add(name: "Quỹ phụ", in: context)
        try AssetStore.setAmount(120, id: fund, in: context)
        try AssetStore.setAmount(20, id: other, in: context)
        try AssetPerformanceStore.setCapital(90, for: fund, in: context)
        try AssetStore.apply(40, mode: .subtract, id: fund, moneyMoved: -40, in: context)
        try AssetStore.apply(5, mode: .add, id: fund, in: context)
        @MainActor func history(_ id: PersistentIdentifier) throws -> AssetHistory {
            try AssetPerformanceStore.load(id, range: .all, in: context)
        }
        let summary = try history(fund).performance.summary
        try expect(summary.value == 85 && summary.capital == 60 && summary.realised == 10 && summary.profit == 25,
                   "capital, withdrawal and gain")
        let count = try context.fetchCount(FetchDescriptor<StoredAssetChange>())
        DailyTotal.record(in: context)
        try expect(try context.fetchCount(FetchDescriptor<StoredAssetChange>()) == count &&
                   history(fund).performance.days.count == 1 && !context.hasChanges, "unchanged state appends nothing")
        try expect(try history(fund).performance.days.first?.gain == 5, "first day's withdrawal excluded from gain")
        do {
            try AssetStore.setAmount(100, id: fund, moneyMoved: 16, in: context)
            try expect(false, "mismatched movement accepted")
        } catch AssetError.invalidAmount {}
        try expect(try history(fund).performance.summary == summary && !context.hasChanges, "rejected edit leaves no flow")
        let transfer = EntryDraft(amount: 17, date: Date().addingTimeInterval(-172_800),
                                  card: .asset(fund), targetCardID: other)
        try AssetPerformanceStore.setCapital(19, for: other, in: context)
        try AssetPerformanceStore.setCapital(20, for: other, in: context)
        let entry = try EntryStore.save(transfer, editing: nil, accepting: [], in: context)
        try expect(try history(fund).performance.summary.capital == 48 &&
                   history(fund).performance.days.count == 1 && history(fund).performance.days.first?.gain == 5 &&
                   history(other).performance.summary.capital == 37 &&
                   context.fetchCount(FetchDescriptor<StoredCapital>()) == 2, "transfer uses both postings once")
        try NoticeStore.delete(EntryStore.record(entry, in: context), in: context)
        try expect(try history(fund).performance.summary.capital == 60 &&
                   history(other).performance.summary.capital == 20, "deleted transfer vanishes")
        try AssetPerformanceStore.removeCapital(for: fund, in: context)
        try expect(try history(fund).performance.summary.capital == nil, "movement alone has no capital")
        try AssetStore.delete(id: fund, in: context)
        try expect(try context.fetchCount(FetchDescriptor<StoredCapital>()) == 1 &&
                   context.fetchCount(FetchDescriptor<StoredAssetChange>()) == count - 3, "asset deletion removes its history")
    }

    private static func checkChangeLog() throws {
        let store = try DemoScreen.empty.makeContainer()
        let context = store.mainContext
        let card = StoredAsset(name: "Quỹ thử", colorIndex: 0, sortOrder: 1)
        let now = Date()
        card.updatedAt = now.addingTimeInterval(-864_000)
        let one = [Holding.coin(id: "bitcoin", quantity: 1)]
        card.holdingsData = try JSONEncoder().encode(one)
        context.insert(card)
        try context.save()
        let id = card.persistentModelID
        let morning = now.addingTimeInterval(-21_600)
        DailyTotal.record(in: context, now: morning)
        card.holdingsData = try JSONEncoder().encode([Holding.coin(id: "bitcoin", quantity: 2)])
        try context.save()
        DailyTotal.record(in: context, now: now)
        DailyTotal.record(in: context, now: now.addingTimeInterval(1))
        let rows = try context.fetch(FetchDescriptor<StoredAssetChange>(sortBy: [SortDescriptor(\.date)]))
            .filter { $0.assetKey == card.syncKey }
        try expect(try rows.map(\.date) == [morning, now] && rows[0].change().state == .holdings(one) &&
                   rows[1].holdingsData == card.holdingsData, "older peer changes holdings once without a timestamp")
        try AssetStore.setHoldings([], id: id, moneyMoved: -90, in: context)
        try AssetStore.setHoldings(one, id: id, moneyMoved: 100, in: context)
        let result = try AssetPerformanceStore.load(id, range: .all, in: context)
        try expect(result.capital == nil && result.hasMovements, "same-day re-entry is not the first purchase")
        let picture = try AssetStore.add(name: "Quỹ ảnh", in: context)
        try AssetStore.setAmount(100, id: picture, in: context)
        try AssetPerformanceStore.setCapital(100, for: picture, in: context)
        try AssetStore.setAmount(120, id: picture, asOf: Date(), moneyMoved: 20, in: context)
        let saved = try AssetPerformanceStore.load(picture, range: .all, in: context).performance
        try expect(saved.summary.capital == 120 && saved.days.first?.gain == 0, "picture deposit")
        let taken = Date()
        for amount: Int64 in [130, 140, 150] {
            try AssetStore.setAmount(amount, id: picture, asOf: taken, moneyMoved: 10, in: context)
        }
        try expect(try AssetPerformanceStore.load(picture, range: .all, in: context).performance.summary.value == 150,
                   "corrected picture keeps the last reading")

        let late = try AssetStore.add(name: "Ảnh cũ", in: context)
        let base = Date().addingTimeInterval(-3_600)
        try AssetStore.setAmount(100, id: late, asOf: base, in: context)
        try AssetPerformanceStore.setCapital(80, for: late, in: context)
        try AssetStore.setAmount(120, id: late, asOf: base.addingTimeInterval(60), in: context)
        try AssetStore.setAmount(120, id: late, in: context)
        try expect(try AssetPerformanceStore.load(late, range: .all, in: context).performance.summary.capital == 80,
                   "older picture is a revaluation, not a deposit")

        let ahead = try AssetStore.add(name: "Đồng hồ", in: context)
        try AssetStore.setAmount(100, id: ahead, in: context)
        let stored = try AssetStore.find(ahead, in: context)
        guard let key = stored.syncKey else { throw AssetError.missing }
        context.insert(StoredAssetChange(assetKey: key, date: Date().addingTimeInterval(86_400), amount: 900))
        try context.save()
        let total = try context.fetchCount(FetchDescriptor<StoredAssetChange>())
        DailyTotal.record(in: context)
        try expect(try context.fetchCount(FetchDescriptor<StoredAssetChange>()) == total &&
                   AssetPerformanceStore.load(ahead, range: .all, in: context).performance.summary.value == 100,
                   "future row stays out of today")

        let bought = try AssetStore.add(name: "Mua coin", in: context)
        try AssetStore.setAmount(100, id: bought, in: context)
        try AssetStore.setHoldings(one, id: bought, moneyMoved: 50, in: context)
        let before = try AssetPerformanceStore.load(bought, range: .all, in: context).performance.summary
        try AssetPerformanceStore.removeCapital(for: bought, in: context)
        try AssetPerformanceStore.setCapital(50, date: Date(), for: bought, in: context)
        try expect(try before.capital == 50 &&
                   AssetPerformanceStore.load(bought, range: .all, in: context).performance.summary == before,
                   "typing the same opening again counts it once")
    }

    private static func checkDemoHistory() async throws {
        step = "ninety days of demo prices and capital"
        let store = try DemoScreen.cardOpenGold.makeContainer()
        let context = store.mainContext
        let cards = try AssetStore.load(in: context)
        guard let book = cards.first(where: \.usesGoldTrades),
              let coin = cards.first(where: { !$0.holdings.coinIDs.isEmpty }),
              let fund = cards.first(where: { $0.name == "Quỹ mở" }),
              let savings = cards.first(where: { $0.name == "Tiết kiệm" }),
              let cash = cards.first(where: { $0.role == .cash }) else { throw AssetError.missing }
        @MainActor func history(_ card: AssetSnapshot) throws -> AssetHistory {
            try AssetPerformanceStore.load(card.id, range: .all, in: context)
        }
        for card in [book, coin, fund, savings, cash] {
            let series = try history(card)
            try expect(series.performance.days.count == 90 && series.performance.summary.value == card.amount,
                       "ninety closes ending at wallet value")
        }
        try expect(try history(book).kind == .book && history(fund).performance.summary.capital == 37_000_000 &&
                   history(savings).performance.summary.roi == nil && history(cash).kind == .balance &&
                   history(cash).performance.summary.capital == nil, "card kinds and typed capital")
        let purchase = try history(coin)
        await PriceStore.shared.refreshHistory(purchase.coinIDs, in: context)
        try expect(purchase.kind == .coins && purchase.capital?.amount == 17_000_000 &&
                   !purchase.pricesLoading && !purchase.pricesMissing && purchase.priceError == nil, "cached coin history")
        do {
            try AssetPerformanceStore.setCapital(1, date: Date().addingTimeInterval(86_400), for: coin.id, in: context)
            try expect(false, "future purchase accepted")
        } catch EntryError.invalidDate {}
        try AssetStore.setHoldings([.coin(id: "bitcoin", quantity: Decimal(2) / 100)], id: coin.id,
                                   moneyMoved: 5_000_000, in: context)
        let added = try history(coin)
        try expect(added.performance.summary.value == 25_000_000 && added.performance.summary.capital == 22_000_000,
                   "coin quantity and contribution saved together")
        try expect(added.hasMovements && CapitalSheet.guidance(for: added) ==
                   "Chỉ nhập tiền mua ban đầu. Các lần mua bán sau đó đã được ghi riêng.", "first purchase guidance")
        try AssetPerformanceStore.setCapital(16_000_000, date: purchase.capital?.date, for: coin.id, in: context)
        try expect(try history(coin).performance.summary.capital == 21_000_000, "edit only the first purchase")
        try AssetPerformanceStore.removeCapital(for: coin.id, in: context)
        try expect(try history(coin).performance.summary.capital == nil, "coin additions do not recreate purchase")
        let soldID = try AssetStore.add(name: "Coin đã bán", in: context)
        let one: [Holding] = [.coin(id: "bitcoin", quantity: 1)]
        let two: [Holding] = [.coin(id: "bitcoin", quantity: 2)]
        @MainActor func soldHistory() throws -> AssetHistory {
            try AssetPerformanceStore.load(soldID, range: .all, in: context)
        }
        try AssetStore.setHoldings(one, id: soldID, moneyMoved: 10_000_000, in: context)
        let today = Prices.calendar.startOfDay(for: Date())
        let first = try soldHistory()
        try expect(first.capital?.amount == 10_000_000 && first.capital.map {
            Prices.calendar.startOfDay(for: $0.date)
        } == today && !first.hasMovements, "first payment opens capital today")
        let yesterday = today.addingTimeInterval(-86_400)
        try AssetPerformanceStore.setCapital(10_000_000, date: yesterday, for: soldID, in: context)
        try AssetStore.setHoldings(two, id: soldID, moneyMoved: 5_000_000, in: context)
        try expect(try soldHistory().performance.points.first?.day == yesterday, "backdated first purchase")
        try AssetStore.setHoldings([], id: soldID, moneyMoved: -7_000_000, in: context)
        let sold = try soldHistory().performance.summary
        try expect(sold.capital == 0 && sold.realised == -8_000_000, "sale share survives storage")
        try AssetPerformanceStore.removeCapital(for: soldID, in: context)
        try AssetStore.delete(id: soldID, in: context)
        guard let gap = try context.fetch(FetchDescriptor<StoredCoinDay>()).first(where: {
            $0.day <= CoinHistory.lastCompleted(at: Date())
        }) else { throw AssetError.missing }
        context.delete(gap)
        try context.save()
        try expect(try history(coin).pricesMissing, "a missing close is visible even with a live price")
    }

    private static func checkScreenCardChoice() throws {
        step = "screen card choice"
        let suite = "screen-check." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw SyncError.invalidRecord }
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try DemoScreen.empty.makeContainer()
        let context = store.mainContext
        let columns = ScreenCardMemory(hasLimit: false, defaults: defaults)
        let summary = ScreenCardMemory(hasLimit: true, defaults: defaults)
        @MainActor
        func choice(_ memory: ScreenCardMemory, from id: PersistentIdentifier? = nil) throws -> ScreenCardChoice {
            let cards = try EntryStore.creditCards(in: context)
            return try memory.choice(startingFrom: id, among: cards, in: context)
        }

        try expect(try choice(columns) == .unselected, "no cards requires explicit creation")
        let first = try CreditStore.save(CreditDraft(kind: .card, name: "Thẻ một", amount: 100, remindersOn: false),
                                         editing: nil, in: context)
        try expect(try choice(columns) == .unselected, "only card is not an implicit choice")
        try expect(!ScreenCardChoice.unselected.canSave && ScreenCardChoice.new.canSave &&
                   ScreenCardChoice.existing(first).canSave, "save requires a card choice")
        columns.record(first, in: context)
        summary.record(first, in: context)
        summary.record(first, in: context)
        let second = try CreditStore.save(CreditDraft(kind: .card, name: "Thẻ hai", amount: 200, remindersOn: false),
                                          editing: nil, in: context)
        try expect(try choice(columns) == .unselected, "two columns always require selection")
        try expect(try choice(summary) == .existing(first), "one remembered card despite repeated saves")
        try expect(try choice(summary, from: second) == .existing(second), "detail wins over remembered card")
        try expect(try choice(columns, from: second) == .existing(second), "detail wins on shared shape")
        try CreditStore.delete(id: first, in: context)
        try expect(try choice(summary) == .unselected, "deleted remembered card has no fallback")
        summary.record(second, in: context)
        let reopened = ScreenCardMemory(hasLimit: true, defaults: defaults)
        try expect(try choice(reopened) == .unselected, "shared shape stays ambiguous after deletion")
        do {
            _ = try choice(reopened, from: first)
            try expect(false, "deleted detail card must stop")
        } catch CreditError.missing {}

        let legacyKey = "screen.credit." + EntryStore.stableID("two columns")
        defaults.set([try CreditStore.find(second, in: context).reminderID], forKey: legacyKey)
        try expect(try choice(columns) == .unselected, "ignore prior two-column memory")
    }

    private static func checkNoticePage() throws {
        step = "notice page"
        typealias Item = ScreenReading.Notice
        let store = try DemoScreen.empty.makeContainer()
        let context = store.mainContext
        _ = try AssetStore.load(in: context)
        guard let cash = try context.fetch(FetchDescriptor<StoredAsset>()).first(where: { $0.role == .cash })
        else { throw SyncError.invalidRecord }
        let now = Date().addingTimeInterval(-60)
        cash.amount = 500_000
        cash.updatedAt = now.addingTimeInterval(-100)
        try context.save()
        func payment(_ seconds: Double, _ amount: String = "20.000") -> Item {
            Item(title: "Thanh toán Quầy mẫu thành công",
                 body: "Bạn đã thực hiện thanh toán thành công cho Quầy mẫu với số tiền \(amount) đ. Nhấn để kiểm tra giao dịch ngay bạn nhé.",
                 date: now.addingTimeInterval(seconds))
        }
        let incoming = Item(title: "Nhận tiền chuyển khoản từ VND-TGTT-MAU",
                            body: "Số tiền 35.000 đ, kèm lời nhắn: \"Mẫu\".", date: now)
        let deposit = Item(title: "Nạp tiền thành công",
                           body: "Quý Khách đã nạp thành công số tiền 50.000 đ từ Ngân hàng Techcombank vào Ví MoMo.",
                           date: now)
        let unknown = Item(title: "Mẫu khác", body: "Chưa hỗ trợ.", date: now)
        let input = [payment(-200), payment(-10), incoming, deposit, unknown]
        let page = try NoticeStore.preview(input, in: context)
        try expect(page.map(\.state) == [.add, .add, .add, .bank, .unreadable], "page decisions")
        let previewCount = try context.fetchCount(FetchDescriptor<StoredNotice>())
        try expect(!context.hasChanges && previewCount == 0, "preview writes nothing")
        let revision = AfterSave.revision
        try NoticeStore.record(page, selected: Set(page.map(\.id)), in: context)
        try expect(AfterSave.revision == revision + 1, "one commit for the page")
        let saved = try context.fetch(FetchDescriptor<StoredNotice>())
        try expect(saved.count == 4 && saved.allSatisfy { $0.arrivedAt == $0.receivedAt && $0.enteredAt == $0.receivedAt },
                   "only parsed rows saved at event time")
        try expect(saved.first { $0.amount == 50_000 }?.possibleDuplicate == true, "top up held")
        try expect(saved.first { $0.amount == 20_000 }?.memo == "Quầy mẫu", "shop memo")
        try expect(cash.wallet(bank: nil).amount == 515_000, "typed balance excludes the older payment")
        try expect(try NoticeStore.preview(input, in: context).map(\.state) ==
                   [.existing, .existing, .existing, .existing, .unreadable], "rescan page")
        let overlap = try NoticeStore.preview([payment(-5), payment(-180), payment(-3600)], in: context)
        try expect(overlap.map(\.state) == [.existing, .existing, .possible], "overlap and relative drift")
        try NoticeStore.record(overlap, selected: [], in: context)
        try expect(try context.fetchCount(FetchDescriptor<StoredNotice>()) == 4, "unchecked payment skipped")

        let manual = EntryDraft(amount: 30_000, content: "Nhập tay", card: .asset(cash.persistentModelID))
        try EntryStore.save(manual, editing: nil, accepting: [], in: context)
        try expect(try NoticeStore.preview([payment(0, "30.000")], in: context).first?.state == .existing,
                   "manual duplicate")
        let ambiguous = try NoticeStore.preview([payment(0, "30.000"), payment(-90, "30.000")], in: context)
        do {
            try NoticeStore.record(ambiguous, selected: Set(ambiguous.map(\.id)), in: context)
            try expect(false, "manual match must not shift to a selected payment")
        } catch NoticeError.manualOverlap {}
        let pending = try NoticeStore.preview([payment(0, "40.000"), payment(0, "60.000")], in: context)
        guard let push = payment(-140, "40.000").input else { throw SyncError.invalidRecord }
        try NoticeStore.record(push, in: context)
        do {
            try NoticeStore.record(pending, selected: Set(pending.map(\.id)), in: context)
            try expect(false, "late push invalidates review")
        } catch NoticeError.pageChanged {}
        let refreshed = try NoticeStore.refresh(pending, selected: Set(pending.map(\.id)), in: context)
        try expect(refreshed.selected == [pending[1].id], "keep the unchanged selection after a late push")
        try expect(try context.fetchCount(FetchDescriptor<StoredNotice>()) == 6, "no partial page after late push")
        let pushed = try NoticeStore.preview([payment(0, "40.000"), payment(-10, "40.000")], in: context)
        try expect(pushed.filter { $0.state == .existing }.count == 1 &&
                   pushed.filter { $0.state == .add }.count == 1, "one push explains one payment")

        let bank = BankNotice(source: .techcombank, title: "+ VND 70,000", subtitle: "",
                              body: "1-0000000000-MAU chuyen tien qua MoMo", receivedAt: now)
        try NoticeStore.record(bank, in: context)
        guard let credit = try context.fetch(FetchDescriptor<StoredNotice>()).first(where: { $0.amount == 70_000 })
        else { throw SyncError.invalidRecord }
        try NoticeStore.markMove(credit.persistentModelID, otherCard: cash.persistentModelID, in: context)
        let transfer = Item(title: "Chuyển tiền thành công",
                            body: "Bạn đã chuyển thành công số tiền 70.000 đ đến MAU (Techcombank), số tài khoản ***1234.",
                            date: now)
        let held = try NoticeStore.preview([transfer], in: context)
        try expect(held.first?.state == .bank, "own bank credit holds transfer")
        try NoticeStore.record(held, selected: [], in: context)
        try NoticeStore.markMove(credit.persistentModelID, otherCard: nil, in: context)
        let released = try context.fetch(FetchDescriptor<StoredNotice>()).filter { $0.amount == 70_000 }
        try expect(released.count == 2 && released.allSatisfy { !$0.possibleDuplicate }, "undo bank move releases transfer")

        let debit = BankNotice(source: .techcombank, title: "- VND 100,000", subtitle: "",
                               body: "Thanh toán", receivedAt: now)
        try NoticeStore.record(debit, in: context)
        let equal = [payment(-120, "100.000"), payment(-10, "100.000")]
        let pair = try NoticeStore.preview(equal, in: context)
        try expect(pair.map(\.state) == [.bank, .add], "one bank debit covers only one shop payment")
        try NoticeStore.record(pair, selected: Set(pair.filter { $0.state == .add }.map(\.id)), in: context)
        try expect(try NoticeStore.preview(equal, in: context).allSatisfy { $0.state == .existing },
                   "bank-held and counted rows both survive rescan")

        let shop = payment(-1800, "100.000")
        let other = Item(title: shop.title.replacingOccurrences(of: "Quầy mẫu", with: "Quầy khác"),
                         body: shop.body.replacingOccurrences(of: "Quầy mẫu", with: "Quầy khác"), date: shop.date)
        let missing = Item(title: shop.title, body: shop.body, date: nil)
        let review = try NoticeStore.preview([other, missing], in: context)
        try expect(review.map(\.state) == [.possible, .unreadable], "other shop and unknown time")
        try NoticeStore.record(review, selected: [review[0].id], in: context)
        try expect(try NoticeStore.preview([other], in: context).first?.state == .existing, "opt in possible match")

        let early = payment(-400, "100.000")
        let heldOnly = try NoticeStore.preview([early], in: context)
        // Trigger a new funding match without an exact MoMo match.
        let distinct = Item(title: other.title, body: other.body, date: now.addingTimeInterval(-590))
        let conflict = try NoticeStore.preview([distinct], in: context)
        try expect(heldOnly.first?.state == .existing, "known row stays off")
        try expect(conflict.first?.held == true, "earlier shop would displace held row")
        do {
            try NoticeStore.record(conflict, selected: [conflict[0].id], in: context)
            try expect(false, "held row must not release an existing debit")
        } catch NoticeError.manualOverlap {}

        guard let prior = payment(-4_320, "45.000").input else { throw SyncError.invalidRecord }
        try NoticeStore.record(prior, in: context)
        try NoticeStore.record(BankNotice(source: .techcombank, title: "- VND 45,000", subtitle: "",
                                          body: "Chi mẫu", receivedAt: now.addingTimeInterval(-120)), in: context)
        let candidates = try NoticeStore.preview([payment(-240, "45.000"), payment(0, "45.000")], in: context)
        let subset = try NoticeStore.review(candidates, selected: [candidates[1].id], in: context)
        try expect(candidates.map(\.state) == [.possible, .add] && candidates.map(\.held) == [true, false]
                   && subset.map(\.held) == [false, true], "bank coverage follows selected payments")

        // A missing category fails after posting has staged every row.
        let broken = CategoryRule(id: UUID().uuidString, words: ["Quầy mẫu"], source: BankSource.momo.rawValue,
                                  direction: .outgoing, categoryID: UUID().uuidString)
        context.insert(StoredCategoryRule(broken))
        try context.save()
        let before = try context.fetchCount(FetchDescriptor<StoredNotice>())
        let batch = try NoticeStore.preview([payment(0, "80.000"), payment(0, "90.000")], in: context)
        do {
            try NoticeStore.record(batch, selected: Set(batch.map(\.id)), in: context)
            try expect(false, "missing category must abort the batch")
        } catch EntryError.category {}
        let after = try context.fetchCount(FetchDescriptor<StoredNotice>())
        try expect(before == after && !context.hasChanges, "rollback all staged notices")
    }

    private static func checkPrices() async throws {
        step = "price refresh after merge"
        let schema = NoticeStore.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let pad = try ModelContainer(for: schema, configurations: [config])
        let context = pad.mainContext
        context.autosaveEnabled = false
        let state = StoredSyncState()
        context.insert(state)
        try context.save()
        let sheet = SheetSync(store: pad) { _ in throw SheetSyncError.network }

        let phone = try DemoScreen.empty.makeContainer()
        let card = StoredAsset(name: "Ví thử", colorIndex: 0, sortOrder: 1)
        card.holdingsData = try JSONEncoder().encode([Holding.coin(id: "bitcoin", quantity: 1)])
        phone.mainContext.insert(card)
        try phone.mainContext.save()
        @MainActor func merge(into prices: PriceStore) throws {
            let remote = try SyncRecords(phone.mainContext).local.filter { $0.kind == .asset }.map(SyncChange.upsert)
            AfterSave.prices = prices
            defer { AfterSave.prices = .shared }
            _ = try sheet.device.checkMerge(remote, state: state, in: context)
        }

        let suite = "price-check." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw SyncError.invalidRecord }
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = Date(timeIntervalSince1970: 1_798_045_200)
        defaults.set(now, forKey: "Prices.lastSuccess")
        func gold(_ kind: GoldKind) -> Data {
            Data("""
            {"success":true,"type":"\(kind.rawValue)","history":[
              {"date":"2026-12-24","prices":{"\(kind.rawValue)":{"buy":120000000,"sell":123000000}}}]}
            """.utf8)
        }
        var requests = [Set<String>]()
        var duringFetch: (@MainActor () throws -> Void)?
        var price = 100
        var includeEther = true
        var limited = false
        let prices = PriceStore(context: context, defaults: defaults, now: { now }) { ids in
            requests.append(ids)
            let hook = duringFetch
            duringFetch = nil
            do { try hook?() }
            catch { return (.failed, .failed, .failed) }
            let ether = includeEther ? #","ethereum":{"vnd":50,"last_updated_at":1798045200}"# : ""
            let coins = Data("""
            {"bitcoin":{"vnd":\(price),"last_updated_at":1798045200}\(ether)}
            """.utf8)
            let reply: PriceFeed = limited ? .limited : .json(coins)
            return (.json(gold(.sjc)), .json(gold(.ring)), Task.isCancelled ? .failed : reply)
        }
        await prices.refresh(force: false)
        try expect(requests.isEmpty, "recent success before joining")
        try merge(into: prices)
        await prices.refreshTask?.value
        try expect(try requests == [["bitcoin"]] && prices.coinPrices(in: context)["bitcoin"]?.vnd == 100 &&
                   prices.lastError == nil && !context.hasChanges, "merged coin priced despite recent success")

        let revision = AfterSave.revision
        await prices.refresh(force: false)
        try expect(requests.count == 1 && AfterSave.revision == revision, "fresh prices skip request and revision")
        await prices.refresh(force: true)
        try expect(requests.count == 2 && AfterSave.revision == revision, "identical prices skip revision")

        now = now.addingTimeInterval(600)
        price = 101
        var caller: Task<Void, Never>?
        duringFetch = { caller?.cancel() }
        caller = Task { await prices.refresh(force: false) }
        await caller?.value
        try expect(try caller?.isCancelled == true && prices.coinPrices(in: context)["bitcoin"]?.vnd == 101,
                   "cancelled caller still waits for the stored price")

        let draft = StoredAsset(name: "Đang nhập", colorIndex: 1, sortOrder: 2)
        context.insert(StoredAsset(name: "Nháp", colorIndex: 0, sortOrder: 3))
        do {
            _ = try SheetSync.snapshot(in: context, token: "")
            try expect(false, "snapshot saved a foreign draft")
        } catch SheetSyncError.unsaved {}
        let count = requests.count
        await prices.refresh(force: true, extraCoinIDs: ["ethereum"])
        try expect(requests.count == count && context.hasChanges, "dirty context defers forced request")
        context.rollback()
        await prices.refresh(force: false)
        try expect(try requests.count == count + 1 && requests.last == ["bitcoin", "ethereum"] &&
                   prices.coinPrices(in: context)["ethereum"]?.vnd == 50, "deferred extra coin fetched")

        duringFetch = { context.insert(draft) }
        price = 102
        await prices.refresh(force: true, extraCoinIDs: ["ethereum"])
        try expect(try context.insertedModelsArray.contains { $0 === draft } &&
                   prices.coinPrices(in: context)["bitcoin"]?.vnd == 101, "price write leaves another insert unsaved")
        context.rollback()
        await prices.refresh(force: false)
        try expect(try requests.count == count + 3 && requests.last == ["bitcoin", "ethereum"] &&
                   prices.coinPrices(in: context)["bitcoin"]?.vnd == 102, "force and extra coin survive discarded reply")

        now = now.addingTimeInterval(600)
        duringFetch = { context.insert(StoredAsset(name: "Nháp", colorIndex: 0, sortOrder: 3)) }
        await prices.refresh(force: false)
        context.rollback()
        await prices.refresh(force: false)
        try expect(requests.count == count + 5, "discarded reply does not start back-off")

        let started = now
        duringFetch = { now = now.addingTimeInterval(600) }
        await prices.refresh(force: true)
        try expect((defaults.object(forKey: "Prices.lastSuccess") as? Date) == started, "stamp uses request start")
        let beforeResume = requests.count
        await prices.refresh(force: false)
        try expect(requests.count == beforeResume + 1, "suspended response already due on resume")

        let beforeMidnight = AfterSave.revision
        now = now.addingTimeInterval(86_400)
        await prices.refresh(force: false)
        try expect(AfterSave.revision == beforeMidnight + 1, "new Vietnamese day with identical quotes")

        let other = StoredAsset(name: "Ví phụ", colorIndex: 2, sortOrder: 2)
        other.holdingsData = try JSONEncoder().encode([Holding.coin(id: "ethereum", quantity: 1)])
        phone.mainContext.insert(other)
        try phone.mainContext.save()
        try expect(try prices.coinPrices(in: context)["ethereum"] != nil, "returning coin still has an old quote")
        includeEther = false
        requests.removeAll()
        duringFetch = { try merge(into: prices) }
        await prices.refresh(force: true)
        try expect(requests == [["bitcoin"], ["bitcoin", "ethereum"]] && prices.lastError != nil,
                   "mid-fetch merge rechecks holdings before the caller returns")
        await prices.refresh(force: false)
        try expect(requests.count == 2, "missing quote backs off")
        now = now.addingTimeInterval(60)
        await prices.refresh(force: false)
        try expect(requests.count == 3, "missing quote retries after one minute")
        now = now.addingTimeInterval(299)
        await prices.refresh(force: false)
        try expect(requests.count == 3, "second failure waits five minutes")
        includeEther = true
        now = now.addingTimeInterval(1)
        await prices.refresh(force: false)
        try expect(requests.count == 4 && prices.lastError == nil, "repeated failure recovers")
        includeEther = false
        await prices.refresh(force: true)
        now = now.addingTimeInterval(60)
        await prices.refresh(force: false)
        try expect(requests.count == 6, "success resets failure streak")

        var history = [String]()
        prices.historySource = { id in
            history.append(id)
            return id == "bitcoin" ? .limited : .failed
        }
        await prices.refreshHistory(["ethereum"], in: context)
        let priorError = prices.historyErrors["ethereum"]
        await prices.refreshHistory(["ethereum"], in: context)
        try expect(history == ["ethereum"] && priorError != nil, "history failure pauses only that coin")
        now = now.addingTimeInterval(60)
        await prices.refreshHistory(["bitcoin", "ethereum"], in: context)
        try expect(history == ["ethereum", "bitcoin"] && prices.historyLoading.isEmpty &&
                   prices.historyErrors["ethereum"] == priorError, "429 stops batch and preserves unrequested error")
        now = now.addingTimeInterval(299)
        await prices.refreshHistory(["ethereum"], in: context)
        try expect(history.count == 2, "history 429 pauses all coins")
        try expect(prices.historyRetry(["ethereum"]) == now.addingTimeInterval(1), "an open chart wakes when the limit ends")
        now = now.addingTimeInterval(1)
        await prices.refreshHistory(["ethereum"], in: context)
        try expect(history.count == 3, "history resumes at five minutes")
        limited = true
        await prices.refresh(force: true)
        await prices.refreshHistory(["solana"], in: context)
        try expect(history.count == 3 && prices.historyLoading.isEmpty, "spot 429 pauses history")
        await prices.refreshHistory(["solana"], force: true, in: context)
        try expect(history.count == 4 && history.last == "solana", "explicit history retry ignores pause")
        await prices.refreshHistory(["bitcoin", "ethereum"], force: true, in: context)
        try expect(history.count == 5 && history.last == "bitcoin" && prices.historyLoading.isEmpty,
                   "new 429 stops even a forced batch")
    }

    private static func check() async throws {
        try checkPerformance()
        try checkChangeLog()
        try await checkDemoHistory()
        try checkNoticePage()
        try checkScreenCardChoice()
        try expect(BackupStore.checkUploadRetry(), "listing or exporting preserves upload retry")
        step = "load Apps Script"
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
        let uploadID = UUID().uuidString
        let sealed = try cipher.seal(example, uploadID: uploadID, sequence: 1)
        try expect((try? cipher.open(uploadID: UUID().uuidString, sequence: 1, body: sealed)) == nil,
                   "exchanged upload ID rejected")
        try expect(try cipher.open(uploadID: uploadID, sequence: 1, body: sealed) == example, "authenticated round trip")
        try expect((try? cipher.open(uploadID: uploadID, sequence: 2, body: sealed)) == nil, "moved ciphertext rejected")
        let replacement = SyncCipher(epoch: UUID().uuidString, key: cipher.key)
        try expect((try? replacement.open(uploadID: uploadID, sequence: 1, body: sealed)) == nil, "other epoch rejected")
        let original = try contents(a)
        try expect(Set(original.keys.map(\.kind)).count == 13, "all thirteen kinds")
        let writes = script.writes
        try await second.connect(code: "https://script.google.com/macros/s/demo/exec#" + UUID().uuidString)
        second.device = DeviceSync(sheet: second)
        try expect(second.device.state == .join && !second.waitingForRestore, "join offered")
        do {
            try await second.device.join(password: UUID().uuidString, replacingLocalData: false)
            try expect(false, "wrong password accepted")
        } catch SheetSyncError.password {}
        try expect(script.writes == writes && !second.device.isOn, "no writes before join")
        step = "retry a failed join"
        script.duringPull = { throw SheetSyncError.network }
        do {
            try await second.device.join(password: password, replacingLocalData: false)
            try expect(false, "join ignored network failure")
        } catch SheetSyncError.network {}
        try expect(second.device.state == .failed(SheetSyncError.network.localizedDescription), "join shows network error")
        try await second.device.retry()
        try expect(second.device.state == .join && script.writes == writes, "retry returns to join without writing")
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
        step = "replace local repayment with unrelated Sheet debit"
        guard let debit = try a.fetch(FetchDescriptor<StoredNotice>()).first(where: {
            !$0.isManual && $0.amount == 45_000 && $0.accountLast4 == "0000"
        }), let debitID = debit.syncID else { throw SyncError.invalidRecord }
        let localLoan = try CreditStore.save(CreditDraft(kind: .loan, name: "Khoản tạm", amount: 90_000, remindersOn: false),
                                             editing: nil, in: b)
        let repayment = CreditMoveDraft(creditID: localLoan, transfer: .payDebt, amount: 45_000,
                                       date: debit.receivedAt.addingTimeInterval(-60))
        try CreditStore.record(repayment, accepting: [], in: b)
        var reclassified = try CreditStore.draft(for: localLoan, in: b)
        try expect(try reclassified.changedRepayments(editing: localLoan, in: b) == nil, "unchanged repayment rule")
        reclassified.paymentsAreSpending = true
        try expect(try reclassified.changedRepayments(editing: localLoan, in: b) == 1, "one old repayment changes")
        let beforeJoin = script.pushes
        try await second.device.join(password: password, replacingLocalData: true)
        guard let joined = try b.fetch(FetchDescriptor<StoredNotice>()).first(where: { $0.syncID == debitID })
        else { throw SyncError.invalidRecord }
        try expect(!joined.matchesEntry && NoticeSnapshot(joined).isCounted, "discarded repayment cannot cover Sheet debit")
        try expect(try contents(b) == original, "initial records equal")
        let joinedAsset = try asset("Sổ mẫu", in: b)
        let joinedHistory = try AssetPerformanceStore.load(joinedAsset.persistentModelID, range: .all, in: b)
        try expect(try joinedHistory.capital?.amount == 85_000 && joinedHistory.performance.days.count == 2 &&
                   b.fetchCount(FetchDescriptor<StoredCoinDay>()) == 0, "history joins without price cache")
        try await second.device.syncNow()
        try expect(script.pushes == beforeJoin, "replacement join uploads no spurious duplicate")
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
        for context in [a, b] {
            let card = try asset("Sổ mẫu", in: context)
            let deposit: Int64 = context === a ? 1_000 : 2_000
            try AssetStore.apply(deposit, mode: .add, id: card.persistentModelID, moneyMoved: deposit, in: context)
            try AssetStore.setAmount(100_000, id: card.persistentModelID, in: context)
        }
        try await converge("two devices append on the same day")
        for context in [a, b] {
            let card = try asset("Sổ mẫu", in: context)
            let rows = try context.fetch(FetchDescriptor<StoredAssetChange>())
            let payments = rows.filter { $0.assetKey == card.syncKey && $0.moved != 0 }.map(\.moved)
            try expect(payments.sorted() == [1_000, 2_000], "both devices keep both payments")
        }
        let gain = try AssetPerformanceStore.load(joinedAsset.persistentModelID, range: .all, in: b).performance.days.first?.gain
        for context in [a, b] {
            let card = try asset("Sổ mẫu", in: context)
            try AssetStore.apply(context === a ? 20 : 30, mode: .add, id: card.persistentModelID,
                                 moneyMoved: context === a ? 20 : 30, in: context)
        }
        try await converge("two deposits made offline")
        for context in [a, b] {
            let card = try asset("Sổ mẫu", in: context)
            let chart = try AssetPerformanceStore.load(card.persistentModelID, range: .all, in: context).performance
            try expect(chart.summary.value == card.wallet(bank: nil).amount && chart.days.first?.gain == gain,
                       "wallet and chart agree after a conflict")
        }
        try AssetStore.setAmount(100_000, id: asset("Sổ mẫu", in: a).persistentModelID, in: a)
        try await converge("balance after the conflict")
        let settled = script.pushes
        try await converge("settled change log")
        try expect(script.pushes == settled, "no repeated historical uploads")
        step = "same missing notice corrected offline"
        for ignored in try a.fetch(FetchDescriptor<StoredIgnoredGap>()) { a.delete(ignored) }
        try a.save()
        try await converge("reopen missing notice")
        for context in [a, b] {
            guard let gap = try MissingNoticeStore.gaps(in: context).first(where: { $0.difference == -250_000 })
            else { throw SyncError.invalidRecord }
            try MissingNoticeStore.record(gap, in: context)
        }
        try await converge("same gap recorded on both devices")
        for context in [a, b] {
            let corrections = try context.fetch(FetchDescriptor<StoredNotice>()).filter {
                $0.isHistoryOnly && $0.amount == 250_000
            }
            try expect(corrections.count == 1 && NoticeSnapshot(corrections[0]).isCounted, "gap correction counted once")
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
        try await checkHolds(first, second, local: purchase, peer: other)
        step = "hold between pull and merge"
        let token = UUID()
        let cursor = try StoredSyncState.read(in: a)?.cursor
        let pulls = script.pulls
        other.memo = "Vé mới"
        try b.save()
        try await second.device.syncNow()
        script.duringPull = { first.setSyncHold(token, active: true) }
        await first.sync()
        try expect(try first.status == .idle && purchase.memo != other.memo &&
                   StoredSyncState.read(in: a)?.cursor == cursor, "hold prevents merge without advancing cursor")
        await first.setSyncHold(token, active: false)?.value
        try expect(purchase.memo == other.memo && script.pulls == pulls + 3, "release pulls again after interrupted merge")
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

        try await deletedTargets(first, second, in: a, and: b)
        try add(517, "Cốc giấy", card: cardA, in: a)
        try add(517, "Cốc giấy", card: cardB, in: b)
        try add(517, "Cốc giấy", card: cardB, in: b)
        try await converge("one-to-one purchase matching")
        for context in [a, b] {
            let pair = try context.fetch(FetchDescriptor<StoredNotice>()).filter { $0.memo == "Cốc giấy" }
            try expect(pair.count == 3 && pair.filter(\.possibleDuplicate).count == 1, "two against one flags only one")
            guard let held = pair.first(where: { $0.possibleDuplicate }) else { throw SyncError.invalidRecord }
            let id = held.persistentModelID
            var draft = try EntryStore.draft(for: id, in: context)
            draft.content = "Cốc giấy đã sửa"
            try EntryStore.save(draft, editing: id, accepting: [], in: context)
            try expect(held.possibleDuplicate && held.memo == draft.content, "memo edit preserves the hold")
            draft.amount = 518
            do {
                try EntryStore.save(draft, editing: id, accepting: [], in: context)
                try expect(false, "replacement counted without confirmation")
            } catch EntryError.confirm {}
            try expect(held.possibleDuplicate && held.amount == 517, "unconfirmed replacement leaves payment held")
        }
        let sale = GoldTradeDraft(isBuy: false, kind: .sjc, chi: 4, pricePerChi: 12_000_000, date: Date(), note: "")
        for context in [a, b] { try GoldTradeStore.save(sale, editing: nil, in: context) }
        try await converge("oversold gold")
        try expect(try GoldTradeStore.ledger(in: a) == GoldTradeStore.ledger(in: b), "valid gold ledger")
        try expect(second.device.message?.contains("4 chỉ SJC") == true, "dropped sale message")
        guard let sold = try GoldTradeStore.trades(in: a).first(where: { !$0.isBuy && $0.chi == 4 }) else {
            throw SyncError.invalidRecord
        }
        try GoldTradeStore.delete(id: sold.id, in: a)
        try await converge("remote gold deletion")
        try expect(try b.fetch(FetchDescriptor<PendingGoldDeletion>()).contains { $0.syncID == sold.id },
                   "gold deletion queued")

        guard let rule = try b.fetch(FetchDescriptor<StoredRecurring>()).first else { throw SyncError.invalidRecord }
        for i in 0...1 {
            rule.day = i == 0 ? 2 : 1
            try b.save()
            if i == 1 { try await converge("restore original recurring day") }
            let left = try RecurringStore.waiting(in: a).first
            let right = try RecurringStore.waiting(in: b).first
            guard let left, let right else { throw SyncError.invalidRecord }
            try expect(left.id.key == right.id.key && left.id.dayKey / 100 == right.id.dayKey / 100 &&
                       (i != 0 || left.id.dayKey != right.id.dayKey), "same occurrence moved to another day")
            try RecurringStore.record(left.id, entry: left.entry, in: a)
            if i == 0 { try RecurringStore.record(right.id, entry: right.entry, in: b) }
            else { try RecurringStore.skip(right.id, in: b) }
            try await converge(i == 0 ? "same recurring month" : "record against skip")
            try expect(try a.fetch(FetchDescriptor<StoredNotice>()).filter { $0.memo == "Vé tháng" }.count == i + 1,
                       "one entry per month")
        }

        step = "concurrent overspending"
        let wallet = try AssetStore.add(name: "Ví nhỏ", in: a)
        try AssetStore.setAmount(100, id: wallet, in: a)
        try await converge("small wallet shared")
        try add(70, "Giấy", card: asset("Ví nhỏ", in: a), in: a)
        try add(60, "Bút", card: asset("Ví nhỏ", in: b), in: b)
        try await converge("both overspending entries retained")
        let warning = "Sau khi gộp hai máy, thẻ Ví nhỏ bị trừ quá số đang có. Hãy kiểm tra số dư của thẻ này."
        for context in [a, b] {
            let card = try asset("Ví nhỏ", in: context)
            try expect(card.entries?.count == 2 && card.wallet(bank: nil).isNegative, "negative balance not corrected")
            let lines = try StoredSyncState.read(in: context)?.message?.components(separatedBy: "\n") ?? []
            try expect(lines.filter { $0 == warning }.count == 1, "negative balance warning once")
        }
        try AssetStore.setAmount(100, id: wallet, in: a)
        try await converge("reset balance before transfers")
        for (context, amount) in [(a, Int64(75)), (b, Int64(55))] {
            let from = try asset("Ví nhỏ", in: context)
            let to = try asset("Sổ mẫu", in: context)
            let draft = EntryDraft(amount: amount, card: .asset(from.persistentModelID), targetCardID: to.persistentModelID)
            try EntryStore.save(draft, editing: nil, accepting: [], in: context)
        }
        try await converge("simultaneous transfers overdraw the same card again")
        for context in [a, b] {
            let card = try asset("Ví nhỏ", in: context)
            let lines = try StoredSyncState.read(in: context)?.message?.components(separatedBy: "\n") ?? []
            try expect(card.entries?.count == 4 && card.wallet(bank: nil).isNegative &&
                       lines.filter { $0 == warning }.count == 1, "transfers retained without duplicate warning")
        }
        try expect(second.device.message?.contains("4 chỉ SJC") == true, "gold and balance warnings coexist")
        first.device.dismissMessage()
        first.device.reload()
        try expect(first.device.message == nil, "warning dismissal persists")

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
        try expect(try first.device.isOn && StoredSyncState.read(in: a)?.uploadIDs.count == 1, "upload ID persisted")
        try await second.device.syncNow()
        try expect(cardB.name == "Sổ mới", "lost upload visible to peer")
        cardB.name = "Sổ cuối"
        try b.save()
        try await second.device.syncNow()
        try await first.device.syncNow()
        try expect(cardA.name == "Sổ cuối", "peer edit after lost reply survives")
        step = "late commit after retry pull"
        cardA.name = "Sổ tạm"
        try a.save()
        var delayed: SyncRequest?
        script.beforePush = { push in
            delayed = push
            throw SheetSyncError.network
        }
        do {
            try await first.device.syncNow()
            try expect(false, "delayed upload did not time out")
        } catch SheetSyncError.network {}
        guard let delayed, let sent = delayed.id else { throw SyncError.invalidRecord }
        first.device = DeviceSync(sheet: first)
        await first.poll()
        try expect(try StoredSyncState.read(in: a)?.uploadIDs == [sent], "empty poll retains timed-out ID")
        script.beforePush = { retry in
            guard let id = retry.id else { throw SyncError.invalidRecord }
            try expect(try sent != id && StoredSyncState.read(in: a)?.uploadIDs == [sent, id], "retry keeps both IDs")
            let reply = try await script.send(delayed)
            try expect(reply.ok, "delayed upload committed")
            try await second.device.syncNow()
            try expect(cardB.name == "Sổ tạm", "peer saw late commit")
            cardB.name = "Sổ sau"
            try b.save()
            try await second.device.syncNow()
        }
        try await first.device.syncNow()
        try expect(try cardA.name == "Sổ sau" && StoredSyncState.read(in: a)?.uploadIDs.isEmpty == true,
                   "peer edit after late commit survives")

        step = "accepted upload followed by failed visible write"
        cardB.name = "Sổ đã sửa"
        try b.save()
        script.failVisibleIn = b
        do {
            try await second.device.syncNow()
            try expect(false, "visible write should fail")
        } catch SheetSyncError.network {}
        let pendingWrites = script.writes, accepted = script.pushes
        try expect(try StoredSyncState.read(in: b)?.visiblePending == true, "unfinished visible write persisted")
        second.device = DeviceSync(sheet: second)
        await second.poll()
        try expect(try script.writes == pendingWrites + 1 && script.pushes == accepted &&
                   StoredSyncState.read(in: b)?.visiblePending == false, "poll finishes only visible write")
        try await first.device.syncNow()
        let nfc = "Nước uống".precomposedStringWithCanonicalMapping
        let nfd = nfc.decomposedStringWithCanonicalMapping
        try expect(Data(nfc.utf8) != Data(nfd.utf8), "distinct accent encodings")
        try add(612, nfc, card: cardA, in: a)
        try add(613, nfd, card: cardB, in: b)
        try await converge("NFC and NFD on both devices")
        for context in [a, b] {
            let rows = try context.fetch(FetchDescriptor<StoredNotice>())
            for (amount, memo) in [(Int64(612), nfc), (Int64(613), nfd)] {
                let text = rows.first { $0.amount == amount && $0.memo == memo }?.memo ?? ""
                try expect(Data(text.utf8) == Data(memo.utf8), "original accented bytes on both devices")
            }
        }
        let quiet = script.pushes
        let quietBytes = try contents(a)
        try await converge("quiet cycles")
        try expect(try contents(a) == quietBytes && contents(b) == quietBytes, "byte-identical NFC and NFD quiet cycle")
        try expect(quiet == script.pushes, "no quiet uploads")
        let visible = script.writes
        try await first.perform(.poll)
        try expect(visible == script.writes, "quiet poll only pulls")
        try await checkDeferredRounds(first, script: script)
        second.device = DeviceSync(sheet: second)
        try expect(second.device.message != nil && second.device.lastSuccess != nil, "offline restart status")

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

        let day = LedgerFormat.calendar.component(.day, from: Date())
        let card = CreditDraft(kind: .card, name: "Thẻ mẫu", amount: 7_500_000,
                               schedule: .monthly(dueDay: day, statementDay: nil), billed: 1_250_000,
                               remindersOn: false)
        let id = try CreditStore.save(card, editing: nil, screenDue: Date(), in: a)
        var edit = try CreditStore.draft(for: id, in: a)
        try expect(edit.billed == card.billed, "bill in draft")
        edit.amount = 7_000_000
        try CreditStore.save(edit, editing: id, in: a)
        try expect(try CreditStore.find(id, in: a).billed == card.billed, "amount correction keeps bill")
        edit.amount = 100
        do {
            try CreditStore.save(edit, editing: id, in: a)
            try expect(false, "bill above debt must stop")
        } catch CreditError.amount {}
        edit.amount = 7_000_000
        edit.schedule = .monthly(dueDay: day, statementDay: 5)
        try CreditStore.save(edit, editing: id, in: a)
        try expect(try CreditStore.find(id, in: a).billed == nil, "manual schedule change clears bill")
        edit.schedule = card.schedule
        try CreditStore.save(edit, editing: id, screenDue: Date().addingTimeInterval(60 * 86400), in: a)
        try expect(try CreditStore.find(id, in: a).billed == nil, "another cycle saves no bill")
        try CreditStore.save(edit, editing: id, screenDue: Date(), in: a)
        try await converge("bill on unchanged balance")
        let exported = try JSONEncoder().encode(CreditStore.sheetCredits(in: b))
        let rows = try JSONSerialization.jsonObject(with: exported) as? [[String: Any]]
        try expect(rows?.contains { ($0["toPay"] as? Int) == 1_250_000 } == true, "bill on peer sheet")

        let statementKey = try CreditStore.find(id, in: a).status(now: Date()).statementKey
        try CreditStore.markSettled(id: id, statement: statementKey, in: a)
        try expect(try CreditStore.newMove(for: id, in: a).amount == nil, "marked bill has no default payment")
        var picture = try CreditStore.draft(for: id, in: a)
        picture.billed = nil
        try CreditStore.save(picture, editing: id, pictureAt: Date(), in: a)
        try expect(try CreditStore.find(id, in: a).billed == card.billed &&
                   CreditStore.newMove(for: id, in: a).amount == nil, "debt-only picture keeps bill and paid marker")
        try CreditStore.markSettled(id: id, statement: statementKey, undo: true, in: a)
        try expect(try CreditStore.newMove(for: id, in: a).amount == card.billed, "undo restores amount due")

        let creditKey = try CreditStore.find(id, in: a).reminderID
        let beforePayment = cardA.wallet(bank: nil).amount
        for context in [a, b] {
            guard let credit = try context.fetch(FetchDescriptor<StoredCredit>()).first(where: { $0.reminderID == creditKey })
            else { throw SyncError.invalidRecord }
            let wallet = context === a ? cardA : cardB
            let payment = CreditMoveDraft(creditID: credit.persistentModelID, transfer: .payDebt, amount: 317,
                                          card: .asset(wallet.persistentModelID), note: "Trả kỳ đầu")
            try CreditStore.record(payment, accepting: [], in: context)
        }
        try await converge("same card repayment on both devices")
        for context in [a, b] {
            let payments = try context.fetch(FetchDescriptor<StoredNotice>()).filter { $0.memo == "Trả kỳ đầu" }
            let wallet = context === a ? cardA : cardB
            try expect(wallet.wallet(bank: nil).amount == beforePayment - 317 &&
                       payments.count == 2 && payments.filter(\.possibleDuplicate).count == 1 &&
                       payments.first?.credit?.status(now: Date()).owed == 6_999_683, "one repayment held")
        }

        var loanKeys = [String]()
        // Either device may be the one that changed the setting, so both sync orders are covered.
        for (editor, amount) in [(a, Int64(213)), (b, 215)] {
            let loanID = try CreditStore.save(CreditDraft(kind: .loan, name: "Khoản mẫu \(amount)", amount: 1_000,
                                                           remindersOn: false), editing: nil, in: editor)
            let loanKey = try CreditStore.find(loanID, in: editor).reminderID
            loanKeys.append(loanKey)
            try await converge("shared loan")
            var loan = try CreditStore.draft(for: loanID, in: editor)
            loan.paymentsAreSpending = true
            try CreditStore.save(loan, editing: loanID, in: editor)
            for context in [a, b] {
                guard let debt = try context.fetch(FetchDescriptor<StoredCredit>()).first(where: { $0.reminderID == loanKey })
                else { throw SyncError.invalidRecord }
                let payment = CreditMoveDraft(creditID: debt.persistentModelID, transfer: .payDebt, amount: amount, note: "Trả kỳ hai")
                try CreditStore.record(payment, accepting: [], in: context)
            }
        }
        try EntryStore.save(EntryDraft(amount: 214, content: "Cùng số tiền", card: .credit(id)),
                            editing: nil, accepting: [], in: a)
        guard let peer = try b.fetch(FetchDescriptor<StoredCredit>()).first(where: { $0.reminderID == creditKey })
        else { throw SyncError.invalidRecord }
        try CreditStore.record(CreditMoveDraft(creditID: peer.persistentModelID, transfer: .payDebt,
                                               amount: 214, note: "Cùng số tiền"), accepting: [], in: b)
        try await converge("loan payment classified differently offline")
        for context in [a, b] {
            let rows = try context.fetch(FetchDescriptor<StoredNotice>())
            for (loanKey, owed) in zip(loanKeys, [Int64(787), 785]) {
                let repayments = rows.filter { $0.credit?.reminderID == loanKey }
                let counted = repayments.filter { !$0.possibleDuplicate }
                try expect(repayments.count == 2 && counted.count == 1 && counted[0].transferKind == nil &&
                           counted[0].credit?.status(now: Date()).owed == owed, "one loan repayment counted as spending")
            }
            let distinct = rows.filter { $0.memo == "Cùng số tiền" }
            try expect(distinct.count == 2 && distinct.allSatisfy { !$0.possibleDuplicate }, "card purchase and repayment")
        }

        step = "migration and replacement"
        let directory = try BackupArchive.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try checkPartialBackup(in: directory)
        try checkHistoryMigration(in: directory)
        let url = directory.appendingPathComponent("notices.store")
        try Legacy15.create(url)
        let migrated = try NoticeStore.openStore(at: url)
        let old = migrated.mainContext
        guard let legacy = try old.fetch(FetchDescriptor<StoredCredit>()).first else { throw SyncError.invalidRecord }
        try expect(legacy.billed == nil, "missing bill after migration")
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
        try expect(try CreditStore.load(in: restored.mainContext).contains { $0.billed == 1_250_000 },
                   "bill survives backup and restore")
        try expect(try contents(restored.mainContext) == contents(old) &&
                   restored.mainContext.fetchCount(FetchDescriptor<StoredSyncBase>()) == 0 &&
                   StoredSyncState.read(in: restored.mainContext) == nil &&
                   old.fetchCount(FetchDescriptor<StoredSyncBase>()) > 0, "only snapshot loses sync rows")
        let restoredRecords = try SyncRecords(restored.mainContext).local
        try expect(restoredRecords.contains { $0.kind == .assetCapital } &&
                   restoredRecords.contains { $0.kind == .assetChange }, "restored openings and changes")
        let newPassword = UUID().uuidString
        let held = UUID()
        first.setSyncHold(held, active: true)
        do {
            try await first.device.prepareTakeOver()
            try expect(false, "held form allowed takeover preparation")
        } catch SheetSyncError.busy {}
        first.setSyncHold(held, active: false)
        var joinedDuringStart = false
        try second.device.leave()
        try await second.device.prepareTakeOver()
        second.device = DeviceSync(sheet: second)
        try await expectExpiredTakeOver(second, script: script, name: "restart requires fresh takeover preparation")
        // Force another multi-call start and join from the still-committed old journal.
        for i in 0...1000 { a.insert(StoredIgnoredGap("replacement-\(i)")) }
        try a.save()
        script.afterStage = {
            try await second.device.join(password: password, replacingLocalData: true)
            joinedDuringStart = try contents(b) == contents(old)
        }
        try await first.device.prepareTakeOver()
        try await third.device.prepareTakeOver()
        try await first.device.takeOver(password: newPassword)
        try expect(joinedDuringStart, "join during staged replacement sees old history")
        await second.sync()
        try expect(second.device.state == .joinAgain, "epoch change requires rejoin")
        try await expectExpiredTakeOver(third, script: script, name: "replacement after opening cannot be overwritten")
        try expect(third.device.state == .joinAgain, "other peer detects replacement")
        try await third.device.prepareTakeOver()
        step = "failed rejoin blocks every automatic trigger after restart"
        script.duringPull = { throw SheetSyncError.network }
        do {
            try await second.device.join(password: newPassword, replacingLocalData: true)
            try expect(false, "interrupted rejoin unexpectedly succeeded")
        } catch SheetSyncError.network {}
        second.device = DeviceSync(sheet: second)
        let failed = DeviceSync.State.failed(SheetSyncError.network.localizedDescription)
        try expect(try StoredSyncState.read(in: b)?.again == true && second.device.state == failed,
                   "failed rejoin persisted")
        let attempts = script.pulls + script.writes
        second.setSyncHold(held, active: true)
        second.schedule()
        await second.syncAfterCapture()
        await second.setSyncHold(held, active: false)?.value
        try await second.perform(.poll)
        await second.sync()
        try expect(second.device.state == failed && attempts == script.pulls + script.writes,
                   "automatic rounds preserve rejoin failure")
        step = "key cleanup failure after join"
        second.keys.failCleanup = true
        try await second.device.join(password: newPassword, replacingLocalData: true)
        second.device = DeviceSync(sheet: second)
        try expect(!second.keys.failCleanup && second.device.isOn, "join survives failed key cleanup")
        try await second.device.syncNow()
        try expect(try contents(a) == contents(b), "replacement rejoined")
        step = "damaged or missing journal"
        for remove in [false, true] {
            try script.damage(remove: remove)
            do {
                try await first.device.syncNow()
                try expect(false, "damaged history accepted")
            } catch SheetSyncError.syncLayout {}
            try expect(first.device.state == .failed(SheetSyncError.syncLayout.localizedDescription), "damage explained")
            if !remove {
                await second.sync()
                try expect(second.device.state == .failed(SheetSyncError.syncLayout.localizedDescription), "peer sees damage")
                try await second.device.prepareTakeOver()
            }
            first.device = DeviceSync(sheet: first)
            try await first.device.prepareTakeOver()
            try await first.device.takeOver(password: newPassword)
            try expect(first.device.isOn, "prepared takeover repairs damaged history after restart")
            if !remove {
                try await expectExpiredTakeOver(third, script: script, name: "rejoin takeover bound to prepared epoch")
                try await expectExpiredTakeOver(second, script: script, name: "damaged takeover bound to prepared epoch")
                try second.device.leave()
                second.device = DeviceSync(sheet: second)
                try await second.device.prepareTakeOver()
            } else {
                try await expectExpiredTakeOver(second, script: script, name: "join takeover bound to prepared epoch")
            }
        }
        step = "lost take-over reply while a rejoin was due"
        try StoredSyncState.read(in: a)?.again = true
        try a.save()
        try await first.device.prepareTakeOver()
        script.loseCommit = true
        do {
            try await first.device.takeOver(password: password)
            try expect(false, "lost replacement reply expected")
        } catch SheetSyncError.network {}
        first.device = DeviceSync(sheet: first)
        try expect(first.device.state != .joinAgain, "unresolved start is shown before rejoin")
        try await first.device.retry()
        let recovered = try StoredSyncState.read(in: a)
        try expect(recovered?.starting == nil && recovered?.again == false && first.device.isOn,
                   "start recovered by header")
        let kept = try contents(a)
        try first.device.leave()
        let priorWrites = script.writes
        do {
            try await first.device.syncNow()
            try expect(false, "left device wrote to a linked sheet")
        } catch SheetSyncError.syncOn {}
        for reply in [#"{"ok":true,"version":3}"#, #"{"ok":false,"version":4,"code":"data"}"#] {
            step = "outdated script after leave"
            script.infoReply = reply
            do {
                try await first.device.syncNow()
                try expect(false, "outdated script allowed after leave")
            } catch SheetSyncError.outdated {}
            first.device.reload()
            try expect(first.device.state == .needsUpdate && script.lists == 0, "no list fallback after leave")
        }
        try expect(script.writes == priorWrites, "no visible writes after leaving")
        try expect(try contents(a) == kept && !first.device.isOn && a.fetchCount(FetchDescriptor<StoredSyncBase>()) == 0,
                   "leave forgets base only")
        try await checkPrices()
        try timeMerge()
    }

    private static func checkDeferredRounds(_ sheet: SheetSync, script: Script) async throws {
        step = "held poll resumes as a poll"
        let token = UUID()
        let pulls = script.pulls, writes = script.writes, pushes = script.pushes
        sheet.setSyncHold(token, active: true)
        try await sheet.perform(.poll)
        try expect(script.pulls == pulls, "held poll waits")
        await sheet.setSyncHold(token, active: false)?.value
        try expect(script.pulls == pulls + 1 && script.writes == writes, "released quiet poll only pulls")
        sheet.setSyncHold(token, active: true)
        try await sheet.perform(.poll)
        await sheet.sync()
        try await sheet.perform(.poll)
        await sheet.setSyncHold(token, active: false)?.value
        try expect(script.pulls == pulls + 2 && script.writes == writes + 1, "full round wins between held polls")

        step = "quiet visible write failure survives restart"
        let context = try sheet.store()
        script.failVisibleIn = context
        do {
            try await sheet.device.syncNow()
            try expect(false, "quiet visible write should fail")
        } catch SheetSyncError.network {}
        sheet.device = DeviceSync(sheet: sheet)
        try expect(try StoredSyncState.read(in: context)?.visiblePending == true, "quiet visible write marked pending")
        try await sheet.perform(.poll)
        try expect(try StoredSyncState.read(in: context)?.visiblePending == false &&
                   script.writes == writes + 2 && script.pushes == pushes, "poll retries quiet write without uploading")
    }

    private static func expectExpiredTakeOver(_ sheet: SheetSync, script: Script, name: String) async throws {
        step = name
        let writes = script.writes
        do {
            try await sheet.device.takeOver(password: UUID().uuidString)
            try expect(false, name)
        } catch SheetSyncError.epoch {}
        try expect(script.writes == writes, name)
    }

    private static func checkHolds(_ first: SheetSync, _ second: SheetSync,
                                   local: StoredNotice, peer: StoredNotice) async throws {
        step = "held draft preserves peer amount and local memo"
        let a = try first.store(), b = try second.store()
        let form = UUID(), nested = UUID()
        var draft = try EntryStore.draft(for: local.persistentModelID, in: a)
        first.setSyncHold(form, active: true)
        first.setSyncHold(form, active: true)
        first.setSyncHold(nested, active: true)
        var edit = try EntryStore.draft(for: peer.persistentModelID, in: b)
        edit.amount = 703
        try EntryStore.save(edit, editing: peer.persistentModelID, accepting: [], in: b)
        try await second.device.syncNow()
        do {
            try await first.device.syncNow()
            try expect(false, "explicit sync accepted during a hold")
        } catch SheetSyncError.busy {}
        await first.sync()
        try expect(local.amount == draft.amount && draft.amount == 701, "held draft still sees original amount")
        draft.content = "Vé đã sửa"
        try EntryStore.save(draft, editing: local.persistentModelID, accepting: [], in: a)
        try expect(first.setSyncHold(nested, active: false) == nil &&
                   first.setSyncHold(nested, active: false) == nil, "nested hold cannot release outer form")
        await first.setSyncHold(form, active: false)?.value
        try expect(local.amount == 703 && local.memo == draft.content, "release merges memo and amount")
        try await second.device.syncNow()
        try expect(peer.amount == 703 && peer.memo == draft.content, "peer received merged draft")
    }

    private static func timeMerge() throws {
        step = "merge 5000 notices"
        let store = try DemoScreen.empty.makeContainer()
        let context = store.mainContext
        let seed = StoredNotice(manualAt: Date())
        seed.amount = 1
        seed.direction = Direction.outgoing.rawValue
        context.insert(seed)
        try context.save()
        guard let fields = try SyncRecords(context).local.first(where: { $0.kind == .notice })?.fields else {
            throw SyncError.invalidRecord
        }
        context.delete(seed)
        try context.save()
        let remote = (0..<5_000).map { _ in
            SyncChange.upsert(SyncRecord(kind: .notice, id: UUID().uuidString, fields: fields))
        }
        let sheet = SheetSync(store: store) { _ in throw SheetSyncError.network }
        let state = StoredSyncState()
        context.insert(state)
        try context.save()
        let start = ContinuousClock.Instant.now
        let outgoing = try sheet.device.checkMerge(remote, state: state, in: context)
        let elapsed = start.duration(to: ContinuousClock.Instant.now)
        FileHandle.standardError.write(Data("syncCheck 5000 notices: \(elapsed)\n".utf8))
        try expect(try outgoing.isEmpty && state.cursor == remote.count &&
                   context.fetchCount(FetchDescriptor<StoredNotice>()) == remote.count &&
                   context.fetchCount(FetchDescriptor<StoredSyncBase>()) == remote.count, "5000 notices and base saved")
    }

    private static func deletedTargets(_ first: SheetSync, _ second: SheetSync,
                                       in a: ModelContext, and b: ModelContext) async throws {
        for deletionFirst in [true, false] {
            let order = deletionFirst ? "deletion first" : "postings first"
            step = "deleted targets, \(order)"
            let id = try CreditStore.save(CreditDraft(kind: .card, name: "Thẻ chi mẫu", amount: 0, remindersOn: false),
                                          editing: nil, in: a)
            let wallet = try AssetStore.add(name: "Ví tạm", in: a)
            try AssetStore.setAmount(3_000, id: wallet, in: a)
            try await first.device.syncNow()
            try await second.device.syncNow()
            guard let card = try b.fetch(FetchDescriptor<StoredCredit>()).first(where: { $0.name == "Thẻ chi mẫu" })
            else { throw SyncError.invalidRecord }
            try CreditStore.delete(id: id, in: a)
            try AssetStore.delete(id: wallet, in: a)
            let source = try asset("Sổ mẫu", in: b)
            let gone = try asset("Ví tạm", in: b)
            guard let deletedKey = gone.syncKey else { throw SyncError.invalidRecord }
            try AssetStore.apply(400, mode: .add, id: gone.persistentModelID, moneyMoved: 400, in: b)
            let choice = CardChoice.credit(card.persistentModelID)
            let buy = try EntryStore.save(EntryDraft(amount: 943, content: "Mua thử", card: choice),
                                          editing: nil, accepting: [], in: b)
            let refund = try EntryStore.save(EntryDraft(direction: .incoming, amount: 112, content: "Hoàn thử", card: choice),
                                             editing: nil, accepting: [], in: b)
            let move = CreditMoveDraft(creditID: card.persistentModelID, transfer: .payDebt, amount: 326,
                                       card: .asset(source.persistentModelID), note: "Trả thử")
            let payment = try CreditStore.record(move, accepting: [], in: b)
            let spend = try add(243, "Chi thử", card: gone, in: b)
            let transfer = EntryDraft(amount: 154, card: .asset(source.persistentModelID), targetCardID: gone.persistentModelID)
            let transferID = try EntryStore.save(transfer, editing: nil, accepting: [], in: b)
            let ids = try [buy, refund, payment, spend.persistentModelID, transferID].map { id -> SyncKey in
                guard let key = try EntryStore.record(id, in: b).syncID else { throw SyncError.invalidRecord }
                return SyncKey(kind: .notice, id: key)
            }
            // Use the actual local deletion path as the reference for every posting field.
            func removeTargets(in context: ModelContext) throws -> [SyncKey: Data] {
                try PostingSession.stage(.removeCredit(card.reminderID), in: context)
                try EntryStore.record(spend.persistentModelID, in: context).card = nil
                try EntryStore.record(transferID, in: context).otherCard = nil
                return try contents(context)
            }
            let scratch = ModelContext(b.container)
            scratch.autosaveEnabled = false
            let expected = try removeTargets(in: scratch)
            // iOS 26 keeps the changed links in memory after a rollback.
            if #available(iOS 27.0, *) {
                _ = try removeTargets(in: b)
                b.rollback()
            }
            let moved = try EntryStore.record(transferID, in: b)
            try expect(try !b.hasChanges && EntryStore.record(refund, in: b).credit != nil && spend.card != nil && moved.otherCard != nil,
                       "linked postings restored before sync, \(order)")
            let leading = deletionFirst ? first : second
            let following = deletionFirst ? second : first
            try await leading.device.syncNow()
            try await following.device.syncNow()
            try await leading.device.syncNow()
            for context in [a, b] {
                try expect(try context.fetchCount(FetchDescriptor<StoredCapital>(predicate: #Predicate {
                    $0.assetKey == deletedKey
                })) == 0 && context.fetchCount(FetchDescriptor<StoredAssetChange>(predicate: #Predicate {
                    $0.assetKey == deletedKey
                })) == 0, "asset deletion wins over concurrent flow, \(order)")
                let actual = try contents(context)
                for (key, kind) in zip(ids, ["card spending", "refund", "payment", "asset spending", "transfer target"]) {
                    try expect(expected[key] != nil && actual[key] == expected[key], "deleted target \(kind), \(order)")
                }
            }
        }
    }

    private static func checkHistoryMigration(in directory: URL) throws {
        step = "1.7.2 store with history kept by an older peer"
        let url = directory.appendingPathComponent("previous.store")
        let key = UUID().uuidString
        let day = Prices.calendar.startOfDay(for: Date()).addingTimeInterval(-86_400)
        try autoreleasepool {
            let schema = Schema([StoredNotice.self, StoredAsset.self, PendingSheetDeletion.self,
                                 StoredGoldDay.self, StoredCoinPrice.self, StoredGoldTrade.self, PendingGoldDeletion.self,
                                 StoredCategory.self, EntryPreference.self, StoredCredit.self, DailyTotal.self,
                                 StoredBudget.self, StoredCategoryRule.self, StoredIgnoredGap.self,
                                 StoredRecurring.self, StoredSummaryPreference.self, StoredSyncBase.self, StoredSyncState.self])
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            let store = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(store)
            let card = StoredAsset(name: "Quỹ trước", colorIndex: 0, sortOrder: 0)
            card.syncKey = key
            card.amount = 140
            card.updatedAt = Date()
            context.insert(card)
            let flow = SyncRecord(kind: .assetCapital, id: StoredCapital.openingKey(key), fields: [
                "assetKey": .string(key), "amount": .integer(100), "date": .date(day), "balance": .null
            ])
            let change = SyncRecord(kind: .assetChange, id: UUID().uuidString, fields: [
                "assetKey": .string(key), "date": .date(day), "amount": .integer(130), "holdingsData": .null,
                "moved": .integer(0), "before": .null, "saleData": .null
            ])
            for record in [flow, change] {
                context.insert(StoredSyncBase(record, body: try record.encoded()))
            }
            try context.save()
        }
        try autoreleasepool {
            let store = try NoticeStore.openStore(at: url)
            let context = store.mainContext
            let card = try asset("Quỹ trước", in: context)
            DailyTotal.record(in: context)
            let history = try AssetPerformanceStore.load(card.persistentModelID, range: .all, in: context)
            try expect(try card.syncKey == key && history.performance.points.map(\.value) == [130, 140] &&
                       history.performance.summary.profit == 40 && context.fetchCount(FetchDescriptor<StoredCoinDay>()) == 0,
                       "legacy base materialised during migration")
            try AssetPerformanceStore.removeCapital(for: card.persistentModelID, in: context)
        }
        let reopened = try NoticeStore.openStore(at: url)
        try expect(try reopened.mainContext.fetchCount(FetchDescriptor<StoredCapital>()) == 0,
                   "reopen respects local opening removal before sync")
    }

    private static func checkPartialBackup(in directory: URL) throws {
        for table in ["ZSTOREDSYNCBASE", "ZSTOREDSYNCSTATE"] {
            step = "strip snapshot containing only \(table)"
            let url = directory.appendingPathComponent(table)
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw BackupError.storage }
            func execute(_ sql: String) throws {
                guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw BackupError.storage }
            }
            try execute("CREATE TABLE \(table)(id INTEGER PRIMARY KEY); INSERT INTO \(table) VALUES(1)")
            try BackupArchive.stripSyncCopy(url)
            try execute("INSERT INTO \(table) VALUES(1)")
            step = "strip snapshot propagates deletion error"
            try execute("CREATE TRIGGER stop BEFORE DELETE ON \(table) BEGIN SELECT RAISE(ABORT, 'blocked'); END")
            do {
                try BackupArchive.stripSyncCopy(url)
                try expect(false, "snapshot ignored deletion error")
            } catch BackupError.storage {}
        }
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
        try AssetStore.setAmount(100_000, id: id, asOf: Date().addingTimeInterval(-86_400), in: context)
        try AssetStore.setAmount(1_000, id: spare, in: context)
        try AssetPerformanceStore.setCapital(85_000, for: id, in: context)
        context.insert(StoredCoinDay(id: "bitcoin", quote: CoinDay(day: Prices.calendar.startOfDay(for: Date())
            .addingTimeInterval(-86_400), vnd: 123)))
        try context.save()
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

    private static func checkGoldSelection() throws {
        step = "1.5 gold selection precedes gold-book fallback"
        let store = try DemoScreen.empty.makeContainer()
        let context = store.mainContext
        _ = try AssetStore.load(in: context)
        let named = try asset("Vàng", in: context)
        let key = named.syncKey
        try GoldTradeStore.linkCard(in: context)
        try expect(named.usesGoldTrades && key != nil && named.syncKey == key, "existing card keeps its identity")
        named.syncKey = "gold-book"
        named.usesGoldTrades = false
        named.name = "Sổ cũ"
        let other = StoredAsset(name: "Vàng", colorIndex: 1, sortOrder: 10)
        let typed = StoredAsset(name: "Quỹ mẫu", colorIndex: 1, sortOrder: 11)
        typed.holdingsData = try JSONEncoder().encode([Holding.gold(chi: 1)])
        context.insert(other)
        context.insert(typed)
        try context.save()
        try GoldTradeStore.linkCard(in: context)
        try expect(typed.usesGoldTrades && !named.usesGoldTrades && !other.usesGoldTrades,
                   "typed gold wins over name and book key")
        typed.usesGoldTrades = false
        typed.holdingsData = nil
        try GoldTradeStore.linkCard(in: context)
        try expect(other.usesGoldTrades && !named.usesGoldTrades, "gold name wins over empty book key")
        other.usesGoldTrades = false
        other.name = "Quỹ phụ"
        try GoldTradeStore.linkCard(in: context)
        try expect(named.usesGoldTrades, "empty unused book is the fallback")
        named.usesGoldTrades = false
        let rule = StoredRecurring()
        context.insert(rule)
        rule.asset = named
        try context.save()
        try GoldTradeStore.linkCard(in: context)
        let added = try asset("Vàng", in: context)
        try expect(added.usesGoldTrades && !named.usesGoldTrades, "recurring rule prevents book reuse")
        context.delete(rule)
        context.delete(added)
        try context.save()
        let row = StoredNotice(manualAt: Date())
        context.insert(row)
        row.otherCard = named
        try context.save()
        try GoldTradeStore.linkCard(in: context)
        try expect(try !named.usesGoldTrades && asset("Vàng", in: context).syncKey != "gold-book",
                   "entry reference prevents book reuse")
    }

    private static func checkBackupEligibility() throws {
        step = "automatic backup retains 1.5 data threshold"
        let store = try DemoScreen.empty.makeContainer()
        let context = store.mainContext
        _ = try AssetStore.load(in: context)
        func joinOnly(_ name: String) throws {
            try expect(try SheetSync.hasLocalData(in: context) &&
                       !SheetSync.hasLocalData(in: context, forBackup: true), name)
        }
        let card = try asset("Vàng", in: context)
        card.walletRole = nil
        try context.save()
        try joinOnly("wallet role alone only requires join confirmation")
        card.walletRole = ""
        try context.save()
        let category = try EntryStore.addCategory(name: "Nhóm mẫu", direction: .outgoing, in: context)
        try joinOnly("custom category alone only requires join confirmation")
        try EntryStore.deleteCategory(id: category.id, in: context)
        DailyTotal.record(in: context, now: Date().addingTimeInterval(-172_800))
        try joinOnly("finished day alone only requires join confirmation")
        try AssetStore.setAmount(0, id: card.persistentModelID, in: context)
        try expect(try SheetSync.hasLocalData(in: context, forBackup: true), "typed zero still enables automatic backup")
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
        let winner = StoredAsset(name: "Vàng mới", colorIndex: 2, sortOrder: 33)
        winner.syncKey = "00-gold"
        let fund = StoredAsset(name: "Quỹ thử", colorIndex: 3, sortOrder: 34)
        a.insert(winner)
        a.insert(fund)
        try a.save()
        try await converge("ordinary cards before concurrent role and quantity changes")
        let quantities = try JSONEncoder().encode([Holding.gold(chi: 2)])
        fund.walletRole = WalletRole.cash.rawValue
        let peerFund = try asset("Quỹ thử", in: b)
        let peerBook = try asset("Vàng mới", in: b)
        peerFund.holdingsData = quantities
        peerBook.walletRole = WalletRole.cash.rawValue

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
        winner.usesGoldTrades = true
        for card in try a.fetch(FetchDescriptor<StoredAsset>()) where card.usesGoldTrades && card !== extra && card !== winner {
            card.usesGoldTrades = false
        }
        try a.save()
        try b.save()
        try await converge("gold card conflict")
        for context in [a, b] {
            let held = try asset("Quỹ thử", in: context)
            let gold = try asset("Vàng mới", in: context)
            try expect(held.holdingsData == quantities && held.role == nil && gold.usesGoldTrades && gold.role == nil,
                       "quantities and gold book take priority over receiving notices")
        }
        let lines = try StoredSyncState.read(in: b)?.message?.components(separatedBy: "\n") ?? []
        for name in ["Quỹ thử", "Vàng mới"] {
            try expect(lines.contains("Thẻ \(name) đang lưu số lượng nên không nhận thông báo MoMo."), "role conflict message")
        }
        let assets = try a.fetch(FetchDescriptor<StoredAsset>())
        try expect(assets.filter(\.usesGoldTrades).count == 1 && winner.usesGoldTrades &&
                   !assets.contains { $0.syncKey == "zz-empty" }
                   && !used.usesGoldTrades && used.amount == 1_000, "one gold card and retained posting")
        try checkGoldSelection()
        try checkBackupEligibility()
        let isolated = try DemoScreen.empty.makeContainer()
        let context = isolated.mainContext
        _ = try AssetStore.load(in: context)
        try AssetStore.rename("Quỹ dự phòng", id: asset("Vàng", in: context).persistentModelID, in: context)
        let trade = GoldTradeDraft(isBuy: true, kind: .ring, chi: 1, pricePerChi: 1_000, date: Date(), note: "")
        try GoldTradeStore.save(trade, editing: nil, in: context)
        let book = try asset("Vàng", in: context)
        try expect(book.syncKey == "gold-book", "automatic gold card key")
        guard let old = try GoldTradeStore.trades(in: context).first else { throw SyncError.invalidRecord }
        try GoldTradeStore.delete(id: old.id, in: context)
        try AssetStore.rename("Tiền dự trữ", id: book.persistentModelID, in: context)
        try AssetStore.setAmount(789, id: book.persistentModelID, in: context)
        try GoldTradeStore.save(trade, editing: nil, in: context)
        let cards = try context.fetch(FetchDescriptor<StoredAsset>())
        try expect(!book.usesGoldTrades && book.amount == 789 && cards.filter { $0.syncKey == "gold-book" }.count == 1 &&
                   cards.contains { $0.usesGoldTrades && $0 !== book }, "repurposed gold book protected without sync")
        guard let fallback = cards.first(where: { $0.usesGoldTrades }) else { throw SyncError.invalidRecord }
        let coins = try JSONEncoder().encode([Holding.coin(id: "demo", quantity: 1)])
        for automatic in [true, false] {
            fallback.usesGoldTrades = false
            book.amount = 0
            book.isAutomatic = automatic
            book.holdingsData = automatic ? nil : coins
            try GoldTradeStore.linkCard(in: context)
            try expect(fallback.usesGoldTrades && !book.usesGoldTrades, "automatic or coin card rejected as gold book")
        }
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
        var failVisibleIn: ModelContext?
        var lists = 0
        var infoReply: String?
        var beforePush: (@MainActor (SyncRequest) async throws -> Void)?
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
            if let command = request as? SyncRequest {
                if command.action == "syncInfo", let infoReply {
                    return try JSONDecoder().decode(SheetSync.Reply.self, from: Data(infoReply.utf8))
                }
                if command.action == "syncPush", let hook = beforePush {
                    beforePush = nil
                    try await hook(command)
                }
            }
            if (request as? SheetSync.BackupRequest)?.action == "list" { lists += 1 }
            if request is VisibleWrite, let context = failVisibleIn {
                failVisibleIn = nil
                try SyncCheck.expect(try !context.hasChanges && StoredSyncState.read(in: context)?.visiblePending == true,
                                     "visible retry saved before transport")
                throw SheetSyncError.network
            }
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
            context.insert(StoredCredit(kind: .card, name: "Thẻ cũ", colorIndex: 0, now: Date()))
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
