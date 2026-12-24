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
        .init(id: "di-lai", name: "Đi lại", direction: .outgoing, symbol: "car.fill"),
        .init(id: "mua-sam", name: "Mua sắm", direction: .outgoing, symbol: "bag.fill"),
        .init(id: "nha-o", name: "Nhà ở", direction: .outgoing, symbol: "house.fill"),
        .init(id: "hoa-don", name: "Hóa đơn", direction: .outgoing, symbol: "doc.text.fill"),
        .init(id: "suc-khoe", name: "Sức khỏe", direction: .outgoing, symbol: "cross.case.fill"),
        .init(id: "giai-tri", name: "Giải trí", direction: .outgoing, symbol: "film.fill"),
        .init(id: "hoc-tap", name: "Học tập", direction: .outgoing, symbol: "book.fill"),
        .init(id: "gia-dinh", name: "Gia đình", direction: .outgoing, symbol: "person.2.fill"),
        .init(id: "dau-tu", name: "Đầu tư", direction: .outgoing, symbol: "chart.line.uptrend.xyaxis"),
        .init(id: "khac-chi", name: "Khác", direction: .outgoing, symbol: "ellipsis.circle"),
        .init(id: "luong", name: "Lương", direction: .incoming, symbol: "briefcase.fill"),
        .init(id: "thuong", name: "Thưởng", direction: .incoming, symbol: "gift.fill"),
        .init(id: "ban-hang", name: "Bán hàng", direction: .incoming, symbol: "cart.fill"),
        .init(id: "hoan-tien", name: "Hoàn tiền", direction: .incoming, symbol: "arrow.uturn.backward"),
        .init(id: "khac-thu", name: "Khác", direction: .incoming, symbol: "ellipsis.circle")
    ]
}
