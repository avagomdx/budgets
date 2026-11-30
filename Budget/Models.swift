import Foundation
import SwiftData
import SwiftUI

// MARK: - Categories and expenses

@Model
final class BudgetCategory {
    var name: String = ""
    var icon: String = "tag"
    var colorName: String = "blue"
    /// Budget used for the very first period (set in the setup). After that, every period
    /// has its own budgets (`PeriodBudget`), copied from the period before.
    var budget: Double = 0
    /// Move unspent (or overspent) budget to the next period.
    var carryOver: Bool = false
    var sortOrder: Int = 0

    @Relationship(deleteRule: .cascade, inverse: \Expense.category)
    var expenses: [Expense]? = []

    @Relationship(deleteRule: .nullify, inverse: \FixedCostTemplate.category)
    var fixedCostTemplates: [FixedCostTemplate]? = []

    @Relationship(deleteRule: .nullify, inverse: \PeriodFixedCost.category)
    var periodFixedCosts: [PeriodFixedCost]? = []

    @Relationship(deleteRule: .cascade, inverse: \CategoryRule.category)
    var rules: [CategoryRule]? = []

    @Relationship(deleteRule: .cascade, inverse: \PeriodBudget.category)
    var periodBudgets: [PeriodBudget]? = []

    init(name: String, icon: String, colorName: String, budget: Double, carryOver: Bool = false, sortOrder: Int) {
        self.name = name
        self.icon = icon
        self.colorName = colorName
        self.budget = budget
        self.carryOver = carryOver
        self.sortOrder = sortOrder
    }

    var color: Color { CategoryPalette.color(named: colorName) }
}

@Model
final class Expense {
    var amount: Double = 0
    var date: Date = Date.now
    var note: String = ""
    var createdAt: Date = Date.now
    var category: BudgetCategory?
    /// Bank transaction ID for imported expenses (used to skip duplicates). Empty for manual ones.
    var externalID: String = ""
    /// "bank" for imported expenses, empty for manual ones.
    var source: String = ""
    /// Added by the automatic bank sync and not yet checked by you.
    var needsReview: Bool = false
    /// Photo of the receipt (JPEG), stored outside the database.
    @Attribute(.externalStorage) var receiptData: Data?
    /// Quick check for lists, so the photo itself doesn't have to be loaded.
    var hasReceipt: Bool = false
    /// "cash" when paid with cash; empty or "bank" when paid from a bank account.
    var paymentMethod: String = ""

    init(amount: Double, date: Date, note: String, category: BudgetCategory?) {
        self.amount = amount
        self.date = date
        self.note = note
        self.category = category
        self.createdAt = .now
    }

    var isCash: Bool { paymentMethod == "cash" }
}

/// Money taken from the bank at an ATM. It's not spending: it moves to your cash.
@Model
final class CashWithdrawal {
    /// Bank transaction ID, or empty when added by hand.
    var externalID: String = ""
    var amount: Double = 0
    var date: Date = Date.now
    var accountName: String = ""

    init(externalID: String, amount: Double, date: Date, accountName: String) {
        self.externalID = externalID
        self.amount = amount
        self.date = date
        self.accountName = accountName
    }
}

// MARK: - Defaults (templates used for every new period)

@Model
final class IncomeSource {
    var key: String = UUID().uuidString
    var name: String = ""
    var amount: Double = 0
    var sortOrder: Int = 0

    init(name: String, amount: Double, sortOrder: Int) {
        self.key = UUID().uuidString
        self.name = name
        self.amount = amount
        self.sortOrder = sortOrder
    }
}

@Model
final class FixedCostTemplate {
    var key: String = UUID().uuidString
    var name: String = ""
    /// Amount per occurrence (per week, month, quarter or year).
    var amount: Double = 0
    var frequencyRaw: String = CostFrequency.monthly.rawValue
    var modeRaw: String = ChargeMode.whenDue.rawValue
    /// A date on which this cost is (or was) charged. Used for weekly, quarterly and yearly costs.
    var anchorDate: Date = Date.now
    var isSavings: Bool = false
    var sortOrder: Int = 0
    var category: BudgetCategory?
    /// Merchant keys of bank payments that belong to this fixed cost, one per line.
    /// Used so these payments aren't imported as expenses as well.
    var bankKeys: String = ""

    init(name: String, amount: Double, frequency: CostFrequency, mode: ChargeMode,
         anchorDate: Date, isSavings: Bool, sortOrder: Int) {
        self.key = UUID().uuidString
        self.name = name
        self.amount = amount
        self.frequencyRaw = frequency.rawValue
        self.modeRaw = mode.rawValue
        self.anchorDate = anchorDate
        self.isSavings = isSavings
        self.sortOrder = sortOrder
    }

    var frequency: CostFrequency {
        get { CostFrequency(rawValue: frequencyRaw) ?? .monthly }
        set { frequencyRaw = newValue.rawValue }
    }

    var mode: ChargeMode {
        get { ChargeMode(rawValue: modeRaw) ?? .whenDue }
        set { modeRaw = newValue.rawValue }
    }

    var spec: FixedCostSpec {
        FixedCostSpec(amount: amount, frequency: frequency, mode: mode, anchorDate: anchorDate)
    }

    var bankKeyList: [String] {
        bankKeys.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    func addBankKey(_ merchantKey: String) {
        guard !merchantKey.isEmpty, !bankKeyList.contains(merchantKey) else { return }
        bankKeys = (bankKeyList + [merchantKey]).joined(separator: "\n")
    }

    func removeBankKey(_ merchantKey: String) {
        bankKeys = bankKeyList.filter { $0 != merchantKey }.joined(separator: "\n")
    }

    /// Renames the fixed cost without losing the link with its bank payments:
    /// the old name is kept as a bank payee.
    func rename(to newName: String) {
        guard newName != name else { return }
        addBankKey(MerchantKey.make(name))
        name = newName
    }
}

// MARK: - Pay periods

@Model
final class BudgetPeriod {
    /// First day of the period (start of day).
    var startDate: Date = Date.now
    /// Start of the next period (exclusive end).
    var endDate: Date = Date.now
    /// The new-period check-in has been completed.
    var isCheckedIn: Bool = false

    @Relationship(deleteRule: .cascade, inverse: \IncomeEntry.period)
    var incomes: [IncomeEntry]? = []

    @Relationship(deleteRule: .cascade, inverse: \PeriodFixedCost.period)
    var fixedCosts: [PeriodFixedCost]? = []

    @Relationship(deleteRule: .cascade, inverse: \PeriodBudget.period)
    var budgets: [PeriodBudget]? = []

    init(startDate: Date, endDate: Date, isCheckedIn: Bool) {
        self.startDate = startDate
        self.endDate = endDate
        self.isCheckedIn = isCheckedIn
    }

    func contains(_ date: Date) -> Bool {
        date >= startDate && date < endDate
    }

    var isCurrent: Bool { contains(.now) }

    /// Planned ahead: hasn't started yet.
    var isUpcoming: Bool { startDate > .now }

    /// Last day that belongs to this period.
    var lastDay: Date {
        Calendar.current.date(byAdding: .day, value: -1, to: endDate) ?? endDate
    }

    var sortedIncomes: [IncomeEntry] {
        (incomes ?? []).sorted { lhs, rhs in
            if lhs.isExtra != rhs.isExtra { return !lhs.isExtra }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.date < rhs.date
        }
    }

    var sortedFixedCosts: [PeriodFixedCost] {
        (fixedCosts ?? []).sorted { lhs, rhs in
            if lhs.isSavings != rhs.isSavings { return !lhs.isSavings }
            return lhs.sortOrder < rhs.sortOrder
        }
    }

    var totalIncome: Double { (incomes ?? []).reduce(0) { $0 + $1.amount } }
    var totalFixedCosts: Double { (fixedCosts ?? []).reduce(0) { $0 + $1.amount } }
    var totalSavings: Double { (fixedCosts ?? []).filter(\.isSavings).reduce(0) { $0 + $1.amount } }
}

extension BudgetPeriod {
    /// This period's budget for a category (0 = no budget).
    func budget(for category: BudgetCategory) -> Double {
        let id = category.persistentModelID
        return (budgets ?? []).first { $0.category?.persistentModelID == id }?.amount ?? 0
    }

    /// All budgets of this period added up.
    var totalBudgets: Double {
        (budgets ?? []).filter { $0.category != nil }.reduce(0) { $0 + $1.amount }
    }

    /// One-off payments planned in this period (matched by date).
    var plannedPayments: [PlannedPayment] {
        guard let context = modelContext else { return [] }
        let all = (try? context.fetch(FetchDescriptor<PlannedPayment>(sortBy: [SortDescriptor(\.date)]))) ?? []
        return all.filter { self.contains($0.date) }
    }

    var totalPlanned: Double { plannedPayments.reduce(0) { $0 + $1.amount } }

    /// Income minus everything that's already spoken for: fixed costs and planned payments.
    var availableToSpend: Double { totalIncome - totalFixedCosts - totalPlanned }
}

// MARK: - Budgets per period

/// The budget of one category in one period.
@Model
final class PeriodBudget {
    var amount: Double = 0
    var period: BudgetPeriod?
    var category: BudgetCategory?

    init(amount: Double) {
        self.amount = amount
    }
}

// MARK: - Planned payments

/// A one-off payment you know is coming, like paying off the credit card or paying someone back.
/// It's deducted from "left to spend" in the period it falls in.
@Model
final class PlannedPayment {
    var key: String = UUID().uuidString
    var name: String = ""
    var amount: Double = 0
    var date: Date = Date.now
    var note: String = ""
    var isPaid: Bool = false
    var paidDate: Date?
    /// How the payee shows up at the bank (merchant key), to recognise the payment. Optional.
    var payeeKey: String = ""
    /// The payee as you typed it for the bank, for showing it again.
    var payeeName: String = ""
    /// ID of the bank transaction this was matched with.
    var externalID: String = ""
    var createdAt: Date = Date.now

    init(name: String, amount: Double, date: Date, note: String = "") {
        self.key = UUID().uuidString
        self.name = name
        self.amount = amount
        self.date = date
        self.note = note
        self.createdAt = .now
    }

    /// Not paid yet while its date has passed (the bank payment wasn't found).
    var isOverdue: Bool {
        !isPaid && Calendar.current.startOfDay(for: date) < Calendar.current.startOfDay(for: .now)
    }
}

@Model
final class IncomeEntry {
    var name: String = ""
    var amount: Double = 0
    /// Extra income during the period (refund, Tikkie, ...), as opposed to regular income.
    var isExtra: Bool = false
    var date: Date = Date.now
    var sortOrder: Int = 0
    /// Key of the IncomeSource this was copied from, if any.
    var sourceKey: String = ""
    var period: BudgetPeriod?

    init(name: String, amount: Double, isExtra: Bool, date: Date, sortOrder: Int, sourceKey: String) {
        self.name = name
        self.amount = amount
        self.isExtra = isExtra
        self.date = date
        self.sortOrder = sortOrder
        self.sourceKey = sourceKey
    }
}

@Model
final class PeriodFixedCost {
    var name: String = ""
    /// Amount for this period.
    var amount: Double = 0
    var isSavings: Bool = false
    var sortOrder: Int = 0
    /// Key of the FixedCostTemplate this was copied from, if any.
    var templateKey: String = ""
    /// Short explanation, e.g. "4 × € 10 weekly" or "Yearly, spread".
    var detail: String = ""
    var period: BudgetPeriod?
    var category: BudgetCategory?
    /// Paid so far in this period, from bank payments the app recognised.
    var paidAmount: Double = 0
    /// IDs of those bank payments, one per line.
    var bankPaymentIDs: String = ""
    /// Ticked off as paid by you.
    var markedPaid: Bool = false
    /// Set by you as not paid yet (when the app guessed it was paid).
    var markedUnpaid: Bool = false

    var bankPaymentIDList: [String] {
        bankPaymentIDs.split(separator: "\n").map(String.init)
    }

    /// Records a recognised bank payment (once).
    func recordPayment(id: String, amount: Double) {
        guard !id.isEmpty, !bankPaymentIDList.contains(id) else { return }
        bankPaymentIDs = (bankPaymentIDList + [id]).joined(separator: "\n")
        paidAmount += amount
    }

    init(name: String, amount: Double, isSavings: Bool, sortOrder: Int, templateKey: String, detail: String) {
        self.name = name
        self.amount = amount
        self.isSavings = isSavings
        self.sortOrder = sortOrder
        self.templateKey = templateKey
        self.detail = detail
    }
}

// MARK: - Bank connections (Enable Banking)

@Model
final class BankConnection {
    var sessionID: String = ""
    var bankName: String = ""
    var bankCountry: String = ""
    var validUntil: Date = Date.now
    var createdAt: Date = Date.now
    var lastSyncedAt: Date?

    @Relationship(deleteRule: .cascade, inverse: \BankAccountLink.connection)
    var accounts: [BankAccountLink]? = []

    init(sessionID: String, bankName: String, bankCountry: String, validUntil: Date) {
        self.sessionID = sessionID
        self.bankName = bankName
        self.bankCountry = bankCountry
        self.validUntil = validUntil
        self.createdAt = .now
    }

    var isValid: Bool { validUntil > .now }
}

@Model
final class BankAccountLink {
    var uid: String = ""
    var iban: String = ""
    var name: String = ""
    var currency: String = ""
    var isEnabled: Bool = true
    var connection: BankConnection?

    init(uid: String, iban: String, name: String, currency: String) {
        self.uid = uid
        self.iban = iban
        self.name = name
        self.currency = currency
    }

    var displayName: String {
        if !name.isEmpty { return name }
        if !iban.isEmpty { return iban }
        return "Account"
    }
}

// MARK: - Category rules and savings goals

/// "If a payment's name contains <pattern>, use <category>."
@Model
final class CategoryRule {
    /// Lowercased text to look for in the payment's name or description.
    var pattern: String = ""
    var createdAt: Date = Date.now
    var category: BudgetCategory?

    init(pattern: String) {
        self.pattern = pattern.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        self.createdAt = .now
    }
}

@Model
final class SavingsGoal {
    var name: String = ""
    var targetAmount: Double = 0
    var deadline: Date?
    /// Money put towards the goal by hand (or moved from a period's leftover).
    var savedAmount: Double = 0
    /// Key of a savings fixed cost whose amounts count towards this goal (empty = none).
    var linkedSavingsKey: String = ""
    var createdAt: Date = Date.now
    var icon: String = "star"

    init(name: String, targetAmount: Double, deadline: Date?, savedAmount: Double, linkedSavingsKey: String) {
        self.name = name
        self.targetAmount = targetAmount
        self.deadline = deadline
        self.savedAmount = savedAmount
        self.linkedSavingsKey = linkedSavingsKey
        self.createdAt = .now
    }
}

// MARK: - Colors and icons

struct PaletteColor: Identifiable {
    let name: String
    let color: Color
    var id: String { name }
}

enum CategoryPalette {
    static let colors: [PaletteColor] = [
        PaletteColor(name: "green", color: .green),
        PaletteColor(name: "mint", color: .mint),
        PaletteColor(name: "teal", color: .teal),
        PaletteColor(name: "blue", color: .blue),
        PaletteColor(name: "indigo", color: .indigo),
        PaletteColor(name: "purple", color: .purple),
        PaletteColor(name: "pink", color: .pink),
        PaletteColor(name: "red", color: .red),
        PaletteColor(name: "orange", color: .orange),
        PaletteColor(name: "yellow", color: .yellow),
        PaletteColor(name: "brown", color: .brown),
        PaletteColor(name: "gray", color: .gray),
    ]

    static let icons: [String] = [
        "cart", "fork.knife", "cup.and.saucer", "car", "fuelpump", "tram",
        "house", "bolt", "phone", "tshirt", "bag", "gift",
        "gamecontroller", "film", "book", "airplane", "figure.run", "heart",
        "cross.case", "pawprint", "graduationcap", "wrench.and.screwdriver", "creditcard", "ellipsis.circle",
        "shield", "repeat", "banknote", "building.columns", "drop", "tv",
    ]

    static func color(named name: String) -> Color {
        colors.first { $0.name == name }?.color ?? .gray
    }
}

// MARK: - Suggestions for the setup wizard

struct CategorySuggestion {
    let name: String
    let icon: String
    let color: String
    let budget: Double
}

enum Suggestions {
    static let categories: [CategorySuggestion] = [
        CategorySuggestion(name: "Groceries", icon: "cart", color: "green", budget: 400),
        CategorySuggestion(name: "Dining out", icon: "fork.knife", color: "orange", budget: 150),
        CategorySuggestion(name: "Transport", icon: "car", color: "blue", budget: 150),
        CategorySuggestion(name: "Leisure", icon: "gamecontroller", color: "purple", budget: 100),
        CategorySuggestion(name: "Clothing", icon: "tshirt", color: "pink", budget: 75),
        CategorySuggestion(name: "Other", icon: "ellipsis.circle", color: "gray", budget: 100),
    ]

    static let incomeNames: [String] = [
        "Salary", "Partner's salary", "Healthcare allowance", "Rent allowance",
        "Child benefit", "Side income",
    ]

    static let fixedCostNames: [String] = [
        "Rent / mortgage", "Energy", "Water", "Health insurance", "Internet & TV",
        "Phone", "Insurance", "Municipal taxes", "Car insurance", "Road tax",
        "Streaming", "Gym", "Savings",
    ]
}
