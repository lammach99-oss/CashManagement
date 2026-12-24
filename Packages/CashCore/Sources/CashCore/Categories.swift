public struct SpendingCategory: Hashable, Identifiable {
    public let id: String
    public let name: String
    public let direction: Direction
    public let symbol: String

    public init(id: String, name: String, direction: Direction, symbol: String) {
        self.id = id
        self.name = name
        self.direction = direction
        self.symbol = symbol
    }
}

public enum Categories {
    public static let builtIn: [SpendingCategory] = [
        .init(id: "an-uong", name: "Ăn uống", direction: .outgoing, symbol: "fork.knife"),
        .init(id: "di-lai", name: "Đi lại", direction: .outgoing, symbol: "car"),
        .init(id: "mua-sam", name: "Mua sắm", direction: .outgoing, symbol: "bag"),
        .init(id: "nha-o", name: "Nhà ở", direction: .outgoing, symbol: "house"),
        .init(id: "hoa-don", name: "Hóa đơn", direction: .outgoing, symbol: "doc.text"),
        .init(id: "suc-khoe", name: "Sức khỏe", direction: .outgoing, symbol: "cross.case"),
        .init(id: "giai-tri", name: "Giải trí", direction: .outgoing, symbol: "film"),
        .init(id: "hoc-tap", name: "Học tập", direction: .outgoing, symbol: "book"),
        .init(id: "gia-dinh", name: "Gia đình", direction: .outgoing, symbol: "person.2"),
        .init(id: "dau-tu", name: "Đầu tư", direction: .outgoing, symbol: "chart.line.uptrend.xyaxis"),
        .init(id: "khac-chi", name: "Khác", direction: .outgoing, symbol: "ellipsis.circle"),
        .init(id: "luong", name: "Lương", direction: .incoming, symbol: "briefcase"),
        .init(id: "thuong", name: "Thưởng", direction: .incoming, symbol: "gift"),
        .init(id: "ban-hang", name: "Bán hàng", direction: .incoming, symbol: "cart"),
        .init(id: "hoan-tien", name: "Hoàn tiền", direction: .incoming, symbol: "arrow.uturn.backward"),
        .init(id: "khac-thu", name: "Khác", direction: .incoming, symbol: "ellipsis.circle")
    ]
}
