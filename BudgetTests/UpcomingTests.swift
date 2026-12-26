import XCTest
import SwiftData
@testable import Budget

/// Looking ahead: repeating payments, expected income, the line until payday, accounts and loans.
@MainActor
final class UpcomingTests: XCTestCase {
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

    private func planned(_ amount: String, _ date: Date, _ rule: RepeatRule) -> PlannedPayment {
        let payment = PlannedPayment(name: "Credit card", amount: d(amount), date: date)
        payment.repeats = rule
        payment.seriesKey = "series"
        payment.repeatDay = Calendar.current.component(.day, from: date)
        context.insert(payment)
        return payment
    }

    private func all() -> [PlannedPayment] {
        ((try? context.fetch(FetchDescriptor<PlannedPayment>(sortBy: [SortDescriptor(\.date)]))) ?? [])
    }

    // MARK: Repeating

    func testTheEndOfTheMonthStaysTheEnd() {
        let february = RepeatRule.monthly.next(after: day(2026, 1, 31), day: 31)!
        XCTAssertEqual(Calendar.current.dateComponents([.month, .day], from: february), DateComponents(month: 2, day: 28))
        let march = RepeatRule.monthly.next(after: february, day: 31)!
        XCTAssertEqual(Calendar.current.component(.day, from: march), 31)
        XCTAssertNil(RepeatRule.never.next(after: february, day: 1))
    }

    func testRepeatingPaymentsAreMadeAheadOnce() {
        _ = period(day(2026, 6, 1), day(2026, 8, 1))
        _ = planned("200", day(2026, 6, 20), .monthly)
        for _ in 0..<2 { PlannedRepeat.extend(context: context, now: day(2026, 6, 10)) }
        XCTAssertEqual(all().map { Calendar.current.component(.month, from: $0.date) }, [6, 7])
        XCTAssertEqual(all().map(\.money), [200, 200])
    }

    func testSkippingTheLastOneKeepsTheSeriesGoing() {
        _ = period(day(2026, 6, 1), day(2026, 7, 1))
        let payment = planned("200", day(2026, 6, 20), .monthly)
        PlannedRepeat.skip(payment, context: context)
        XCTAssertEqual(Calendar.current.component(.month, from: all()[0].date), 7)
    }

    func testStoppingKeepsWhatWasPaid() {
        let first = planned("200", day(2026, 5, 20), .monthly)
        first.isPaid = true
        let second = planned("200", day(2026, 6, 20), .monthly)
        _ = planned("200", day(2026, 7, 20), .monthly)
        PlannedRepeat.stop(at: second, context: context)
        XCTAssertEqual(all().count, 1)
        XCTAssertEqual(all()[0].repeats, .never)
    }

    // MARK: Expected income

    func testExpectedIncomeMovesToItsPeriod() throws {
        context.insert(ExpectedIncome(name: "Holiday pay", amount: d("1500"), date: day(2026, 5, 20), repeatsYearly: true))
        ExpectedIncomes.place(context: context)
        XCTAssertEqual(try context.fetch(FetchDescriptor<IncomeEntry>()).count, 0)

        let may = period(day(2026, 5, 1), day(2026, 6, 1))
        for _ in 0..<2 { ExpectedIncomes.place(context: context) }

        XCTAssertEqual((may.incomes ?? []).map(\.money), [d("1500")])
        XCTAssertTrue(may.incomes?.first?.isExtra == true)
        let left = try context.fetch(FetchDescriptor<ExpectedIncome>())
        XCTAssertEqual(left.map { Calendar.current.component(.year, from: $0.date) }, [2027])
    }

    // MARK: Until payday

    func testTheLineEndsAtWhatIsLeft() {
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        let rent = FixedCostTemplate(name: "Rent", amount: d("900"), frequency: .monthly, mode: .whenDue,
                                     anchorDate: day(2026, 1, 25), isSavings: false, sortOrder: 0)
        let gym = FixedCostTemplate(name: "Gym", amount: d("10"), frequency: .weekly, mode: .whenDue,
                                    anchorDate: day(2026, 6, 1), isSavings: false, sortOrder: 1)
        for (template, amount) in [(rent, "900"), (gym, "50")] {
            context.insert(template)
            let cost = PeriodFixedCost(name: template.name, amount: d(amount), isSavings: false, sortOrder: 0,
                                       templateKey: template.key, detail: "")
            context.insert(cost)
            cost.period = june
        }
        let payment = planned("120", day(2026, 6, 18), .never)
        let now = day(2026, 6, 15)

        let events = Timeline.events(in: june, planned: [payment], templates: [rent, gym], hasBank: false, now: now)
        let gymLeft = FixedCostStatus.stillToPay(june.fixedCosts!.first { $0.name == "Gym" }!, templates: [rent, gym],
                                                 hasBank: false, now: now)
        XCTAssertEqual(events.reduce(Decimal(0)) { $0 + $1.amount }, -(900 + 120 + gymLeft))
        // The same day of the month as its anchor, in the time zone of the device.
        XCTAssertEqual(events.last { $0.name == "Rent" }.map { Calendar.current.component(.day, from: $0.date) },
                       Calendar.current.component(.day, from: rent.anchorDate))

        let days = Timeline.days(start: 2000, events: events, dailySpending: d("160"), until: june.lastDay, now: now)
        XCTAssertEqual(days.count, 16)
        XCTAssertEqual(days.last?.balance, 2000 - 900 - 120 - gymLeft - 160)
    }

    func testCalendarLooksPastYourPeriods() {
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        let rent = FixedCostTemplate(name: "Rent", amount: d("900"), frequency: .monthly, mode: .whenDue,
                                     anchorDate: day(2026, 1, 25), isSavings: false, sortOrder: 0)
        context.insert(rent)
        let card = planned("120", day(2026, 6, 18), .monthly)
        let pay = ExpectedIncome(name: "Tax", amount: 80, date: day(2026, 9, 3), repeatsYearly: false)
        context.insert(pay)
        let events = Timeline.calendarEvents(from: day(2026, 9, 1), to: day(2026, 10, 1), periods: [june], planned: [card],
                                             templates: [rent], expected: [pay], hasBank: false)
        XCTAssertEqual(Set(events.filter { $0.kind != .payday }.map(\.name)), ["Rent", "Credit card", "Tax"])
        XCTAssertTrue(events.contains { $0.kind == .payday })
    }

    // MARK: Can I afford it?

    func testVerdict() {
        XCTAssertEqual(AffordView.Verdict.make(price: 50, withBudgets: 60, free: 300), .yes)
        XCTAssertEqual(AffordView.Verdict.make(price: 100, withBudgets: 60, free: 300), .tight)
        XCTAssertEqual(AffordView.Verdict.make(price: 301, withBudgets: 60, free: 300), .no)
    }

    // MARK: Accounts

    func testTooLittleOnTheAccountTheRentIsTakenFrom() {
        let june = period(day(2026, 6, 1), day(2026, 7, 1))
        let rent = FixedCostTemplate(name: "Rent", amount: d("900"), frequency: .monthly, mode: .whenDue,
                                     anchorDate: day(2026, 1, 25), isSavings: false, sortOrder: 0)
        rent.addBankKey("housing company")
        context.insert(rent)
        let cost = PeriodFixedCost(name: "Rent", amount: d("900"), isSavings: false, sortOrder: 0, templateKey: rent.key, detail: "")
        context.insert(cost)
        cost.period = june
        let bank = BankConnection(sessionID: "s", bankName: "Bank", bankCountry: "NL", validUntil: .now.addingTimeInterval(9_000_000))
        context.insert(bank)
        for name in ["Main", "Spare"] {
            let account = BankAccountLink(uid: name, iban: "", name: name, currency: "EUR")
            context.insert(account)
            account.connection = bank
        }
        let main = bank.accounts?.first { $0.uid == "Main" }?.displayName ?? ""
        let history = [HistoryPayment(id: "1", date: day(2026, 5, 25), amount: 900, name: "Housing Company", details: "",
                                      account: main, mcc: "")]
        func found(_ balance: Decimal) -> [AccountCheck.Shortfall] {
            AccountCheck.shortfalls(period: june, templates: [rent], connections: [bank],
                                    balances: ["Main": balance, "Spare": 5000], history: history, now: day(2026, 6, 15))
        }
        XCTAssertEqual(found(850).map(\.short), [50])
        XCTAssertEqual(found(850).first?.costName, "Rent")
        XCTAssertTrue(found(900).isEmpty)
    }

    // MARK: Loans

    func testLoanWithoutInterest() {
        let spec = FixedCostSpec(amount: 100, frequency: .monthly, mode: .whenDue, anchorDate: day(2026, 1, 10))
        let state = LoanState.make(owed: 350, on: day(2026, 1, 10), yearlyRate: 0, spec: spec, now: day(2026, 3, 1))
        XCTAssertEqual(state?.left, 250)
        XCTAssertEqual(state?.end.map { Calendar.current.component(.month, from: $0) }, 5)
    }

    func testInterestTakesLonger() {
        let spec = FixedCostSpec(amount: 100, frequency: .monthly, mode: .whenDue, anchorDate: day(2026, 1, 10))
        let state = LoanState.make(owed: 1000, on: day(2026, 1, 10), yearlyRate: 12, spec: spec, now: day(2026, 2, 11))
        XCTAssertEqual(state?.left, 910)   // 1000 + 1% − 100
        XCTAssertEqual(state?.end.map { Calendar.current.dateComponents([.year, .month], from: $0) }, DateComponents(year: 2026, month: 12))
        XCTAssertNil(LoanState.make(owed: 100_000, on: day(2026, 1, 10), yearlyRate: 12, spec: spec)?.end)
    }

    func testRepeatsAndLoansAreInTheBackup() throws {
        let payment = planned("200", day(2026, 6, 20), .quarterly)
        payment.repeatDay = 31
        let loan = FixedCostTemplate(name: "Car", amount: 100, frequency: .monthly, mode: .whenDue,
                                     anchorDate: day(2026, 1, 10), isSavings: false, sortOrder: 0)
        loan.loanMoney = 5000
        loan.loanDate = day(2026, 1, 1)
        loan.loanRate = d("4.5")
        context.insert(loan)
        try context.save()
        let backup = BackupManager.makeBackup(context: context)
        XCTAssertEqual(backup.plannedPayments?.first?.repeats, .quarterly)
        XCTAssertEqual(backup.plannedPayments?.first?.repeatDay, 31)
        XCTAssertEqual(backup.fixedCostTemplates.first?.loanAmount, 5000)
        XCTAssertEqual(backup.fixedCostTemplates.first?.loanRate, d("4.5"))
    }
}
