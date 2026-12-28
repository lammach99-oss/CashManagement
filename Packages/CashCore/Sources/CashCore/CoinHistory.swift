import Foundation

public struct CoinDay: Equatable {
    public let day: Date
    public let vnd: Decimal

    public init(day: Date, vnd: Decimal) {
        self.day = day
        self.vnd = vnd
    }
}

public enum CoinHistory {
    private struct Chart: Decodable {
        let prices: [Point]
    }

    private struct Point: Decodable {
        let close: (date: Date, vnd: Decimal)?

        init(from decoder: Decoder) throws {
            guard var pair = try? decoder.unkeyedContainer(),
                  let ms = try? pair.decode(Int64.self), ms > 0, ms % 86_400_000 == 0,
                  let price = try? pair.decode(Decimal.self), !price.isNaN, price > 0, pair.isAtEnd else {
                close = nil
                return
            }
            close = (Date(timeIntervalSince1970: TimeInterval(ms / 1000)), price)
        }
    }

    public static func lastCompleted(at now: Date) -> Date {
        let midnight = floor(now.timeIntervalSince1970 / 86_400) * 86_400
        return Prices.calendar.startOfDay(for: Date(timeIntervalSince1970: midnight - 86_400))
    }

    public static func nextClose(after now: Date) -> Date {
        Date(timeIntervalSince1970: (floor(now.timeIntervalSince1970 / 86_400) + 1) * 86_400)
    }

    public static func days(_ data: Data, through now: Date) throws -> [CoinDay] {
        let chart = try JSONDecoder().decode(Chart.self, from: data)
        var days = [Date: CoinDay]()
        for point in chart.prices {
            // Midnight UTC arrives at 07:00 in Vietnam and closes the preceding day.
            guard let close = point.close, close.date <= now else { continue }
            let day = lastCompleted(at: close.date)
            if days[day] == nil { days[day] = CoinDay(day: day, vnd: close.vnd) }
        }
        return days.values.sorted { $0.day < $1.day }
    }
}
