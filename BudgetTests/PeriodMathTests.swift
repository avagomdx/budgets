import XCTest
@testable import Budget

final class PaydayRuleTests: XCTestCase {
    private let calendar = TestDates.calendar
    private let rule = PaydayRule.standard  // day 20, Saturday → Friday, Sunday → Monday
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestDates.day(y, m, d) }

    func testPaydayOnAWeekdayStaysPut() {
        XCTAssertEqual(rule.payday(year: 2026, month: 11, calendar: calendar), day(2026, 11, 20))
    }

    func testSaturdayMovesToFriday() {
        XCTAssertEqual(rule.payday(year: 2025, month: 12, calendar: calendar), day(2025, 12, 19))
    }

    func testSundayMovesToMonday() {
        XCTAssertEqual(rule.payday(year: 2026, month: 9, calendar: calendar), day(2026, 9, 21))
    }

    func testSameDayKeepsWeekendPayday() {
        let sameDay = PaydayRule(day: 20, saturday: .sameDay, sunday: .sameDay)
        XCTAssertEqual(sameDay.payday(year: 2026, month: 6, calendar: calendar), day(2026, 6, 20))
    }

    func testDayIsClampedToTheEndOfTheMonth() {
        let endOfMonth = PaydayRule(day: 31, saturday: .sameDay, sunday: .sameDay)
        XCTAssertEqual(endOfMonth.payday(year: 2026, month: 2, calendar: calendar), day(2026, 2, 28))
    }

    func testNextPaydayIsStrictlyAfter() {
        // 20 Dec 2026 is a Sunday, so the next payday is Monday 21 Dec.
        XCTAssertEqual(rule.nextPayday(after: day(2026, 11, 20), calendar: calendar), day(2026, 12, 21))
    }

    func testPeriodStartIsTheLatestPaydayOnOrBefore() {
        XCTAssertEqual(rule.periodStart(containing: day(2026, 12, 5), calendar: calendar), day(2026, 11, 20))
        // Sunday 20 Dec still belongs to the period that started on 20 Nov.
        XCTAssertEqual(rule.periodStart(containing: day(2026, 12, 20), calendar: calendar), day(2026, 11, 20))
        XCTAssertEqual(rule.periodStart(containing: day(2026, 12, 21), calendar: calendar), day(2026, 12, 21))
    }
}

final class FixedCostSpecTests: XCTestCase {
    private let calendar = TestDates.calendar
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestDates.day(y, m, d) }

    func testMonthlyIsAlwaysTheFullAmount() {
        let spec = FixedCostSpec(amount: 850, frequency: .monthly, mode: .whenDue, anchorDate: day(2026, 1, 1))
        XCTAssertEqual(spec.charge(start: day(2026, 11, 20), end: day(2026, 12, 21), calendar: calendar).amount, 850)
    }

    func testWeeklyWhenDueCountsTheWeeksInThePeriod() {
        // Mondays in 20 Nov – 20 Dec 2026: 23 Nov, 30 Nov, 7 Dec, 14 Dec. 21 Dec is the next period.
        let spec = FixedCostSpec(amount: 10, frequency: .weekly, mode: .whenDue, anchorDate: day(2026, 11, 23))
        XCTAssertEqual(spec.charge(start: day(2026, 11, 20), end: day(2026, 12, 21), calendar: calendar).amount, 40)
    }

    func testWeeklyWhenDueWithAnAnchorLongAgo() {
        let spec = FixedCostSpec(amount: 10, frequency: .weekly, mode: .whenDue, anchorDate: day(2020, 1, 6))  // a Monday
        XCTAssertEqual(spec.charge(start: day(2026, 11, 20), end: day(2026, 12, 21), calendar: calendar).amount, 40)
    }

    func testWeeklySpreadIsAveragedPerMonth() {
        let spec = FixedCostSpec(amount: 10, frequency: .weekly, mode: .spread, anchorDate: day(2026, 1, 5))
        XCTAssertEqual(spec.charge(start: day(2026, 11, 20), end: day(2026, 12, 21), calendar: calendar).amount, d("43.33"))
    }

    func testYearlyWhenDueOnlyInItsPeriod() {
        let spec = FixedCostSpec(amount: 420, frequency: .yearly, mode: .whenDue, anchorDate: day(2026, 3, 15))
        XCTAssertEqual(spec.charge(start: day(2027, 2, 20), end: day(2027, 3, 22), calendar: calendar).amount, 420)
        XCTAssertEqual(spec.charge(start: day(2026, 11, 20), end: day(2026, 12, 21), calendar: calendar).amount, 0)
    }

    func testYearlySpread() {
        let spec = FixedCostSpec(amount: 1000, frequency: .yearly, mode: .spread, anchorDate: day(2026, 3, 15))
        XCTAssertEqual(spec.charge(start: day(2026, 11, 20), end: day(2026, 12, 21), calendar: calendar).amount, d("83.33"))
    }

    func testQuarterlyWhenDue() {
        let spec = FixedCostSpec(amount: 90, frequency: .quarterly, mode: .whenDue, anchorDate: day(2026, 1, 25))
        // Due 25 Jan, 25 Apr, 25 Jul, 25 Oct, 25 Jan ...
        XCTAssertEqual(spec.charge(start: day(2026, 10, 20), end: day(2026, 11, 20), calendar: calendar).amount, 90)
        XCTAssertEqual(spec.charge(start: day(2026, 11, 20), end: day(2026, 12, 21), calendar: calendar).amount, 0)
    }
}

final class AmountParsingTests: XCTestCase {
    func testReadsCommonWaysOfTypingAnAmount() {
        XCTAssertEqual("12,50".amountValue, d("12.5"))
        XCTAssertEqual("12.5".amountValue, d("12.5"))
        XCTAssertEqual("€ 12".amountValue, 12)
        XCTAssertEqual("1.500".amountValue, 1500)
        XCTAssertEqual("1.234,56".amountValue, d("1234.56"))
        XCTAssertEqual("1,234.56".amountValue, d("1234.56"))
        XCTAssertEqual("0,1".amountValue, d("0.1"))
    }

    func testRejectsEmptyOrInvalidInput() {
        XCTAssertNil("".amountValue)
        XCTAssertNil("abc".amountValue)
        XCTAssertNil("0".parsedAmount)
        XCTAssertEqual("  ".parsedNonNegativeAmount, 0)
    }
}

final class DecimalMoneyTests: XCTestCase {
    func testStoredDoublesAreReadAsExactCents() {
        XCTAssertEqual(Decimal(money: 0.1), d("0.1"))
        XCTAssertEqual(Decimal(money: 0.1 + 0.2), d("0.3"))
        XCTAssertEqual(Decimal(money: 1234.5649), d("1234.56"))
        XCTAssertEqual(Decimal(money: 0.125), d("0.13"))  // exactly half: away from zero
        XCTAssertEqual(Decimal(money: -0.125), d("-0.13"))
        XCTAssertEqual(Decimal(money: .nan), 0)
    }

    func testRoundTripThroughStorageKeepsTheAmount() {
        for text in ["0.01", "0.1", "19.99", "1234.56", "99999.99", "-42.42"] {
            let amount = d(text)
            XCTAssertEqual(Decimal(money: amount.double), amount, text)
        }
    }

    func testFractionForProgressBars() {
        XCTAssertEqual(d("50").fraction(of: 200), 0.25, accuracy: 0.0000001)
        XCTAssertEqual(d("50").fraction(of: 0), 0)
    }

    func testTrailingDecimalsAreRoundedWhenTyped() {
        XCTAssertEqual("12,345".amountValue, d("12345"))  // three digits: thousands separator
        XCTAssertEqual("12,3456".amountValue, d("12.35"))
    }
}

final class ChargeDateTests: XCTestCase {
    private let calendar = TestDates.calendar
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestDates.day(y, m, d) }

    func testMonthlyOnTheSameDayEveryMonth() {
        let spec = FixedCostSpec(amount: 850, frequency: .monthly, mode: .whenDue, anchorDate: day(2025, 3, 1))
        XCTAssertEqual(spec.chargeDates(from: day(2026, 11, 20), to: day(2027, 1, 15), calendar: calendar),
                       [day(2026, 12, 1), day(2027, 1, 1)])
    }

    func testMonthlyOnThe31stUsesTheLastDayOfShortMonths() {
        let spec = FixedCostSpec(amount: 10, frequency: .monthly, mode: .whenDue, anchorDate: day(2026, 1, 31))
        XCTAssertEqual(spec.chargeDates(from: day(2026, 2, 1), to: day(2026, 4, 1), calendar: calendar),
                       [day(2026, 2, 28), day(2026, 3, 31)])
    }

    func testWeekly() {
        let spec = FixedCostSpec(amount: 10, frequency: .weekly, mode: .whenDue, anchorDate: day(2020, 1, 6))
        XCTAssertEqual(spec.chargeDates(from: day(2026, 11, 20), to: day(2026, 12, 8), calendar: calendar),
                       [day(2026, 11, 23), day(2026, 11, 30), day(2026, 12, 7)])
    }

    func testTodayCountsAndTheEndDoesNot() {
        let spec = FixedCostSpec(amount: 10, frequency: .monthly, mode: .whenDue, anchorDate: day(2026, 1, 20))
        XCTAssertEqual(spec.chargeDates(from: day(2026, 11, 20), to: day(2026, 12, 20), calendar: calendar),
                       [day(2026, 11, 20)])
    }

    func testYearlyAndQuarterlyEvenWhenSpread() {
        let yearly = FixedCostSpec(amount: 600, frequency: .yearly, mode: .spread, anchorDate: day(2024, 12, 5))
        XCTAssertEqual(yearly.chargeDates(from: day(2026, 11, 20), to: day(2027, 1, 1), calendar: calendar),
                       [day(2026, 12, 5)])
        let quarterly = FixedCostSpec(amount: 90, frequency: .quarterly, mode: .whenDue, anchorDate: day(2026, 1, 25))
        XCTAssertEqual(quarterly.chargeDates(from: day(2026, 11, 20), to: day(2027, 5, 1), calendar: calendar),
                       [day(2027, 1, 25), day(2027, 4, 25)])
    }

    func testAnchorInTheFuture() {
        let spec = FixedCostSpec(amount: 10, frequency: .monthly, mode: .whenDue, anchorDate: day(2027, 3, 10))
        XCTAssertEqual(spec.chargeDates(from: day(2026, 11, 20), to: day(2027, 1, 1), calendar: calendar),
                       [day(2026, 12, 10)])
    }
}

final class BankSetupCheckTests: XCTestCase {
    func testExplainsARejectedKey() {
        XCTAssertTrue(BankSetupCheck.explain(.http(401, "")).contains("doesn't accept this key"))
        XCTAssertTrue(BankSetupCheck.explain(.missingAppID).contains("application ID"))
    }
}

final class BankPresenceTests: XCTestCase {
    func testOnlyPlainIPAddressesAreAccepted() {
        XCTAssertTrue(BankPresence.isIPAddress("84.241.12.7"))
        XCTAssertTrue(BankPresence.isIPAddress("2a02:a46c:5e1f:1:20c4:3d3b:9b8a:1f5e"))
        XCTAssertFalse(BankPresence.isIPAddress("256.1.1.1"))
        XCTAssertFalse(BankPresence.isIPAddress("1.2.3"))
        XCTAssertFalse(BankPresence.isIPAddress("<html>"))
        XCTAssertFalse(BankPresence.isIPAddress(""))
    }
}

final class AppUpdatesTests: XCTestCase {
    func testVersionOrder() {
        XCTAssertTrue(AppUpdates.isNewer("1.8.2", than: "1.8.1"))
        XCTAssertTrue(AppUpdates.isNewer("1.10.0", than: "1.9.3"))
        XCTAssertTrue(AppUpdates.isNewer("2.0", than: "1.99.99"))
        XCTAssertFalse(AppUpdates.isNewer("1.8", than: "1.8.0"))
        XCTAssertFalse(AppUpdates.isNewer("1.8.0", than: "1.8.0"))
        XCTAssertFalse(AppUpdates.isNewer("1.7.9", than: "1.8.0"))
    }

    func testReadsTheNewestVersionFromTheSource() throws {
        let json = """
        {"apps": [
          {"bundleIdentifier": "other.app", "versions": [{"version": "9.9.9"}]},
          {"bundleIdentifier": "com.anthony.budget", "versions": [
            {"version": "1.8.1", "localizedDescription": "Older"},
            {"version": "1.9.0", "localizedDescription": "Newest"},
            {"version": "1.8.0"}
          ]}
        ]}
        """
        let latest = try XCTUnwrap(AppUpdates.latest(in: Data(json.utf8)))
        XCTAssertEqual(latest, AppUpdates.Available(version: "1.9.0", notes: "Newest"))
    }

    func testBrokenSourceGivesNothing() {
        XCTAssertNil(AppUpdates.latest(in: Data("not json".utf8)))
    }
}

final class MoneyTotalTests: XCTestCase {
    func testOnlyCurrentAccountsCount() {
        // "old" is from a connection that was replaced: its remembered balance must not count.
        let balances: [String: Decimal] = ["abn": d("284.70"), "rev1": d("0.43"), "rev2": 0, "old": d("159.02")]
        let total = Money.total(balances: balances, counted: ["abn", "rev1", "rev2"], excluded: [])
        XCTAssertEqual(total, d("285.13"))
    }

    func testSwitchedOffAccountsDontCount() {
        let balances: [String: Decimal] = ["abn": d("100"), "savings": d("5000")]
        XCTAssertEqual(Money.total(balances: balances, counted: ["abn", "savings"], excluded: ["savings"]), d("100"))
    }

    func testNoBalanceYetIsUnknown() {
        XCTAssertNil(Money.total(balances: ["old": d("10")], counted: ["abn"], excluded: []))
    }
}
