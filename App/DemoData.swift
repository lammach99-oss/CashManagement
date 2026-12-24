#if DEBUG
import CashCore
import Foundation
import SwiftData

enum DemoScreen: String {
    case list, detail, review, duplicate, empty, guide
    case quickEntry, quickCalc, quickReview, entrySaved, reportCategory, detailManual
    case wallet, entry, walletEmpty, manyAssets, migrate
    case goldEntry, coinEntry, goldHistory, goldRing
    case goldTrades, goldTradeForm
    case report, reportQuarter, reportYear, sheetOff, sheetOn
    case creditDebts, creditLent, creditForm, creditDetail, creditPay, installment, creditEmpty
    case settings, backup, backupRestore, lock, walletHidden, transactionsHidden, creditHidden

    var hidesAmounts: Bool {
        switch self {
        case .walletHidden, .transactionsHidden, .creditHidden:
            return true
        default:
            return false
        }
    }

    static var current: DemoScreen? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-demoScreen"),
              arguments.indices.contains(index + 1) else { return nil }
        return DemoScreen(rawValue: arguments[index + 1])
    }

    @MainActor
    func makeContainer() throws -> ModelContainer {
        let schema = NoticeStore.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container: ModelContainer
        if self == .migrate {
            container = Self.migratedContainer()
        } else {
            container = try ModelContainer(for: schema, configurations: [config])
        }
        let context = container.mainContext
        context.autosaveEnabled = false
        try populatePrices(in: context)
        guard self != .empty, self != .migrate else { return container }
        if self == .walletEmpty || self == .creditEmpty {
            _ = try AssetStore.load(in: context)
            return container
        }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func add(_ daysAgo: Int, _ hour: Int, _ minute: Int, _ title: String,
                 _ balance: String, _ memo: String, source: BankSource = .techcombank) throws {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: today),
                  let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
            else { throw NoticeError.rawSave }
            let body = source == .momo ? memo : "Tài khoản: 19000000001234\nSố dư: VND \(balance)\n\(memo)"
            let record = StoredNotice(BankNotice(source: source, title: title, subtitle: "",
                                                 body: body, receivedAt: date))
            context.insert(record)
            try context.save()
            try NoticeStore.process(record, in: context)
        }

        if [DemoScreen.report, .reportQuarter, .reportYear, .sheetOff, .sheetOn].contains(self) {
            let start = Ledger.month(of: today, calendar: calendar)
            for offset in (0..<14).reversed() {
                guard let month = calendar.date(byAdding: .month, value: -offset, to: start),
                      let days = calendar.dateComponents([.day], from: month, to: today).day else { continue }
                let pay = 15_000_000 + (offset * 7 % 9) * 850_000
                try add(days, 7, 30, "+ VND \(pay)", "25000000", "Lương tháng")
                for (week, memo) in ["Tiền nhà", "Đi chợ", "Học phí", "Đi lại"].enumerated() where days >= week * 7 {
                    let cost = 1_250_000 + ((offset + week) * 5 % 7) * 425_000
                    try add(days - week * 7, 10, 0, "- VND \(cost)", "19000000", memo)
                }
                if days >= 14 {
                    try add(days - 14, 8, 15, "+ VND 2,500,000", "22000000", "Thưởng dự án")
                }
            }
        }

        let dayOfMonth = calendar.component(.day, from: today)
        try add(dayOfMonth + 7, 8, 30, "+ VND 5,000,000", "6,000,000", "Quỹ sinh hoạt")
        try add(7, 17, 20, "- VND 300,000", "5,700,000", "Mua sách")
        try add(5, 12, 15, "- VND 100,000", "5,600,000", "Cơm trưa")
        try add(3, 9, 10, "+ VND 500,000", "6,100,000", "Hoàn tiền đặt phòng")
        try add(2, 16, 30, "- VND 200,000", "5,900,000", "Vé xem phim")
        try add(1, 8, 15, "Biến động số dư", "5,900,000", "Thông báo giao dịch mẫu")
        try add(1, 18, 45, "- VND 400,000", "5,500,000", "Đi chợ cuối tuần")
        try add(0, 7, 10, "+ VND 2,000,000", "7,500,000", "Góp tiền nhà")
        for minute in [25, 28] {
            try add(0, 8, minute, "- VND 50,000", "7,450,000", "Cà phê sáng")
        }
        try add(0, 9, 5, "Thanh toán thành công", "", "Vé xe buýt 20.000 đ", source: .momo)
        if [DemoScreen.quickEntry, .quickCalc, .quickReview, .entrySaved, .detailManual, .reportCategory].contains(self) {
            try EntryDemo.populate(self, in: context)
        }
        try add(0, 9, 35, "- VND 350,000", "7,100,000",
                "Mua rau củ, trái cây, bánh mì và nước uống cho buổi dã ngoại cuối tuần cùng gia đình tại công viên")
        if [DemoScreen.wallet, .entry, .manyAssets, .goldEntry, .coinEntry, .goldHistory, .goldRing, .quickCalc,
            .creditDebts, .creditLent, .creditForm, .creditDetail, .creditPay, .installment, .creditEmpty,
            .settings, .backup, .backupRestore, .lock, .walletHidden, .creditHidden].contains(self) {
            try populateAssets(in: context)
        }
        if [DemoScreen.creditDebts, .creditLent, .creditForm, .creditDetail, .creditPay, .installment,
            .creditHidden].contains(self) {
            try populateCredits(in: context, today: today, calendar: calendar)
        }
        if self == .goldTrades || self == .goldTradeForm {
            try populateAssets(in: context)
            func trade(_ days: Int, _ kind: GoldKind, _ chi: Decimal, _ price: Int64, buy: Bool = true) throws {
                let date = today.addingTimeInterval(-Double(days) * 86_400)
                let draft = GoldTradeDraft(isBuy: buy, kind: kind, chi: chi, pricePerChi: price,
                                           date: date, note: days == 60 ? "Vàng đã có" : "")
                try GoldTradeStore.save(draft, editing: nil, in: context)
            }
            try trade(60, .sjc, 5, 11_800_000)
            try trade(30, .ring, Decimal(25) / 10, 12_800_000)
            try trade(15, .sjc, 2, 12_500_000)
            try trade(3, .sjc, 2, 12_900_000, buy: false)
        }
        return container
    }

    @MainActor
    private func populatePrices(in context: ModelContext) throws {
        let now = Date()
        let calendar = Prices.calendar
        let today = calendar.startOfDay(for: now)
        for kind in GoldKind.allCases {
            let base: Int64 = kind == .sjc ? 130_000_000 : 126_500_000
            for age in 0..<90 {
                guard let day = calendar.date(byAdding: .day, value: -age, to: today) else { throw AssetError.save }
                let wave = sin(Double(age) / 5) * 24 + sin(Double(age) / 2) * 8
                let buy = base + (Int64(wave) - Int64(age)) * 100_000
                let quote = GoldDay(day: day, buy: buy, sell: buy + 3_000_000)
                context.insert(StoredGoldDay(kind: kind, quote: quote))
            }
        }
        let invented: [String: Decimal] = ["bitcoin": 1_250_000_000, "ethereum": 50_000_000, "tether": 26_000]
        for (index, coin) in Coins.all.enumerated() {
            let price = invented[coin.id] ?? Decimal(100_000 + index * 5_000)
            context.insert(StoredCoinPrice(id: coin.id, quote: CoinPrice(vnd: price, date: now)))
        }
        try context.save()
    }

    @MainActor
    private func populateAssets(in context: ModelContext) throws {
        let amounts: [String: Int64] = [
            "Tiết kiệm": 150_000_000, "Chứng khoán": 118_500_000, "Vàng": 96_000_000,
            "Tiền mặt, MoMo": 12_000_000, "Quỹ mở": 40_000_000, "Crypto": 20_000_000
        ]
        let showHoldings = [DemoScreen.goldEntry, .coinEntry, .goldHistory, .goldRing].contains(self)
        for asset in try AssetStore.load(in: context) where !asset.isAutomatic {
            guard let amount = amounts[asset.name] else { throw AssetError.missing }
            if showHoldings, asset.name == "Vàng" {
                try AssetStore.setHoldings([.gold(chi: Decimal(75) / 10)], id: asset.id, in: context)
            } else if showHoldings, asset.name == "Crypto" {
                let holdings: [Holding] = [.coin(id: "bitcoin", quantity: Decimal(2) / 100),
                                           .coin(id: "ethereum", quantity: Decimal(1) / 10)]
                try AssetStore.setHoldings(holdings, id: asset.id, in: context)
            } else {
                try AssetStore.setAmount(amount, id: asset.id, in: context)
            }
        }
        guard self == .manyAssets else { return }
        let extras: [(String, Int64)] = [
            ("Nhà đất", 98_765_432_100), ("Góp vốn mở quán cà phê cùng bạn", 250_000_000),
            ("Trái phiếu", 80_000_000), ("Tiền lẻ", 250_000)
        ]
        for (name, amount) in extras {
            let id = try AssetStore.add(name: name, in: context)
            try AssetStore.setAmount(amount, id: id, in: context)
        }
    }

    @MainActor
    private func populateCredits(in context: ModelContext, today: Date, calendar: Calendar) throws {
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: today) ?? today
        let threeDaysLater = calendar.date(byAdding: .day, value: 3, to: today) ?? today
        let fiveDaysLater = calendar.date(byAdding: .day, value: 5, to: today) ?? today
        let tenDaysLater = calendar.date(byAdding: .day, value: 10, to: today) ?? today

        let dueDayCard = calendar.component(.day, from: threeDaysLater)
        let dueDayPlan = calendar.component(.day, from: fiveDaysLater)
        let dueDaySettled = calendar.component(.day, from: tenDaysLater)

        // 1. Overdue loan (single due date 2 days ago)
        var overdueLoan = CreditDraft(kind: .loan)
        overdueLoan.name = "Vay anh Khánh"
        overdueLoan.amount = 3_000_000
        overdueLoan.schedule = .once(twoDaysAgo)
        overdueLoan.note = "Mượn tạm đóng tiền bảo hiểm"
        try CreditStore.save(overdueLoan, editing: nil, in: context)

        // 2. Credit card with limit, upcoming in 3 days
        var cardDraft = CreditDraft(kind: .card)
        cardDraft.name = "Thẻ Sao Mai"
        cardDraft.amount = 4_800_000
        cardDraft.limit = 20_000_000
        cardDraft.schedule = .monthly(dueDay: dueDayCard, statementDay: nil)
        cardDraft.note = "Thẻ chi tiêu hằng tháng"
        let cardID = try CreditStore.save(cardDraft, editing: nil, in: context)

        // 3. Installment plan loan (3/12 kỳ, upcoming in 5 days)
        let plan = InstallmentPlan(
            price: 18_000_000,
            cashPrice: 17_200_000,
            downPayment: 3_000_000,
            months: 12,
            monthlyRate: Decimal(8) / 10,
            method: .flat,
            upfrontFee: .percent(2),
            monthlyFee: 12_000
        )
        var planDraft = CreditDraft(kind: .loan)
        planDraft.name = "Trả góp Laptop"
        planDraft.plan = plan
        planDraft.paidPeriods = 3
        if case .success(let res) = plan.result() {
            planDraft.amount = res.open(afterPaid: 3)
            planDraft.installment = res.monthlyPayment
        }
        planDraft.schedule = .monthly(dueDay: dueDayPlan, statementDay: nil)
        planDraft.paymentsAreSpending = true
        planDraft.spendingCategoryID = "mua-sam"
        planDraft.note = "Trả góp 12 tháng tại cửa hàng"
        let planID = try CreditStore.save(planDraft, editing: nil, in: context)

        // Record a sample payment movement so creditDetail has visible history
        var sampleMove = try CreditStore.newMove(for: planID, in: context)
        sampleMove.transfer = .payDebt
        sampleMove.amount = 500_000
        sampleMove.card = .none
        sampleMove.date = Date().addingTimeInterval(-3_600)
        sampleMove.note = "Trả trước một phần kỳ 4"
        try CreditStore.record(sampleMove, accepting: [], in: context)

        var cardMove = try CreditStore.newMove(for: cardID, in: context)
        cardMove.transfer = .payDebt
        cardMove.amount = 800_000
        cardMove.card = .none
        cardMove.date = Date().addingTimeInterval(-7_200)
        cardMove.note = "Thanh toán một phần sao kê"
        try CreditStore.record(cardMove, accepting: [], in: context)

        // 4. Settled pay-later wallet
        var settledCard = CreditDraft(kind: .card)
        settledCard.name = "Ví Trả Sau Xanh"
        settledCard.amount = 1_200_000
        settledCard.limit = 10_000_000
        settledCard.schedule = .monthly(dueDay: dueDaySettled, statementDay: nil)
        let settledCardID = try CreditStore.save(settledCard, editing: nil, in: context)
        try CreditStore.markSettled(id: settledCardID, in: context)

        // 5. Done loan (appears in collapsed "Đã xong")
        var doneLoan = CreditDraft(kind: .loan)
        doneLoan.name = "Vay sửa bếp"
        doneLoan.amount = 0
        doneLoan.schedule = .none
        doneLoan.remindersOn = false
        try CreditStore.save(doneLoan, editing: nil, in: context)

        // 6. Lent item with due date in 3 days
        var lentMinh = CreditDraft(kind: .lent)
        lentMinh.name = "Minh"
        lentMinh.amount = 5_000_000
        lentMinh.schedule = .once(threeDaysLater)
        lentMinh.note = "Ứng tiền đi công tác"
        try CreditStore.save(lentMinh, editing: nil, in: context)

        // 7. Lent item without due date
        var lentLan = CreditDraft(kind: .lent)
        lentLan.name = "Lan"
        lentLan.amount = 2_000_000
        lentLan.schedule = .none
        lentLan.remindersOn = false
        lentLan.note = "Góp tiền đặt vé"
        try CreditStore.save(lentLan, editing: nil, in: context)

        // 8. Done lent item
        var doneLent = CreditDraft(kind: .lent)
        doneLent.name = "Hùng"
        doneLent.amount = 0
        doneLent.schedule = .none
        doneLent.remindersOn = false
        try CreditStore.save(doneLent, editing: nil, in: context)
    }

    @MainActor
    private static func migratedContainer() -> ModelContainer {
        do {
            try BeforeCredits.checkMigration()
            try EntryDemo.checkCardHistory()
            _ = try migrate(from: .v11)
            _ = try migrate(from: .v12)
            return try migrate(from: .v13)
        } catch {
            fatalError("Migration check failed: \(error)")
        }
    }

    private enum Release { case v11, v12, v13 }

    @MainActor
    private static func migrate(from version: Release) throws -> ModelContainer {
        let folder = try BackupArchive.temporaryDirectory()
        let url = folder.appendingPathComponent("notices.store")
        let input = BankNotice(source: .techcombank, title: "+ VND 5,000", subtitle: "",
                               body: "Số dư: VND 15,000\nGiao dịch mẫu", receivedAt: Date())

        // 1.2 and 1.3 share the same frozen asset schema.
        try autoreleasepool {
            let schema: Schema
            switch version {
            case .v11: schema = Schema([Legacy.StoredNotice.self])
            case .v12: schema = Schema([Legacy.StoredNotice.self, Legacy.StoredAsset.self])
            case .v13: schema = Schema([Legacy13.StoredNotice.self, Legacy.StoredAsset.self,
                                        Legacy13.PendingSheetDeletion.self])
            }
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            let legacy = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(legacy)
            if version == .v13 {
                context.insert(Legacy13.StoredNotice(input))
                context.insert(Legacy13.PendingSheetDeletion())
            } else {
                context.insert(Legacy.StoredNotice(input))
                if version == .v12 {
                    let bank = Legacy.StoredAsset()
                    bank.name = "Techcombank"
                    bank.isAutomatic = true
                    bank.amount = 0
                    bank.updatedAt = nil
                    bank.sortOrder = 0
                    context.insert(bank)
                    for delay in [540.0, 1080.0] {
                        let copy = Legacy.StoredNotice(input)
                        copy.receivedAt = input.receivedAt.addingTimeInterval(delay)
                        copy.possibleDuplicate = true
                        context.insert(copy)
                    }
                }
            }
            if version != .v11 { context.insert(Legacy.StoredAsset()) }
            try context.save()
        }

        let container = try NoticeStore.openStore(at: url)
        let context = container.mainContext
        let notices = try context.fetch(FetchDescriptor<StoredNotice>(sortBy: [SortDescriptor(\.receivedAt)]))
        let deletions = try context.fetch(FetchDescriptor<PendingSheetDeletion>())
        guard deletions.map(\.syncID) == (version == .v13 ? ["deleted"] : []) else {
            fatalError("Migration lost pending Sheet deletions")
        }
        guard notices.count == (version == .v12 ? 3 : 1), let row = notices.first, row.syncID == (version == .v13 ? "saved" : nil),
              row.body == input.body, row.title == input.title, row.processed,
              row.credit == nil, row.creditAt == nil, row.transferKind == nil,
              !row.isManual, row.categoryID == nil, row.card == nil, row.cardDelta == 0,
              !row.matchesEntry, !row.countedByUser, !row.possibleDuplicate, row.repeatGroup != nil,
              row.amount == 5_000, row.balance == 15_000, row.memo == "Giao dịch mẫu" else {
            fatalError("Migration lost the saved notice")
        }
        for copy in notices.dropFirst() {
            guard copy.repeatGroup == row.repeatGroup, copy.possibleDuplicate, !copy.matchesEntry
            else { fatalError("Migration lost the legacy repeat group") }
            try NoticeStore.delete(copy, in: context)
        }
        let assets = try AssetStore.load(in: context)
        if version != .v11 {
            guard assets.count == (version == .v12 ? 2 : 1),
                  assets.first?.name == "Tiết kiệm", assets.first?.amount == 42_000,
                  assets.first?.updatedAt != nil, assets.first?.holdings.isEmpty == true,
                  assets.first?.priceDate == nil else { fatalError("Migration lost the saved asset") }
        } else if assets.count != 7 {
            fatalError("Migration failed to seed the 1.1 wallet")
        }
        if version != .v13, assets.first(where: { $0.isAutomatic })?.amount != 15_000 {
            fatalError("Migration lost the Techcombank balance")
        }
        try EntryDemo.checkMigration(in: context, backupFixture: version == .v13 ? url : nil)
        return container
    }
}

extension EntryDemo {
    static func checkCardHistory() throws {
        let schema = NoticeStore.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        let calendar = LedgerFormat.vietnamCalendar
        let now = Date()
        let start = Ledger.month(of: now, calendar: calendar)
        let bank = StoredAsset(name: "Bank", isAutomatic: true, colorIndex: 0, sortOrder: 0)
        let cash = StoredAsset(name: "Cash", colorIndex: 1, sortOrder: 1)
        let credit = StoredCredit(kind: .card, name: "Credit", colorIndex: 2, now: now)
        context.insert(bank)
        context.insert(cash)
        context.insert(credit)

        let input = BankNotice(source: .techcombank, title: "", subtitle: "", body: "", receivedAt: start)
        let manual = StoredNotice(manualAt: start)
        let repeatRow = StoredNotice(input)
        let review = StoredNotice(input)
        let payment = StoredNotice(input)
        let purchase = StoredNotice(input)
        for row in [manual, repeatRow, review, payment, purchase] {
            context.insert(row)
            row.amount = 50
            row.direction = Direction.outgoing.rawValue
            row.processed = true
        }
        manual.card = bank
        repeatRow.possibleDuplicate = true
        repeatRow.matchesEntry = true
        review.reviewReason = "Check"
        review.receivedAt = start.addingTimeInterval(1)
        payment.card = bank
        payment.credit = credit
        payment.transferKind = Transfer.payDebt.rawValue
        purchase.isManual = true
        purchase.credit = credit
        for _ in 0..<101 {
            let row = StoredNotice(manualAt: start.addingTimeInterval(-1))
            context.insert(row)
            row.card = cash
        }
        let older = StoredNotice(manualAt: start.addingTimeInterval(-2))
        context.insert(older)
        older.card = bank
        try context.save()

        let first = try CardHistory.load(bank.persistentModelID, limit: 1, now: now, calendar: calendar, in: context)
        let all = try CardHistory.load(bank.persistentModelID, limit: 5, now: now, calendar: calendar, in: context)
        guard first.entries.count == 1, first.entries.first === review, first.hasMore,
              first.month == all.month, first.month.outgoing == 50,
              first.month.reviewCount == 1, first.month.duplicateCount == 1,
              all.entries.count == 5, all.entries.last === older, !all.hasMore,
              all.entries.contains(where: { $0 === manual }),
              all.entries.contains(where: { $0 === repeatRow && $0.possibleDuplicate }),
              let linked = all.entries.first(where: { $0 === payment }),
              NoticeSnapshot(linked).creditName == "Credit", NoticeSnapshot(linked).transfer == .payDebt
        else { fatalError("Wrong automatic card history or month") }

        let id = cash.persistentModelID
        let page = try CardHistory.load(id, limit: 50, now: now, calendar: calendar, in: context)
        let full = try CardHistory.load(id, limit: 101, now: now, calendar: calendar, in: context)
        let ids = full.entries.map(\.persistentModelID)
        guard page.hasMore, !full.hasMore, ids.count == 101, Set(ids).count == 101,
              page.entries.map(\.persistentModelID) == Array(ids.prefix(50)), !context.hasChanges
        else { fatalError("Card history changed the store or lost tied entries") }
        context.delete(cash)
        try context.save()
        do {
            _ = try CardHistory.load(id, limit: 50, now: now, calendar: calendar, in: context)
            fatalError("Deleted card still has a history")
        } catch AssetError.missing {}
    }
}

// Frozen SQLite fixtures. Keep these declarations independent of future model changes.
private enum Legacy {
    @Model
    final class StoredNotice {
        var source: String
        var title: String
        var subtitle: String
        var body: String
        var receivedAt: Date
        var processed = false
        var direction: String?
        var amount: Int64?
        var balance: Int64?
        var accountLast4: String?
        var memo: String?
        var reviewReason: String?
        var possibleDuplicate = false

        init(_ notice: BankNotice) {
            source = notice.source.rawValue
            title = notice.title
            subtitle = notice.subtitle
            body = notice.body
            receivedAt = notice.receivedAt
            processed = true
            direction = "incoming"
            amount = 5_000
            balance = 15_000
            memo = "Giao dịch mẫu"
        }
    }

    @Model
    final class StoredAsset {
        var name: String
        var isAutomatic: Bool
        var amount: Int64 = 0
        var updatedAt: Date?
        var colorIndex: Int
        var sortOrder: Int

        init() {
            name = "Tiết kiệm"
            isAutomatic = false
            colorIndex = 0
            sortOrder = 2
            amount = 42_000
            updatedAt = Date()
        }
    }
}

private enum Legacy13 {
    @Model
    final class StoredNotice {
        var syncID: String?
        var source: String
        var title: String
        var subtitle: String
        var body: String
        var receivedAt: Date
        var processed = false
        var direction: String?
        var amount: Int64?
        var balance: Int64?
        var accountLast4: String?
        var memo: String?
        var reviewReason: String?
        var possibleDuplicate = false

        init(_ notice: BankNotice) {
            syncID = "saved"
            source = notice.source.rawValue
            title = notice.title
            subtitle = notice.subtitle
            body = notice.body
            receivedAt = notice.receivedAt
            processed = true
            direction = "incoming"
            amount = 5_000
            balance = 15_000
            memo = "Giao dịch mẫu"
        }
    }

    @Model
    final class PendingSheetDeletion {
        var syncID: String

        init() {
            syncID = "deleted"
        }
    }
}

// Last store before the credit relationship. Keep the two wallet inverses in this fixture.
private enum BeforeCredits {
    @Model final class StoredNotice {
        var syncID: String?
        var source: String
        var title: String
        var subtitle: String
        var body: String
        var receivedAt: Date
        var arrivedAt: Date?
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
        var card: StoredAsset?
        var cardDelta: Int64 = 0
        var isManual = false

        init() {
            source = "manual"
            title = ""
            subtitle = ""
            body = ""
            let now = Date()
            receivedAt = now
            enteredAt = now
            processed = true
            isManual = true
            direction = "outgoing"
            amount = 200
            cardDelta = -200
        }
    }

    @Model final class StoredAsset {
        @Relationship(deleteRule: .nullify, inverse: \StoredNotice.card) var entries: [StoredNotice]?
        @Relationship(deleteRule: .nullify, inverse: \EntryPreference.lastCard) var preferences: [EntryPreference]?
        var name: String
        var isAutomatic: Bool
        var amount: Int64 = 0
        var updatedAt: Date?
        var holdingsData: Data?
        var usesGoldTrades = false
        var colorIndex: Int
        var sortOrder: Int

        init() {
            name = "Tiết kiệm"
            isAutomatic = false
            amount = 1_000
            colorIndex = 0
            sortOrder = 0
            updatedAt = Date().addingTimeInterval(-60)
        }
    }

    @Model final class EntryPreference {
        var lastCard: StoredAsset?
        init() {}
    }

    @MainActor static func checkMigration() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".store")
        try autoreleasepool {
            let schema = Schema([StoredNotice.self, StoredAsset.self, PendingSheetDeletion.self,
                                 StoredGoldDay.self, StoredCoinPrice.self, StoredGoldTrade.self, PendingGoldDeletion.self,
                                 StoredCategory.self, EntryPreference.self])
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(container)
            let wallet = StoredAsset()
            let row = StoredNotice()
            let preference = EntryPreference()
            context.insert(wallet)
            context.insert(row)
            context.insert(preference)
            row.card = wallet
            preference.lastCard = wallet
            try context.save()
        }
        let container = try NoticeStore.openStore(at: url)
        let context = container.mainContext
        guard let wallet = try EntryStore.cards(in: context).first, wallet.amount == 800,
              try EntryStore.newDraft(in: context).card == .asset(wallet.id),
              let entry = try NoticeSnapshotQueries.fetchAll(in: context).first,
              entry.creditID == nil, entry.transfer == nil, entry.isCounted, entry.cardID == wallet.id
        else { fatalError("Migration lost the wallet entry or its preference") }

        let midnight = LedgerFormat.vietnamCalendar.startOfDay(for: Date())
        DailyTotal.record(in: context, now: midnight.addingTimeInterval(-86_401))
        DailyTotal.record(in: context, now: midnight)
        let days = try context.fetch(FetchDescriptor<DailyTotal>(sortBy: [SortDescriptor(\.day)]))
        guard days.map(\.day) == [midnight.addingTimeInterval(-172_800), midnight]
        else { fatalError("Daily record filled a missing day or used the wrong time zone") }
    }
}
#endif
