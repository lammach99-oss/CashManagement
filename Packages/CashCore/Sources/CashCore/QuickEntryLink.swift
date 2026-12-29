import Foundation

public struct QuickEntryLink: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let symbol: String
    public let direction: Direction
    public let categoryID: String?

    public static let items: [QuickEntryLink] = [
        "an-uong", "di-lai", "mua-sam", "hoa-don", "nha-o", "giai-tri"
    ].map { id in
        guard let category = Categories.builtIn.first(where: { $0.id == id && $0.direction == .outgoing })
        else { preconditionFailure("Missing built-in widget category") }
        return QuickEntryLink(id: id, name: category.name, symbol: category.symbol, direction: .outgoing, categoryID: id)
    } + [
        QuickEntryLink(id: "thu-nhap", name: "Thu nhập", symbol: "arrow.down.left", direction: .incoming, categoryID: nil),
        QuickEntryLink(id: "khac", name: "Khác", symbol: "plus.circle.fill", direction: .outgoing, categoryID: nil)
    ]

    public var url: URL { URL(string: "cashmanagement://entry/\(id)")! }
}

extension QuickEntryLink {
    public init?(url: URL) {
        // Compare the complete spelling, including case, escapes and empty query delimiters.
        guard url.baseURL == nil,
              let item = Self.items.first(where: { $0.url.absoluteString == url.absoluteString }) else { return nil }
        self = item
    }
}
