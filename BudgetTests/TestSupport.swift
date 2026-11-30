import Foundation
import SwiftData
@testable import Budget

/// Fixed calendar and dates, so tests don't depend on the simulator's region or today's date.
enum TestDates {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        return calendar
    }()

    static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}

/// An empty in-memory store with the app's schema.
@MainActor
func makeTestContext() throws -> ModelContext {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    let container = try ModelContainer(for: BudgetApp.schema, configurations: [configuration])
    // A context doesn't keep its container alive; without this the store disappears mid-test.
    TestContainers.all.append(container)
    return ModelContext(container)
}

/// An exact amount from text (a Decimal float literal like 0.1 goes through Double and isn't exact).
func d(_ text: String) -> Decimal {
    Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))!
}

@MainActor
enum TestContainers {
    static var all: [ModelContainer] = []
}
