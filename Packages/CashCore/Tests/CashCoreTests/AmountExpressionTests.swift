import CashCore
import XCTest

final class AmountExpressionTests: XCTestCase {
    func testPendingOperationKeepsPreviewUntilCompletedOrRemoved() {
        for op in AmountExpression.Operation.allCases {
            var expression = AmountExpression(85_000)
            XCTAssertFalse(expression.hasPendingOperation)
            expression.append(op)
            XCTAssertTrue(expression.hasPendingOperation)
            XCTAssertEqual(expression.value, 85_000)
            expression.append("2")
            XCTAssertFalse(expression.hasPendingOperation)
            expression.deleteLast()
            XCTAssertTrue(expression.hasPendingOperation)
            expression.deleteLast()
            XCTAssertFalse(expression.hasPendingOperation)
        }
    }

    func testEditingThroughAnOperation() {
        var expression = AmountExpression()
        expression.append(.add)
        expression.deleteLast()
        XCTAssertNil(expression.value)
        XCTAssertNil(expression.problem)
        XCTAssertEqual(expression.text { String($0) }, "")

        expression.append("8")
        expression.append("5")
        expression.append("000")
        expression.append(.add)
        expression.append(.multiply)
        XCTAssertTrue(expression.isCalculation)
        XCTAssertEqual(expression.value, 85_000)
        XCTAssertEqual(expression.text { String($0) }, "85000 ×")

        expression.append("2")
        expression.deleteLast()
        XCTAssertEqual(expression.text { String($0) }, "85000 ×")
        expression.deleteLast()
        XCTAssertFalse(expression.isCalculation)
        expression.deleteLast()
        XCTAssertEqual(expression.value, 8_500)
        expression.clear()
        XCTAssertEqual(expression, AmountExpression())
    }

    private func calculate(_ first: Int64, _ rest: (AmountExpression.Operation, Int64)...) -> AmountExpression {
        var expression = AmountExpression(first)
        for (operation, number) in rest {
            expression.append(operation)
            for digit in String(number) { expression.append(String(digit)) }
        }
        return expression
    }

    func testPrecedenceAndLeftAssociativity() {
        XCTAssertEqual(calculate(10, (.add, 6), (.multiply, 3), (.subtract, 8), (.divide, 2)).value, 24)
        XCTAssertEqual(calculate(10, (.subtract, 6), (.add, 3)).value, 7)
        XCTAssertEqual(calculate(24, (.divide, 3), (.divide, 2), (.multiply, 4)).value, 16)
        XCTAssertEqual(calculate(1, (.subtract, 2), (.add, 3)).value, 2)
    }

    func testRoundsOnlyTheFinalSum() {
        XCTAssertEqual(calculate(1, (.divide, 3)).value, 0)
        XCTAssertEqual(calculate(5, (.divide, 2)).value, 3)
        XCTAssertEqual(calculate(2, (.divide, 3)).value, 1)
        XCTAssertEqual(calculate(1, (.divide, 3), (.add, 1), (.divide, 6)).value, 1)
        XCTAssertEqual(calculate(2, (.subtract, 1), (.divide, 2)).value, 2)
        XCTAssertEqual(calculate(100_000, (.divide, 3), (.multiply, 3)).value, 100_000)
    }

    func testZeroDivisorCanBeEditedInPlace() {
        var expression = AmountExpression(10)
        expression.append(.divide)
        expression.append("0")
        XCTAssertNil(expression.value)
        XCTAssertEqual(expression.problem, .divisionByZero)
        expression.append("5")
        XCTAssertNil(expression.problem)
        XCTAssertEqual(expression.value, 2)
        XCTAssertEqual(expression.text { String($0) }, "10 ÷ 5")
    }

    func testRejectsNegativeAndOversizedResults() {
        let negative = calculate(0, (.subtract, 1), (.divide, 3))
        XCTAssertNil(negative.value)
        XCTAssertEqual(negative.problem, .negative)

        let limit = Portfolio.maximumAmount
        let product = calculate(limit, (.multiply, limit))
        XCTAssertNil(product.value)
        XCTAssertEqual(product.problem, .tooLarge)
        XCTAssertEqual(calculate(limit, (.add, 1), (.divide, 2)).problem, .tooLarge)
        XCTAssertEqual(calculate(limit, (.add, 1), (.subtract, 1)).value, limit)
    }

    func testExactBeyondFixedWidthIntermediates() {
        let limit = Portfolio.maximumAmount
        var product = AmountExpression(limit)
        for _ in 0..<5 {
            product.append(.multiply)
            for _ in 0..<12 { product.append("9") }
        }
        XCTAssertEqual(product.problem, .tooLarge)
        for _ in 0..<5 {
            product.append(.divide)
            for _ in 0..<12 { product.append("9") }
        }
        XCTAssertEqual(product.value, limit)

        // A fraction smaller than 10^-100 still changes which side of the tie wins.
        var belowHalf = calculate(1, (.divide, 2), (.subtract, 1))
        for _ in 0..<9 {
            belowHalf.append(.divide)
            for _ in 0..<12 { belowHalf.append("9") }
        }
        XCTAssertEqual(belowHalf.value, 0)
    }

    func testKeyAndOperandLimits() {
        var expression = AmountExpression(9_999_999_999)
        expression.append("000")
        expression.append("12")
        XCTAssertEqual(expression.value, 9_999_999_999)
        for _ in 0..<3 { expression.append("9") }
        XCTAssertEqual(expression.value, Portfolio.maximumAmount)

        expression.clear()
        expression.append("1")
        for _ in 0..<11 {
            XCTAssertTrue(expression.canAppendOperation)
            expression.append(.add)
            expression.append("1")
        }
        XCTAssertFalse(expression.canAppendOperation)
        expression.append(.add)
        XCTAssertEqual(expression.value, 12)
        expression.deleteLast()
        XCTAssertTrue(expression.canAppendOperation)
        expression.clear()
        XCTAssertFalse(expression.isCalculation)
        XCTAssertNil(expression.value)
    }

    func testFormatsEachNumberAndKeepsTrailingSymbol() {
        var expression = calculate(85_000, (.multiply, 2), (.add, 10_000))
        expression.append(.subtract)
        XCTAssertEqual(expression.value, 180_000)
        let text = expression.text { number in
            number >= 1_000 ? "\(number / 1_000).000" : String(number)
        }
        XCTAssertEqual(text, "85.000 × 2 + 10.000 −")
    }
}
