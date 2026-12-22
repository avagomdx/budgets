import Foundation
import SwiftData

// MARK: - A payment in more than one category

/// The part of a payment that belongs to another category than its main one. What's left of the
/// amount stays in the payment's own category, so the parts always add up to what you paid.
@Model
final class ExpensePart {
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    var sortOrder: Int = 0
    var category: BudgetCategory?
    var expense: Expense?

    init(amount: Decimal, sortOrder: Int) {
        self.amount = amount.double
        self.sortOrder = sortOrder
    }
}

/// What a payment really costs you per category, after its parts and what others paid back.
enum ShareMath {
    /// `main` is for the payment's own category, `parts` for the others (same order as given).
    /// What people paid back comes off the main category first, then off the other parts. More
    /// back than you paid makes the main category negative (you gained on it).
    static func shares(total: Decimal, parts: [Decimal], repaid: Decimal) -> (main: Decimal, parts: [Decimal]) {
        // The amount can change after splitting (a pending payment that's booked): never more than the total.
        var room = max(0, total)
        var result: [Decimal] = []
        for part in parts {
            let value = min(max(0, part), room)
            result.append(value)
            room -= value
        }
        var main = total - result.reduce(0, +)
        var back = repaid
        let fromMain = min(back, max(0, main))
        main -= fromMain
        back -= fromMain
        for index in result.indices where back > 0 {
            let off = min(back, result[index])
            result[index] -= off
            back -= off
        }
        return (main - back, result)
    }

    /// What each person pays: the amount over everyone who takes part, rounded up to a cent
    /// (so you don't end up short). Nil when nobody else takes part.
    static func perPerson(total: Decimal, others: Int, includesMe: Bool) -> Decimal? {
        guard others > 0, total > 0 else { return nil }
        return (total / Decimal(others + (includesMe ? 1 : 0))).rounded(scale: 2, mode: .up)
    }
}

extension Expense {
    struct Share {
        let category: BudgetCategory?
        let amount: Decimal
    }

    var sortedParts: [ExpensePart] {
        hasParts ? (parts ?? []).sorted { $0.sortOrder < $1.sortOrder } : []
    }

    /// What it costs you: what you paid minus what others paid back.
    var netMoney: Decimal { money - repaidMoney }

    /// What it costs you per category (the main one first).
    var shares: [Share] {
        guard hasParts else { return [Share(category: category, amount: netMoney)] }
        let parts = sortedParts
        let split = ShareMath.shares(total: money, parts: parts.map(\.money), repaid: repaidMoney)
        return [Share(category: category, amount: split.main)]
            + zip(parts, split.parts).map { Share(category: $0.category, amount: $1) }
    }

    /// What it costs you in one category; nil when no part of it is in that category.
    func share(in category: BudgetCategory) -> Decimal? {
        let id = category.persistentModelID
        guard hasParts else {
            return self.category?.persistentModelID == id ? netMoney : nil
        }
        let matching = shares.filter { $0.category?.persistentModelID == id }
        return matching.isEmpty ? nil : matching.reduce(0) { $0 + $1.amount }
    }

    /// "Groceries", or "Groceries + Gifts" when it's in more than one.
    var categoryText: String? {
        guard hasParts else { return category?.name }
        var names: [String] = []
        for item in [category] + sortedParts.map(\.category) {
            let name = item?.name ?? "No category"
            if !names.contains(name) { names.append(name) }
        }
        return names.joined(separator: " + ")
    }

    /// Replaces the parts in other categories (empty = everything in the main category).
    func setParts(_ items: [(category: BudgetCategory, amount: Decimal)], context: ModelContext) {
        for part in parts ?? [] {
            part.expense = nil
            context.delete(part)
        }
        for (index, item) in items.enumerated() {
            let part = ExpensePart(amount: item.amount, sortOrder: index)
            context.insert(part)
            part.expense = self
            part.category = item.category
        }
        hasParts = !items.isEmpty
    }

    // MARK: Shared with others

    /// The payment is shared with others, or someone already paid something back.
    var isShared: Bool { splitOthers > 0 || repaidMoney != 0 || repaidPeople > 0 }

    /// What each of the others pays, if you said how many there are.
    var perPerson: Decimal? {
        ShareMath.perPerson(total: money, others: splitOthers, includesMe: splitIncludesMe)
    }

    /// People still have to pay you back.
    var isWaitingForOthers: Bool { splitOthers > 0 && repaidPeople < splitOthers }

    /// "3 of 9 paid back".
    var sharedText: String? {
        guard isShared else { return nil }
        if splitOthers > 0 {
            return repaidPeople >= splitOthers ? "Everyone paid back" : "\(repaidPeople) of \(splitOthers) paid back"
        }
        return repaidPeople == 1 ? "1 person paid back" : "\(repaidPeople) people paid back"
    }
}
