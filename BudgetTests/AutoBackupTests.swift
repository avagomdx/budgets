import XCTest
import SwiftData
@testable import Budget

@MainActor
final class AutoBackupTests: XCTestCase {
    private func expense(_ amount: String, _ date: Date, _ note: String) -> ExpenseBackup {
        ExpenseBackup(amount: d(amount), date: date, note: note, createdAt: date, categoryID: "c1",
                      externalID: nil, source: nil, needsReview: false, paymentMethod: nil)
    }

    private func sample() -> BackupFile {
        let period1 = PeriodBackup(startDate: TestDates.day(2025, 12, 24), endDate: TestDates.day(2026, 1, 23),
                                   isCheckedIn: true, incomes: [], fixedCosts: [], budgets: [])
        let period2 = PeriodBackup(startDate: TestDates.day(2026, 1, 23), endDate: TestDates.day(2026, 2, 24),
                                   isCheckedIn: false, incomes: [], fixedCosts: [], budgets: [])
        return BackupFile(version: 1, createdAt: TestDates.day(2026, 2, 1),
                          payday: PaydayBackup(day: 24, saturday: "before", sunday: "before"),
                          categories: [CategoryBackup(id: "c1", name: "Groceries", icon: "cart", colorName: "green",
                                                      budget: d("300"), carryOver: false, sortOrder: 0)],
                          incomeSources: [], fixedCostTemplates: [],
                          periods: [period2, period1],
                          expenses: [expense("12.50", TestDates.day(2026, 1, 15), "Bakery"),
                                     expense("40.10", TestDates.day(2025, 12, 15), "Supermarket"),
                                     expense("3.99", TestDates.day(2026, 1, 16), "Coffee")],
                          rules: [], goals: [], plannedPayments: [], cash: nil, shopTypes: ["5411": "ask"])
    }

    func testSplitsIntoCorePeriodsPerYearAndExpensesPerMonth() throws {
        let parts = try BackupParts.encode(sample())
        XCTAssertEqual(Set(parts.keys), ["core.json", "periods-2025.json", "periods-2026.json",
                                         "expenses-2025-12.json", "expenses-2026-01.json"])
        XCTAssertTrue(parts.keys.allSatisfy(BackupParts.isPartName))
        XCTAssertFalse(BackupParts.isPartName("manifest.json"))
    }

    func testPartsGoBackTogether() throws {
        let original = sample()
        let parts = try BackupParts.encode(original)
        let manifest = BackupParts.manifest(for: parts, createdAt: original.createdAt)
        let restored = try BackupParts.assemble(manifest: manifest) { name in
            try XCTUnwrap(parts[name])
        }
        XCTAssertEqual(restored.createdAt, original.createdAt)
        XCTAssertEqual(restored.categories.map(\.name), ["Groceries"])
        XCTAssertEqual(restored.periods.map(\.startDate), [TestDates.day(2025, 12, 24), TestDates.day(2026, 1, 23)])
        XCTAssertEqual(restored.expenses.map(\.note), ["Supermarket", "Bakery", "Coffee"])
        XCTAssertEqual(restored.expenses.map(\.amount), [d("40.10"), d("12.50"), d("3.99")])
        XCTAssertEqual(restored.shopTypes, ["5411": "ask"])
        XCTAssertEqual(restored.payday.day, 24)
    }

    func testOnlyTheChangedMonthIsWritten() throws {
        let before = sample()
        let current = BackupParts.manifest(for: try BackupParts.encode(before), createdAt: .now).parts

        // Nothing changed (only the time the backup was made): nothing to write.
        var same = before
        same.createdAt = .now
        let unchanged = BackupParts.changes(parts: try BackupParts.encode(same), current: current)
        XCTAssertEqual(unchanged.write, [])
        XCTAssertEqual(unchanged.remove, [])

        // One payment in January changed: only January is written.
        var edited = before
        edited.expenses[0].amount = d("13.00")
        let one = BackupParts.changes(parts: try BackupParts.encode(edited), current: current)
        XCTAssertEqual(one.write, ["expenses-2026-01.json"])
        XCTAssertEqual(one.remove, [])

        // The only December payment deleted: December's file is removed.
        var deleted = before
        deleted.expenses.remove(at: 1)
        let gone = BackupParts.changes(parts: try BackupParts.encode(deleted), current: current)
        XCTAssertEqual(gone.write, [])
        XCTAssertEqual(gone.remove, ["expenses-2025-12.json"])

        // A category renamed: only the core is written.
        var renamed = before
        renamed.categories[0].name = "Food"
        XCTAssertEqual(BackupParts.changes(parts: try BackupParts.encode(renamed), current: current).write,
                       ["core.json"])
    }

    func testEmptyFolderGetsEverything() throws {
        let parts = try BackupParts.encode(sample())
        XCTAssertEqual(BackupParts.changes(parts: parts, current: [:]).write, parts.keys.sorted())
    }

    func testBackupOfTheSameDataIsTheSameEveryTime() throws {
        let context = try makeTestContext()
        let category = BudgetCategory(name: "Groceries", icon: "cart", colorName: "green", budget: d("250"), sortOrder: 0)
        context.insert(category)
        context.insert(Expense(amount: d("9.95"), date: TestDates.day(2026, 3, 10), note: "Market", category: category))
        try context.save()

        let first = try BackupParts.encode(BackupManager.makeBackup(context: context, stableIDs: true))
        let second = try BackupParts.encode(BackupManager.makeBackup(context: context, stableIDs: true))
        XCTAssertEqual(first, second)

        // And it restores with the payment in its category.
        let manifest = BackupParts.manifest(for: first, createdAt: .now)
        let backup = try BackupParts.assemble(manifest: manifest) { try XCTUnwrap(first[$0]) }
        XCTAssertEqual(backup.expenses.first?.categoryID, backup.categories.first?.id)
    }
}
