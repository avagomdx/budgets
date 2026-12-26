import XCTest
import SwiftData
@testable import Budget

@MainActor
final class PendingPaymentsTests: XCTestCase {
    private var context: ModelContext!

    override func setUp() async throws {
        context = try makeTestContext()
    }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestDates.day(y, m, d) }

    private func tx(_ id: String, _ amount: String, _ date: Date, _ name: String, pending: Bool = false) -> FetchedTransaction {
        FetchedTransaction(id: id, date: date, amount: d(amount), isDebit: true, counterparty: name, isPending: pending)
    }

    @discardableResult
    private func pendingExpense(_ id: String, _ amount: String, _ date: Date, _ name: String) -> Expense {
        let expense = Expense(amount: d(amount), date: date, note: name, category: nil)
        expense.externalID = Expense.pendingPrefix + id
        expense.source = "bank"
        expense.needsReview = true
        context.insert(expense)
        return expense
    }

    private var expenses: [Expense] { (try? context.fetch(FetchDescriptor<Expense>())) ?? [] }

    /// A pending expense as 1.8.1 stores it: with the bank's name and account.
    @discardableResult
    private func pendingExpense(_ pending: FetchedTransaction) -> Expense {
        let expense = Expense(amount: pending.amount, date: pending.date, note: pending.counterparty, category: nil)
        expense.externalID = Expense.pendingExternalID(for: pending)
        expense.source = "bank"
        expense.needsReview = true
        context.insert(expense)
        return expense
    }

    private func tx(_ id: String, _ amount: String, _ date: Date, _ name: String, account: String,
                    pending: Bool = false) -> FetchedTransaction {
        FetchedTransaction(id: id, date: date, amount: d(amount), isDebit: true, counterparty: name,
                           accountName: account, isPending: pending)
    }

    // MARK: Stored bank details

    func testBankDetailsRoundTrip() {
        let pending = tx("abc/123+=", "12.00", day(2026, 12, 1), "Albert Heijn | 1234", account: "Revolut EUR", pending: true)
        let expense = Expense(amount: d("12"), date: pending.date, note: "Boodschappen", category: nil)
        expense.externalID = Expense.pendingExternalID(for: pending)
        XCTAssertTrue(expense.isPending)
        XCTAssertEqual(expense.pendingInfo, PendingInfo(id: "abc/123+=", name: "Albert Heijn | 1234", account: "Revolut EUR"))
    }

    func testOldFormatFrom180StillWorks() {
        let expense = Expense(amount: d("12"), date: day(2026, 12, 1), note: "Bol.com", category: nil)
        expense.externalID = Expense.pendingPrefix + "p1"
        XCTAssertEqual(expense.pendingInfo, PendingInfo(id: "p1", name: "Bol.com", account: ""))
    }

    func testRenamedExpenseStillMatchesItsBookedPayment() throws {
        let expense = pendingExpense(tx("p1", "12.00", day(2026, 12, 1), "Albert Heijn 1234", account: "ABN", pending: true))
        expense.note = "Boodschappen weekend"
        try context.save()

        let booked = tx("b1", "12.40", day(2026, 12, 2), "Albert Heijn 1234", account: "ABN")
        PendingPayments.reconcile(pending: [], booked: [booked], allAccountsFetched: true, context: context)

        XCTAssertEqual(expenses.map(\.externalID), ["b1"])
        XCTAssertEqual(expenses.first?.note, "Boodschappen weekend")  // your name stays
    }

    func testPaymentFromAnotherAccountIsNotTakenOver() throws {
        pendingExpense(tx("p1", "25.00", day(2026, 12, 1), "Shell", account: "Revolut", pending: true))
        try context.save()

        let otherAccount = tx("b1", "25.00", day(2026, 12, 2), "Shell", account: "ABN")
        let took = PendingPayments.reconcile(pending: [], booked: [otherAccount], allAccountsFetched: false, context: context)

        XCTAssertTrue(took.isEmpty)
        XCTAssertEqual(expenses.first?.isPending, true)
    }

    func testStillPendingIsFoundByItsBankID() throws {
        pendingExpense(tx("p1", "12.00", day(2026, 12, 1), "Bol.com", account: "ABN", pending: true))
        try context.save()

        let stillPending = tx("p1", "12.50", day(2026, 12, 1), "Bol.com", account: "ABN", pending: true)
        PendingPayments.reconcile(pending: [stillPending], booked: [], allAccountsFetched: true, context: context)

        XCTAssertEqual(expenses.count, 1)
        XCTAssertEqual(expenses.first?.money, d("12.50"))
    }

    // MARK: Matching

    func testSameMerchantSlightlyDifferentAmountLaterIsTheSamePayment() {
        let pending = tx("p1", "12.00", day(2026, 12, 1), "Albert Heijn 1234", pending: true)
        XCTAssertTrue(PendingPayments.isSamePayment(pending, tx("b1", "12.40", day(2026, 12, 3), "Albert Heijn 1234")))
    }

    func testDifferentNameNeedsTheExactAmount() {
        let pending = tx("p1", "23.95", day(2026, 12, 1), "AMZN Mktp", pending: true)
        XCTAssertTrue(PendingPayments.isSamePayment(pending, tx("b1", "23.95", day(2026, 12, 2), "Amazon EU")))
        XCTAssertFalse(PendingPayments.isSamePayment(pending, tx("b2", "23.90", day(2026, 12, 2), "Amazon EU")))
    }

    func testTooLateOrTooDifferentIsAnotherPayment() {
        let pending = tx("p1", "50.00", day(2026, 12, 1), "Shell", pending: true)
        XCTAssertFalse(PendingPayments.isSamePayment(pending, tx("b1", "50.00", day(2026, 12, 20), "Shell")))
        XCTAssertFalse(PendingPayments.isSamePayment(pending, tx("b2", "80.00", day(2026, 12, 2), "Shell")))
    }

    // MARK: Reconciling

    func testBookedPaymentTakesOverThePendingExpense() throws {
        let groceries = BudgetCategory(name: "Groceries", icon: "cart", colorName: "green", budget: 0, sortOrder: 0)
        context.insert(groceries)
        let expense = pendingExpense("p1", "12.00", day(2026, 12, 1), "Albert Heijn")
        expense.category = groceries
        expense.needsReview = false
        try context.save()

        let booked = tx("b1", "12.40", day(2026, 12, 2), "Albert Heijn")
        let took = PendingPayments.reconcile(pending: [], booked: [booked], allAccountsFetched: true, context: context)

        XCTAssertEqual(took, ["b1"])
        XCTAssertEqual(expenses.count, 1)
        let result = try XCTUnwrap(expenses.first)
        XCTAssertFalse(result.isPending)
        XCTAssertEqual(result.externalID, "b1")
        XCTAssertEqual(result.money, d("12.40"))
        XCTAssertEqual(result.category?.name, "Groceries")  // your category stays
        XCTAssertFalse(result.needsReview)                  // and so does your check
    }

    func testStillPendingFollowsTheBankAmount() throws {
        pendingExpense("p1", "12.00", day(2026, 12, 1), "Bol.com")
        try context.save()

        let stillPending = tx("p1", "12.50", day(2026, 12, 1), "Bol.com", pending: true)
        PendingPayments.reconcile(pending: [stillPending], booked: [], allAccountsFetched: true, context: context)

        XCTAssertEqual(expenses.first?.money, d("12.50"))
        XCTAssertEqual(expenses.first?.isPending, true)
    }

    func testCancelledPaymentIsRemoved() throws {
        pendingExpense("p1", "30.00", day(2026, 12, 1), "Hotel")
        try context.save()

        PendingPayments.reconcile(pending: [], booked: [], allAccountsFetched: true, context: context)

        XCTAssertTrue(expenses.isEmpty)
    }

    func testNothingIsRemovedWhenAnAccountDidNotSync() throws {
        pendingExpense("p1", "30.00", day(2026, 12, 1), "Hotel")
        try context.save()

        PendingPayments.reconcile(pending: [], booked: [], allAccountsFetched: false, context: context)

        XCTAssertEqual(expenses.count, 1)
    }

    func testABookedPaymentAlreadyImportedIsNotTakenTwice() throws {
        pendingExpense("p1", "9.99", day(2026, 12, 1), "Spotify")
        let imported = Expense(amount: d("9.99"), date: day(2026, 12, 2), note: "Spotify", category: nil)
        imported.externalID = "b1"
        imported.source = "bank"
        context.insert(imported)
        try context.save()

        let booked = tx("b1", "9.99", day(2026, 12, 2), "Spotify")
        PendingPayments.reconcile(pending: [], booked: [booked], allAccountsFetched: true, context: context)

        // b1 was already an expense, so the pending one had no booked payment left: it's removed.
        XCTAssertEqual(expenses.map(\.externalID), ["b1"])
    }

    // MARK: New pending payments

    func testPendingWithItsBookedVersionInTheSameFetchIsSkipped() throws {
        let pending = tx("p1", "4.50", day(2026, 12, 1), "Starbucks", pending: true)
        let booked = tx("b1", "4.50", day(2026, 12, 1), "Starbucks")
        let other = tx("p2", "15.00", day(2026, 12, 1), "Jumbo", pending: true)

        let result = PendingPayments.newCandidates(pending: [pending, other], booked: [booked], context: context)

        XCTAssertEqual(result.map(\.id), ["p2"])
    }

    /// € 3.27 at a supermarket where you spent € 2.99 yesterday: two payments, not one.
    func testSmallPaymentAtAShopYouJustVisitedIsNotSkipped() {
        let pending = tx("p1", "3.27", day(2026, 12, 25), "Albert Heijn", pending: true)
        let yesterday = tx("b1", "2.99", day(2026, 12, 24), "Albert Heijn")
        let sameDay = tx("b2", "3.80", day(2026, 12, 25), "Albert Heijn")
        let sameAmountYesterday = tx("b3", "3.27", day(2026, 12, 24), "Albert Heijn")

        let result = PendingPayments.newCandidates(pending: [pending], booked: [yesterday, sameDay, sameAmountYesterday],
                                                   context: context)

        XCTAssertEqual(result.map(\.id), ["p1"])
    }

    func testOneBookedPaymentStandsForOnePendingPayment() {
        let first = tx("p1", "3.27", day(2026, 12, 25), "Albert Heijn", pending: true)
        let second = tx("p2", "3.27", day(2026, 12, 25), "Albert Heijn", pending: true)
        let booked = tx("b1", "3.27", day(2026, 12, 25), "Albert Heijn")

        let result = PendingPayments.newCandidates(pending: [first, second], booked: [booked], context: context)

        XCTAssertEqual(result.map(\.id), ["p2"])
    }

    func testNewBankIDKeepsYourCategory() throws {
        let groceries = BudgetCategory(name: "Groceries", icon: "cart", colorName: "green", budget: 0, sortOrder: 0)
        context.insert(groceries)
        let expense = pendingExpense(tx("p1", "3.27", day(2026, 12, 25), "Albert Heijn", account: "Revolut", pending: true))
        expense.category = groceries
        expense.needsReview = false
        try context.save()

        let sameWithNewID = tx("p9", "3.27", day(2026, 12, 25), "Albert Heijn", account: "Revolut", pending: true)
        PendingPayments.reconcile(pending: [sameWithNewID], booked: [], allAccountsFetched: true, context: context)

        XCTAssertEqual(expenses.count, 1)
        XCTAssertEqual(expenses.first?.pendingInfo?.id, "p9")
        XCTAssertEqual(expenses.first?.category?.name, "Groceries")
        XCTAssertEqual(expenses.first?.needsReview, false)
    }

    func testPendingPaymentWithoutADateIsFromToday() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func transaction(_ status: String) throws -> FetchedTransaction? {
            let json = """
            {"status": "\(status)", "credit_debit_indicator": "DBIT", "creditor": {"name": "Albert Heijn"},
             "transaction_amount": {"amount": "3.27", "currency": "EUR"}}
            """
            let account = BankAccountLink(uid: "a", iban: "", name: "Current", currency: "EUR")
            return FetchedTransaction(try decoder.decode(BankTransaction.self, from: Data(json.utf8)), account: account)
        }
        let pending = try XCTUnwrap(transaction("PDNG"))
        XCTAssertTrue(pending.isPending)
        XCTAssertTrue(Calendar.current.isDateInToday(pending.date))
        XCTAssertNil(try transaction("BOOK"))
    }

    func testReportSaysWhatHappened() throws {
        let known = pendingExpense(tx("p1", "3.27", day(2026, 12, 25), "Albert Heijn", account: "Revolut", pending: true))
        known.needsReview = true
        context.insert(FixedCostTemplate(name: "Vattenfall", amount: 100, frequency: .monthly, mode: .whenDue,
                                         anchorDate: day(2026, 12, 1), isSavings: false, sortOrder: 0))
        try context.save()
        let report = BankReport()
        report.update(transactions: [
            tx("p1", "3.27", day(2026, 12, 25), "Albert Heijn", pending: true),
            tx("b1", "100", day(2026, 12, 24), "Vattenfall"),
            tx("b2", "50", day(2026, 12, 24), "Geldautomaat Utrecht"),
        ], ownIBANs: [], plannedIDs: [], withdrawalIDs: ["b2"], context: context)

        XCTAssertEqual(report.lines.map(\.outcome), [.toCheck, .fixedCost, .cash])
    }

    func testPendingPlannedPaymentIsSkipped() throws {
        context.insert(PlannedPayment(name: "Creditcard", amount: d("250"), date: day(2026, 12, 2)))
        try context.save()
        let pending = tx("p1", "250.00", day(2026, 12, 2), "Creditcard", pending: true)

        XCTAssertTrue(PendingPayments.newCandidates(pending: [pending], booked: [], context: context).isEmpty)
    }
}
