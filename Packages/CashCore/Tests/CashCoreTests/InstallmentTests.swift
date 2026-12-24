import CashCore
import Foundation
import XCTest

final class InstallmentTests: XCTestCase {
    private func plan(price: Int64 = 10_000_000, cash: Int64? = nil, down: Int64 = 0,
                      months: Int = 12, rate: Decimal = 0, method: InterestMethod = .reducing,
                      upfront: UpfrontFee = .amount(0), fee: Int64 = 0) -> InstallmentPlan {
        InstallmentPlan(price: price, cashPrice: cash ?? price, downPayment: down,
                        months: months, monthlyRate: rate, method: method,
                        upfrontFee: upfront, monthlyFee: fee)
    }

    func testRevisedTermsKeepRecordedMoneyAndPaidPlansStayClosed() throws {
        let old = try plan(price: 1_200_000, months: 6).result().get()
        let revised = try plan(price: 1_200_000, months: 6, fee: 10_000).result().get()
        XCTAssertEqual(old.open(afterPaid: 0, previous: old, owed: 1_100_000), 1_100_000)
        XCTAssertEqual(revised.open(afterPaid: 0, previous: old, owed: 1_100_000), 1_160_000)
        XCTAssertEqual(revised.open(afterPaid: 1, previous: old, owed: 900_000), 960_000)
        let shorter = try plan(price: 1_200_000, months: 3).result().get()
        XCTAssertEqual(shorter.open(afterPaid: 3, previous: old, owed: 300_000), 300_000)
        XCTAssertEqual(old.open(afterPaid: 6, previous: old, owed: 0), 0)
        XCTAssertEqual(old.open(afterPaid: 6, previous: old, owed: -20), -20)
        XCTAssertEqual(old.open(afterPaid: 6, previous: old, owed: 100), 0)
    }

    func testProgressCountsOnlyWholePaymentsIncludingSmallerFinalPayment() throws {
        let result = try plan(price: 100, months: 3).result().get()
        XCTAssertEqual([Int64(101), 100, 67, 66, 33, 32, 1, 0, -1].map { result.paidPeriods(owed: $0) },
                       [0, 0, 0, 1, 1, 2, 2, 3, 3])
    }

    func testReducingAnnuity() throws {
        // Python Fraction: 10,000,000 / sum((200/203)^k for k = 1...12)
        // gives 916,799.929062... before rounding up.
        let result = try plan(rate: 1.5).result().get()
        XCTAssertEqual(result.monthlyPayment, 916_800)
        XCTAssertEqual(result.periods.map(\.payment), Array(repeating: 916_800, count: 11) + [916_799])
        XCTAssertEqual(result.periods.first?.interest, 150_000)
        XCTAssertEqual(result.periods.first?.remaining, 9_233_200)
        XCTAssertEqual(result.periods.last?.interest, 13_549)
        XCTAssertEqual(result.totalInterest, 1_001_599)
        XCTAssertEqual(result.total, 11_001_599)
        XCTAssertEqual(result.effectiveMonthlyRate, 1.5)
    }

    func testRoundingInterestCannotMakeLastPaymentLarger() throws {
        // With payments of 199, 18.5 and 9.5 round up and the second payment would be 200.
        let result = try plan(price: 370, months: 2, rate: 5).result().get()
        XCTAssertEqual(result.periods.map(\.interest), [19, 9])
        XCTAssertEqual(result.periods.map(\.payment), [200, 198])
        XCTAssertEqual(result.periods.last?.remaining, 0)
    }

    func testFlatInterestAndEffectiveRate() throws {
        let result = try plan(price: 15_000_000, down: 3_000_000, rate: 1, method: .flat).result().get()
        XCTAssertEqual(result.financed, 12_000_000)
        XCTAssertEqual(result.monthlyPayment, 1_120_000)
        XCTAssertTrue(result.periods.allSatisfy { $0.interest == 120_000 && $0.principal == 1_000_000 })
        XCTAssertEqual(result.totalInterest, 1_440_000)
        XCTAssertEqual(result.total, 16_440_000)
        XCTAssertEqual(result.difference, 1_440_000)
        XCTAssertEqual(result.differencePercent, Decimal(96) / 10)
        XCTAssertEqual(result.effectiveMonthlyRate, Decimal(179) / 100)
    }

    func testFlatRoundsTotalOnce() throws {
        let result = try plan(price: 150, months: 3, rate: 1, method: .flat).result().get()
        XCTAssertEqual(result.totalInterest, 5)
        XCTAssertEqual(result.periods.map(\.interest), [2, 1, 2])
        XCTAssertEqual(result.periods.map(\.payment), [52, 52, 51])
        XCTAssertEqual(result.total, 155)
    }

    func testZeroRateWithAndWithoutFees() throws {
        for method in InterestMethod.allCases {
            let free = try plan(price: 10_001, months: 2, method: method).result().get()
            XCTAssertEqual(free.periods.map(\.payment), [5_001, 5_000])
            XCTAssertEqual(free.totalInterest, 0)
            XCTAssertEqual(free.totalFees, 0)
            XCTAssertEqual(free.effectiveMonthlyRate, 0)

            let paid = try plan(price: 12_000, down: 2_000, months: 2, method: method,
                                upfront: .percent(1), fee: 100).result().get()
            XCTAssertEqual(paid.monthlyPayment, 5_100)
            XCTAssertEqual(paid.totalFees, 300)
            XCTAssertEqual(paid.total, 12_300)
            XCTAssertEqual(paid.differencePercent, 2.5)
            XCTAssertEqual(paid.effectiveMonthlyRate, Decimal(201) / 100)
            let fixed = plan(price: 12_000, down: 2_000, months: 2, method: method,
                             upfront: .amount(100), fee: 100)
            XCTAssertEqual(try fixed.result().get(), paid)
        }
    }

    func testCashDiscountAndUpfrontFeeReduceProceeds() throws {
        let result = try plan(price: 1_200, cash: 1_150, down: 200, months: 1,
                              upfront: .amount(50)).result().get()
        XCTAssertEqual(result.monthlyPayment, 1_000)
        XCTAssertEqual(result.difference, 100)
        XCTAssertEqual(result.differencePercent, Decimal(87) / 10)
        XCTAssertEqual(result.effectiveMonthlyRate, Decimal(1111) / 100)

        let cheaper = try plan(price: 900, cash: 1_000).result().get()
        XCTAssertEqual(cheaper.difference, -100)
        XCTAssertEqual(cheaper.differencePercent, -10)
        XCTAssertNil(cheaper.effectiveMonthlyRate)
        XCTAssertNil(try plan(price: 100, upfront: .amount(100)).result().get().effectiveMonthlyRate)
        XCTAssertNil(try plan(price: 100, cash: 10, down: 20).result().get().effectiveMonthlyRate)
    }

    func testOpenClampsPaidCountAndExcludesUpfrontAmounts() throws {
        let result = try plan(price: 110, down: 10, months: 3, upfront: .amount(7), fee: 2).result().get()
        XCTAssertEqual(result.periods.map(\.payment), [36, 36, 34])
        XCTAssertEqual(result.open(afterPaid: .min), 106)
        XCTAssertEqual(result.open(afterPaid: 0), 106)
        XCTAssertEqual(result.open(afterPaid: 1), 70)
        XCTAssertEqual(result.open(afterPaid: 3), 0)
        XCTAssertEqual(result.open(afterPaid: .max), 0)
    }

    func testTinyAmountsAndEarlyPayoff() throws {
        for method in InterestMethod.allCases {
            let tiny = try plan(price: 1, method: method).result().get()
            XCTAssertEqual(tiny.periods.map(\.payment), [1] + Array(repeating: 0, count: 11))
            XCTAssertEqual(tiny.open(afterPaid: 1), 0)
            XCTAssertEqual(tiny.periods.last?.remaining, 0)
            let fees = try plan(price: 1, method: method, fee: 1).result().get()
            XCTAssertEqual(fees.periods.map(\.payment), [2] + Array(repeating: 1, count: 11))
        }
        let flat = try plan(price: 1, months: 120, rate: 20, method: .flat).result().get()
        XCTAssertEqual(flat.totalInterest, 24)
        XCTAssertEqual(flat.total, 25)
        XCTAssertTrue(flat.periods.allSatisfy { $0.principal >= 0 && $0.remaining >= 0 && $0.interest >= 0 })
    }

    func testAllColumnsReconcile() throws {
        for method in InterestMethod.allCases {
            for months in [1, 3, 12, 120] {
                let result = try plan(price: 1_100_025, cash: 1_000_000, down: 100_000, months: months,
                                      rate: 20, method: method, upfront: .percent(2), fee: 17).result().get()
                XCTAssertEqual(result.periods.count, months)
                XCTAssertEqual(result.monthlyPayment, result.periods.first?.payment)
                var balance = result.financed
                for (index, row) in result.periods.enumerated() {
                    XCTAssertEqual(row.number, index + 1)
                    XCTAssertEqual(row.fee, 17)
                    XCTAssertGreaterThanOrEqual(row.principal, 0)
                    XCTAssertGreaterThanOrEqual(row.interest, 0)
                    XCTAssertEqual(row.payment, row.principal + row.interest + row.fee)
                    XCTAssertLessThanOrEqual(row.payment, result.monthlyPayment)
                    balance -= row.principal
                    XCTAssertEqual(row.remaining, balance)
                    XCTAssertGreaterThanOrEqual(balance, 0)
                }
                XCTAssertEqual(balance, 0)
                let rows = result.periods
                XCTAssertEqual(rows.map(\.principal).reduce(0, +), result.financed)
                XCTAssertEqual(rows.map(\.interest).reduce(0, +), result.totalInterest)
                // 2% of 1,000,025 is 20,000.5, rounded half up.
                XCTAssertEqual(rows.map(\.fee).reduce(0, +) + 20_001, result.totalFees)
                XCTAssertEqual(rows.map(\.payment).reduce(0, +) + 120_001, result.total)
                XCTAssertEqual(result.total, 1_100_025 + result.totalInterest + result.totalFees)
                XCTAssertEqual(result.difference, result.total - 1_000_000)
                XCTAssertLessThanOrEqual(try XCTUnwrap(rows.last).payment, try XCTUnwrap(rows.first).payment)
            }
        }
    }

    func testInvalidInputs() {
        let over = Portfolio.maximumAmount + 1
        for bad in [Int64.min, 0, over, Int64.max] {
            XCTAssertEqual(plan(price: bad).result(), .failure(.price))
            XCTAssertEqual(plan(cash: bad).result(), .failure(.cashPrice))
        }
        for bad in [Int64.min, 10_000_000, Int64.max] {
            XCTAssertEqual(plan(down: bad).result(), .failure(.downPayment))
        }
        for bad in [Int.min, 0, 121, Int.max] {
            XCTAssertEqual(plan(months: bad).result(), .failure(.months))
        }
        for bad in [Decimal.nan, -1, 21, Decimal.greatestFiniteMagnitude] {
            XCTAssertEqual(plan(rate: bad).result(), .failure(.rate))
        }
        for bad in [Int64.min, -1, over, Int64.max] {
            XCTAssertEqual(plan(upfront: .amount(bad)).result(), .failure(.fee))
            XCTAssertEqual(plan(fee: bad).result(), .failure(.fee))
        }
        XCTAssertEqual(plan(upfront: .percent(-1)).result(), .failure(.fee))
        XCTAssertEqual(plan(upfront: .percent(.nan)).result(), .failure(.fee))
        XCTAssertEqual(plan(upfront: .percent(.greatestFiniteMagnitude)).result(), .failure(.tooLarge))
        XCTAssertEqual(plan(price: Portfolio.maximumAmount, rate: 1).result(), .failure(.tooLarge))
        XCTAssertEqual(plan(fee: Portfolio.maximumAmount).result(), .failure(.tooLarge))
    }

    func testBoundariesAndRounding() throws {
        let limit = Portfolio.maximumAmount
        let largest = try plan(price: limit, cash: 1, months: 1).result().get()
        XCTAssertEqual(largest.total, limit)
        XCTAssertEqual(largest.effectiveMonthlyRate, Decimal(limit - 1) * 100)
        let tie = try plan(price: 20_001, cash: 20_000, months: 1).result().get()
        XCTAssertEqual(tie.effectiveMonthlyRate, Decimal(1) / 100)
        let tiny = try XCTUnwrap(Decimal(string: "1e-100"))
        let tinyRate = try plan(price: 100, months: 2, rate: tiny,
                                upfront: .percent(tiny)).result().get()
        XCTAssertEqual(tinyRate.periods.map(\.payment), [51, 49])
        XCTAssertEqual(tinyRate.total, 100)
    }

    func testFiniteTermFallsJustBelowRateRoundingBoundary() throws {
        // At 1,396.875% the 447 payment only covers interest on 32.
        // Any finite term therefore has a strictly lower rate.
        let result = try plan(price: 53_640, cash: 32, months: 120).result().get()
        XCTAssertEqual(result.monthlyPayment, 447)
        XCTAssertEqual(result.effectiveMonthlyRate, Decimal(139_687) / 100)
    }
}
