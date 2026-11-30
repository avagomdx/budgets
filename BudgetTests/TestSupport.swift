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
    return ModelContext(container)
}
