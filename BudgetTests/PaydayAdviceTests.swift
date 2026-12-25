import XCTest
@testable import Budget

/// The line under "Left at payday" on Home goes with the choice under it.
@MainActor
final class PaydayAdviceTests: XCTestCase {
    private func numbers(bank: String, out: String, budgets: String) -> SurvivalNumbers {
        SurvivalNumbers(bank: d(bank), cash: 0, fixedStillToPay: d(out), plannedStillToPay: 0, incomeStillToCome: 0,
                        restOfBudgets: d(budgets), next: nil, nextIncome: 0, nextFixed: 0, nextPlanned: 0,
                        nextBudgets: 0, nextSpent: 0)
    }

    func testWithBudgetsItsWhatYourBudgetsAllow() {
        let sum = numbers(bank: "3000", out: "1000", budgets: "800")
        XCTAssertEqual(sum.leftAtPayday(useBudgets: true), 1200)
        XCTAssertEqual(sum.advice(usesBudgets: true, days: 20),
                       "If you stay within your budgets: about \(d("40").asCurrency) a day.")
    }

    func testWithoutBudgetsItsTheWholeAmount() {
        let sum = numbers(bank: "3000", out: "1000", budgets: "800")
        XCTAssertEqual(sum.leftAtPayday(useBudgets: false), 2000)
        XCTAssertEqual(sum.advice(usesBudgets: false, days: 20),
                       "This is all you can still spend: about \(d("100").asCurrency) a day.")
        XCTAssertEqual(sum.advice(usesBudgets: false, days: 1),
                       "This is all you can still spend: \(d("2000").asCurrency) today.")
    }

    func testBudgetsHigherThanYourMoney() {
        let sum = numbers(bank: "1500", out: "1000", budgets: "800")
        XCTAssertLessThan(sum.leftAtPayday(useBudgets: true), 0)
        XCTAssertEqual(sum.advice(usesBudgets: true, days: 10),
                       "Your budgets are more than you have. You can spend about \(d("50").asCurrency) a day.")
    }

    func testSpendableNeverMoreThanYouHave() {
        XCTAssertEqual(numbers(bank: "3000", out: "1000", budgets: "800").spendable(usesBudgets: true), 800)
        XCTAssertEqual(numbers(bank: "3000", out: "1000", budgets: "800").spendable(usesBudgets: false), 2000)
        XCTAssertEqual(numbers(bank: "1500", out: "1000", budgets: "800").spendable(usesBudgets: true), 500)
        XCTAssertEqual(numbers(bank: "900", out: "1000", budgets: "800").spendable(usesBudgets: true), 0)
    }

    func testNothingLeftInTheBudgets() {
        XCTAssertTrue(numbers(bank: "1500", out: "1000", budgets: "0").advice(usesBudgets: true, days: 10)
            .hasPrefix("There's nothing left in your budgets"))
    }

    func testNotEnoughMoney() {
        let sum = numbers(bank: "900", out: "1000", budgets: "100")
        let text = "Everything you have now still has to go out before payday."
        XCTAssertEqual(sum.advice(usesBudgets: true, days: 10), text)
        XCTAssertEqual(sum.advice(usesBudgets: false, days: 10), text)
    }
}
