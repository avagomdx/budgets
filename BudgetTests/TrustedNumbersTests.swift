import XCTest
import SwiftData
@testable import Budget

/// The numbers on Home: money that's already spoken for, other currencies, and what's left at your pace.
@MainActor
final class TrustedNumbersTests: XCTestCase {
    private var context: ModelContext!

    override func setUp() async throws {
        context = try makeTestContext()
    }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestDates.day(y, m, d) }

    private func period(_ start: Date, _ end: Date) -> BudgetPeriod {
        let period = BudgetPeriod(startDate: start, endDate: end, isCheckedIn: true)
        context.insert(period)
        return period
    }

    @discardableResult
    private func cost(_ template: FixedCostTemplate, _ amount: String, in period: BudgetPeriod) -> PeriodFixedCost {
        let cost = PeriodFixedCost(name: template.name, amount: d(amount), isSavings: template.isSavings, sortOrder: 0,
                                   templateKey: template.key, detail: "")
        context.insert(cost)
        cost.period = period
        return cost
    }

    private func template(_ name: String, _ amount: String, _ frequency: CostFrequency, on date: Date,
                          savings: Bool = false) -> FixedCostTemplate {
        let template = FixedCostTemplate(name: name, amount: d(amount), frequency: frequency, mode: .spread,
                                         anchorDate: date, isSavings: savings, sortOrder: 0)
        context.insert(template)
        return template
    }

    // MARK: Costs you spread

    func testEarlierPartsOfAYearlyCostAreSetAside() {
        let insurance = template("Insurance", "600", .yearly, on: day(2026, 3, 10))
        let march = period(day(2026, 3, 1), day(2026, 4, 1))      // charged here: that part is used
        let april = period(day(2026, 4, 1), day(2026, 5, 1))
        let may = period(day(2026, 5, 1), day(2026, 6, 1))
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        for item in [march, april, may, june] { cost(insurance, "50", in: item) }

        let items = SetAside.costs(current: june, periods: [march, april, may, june], templates: [insurance],
                                   hasBank: false, now: day(2026, 6, 15))

        XCTAssertEqual(items.map(\.amount), [d("100")])
    }

    func testTheWholeBillCountsInThePeriodItIsCharged() {
        let insurance = template("Insurance", "600", .yearly, on: day(2025, 6, 20))
        let may = period(day(2026, 5, 1), day(2026, 6, 1))
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        cost(insurance, "50", in: may)
        let now = cost(insurance, "50", in: june)

        let before = SetAside.costs(current: june, periods: [may, june], templates: [insurance], hasBank: false,
                                    now: day(2026, 6, 15))
        XCTAssertEqual(before.map(\.amount), [d("550")])  // and the other 50 is in "Still going out"
        XCTAssertEqual(FixedCostStatus.stillToPay(now, templates: [insurance], hasBank: false, now: day(2026, 6, 15)), d("50"))

        let after = SetAside.costs(current: june, periods: [may, june], templates: [insurance], hasBank: false,
                                   now: day(2026, 6, 25))
        XCTAssertTrue(after.isEmpty)
    }

    func testPartsYouMovedAwayYourselfDontCount() {
        let insurance = template("Insurance", "600", .yearly, on: day(2026, 1, 10))
        let april = period(day(2026, 4, 1), day(2026, 5, 1))
        let may = period(day(2026, 5, 1), day(2026, 6, 1))
        cost(insurance, "50", in: april).markedPaid = true
        cost(insurance, "50", in: may)

        XCTAssertTrue(SetAside.costs(current: may, periods: [april, may], templates: [insurance], hasBank: false,
                                     now: day(2026, 5, 15)).isEmpty)
    }

    // MARK: Savings goals

    func testOnlyGoalsWithYourMoneyComeOff() {
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        let goal = SavingsGoal(name: "Bike", targetAmount: 800, deadline: nil, savedAmount: 300, linkedSavingsKey: "")
        context.insert(goal)
        func kept() -> Decimal {
            SetAside.kept(for: goal, current: june, periods: [june], templates: [], hasBank: false, now: day(2026, 6, 15))
        }
        XCTAssertEqual(kept(), 0)          // not said where it is: nothing changes by itself
        goal.place = .counted
        XCTAssertEqual(kept(), 300)
        goal.place = .elsewhere
        XCTAssertEqual(kept(), 0)
    }

    private func numbers(bank: String, out: String, budgets: String, aside: String = "0", pace: String? = nil) -> SurvivalNumbers {
        SurvivalNumbers(bank: d(bank), cash: 0, fixedStillToPay: d(out), plannedStillToPay: 0, incomeStillToCome: 0,
                        restOfBudgets: d(budgets), next: nil, nextIncome: 0, nextFixed: 0, nextPlanned: 0,
                        nextBudgets: 0, nextSpent: 0, setAside: d(aside), spentPerDay: pace.map { d($0) })
    }

    func testSetAsideComesOffWhatsLeft() {
        let result = numbers(bank: "1000", out: "300", budgets: "200", aside: "150")
        XCTAssertEqual(result.leftAtPayday(useBudgets: false), d("550"))
        XCTAssertEqual(result.leftAtPayday(useBudgets: true), d("350"))
        XCTAssertEqual(result.spendable(usesBudgets: false), d("550"))
    }

    // MARK: At your pace

    func testLeftAtYourPace() {
        let result = numbers(bank: "1000", out: "300", budgets: "200", pace: "20")
        XCTAssertEqual(result.leftAtPace(days: 11), d("500"))   // ten more days after today
        XCTAssertEqual(result.paceText(days: 11)?.contains("left"), true)
        XCTAssertEqual(result.paceText(days: 61)?.contains("short"), true)
        XCTAssertNil(numbers(bank: "1000", out: "300", budgets: "200").paceText(days: 11))
    }

    func testSiriSaysWhatHomeSays() {
        let text = numbers(bank: "1000", out: "300", budgets: "200")
            .summary(payday: day(2026, 7, 1), usesBudgets: true, days: 10)
        XCTAssertTrue(text.contains(d("500").asCurrency))
        XCTAssertTrue(text.contains(d("20").asCurrency))
        XCTAssertTrue(numbers(bank: "100", out: "300", budgets: "0")
            .summary(payday: day(2026, 7, 1), usesBudgets: false, days: 10).contains("short"))
    }

    // MARK: Other currencies

    private let table: ExchangeRates.Table = ["USD>EUR": ["2026-12-23": 0.9365, "2026-12-24": 0.935]]

    private func dollars(_ amount: String, _ date: Date, currency: String = "USD") -> FetchedTransaction {
        FetchedTransaction(id: "t", date: date, amount: d(amount), isDebit: true, counterparty: "Diner", currency: currency)
    }

    func testDollarsBecomeEuros() {
        let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 12))!
        let result = ExchangeRates.inHomeCurrency([dollars("10", noon), dollars("10", noon, currency: "EUR")],
                                                  home: "EUR", table: table)
        XCTAssertEqual(result.map(\.amount), [d("9.35"), d("10")])   // no rate in the weekend: Friday's
        XCTAssertEqual(result.map(\.originalCurrency), ["USD", ""])
        XCTAssertEqual(result[0].originalAmount, d("10"))
    }

    func testWithoutARateTheAmountStaysAndIsRepairedLater() throws {
        let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12))!
        let first = ExchangeRates.inHomeCurrency([dollars("10", noon)], home: "EUR", table: [:])
        XCTAssertEqual(first[0].amount, d("10"))
        let expense = Expense(amount: d("10"), date: noon, note: "Diner", category: nil)
        expense.externalID = "t"
        context.insert(expense)
        try context.save()

        ExchangeRates.repair(with: ExchangeRates.inHomeCurrency([dollars("10", noon)], home: "EUR", table: table), context: context)

        XCTAssertEqual(expense.money, d("9.35"))
        XCTAssertEqual(expense.originalMoney, d("10"))
        XCTAssertEqual(expense.originalCurrency, "USD")
    }

    func testHomeCurrencyFollowsYourAccounts() {
        XCTAssertEqual(ExchangeRates.home(accounts: ["EUR", "USD"], shown: "EUR"), "EUR")
        XCTAssertEqual(ExchangeRates.home(accounts: ["EUR", "EUR", "GBP"], shown: "USD"), "EUR")
        XCTAssertEqual(ExchangeRates.home(accounts: [], shown: "USD"), "USD")
    }

    // MARK: Bank access

    private func connection(_ name: String, _ until: Date, iban: String = "") -> BankConnection {
        let connection = BankConnection(sessionID: UUID().uuidString, bankName: name, bankCountry: "NL", validUntil: until)
        context.insert(connection)
        let account = BankAccountLink(uid: UUID().uuidString, iban: iban, name: "Current", currency: "EUR")
        context.insert(account)
        account.connection = connection
        return connection
    }

    func testAccessThatEndsSoon() {
        let now = day(2026, 6, 1)
        let soon = connection("First", day(2026, 6, 4))
        let fine = connection("Second", day(2026, 9, 1))
        let replaced = connection("Third", day(2026, 5, 1))
        let newer = connection("Third", day(2026, 10, 1))
        XCTAssertEqual(BankAccess.ending([soon, fine, replaced, newer], now: now).map(\.bankName), ["First"])
        XCTAssertTrue(BankAccess.text(for: soon, now: now).contains("in 3 days"))
    }

    func testConnectingAgainReplacesTheOldOne() throws {
        let old = connection("First", .now.addingTimeInterval(20 * 86_400), iban: "NL01")
        old.accounts?.first?.isEnabled = false
        let partner = connection("First", .now.addingTimeInterval(60 * 86_400), iban: "NL02")
        let new = connection("First", .now.addingTimeInterval(180 * 86_400), iban: "NL01")
        try context.save()

        BankAccess.replaceOld(with: new, context: context)

        let left = try context.fetch(FetchDescriptor<BankConnection>()).map(\.sessionID)
        XCTAssertEqual(Set(left), [partner.sessionID, new.sessionID])
        XCTAssertEqual(new.accounts?.first?.isEnabled, false)
    }

    /// The account's ID changes when you connect again; payments without a bank ID keep theirs.
    func testConnectingAgainDoesNotAddPaymentsTwice() {
        let payment = FetchedTransaction(id: "new-uid|2026-12-24|3.27||", date: day(2026, 12, 24), amount: d("3.27"),
                                         isDebit: true, counterparty: MerchantKey.namelessTitle)
        let other = FetchedTransaction(id: "bank-id-1", date: day(2026, 12, 24), amount: d("5"), isDebit: true, counterparty: "Shop")

        let result = BankLink.keepingKnownIDs([payment, other], accounts: ["new-uid", "second"],
                                              stored: ["old-uid|2026-12-24|3.27||", "bank-id-1"])
        XCTAssertEqual(result.map(\.id), ["old-uid|2026-12-24|3.27||", "bank-id-1"])

        // The same payment on another account you still have is another payment.
        let separate = BankLink.keepingKnownIDs([payment], accounts: ["new-uid", "second"],
                                                stored: ["second|2026-12-24|3.27||"])
        XCTAssertEqual(separate.map(\.id), ["new-uid|2026-12-24|3.27||"])
    }
}
