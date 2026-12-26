import XCTest
import SwiftData
@testable import Budget

/// Some banks only give the amount and the day of a payment, not who was paid.
@MainActor
final class NamelessPaymentTests: XCTestCase {
    private var context: ModelContext!
    private let repairedKey = "namelessPaymentsReleased"
    private let dismissedKey = "bankDismissedTransactionIDs"
    private var savedDismissed: [String]?

    override func setUp() async throws {
        context = try makeTestContext()
        savedDismissed = UserDefaults.standard.stringArray(forKey: dismissedKey)
        UserDefaults.standard.removeObject(forKey: dismissedKey)
        UserDefaults.standard.removeObject(forKey: repairedKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(savedDismissed, forKey: dismissedKey)
        UserDefaults.standard.removeObject(forKey: repairedKey)
    }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestDates.day(y, m, d) }

    private func tx(_ id: String, _ amount: String, _ date: Date, _ name: String = MerchantKey.namelessTitle,
                    pending: Bool = false) -> FetchedTransaction {
        FetchedTransaction(id: id, date: date, amount: d(amount), isDebit: true, counterparty: name, isPending: pending)
    }

    private var expenses: [Expense] { (try? context.fetch(FetchDescriptor<Expense>())) ?? [] }

    private func fixedCost(_ name: String, _ amount: String, on date: Date, bankKeys: String = "") -> PeriodFixedCost {
        let template = FixedCostTemplate(name: name, amount: d(amount), frequency: .monthly, mode: .whenDue,
                                         anchorDate: date, isSavings: false, sortOrder: 0)
        template.bankKeys = bankKeys
        context.insert(template)
        let period = BudgetPeriod(startDate: day(2026, 12, 1), endDate: day(2027, 1, 1), isCheckedIn: true)
        context.insert(period)
        let cost = PeriodFixedCost(name: name, amount: d(amount), isSavings: false, sortOrder: 0,
                                   templateKey: template.key, detail: "")
        context.insert(cost)
        cost.period = period
        return cost
    }

    func testPaymentsWithoutANameAreNotOneShop() {
        XCTAssertEqual(MerchantKey.make("Bank transaction"), "")
        XCTAssertTrue(tx("a", "3.27", day(2026, 12, 25)).isNameless)
        XCTAssertEqual(MerchantKey.make("Albert Heijn 1234"), "albert heijn")
    }

    /// One of them was once linked to a fixed cost: the others still come in.
    func testOldLinkNoLongerSwallowsThemAll() throws {
        _ = fixedCost("Insurance", "40", on: day(2026, 12, 3), bankKeys: "bank")
        try context.save()

        let added = BankSync.addForReview([tx("a", "3.27", day(2026, 12, 25)), tx("b", "12.10", day(2026, 12, 24))],
                                          ownIBANs: [], context: context)

        XCTAssertEqual(added, 2)
    }

    func testEarlierSkippedOnesComeBackOnce() throws {
        let cost = fixedCost("Insurance", "40", on: day(2026, 12, 3), bankKeys: "bank")
        cost.recordPayment(id: "rent", amount: d("40"))
        cost.recordPayment(id: "a", amount: d("3.27"))
        BankSync.dismiss(externalID: "a")
        let deleted = tx("b", "9.00", day(2026, 12, 20))
        UserDefaults.standard.set(BankSync.dismissedValues + ["b", BankSync.fingerprint(of: deleted)], forKey: dismissedKey)
        try context.save()

        FixedCostMatcher.releaseNameless([tx("rent", "40", day(2026, 12, 3)), tx("a", "3.27", day(2026, 12, 25)), deleted],
                                         plannedIDs: [], context: context)

        XCTAssertEqual(cost.paidMoney, d("40"))
        XCTAssertFalse(BankSync.dismissedValues.contains("a"))
        XCTAssertTrue(BankSync.dismissedValues.contains("b"))  // you deleted that one yourself
    }

    func testFixedCostIsRecognisedByAmountAndDay() throws {
        let cost = fixedCost("Insurance", "40", on: day(2026, 12, 3))
        try context.save()
        let payments = [tx("late", "40", day(2026, 12, 20)), tx("fixed", "40", day(2026, 12, 4))]

        FixedCostMatcher.recordPayments(payments, context: context)
        let added = BankSync.addForReview(payments, ownIBANs: [], context: context)

        XCTAssertEqual(cost.bankPaymentIDList, ["fixed"])
        XCTAssertEqual(added, 1)
        XCTAssertEqual(expenses.map(\.externalID), ["late"])
    }

    func testTwoIdenticalPaymentsStayTwo() {
        let ids = BankLink.numbered([tx("acc|x", "2.80", day(2026, 12, 24)), tx("acc|x", "2.80", day(2026, 12, 24)),
                                     tx("acc|x", "2.80", day(2026, 12, 24), pending: true)]).map(\.id)
        XCTAssertEqual(ids, ["acc|x", "acc|x|#2", "acc|x"])
    }

    // MARK: Typed in by you, then also from the bank

    private func manual(_ amount: String, _ date: Date, _ note: String, cash: Bool = false) -> Expense {
        let expense = Expense(amount: d(amount), date: date, note: note, category: nil)
        expense.paymentMethod = cash ? "cash" : "bank"
        context.insert(expense)
        return expense
    }

    func testYourOwnPaymentBecomesTheBanks() throws {
        let mine = manual("3.27", day(2026, 12, 25), "Albert Heijn")
        try context.save()

        let added = BankSync.addForReview([tx("a", "3.27", day(2026, 12, 27))], ownIBANs: [], context: context)

        XCTAssertEqual(added, 0)
        XCTAssertEqual(expenses.count, 1)
        XCTAssertEqual(mine.externalID, "a")
        XCTAssertEqual(mine.note, "Albert Heijn")  // the bank had no name
        XCTAssertFalse(mine.needsReview)
    }

    func testBankNameOnTopAndYourTextUnderIt() throws {
        let mine = manual("25", day(2026, 12, 20), "Present for Kim")
        try context.save()

        _ = BankSync.addForReview([tx("a", "25", day(2026, 12, 21), "Bol.com")], ownIBANs: [], context: context)

        XCTAssertEqual(mine.note, "Bol.com")
        XCTAssertEqual(mine.memo, "Present for Kim")
    }

    func testCashAndOtherAmountsAreNotTakenOver() throws {
        _ = manual("3.27", day(2026, 12, 25), "Market", cash: true)
        _ = manual("3.20", day(2026, 12, 25), "Bakery")
        _ = manual("3.27", day(2026, 12, 10), "Bakery")
        try context.save()

        let added = BankSync.addForReview([tx("a", "3.27", day(2026, 12, 25))], ownIBANs: [], context: context)

        XCTAssertEqual(added, 1)
        XCTAssertEqual(expenses.count, 4)
    }

    func testOneBankPaymentTakesOneOfYours() throws {
        _ = manual("3.27", day(2026, 12, 25), "Coffee")
        _ = manual("3.27", day(2026, 12, 25), "Tea")
        try context.save()

        _ = BankSync.addForReview([tx("a", "3.27", day(2026, 12, 25))], ownIBANs: [], context: context)

        XCTAssertEqual(expenses.count, 2)
        XCTAssertEqual(expenses.filter { $0.externalID == "a" }.count, 1)
    }
}
