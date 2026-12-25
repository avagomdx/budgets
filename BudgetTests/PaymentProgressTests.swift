import XCTest
import SwiftData
@testable import Budget

/// Total, paid and still to pay on "Still going out".
@MainActor
final class PaymentProgressTests: XCTestCase {
    private func cost(_ name: String, _ amount: String, in context: ModelContext) -> PeriodFixedCost {
        let cost = PeriodFixedCost(name: name, amount: d(amount), isSavings: false, sortOrder: 0, templateKey: "", detail: "")
        context.insert(cost)
        return cost
    }

    func testFixedCosts() throws {
        let context = try makeTestContext()
        let mortgage = cost("Mortgage", "1000", in: context)
        let phone = cost("Phone", "20.50", in: context)
        phone.markedPaid = true
        let energy = cost("Energy", "150", in: context)
        energy.paidMoney = d("50")
        let internet = cost("Internet", "40", in: context)
        // The bank took a little more than planned: still just paid.
        internet.paidMoney = d("42")

        let progress = FixedCostStatus.progress([mortgage, phone, energy, internet], templates: [], hasBank: true)
        XCTAssertEqual(progress.total, d("1210.50"))
        XCTAssertEqual(progress.left, d("1100"))
        XCTAssertEqual(progress.paid, d("110.50"))
    }

    func testPlannedPayments() throws {
        let context = try makeTestContext()
        let loan = PlannedPayment(name: "Loan", amount: d("500"), date: .now)
        let card = PlannedPayment(name: "Card", amount: d("80.25"), date: .now)
        card.isPaid = true
        [loan, card].forEach(context.insert)

        let progress = PaymentProgress(planned: [loan, card])
        XCTAssertEqual(progress.total, d("580.25"))
        XCTAssertEqual(progress.left, d("500"))
        XCTAssertEqual(progress.paid, d("80.25"))
    }

    func testNothing() {
        XCTAssertEqual(PaymentProgress(planned: []), PaymentProgress(total: 0, left: 0))
    }
}
