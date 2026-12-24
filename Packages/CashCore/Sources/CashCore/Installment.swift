import Foundation

public enum InterestMethod: String, Codable, CaseIterable {
    case flat, reducing
}

public enum UpfrontFee: Codable, Equatable {
    case amount(Int64)
    case percent(Decimal)
}

public struct InstallmentPlan: Codable, Equatable {
    public let price: Int64
    public let cashPrice: Int64
    public let downPayment: Int64
    public let months: Int
    /// Percentage points per month, e.g. 1.5 for 1.5%.
    public let monthlyRate: Decimal
    public let method: InterestMethod
    public let upfrontFee: UpfrontFee
    public let monthlyFee: Int64

    public init(price: Int64, cashPrice: Int64, downPayment: Int64, months: Int,
                monthlyRate: Decimal, method: InterestMethod, upfrontFee: UpfrontFee, monthlyFee: Int64) {
        self.price = price
        self.cashPrice = cashPrice
        self.downPayment = downPayment
        self.months = months
        self.monthlyRate = monthlyRate
        self.method = method
        self.upfrontFee = upfrontFee
        self.monthlyFee = monthlyFee
    }
}

public struct InstallmentPeriod: Equatable {
    public let number: Int
    public let payment: Int64
    public let principal: Int64
    public let interest: Int64
    public let fee: Int64
    public let remaining: Int64
}

public struct InstallmentResult: Equatable {
    public let financed: Int64
    public let monthlyPayment: Int64
    public let totalInterest: Int64
    public let totalFees: Int64
    public let total: Int64
    public let difference: Int64
    public let differencePercent: Decimal
    public let effectiveMonthlyRate: Decimal?
    public let periods: [InstallmentPeriod]

    public func paidPeriods(owed: Int64) -> Int {
        var remaining: Int64 = 0
        for period in periods.reversed() {
            if remaining >= owed { return period.number }
            remaining += period.payment
        }
        return 0
    }

    public func open(afterPaid: Int, previous: InstallmentResult? = nil, owed: Int64? = nil) -> Int64 {
        let scheduled = periods.dropFirst(min(max(afterPaid, 0), periods.count)).reduce(Int64(0)) { $0 + $1.payment }
        guard let previous, let owed else { return scheduled }
        // Keep the actual amount paid when repricing. An explicit change of progress
        // replaces whole periods but carries any partial payment into the next one.
        let paid = previous.paidPeriods(owed: owed)
        if afterPaid == min(paid, periods.count) {
            return Int64(clamping: Int128(owed) + Int128(open(afterPaid: 0)) - Int128(previous.open(afterPaid: 0)))
        }
        if afterPaid == periods.count { return 0 }
        return Int64(clamping: Int128(scheduled) + Int128(owed) - Int128(previous.open(afterPaid: paid)))
    }
}

public enum InstallmentProblem: Error, Equatable {
    case price, cashPrice, downPayment, months, rate, fee, tooLarge
}

private func rounded(_ value: Decimal, scale: Int, mode: Decimal.RoundingMode = .plain) -> Decimal {
    var input = value
    var output = Decimal()
    NSDecimalRound(&output, &input, scale, mode)
    return output
}

// Avoid underflow on extreme Decimal inputs. Below this percentage even
// 120 months of flat interest on the maximum amount round to zero.
private let negligiblePercent = Decimal(1) / 1_000_000_000_000_000

private func charge(_ amount: Int64, percent: Decimal) -> Int64 {
    guard percent >= negligiblePercent else { return 0 }
    let value = Decimal(amount) * percent / 100
    return NSDecimalNumber(decimal: rounded(value, scale: 0)).int64Value
}

extension InstallmentPlan {
    public func result() -> Result<InstallmentResult, InstallmentProblem> {
        let limit = Portfolio.maximumAmount
        guard (1...limit).contains(price) else { return .failure(.price) }
        guard (1...limit).contains(cashPrice) else { return .failure(.cashPrice) }
        guard (0..<price).contains(downPayment) else { return .failure(.downPayment) }
        guard (1...120).contains(months) else { return .failure(.months) }
        guard !monthlyRate.isNaN, monthlyRate >= 0, monthlyRate <= 20 else { return .failure(.rate) }
        guard (0...limit).contains(monthlyFee) else { return .failure(.fee) }

        let financed = price - downPayment
        let upfront: Int64
        switch upfrontFee {
        case .amount(let value):
            guard (0...limit).contains(value) else { return .failure(.fee) }
            upfront = value
        case .percent(let percent):
            guard !percent.isNaN, percent >= 0 else { return .failure(.fee) }
            // Bound even extreme Decimal inputs before multiplying or converting.
            guard percent <= Decimal(limit * 100) / Decimal(financed) else { return .failure(.tooLarge) }
            upfront = charge(financed, percent: percent)
        }

        // At most 120 fees and 120 charges of at most 20% of a 12-digit amount fit in Int64.
        let totalFees = upfront + monthlyFee * Int64(months)
        guard price + totalFees <= limit else { return .failure(.tooLarge) }
        var periods: [InstallmentPeriod]
        switch method {
        case .flat:
            periods = flatPeriods(financed)
        case .reducing:
            let payment = annuity(financed)
            periods = reducingPeriods(financed, payment: payment)
            if periods.last?.remaining != 0 {
                // Each interest rounding adds at most half a đồng. One extra
                // đồng per period covers it without a larger final payment.
                periods = reducingPeriods(financed, payment: payment + 1)
            }
        }

        let interest = periods.reduce(Int64(0)) { $0 + $1.interest }
        let total = price + interest + totalFees
        guard total <= limit else { return .failure(.tooLarge) }
        let difference = total - cashPrice
        let proceeds = cashPrice - downPayment - upfront
        return .success(InstallmentResult(
            financed: financed, monthlyPayment: periods[0].payment,
            totalInterest: interest, totalFees: totalFees, total: total, difference: difference,
            differencePercent: rounded(Decimal(difference) * 100 / Decimal(cashPrice), scale: 1),
            effectiveMonthlyRate: effectiveRate(proceeds: proceeds, periods: periods),
            periods: periods
        ))
    }

    private func flatPeriods(_ financed: Int64) -> [InstallmentPeriod] {
        let count = Int64(months)
        let total = financed + charge(financed * count, percent: monthlyRate)
        let payment = (total + count - 1) / count
        var paid: Int64 = 0
        var interestPaid: Int64 = 0
        return (1...months).map { number in
            let amount = min(payment, total - paid)
            paid += amount
            // Differences of rounded cumulative charges preserve the once-rounded
            // total. For tiny loans, never allocate more principal than was lent.
            let accrued = charge(financed * Int64(number), percent: monthlyRate)
            let interest = max(accrued, paid - financed) - interestPaid
            interestPaid += interest
            return InstallmentPeriod(number: number, payment: amount + monthlyFee,
                                     principal: amount - interest, interest: interest, fee: monthlyFee,
                                     remaining: financed - (paid - interestPaid))
        }
    }

    private func effectiveRate(proceeds: Int64, periods: [InstallmentPeriod]) -> Decimal? {
        let payments = periods.reduce(Int64(0)) { $0 + $1.payment }
        guard proceeds > 0, payments >= proceeds else { return nil }
        if payments == proceeds { return 0 }

        // Search in hundredths of a percent, testing the midpoint between
        // adjacent answers. Even receiving just one đồng and repaying the
        // maximum in month one costs less than 10^16 basis points (< 2^54).
        var low: Int64 = 0
        var high: Int64 = (1 << 54) - 1
        for _ in 0..<54 {
            let mid = (low + high) / 2
            let factor = 1 + Decimal(2 * mid + 1) / 20_000
            // A backward discount sum can round a long finite schedule
            // to a perpetuity. Instead check whether payments clear the debt.
            var balance = Decimal(proceeds)
            for period in periods {
                balance = balance * factor - Decimal(period.payment)
                if balance <= 0 || balance > Decimal(payments) { break }
            }
            if balance <= 0 {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return Decimal(low) / 100
    }

    private func annuity(_ financed: Int64) -> Int64 {
        // For tiny positive rates the extra payment is below 1/months,
        // but still pushes a whole principal share up by one đồng.
        if monthlyRate < negligiblePercent {
            let count = Int64(months)
            return monthlyRate == 0 ? (financed + count - 1) / count : financed / count + 1
        }

        // P * q^n / (1 + q + ... + q^(n-1)) avoids subtracting nearly equal powers.
        let q = 1 + monthlyRate / 100
        var power: Decimal = 1
        var sum: Decimal = 0
        for _ in 0..<months {
            sum += power
            power *= q
        }
        let amount = Decimal(financed) * power / sum
        return NSDecimalNumber(decimal: rounded(amount, scale: 0, mode: .up)).int64Value
    }

    private func reducingPeriods(_ financed: Int64, payment: Int64) -> [InstallmentPeriod] {
        var balance = financed
        return (1...months).map { number in
            let interest = charge(balance, percent: monthlyRate)
            let principal = min(payment - interest, balance)
            balance -= principal
            return InstallmentPeriod(number: number, payment: principal + interest + monthlyFee,
                                     principal: principal, interest: interest, fee: monthlyFee, remaining: balance)
        }
    }
}
