import Foundation

public protocol AllocationAsset: Identifiable {
    var amount: Int64 { get }
    var updatedAt: Date? { get }
    var percent: Int { get }
}

public struct Allocation<Asset: AllocationAsset> {
    public enum ID: Hashable {
        case card(Asset.ID)
        case other
    }

    public struct Slice: Identifiable {
        public let asset: Asset?
        public let percent: Int
        public let start: Double
        public let fraction: Double
        public let end: Double

        public var id: Allocation.ID { asset.map { .card($0.id) } ?? .other }
        public var percentText: String { percent > 0 ? "\(percent)%" : "<1%" }
    }

    public static var diameter: Double { 132 }
    public static var lineWidth: Double { 16 }
    public let slices: [Slice]
    public private(set) var selected: ID?

    public var center: Slice? {
        slices.first { $0.id == selected } ?? slices.first
    }

    public init(_ assets: [Asset], selected: ID? = nil) {
        let cards = assets.filter { $0.updatedAt != nil && $0.amount > 0 }
            .sorted { $0.amount > $1.amount }
        let total = cards.reduce(0.0) { $0 + Double($1.amount) }
        let limit = cards.count > 6 ? 5 : cards.count
        var result: [Slice] = []
        var start = 0.0
        func append(_ asset: Asset?, amount: Double, percent: Int) {
            let fraction = amount / total
            let gap = cards.count == 1 ? 0 : min(0.006, fraction / 4)
            result.append(Slice(asset: asset, percent: percent, start: start,
                                fraction: fraction, end: min(1, start + fraction - gap)))
            start += fraction
        }
        for card in cards.prefix(limit) {
            append(card, amount: Double(card.amount), percent: card.percent)
        }
        let rest = cards.dropFirst(limit)
        if !rest.isEmpty {
            // Cards that each round to 0% can still make up a whole percent together.
            let amount = rest.reduce(0.0) { $0 + Double($1.amount) }
            let sum = rest.reduce(0) { $0 + $1.percent }
            append(nil, amount: amount, percent: sum > 0 ? sum : Int(amount / total * 100))
        }
        slices = result
        self.selected = result.first { $0.id == selected }?.id
    }

    public mutating func toggle(_ id: ID) {
        selected = selected == id ? nil : id
    }

    /// Coordinates relative to the center, with positive y pointing down.
    public func hit(x: Double, y: Double) -> ID? {
        let outer = Self.diameter / 2
        // The line is thin for a finger, so the tap band reaches 10 points further in.
        guard (outer - Self.lineWidth - 10...outer).contains(hypot(x, y)) else { return nil }
        let turns = atan2(x, -y) / (2 * Double.pi)
        let angle = turns < 0 ? turns + 1 : turns
        return slices.first { angle >= $0.start && angle < $0.start + $0.fraction }?.id
    }
}
