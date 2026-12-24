#if DEBUG
import CashCore
import Foundation
import SwiftData

enum DemoScreen: String {
    case list, detail, review, duplicate, empty, guide
    case quickEntry, quickReview, reportCategory, detailManual
    case wallet, entry, walletEmpty, manyAssets, migrate
    case report, reportQuarter, reportYear, sheetOff, sheetOn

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
        guard self != .empty, self != .migrate else { return container }
        if self == .walletEmpty {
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
        if [DemoScreen.quickEntry, .quickReview, .detailManual, .reportCategory].contains(self) {
            try EntryDemo.populate(self, in: context)
        }
        try add(0, 9, 35, "- VND 350,000", "7,100,000",
                "Mua rau củ, trái cây, bánh mì và nước uống cho buổi dã ngoại cuối tuần cùng gia đình tại công viên")
        if self == .wallet || self == .entry || self == .manyAssets {
            try populateAssets(in: context)
        }
        return container
    }

    @MainActor
    private func populateAssets(in context: ModelContext) throws {
        let amounts: [String: Int64] = [
            "Tiết kiệm": 150_000_000, "Chứng khoán": 118_500_000, "Vàng": 96_000_000,
            "Tiền mặt, MoMo": 12_000_000, "Quỹ mở": 40_000_000, "Crypto": 20_000_000
        ]
        for asset in try AssetStore.load(in: context) where !asset.isAutomatic {
            guard let amount = amounts[asset.name] else { throw AssetError.missing }
            try AssetStore.setAmount(amount, id: asset.id, in: context)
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
    private static func migratedContainer() -> ModelContainer {
        do {
            _ = try migrate(withAssets: false)
            return try migrate(withAssets: true)
        } catch {
            fatalError("Migration check failed: \(error)")
        }
    }

    @MainActor
    private static func migrate(withAssets: Bool) throws -> ModelContainer {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("notices.store")
        let input = BankNotice(source: .techcombank, title: "+ VND 5,000", subtitle: "",
                               body: "Số dư: VND 15,000\nGiao dịch mẫu", receivedAt: Date())

        // Both releases used the same notice entity. Only 1.2 included assets.
        try autoreleasepool {
            let schema = withAssets ? Schema([Legacy.StoredNotice.self, Legacy.StoredAsset.self])
                                    : Schema([Legacy.StoredNotice.self])
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            let legacy = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(legacy)
            context.insert(Legacy.StoredNotice(input))
            if withAssets { context.insert(Legacy.StoredAsset()) }
            try context.save()
        }

        let container = try NoticeStore.openStore(at: url)
        let context = container.mainContext
        let notices = try context.fetch(FetchDescriptor<StoredNotice>())
        guard notices.count == 1, let row = notices.first, row.syncID == nil,
              row.body == input.body, row.title == input.title, row.processed,
              !row.isManual, row.categoryID == nil, row.card == nil, row.cardDelta == 0, !row.matchesEntry,
              row.amount == 5_000, row.balance == 15_000, row.memo == "Giao dịch mẫu" else {
            fatalError("Migration lost the saved notice")
        }
        let assets = try AssetStore.load(in: context)
        if withAssets {
            guard assets.count == 1, assets.first?.name == "Tiết kiệm", assets.first?.amount == 42_000,
                  assets.first?.updatedAt != nil else { fatalError("Migration lost the 1.2 asset") }
        } else if assets.count != 7 || assets.first(where: { $0.isAutomatic })?.amount != 15_000 {
            fatalError("Migration failed to load assets or recover the 1.1 Techcombank balance")
        }
        try EntryDemo.checkMigration(in: context)
        return container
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
#endif
