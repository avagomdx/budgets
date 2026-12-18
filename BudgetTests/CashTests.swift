import XCTest
import SwiftData
@testable import Budget

@MainActor
final class CashTests: XCTestCase {
    private var savedCounted: Any?
    private var savedCountedAt: Any?

    override func setUp() async throws {
        savedCounted = UserDefaults.standard.object(forKey: CashWallet.countedKey)
        savedCountedAt = UserDefaults.standard.object(forKey: CashWallet.countedAtKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(savedCounted, forKey: CashWallet.countedKey)
        UserDefaults.standard.set(savedCountedAt, forKey: CashWallet.countedAtKey)
    }

    func testCashPlannedPaymentComesOffYourCashOnceItIsPaid() throws {
        let context = try makeTestContext()
        let countedAt = Date.now.addingTimeInterval(-3600)
        CashWallet.restore(counted: d("100"), countedAt: countedAt)

        let cashExpense = Expense(amount: d("12.50"), date: .now, note: "Market", category: nil)
        cashExpense.paymentMethod = "cash"
        let bankExpense = Expense(amount: d("30"), date: .now, note: "Shop", category: nil)
        let babysitter = PlannedPayment(name: "Babysitter", amount: d("40"), date: .now)
        babysitter.paymentMethod = "cash"
        let bankPlanned = PlannedPayment(name: "Credit card", amount: d("200"), date: .now)
        bankPlanned.isPaid = true
        bankPlanned.paidDate = .now
        let withdrawal = CashWithdrawal(externalID: "atm1", amount: d("50"), date: .now, accountName: "Bank")
        [cashExpense, bankExpense].forEach(context.insert)
        [babysitter, bankPlanned].forEach(context.insert)
        context.insert(withdrawal)

        // Not paid yet: only the cash expense and the withdrawal count.
        XCTAssertEqual(CashWallet.currentBalance(context: context), d("137.50"))

        babysitter.isPaid = true
        babysitter.paidDate = .now
        XCTAssertEqual(CashWallet.currentBalance(context: context), d("97.50"))

        // Paid before the count: already left out of what you counted.
        babysitter.paidDate = countedAt.addingTimeInterval(-60)
        XCTAssertEqual(CashWallet.currentBalance(context: context), d("137.50"))
    }

    func testNoCashBalanceBeforeCounting() throws {
        let context = try makeTestContext()
        CashWallet.restore(counted: 0, countedAt: nil)
        XCTAssertNil(CashWallet.currentBalance(context: context))
    }

    func testCashPlannedPaymentIsNeverMatchedWithTheBank() throws {
        let context = try makeTestContext()
        let payment = PlannedPayment(name: "Garage", amount: d("250"), date: .now)
        payment.paymentMethod = "cash"
        context.insert(payment)
        let transaction = FetchedTransaction(id: "t1", date: .now, amount: d("250"), isDebit: true,
                                             counterparty: "Garage")
        let used = PlannedMatcher.match([transaction], context: context)
        XCTAssertFalse(used.contains("t1"))
        XCTAssertFalse(payment.isPaid)
    }
}
