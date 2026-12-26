import Foundation
import SwiftData
import SwiftUI

// Amounts: SwiftData stores them as Double, exactly as in earlier versions, so no data
// migration is needed. The app itself only works with Decimal: every stored amount is read
// through a computed property (`money`, `startingBudget`, ...) that rounds it to cents.

// MARK: - Categories and expenses

@Model
final class BudgetCategory {
    var name: String = ""
    var icon: String = "tag"
    var colorName: String = "blue"
    /// Budget used for the very first period (set in the setup). After that, every period
    /// has its own budgets (`PeriodBudget`), copied from the period before.
    private var budget: Double = 0
    var startingBudget: Decimal {
        get { Decimal(money: budget) }
        set { budget = newValue.double }
    }
    /// Move unspent (or overspent) budget to the next period.
    var carryOver: Bool = false
    /// The first period whose rest moves on (its start). See `BudgetCarry`.
    var carrySince: Date?
    /// Subcategories, one per line. See `Subcategories`.
    var subNames: String = ""
    var subList: [String] {
        get { subNames.split(separator: "\n").map(String.init) }
        set { subNames = newValue.joined(separator: "\n") }
    }
    var sortOrder: Int = 0

    @Relationship(deleteRule: .cascade, inverse: \Expense.category)
    var expenses: [Expense]? = []

    /// Parts of payments whose main category is another one.
    @Relationship(deleteRule: .nullify, inverse: \ExpensePart.category)
    var expenseParts: [ExpensePart]? = []

    /// Payments of another category that count in full for this one too.
    @Relationship(deleteRule: .nullify, inverse: \Expense.alsoCategories)
    var alsoExpenses: [Expense]? = []

    @Relationship(deleteRule: .nullify, inverse: \FixedCostTemplate.category)
    var fixedCostTemplates: [FixedCostTemplate]? = []

    @Relationship(deleteRule: .nullify, inverse: \PeriodFixedCost.category)
    var periodFixedCosts: [PeriodFixedCost]? = []

    @Relationship(deleteRule: .cascade, inverse: \CategoryRule.category)
    var rules: [CategoryRule]? = []

    @Relationship(deleteRule: .cascade, inverse: \PeriodBudget.category)
    var periodBudgets: [PeriodBudget]? = []

    init(name: String, icon: String, colorName: String, budget: Decimal, carryOver: Bool = false, sortOrder: Int) {
        self.name = name
        self.icon = icon
        self.colorName = colorName
        self.budget = budget.double
        self.carryOver = carryOver
        self.sortOrder = sortOrder
    }

    var color: Color { CategoryPalette.color(named: colorName) }
}

@Model
final class Expense {
    /// Stored as Double (unchanged since the first version); use `money`.
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    var date: Date = Date.now
    /// What it was: the payee as the bank shows it, or what you typed for one you added yourself.
    var note: String = ""
    /// Your own note with a bank payment, next to the payee.
    var memo: String = ""
    /// The bank gave no name, so `note` is what you made of it.
    var namedByYou: Bool = false
    /// Your own name for the shop ("Energy" instead of the company's full name). Empty = the bank's.
    var shownName: String = ""
    /// The bank account it was paid from (as BankAccountLink.displayName).
    var accountName: String = ""
    /// What you paid in another currency, with its code ("USD"). Empty for your own currency.
    private var originalAmount: Double = 0
    var originalMoney: Decimal {
        get { Decimal(money: originalAmount) }
        set { originalAmount = newValue.double }
    }
    var originalCurrency: String = ""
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

    /// Parts in other categories (see `ExpenseShares.swift`); `hasParts` says whether to look.
    @Relationship(deleteRule: .cascade, inverse: \ExpensePart.expense)
    var parts: [ExpensePart]? = []
    var hasParts: Bool = false

    /// Categories it counts for in full, next to its own ("Vacation, also Princess"). Counted once
    /// in every total. `hasAlso` says whether to look; read them with `alsoCounted`.
    var alsoCategories: [BudgetCategory]? = []
    var hasAlso: Bool = false

    /// Its subcategory; read it with `shownSub`.
    var subName: String = ""
    /// The trip or project it belongs to, when you chose that yourself (see `Trips`).
    var tripKey: String = ""

    /// Money others paid you back for this payment.
    @Relationship(deleteRule: .nullify, inverse: \IncomingPayment.expense)
    var repayments: [IncomingPayment]? = []
    /// The total and number of people of `repayments`, kept here so adding up expenses stays fast.
    private var repaid: Double = 0
    var repaidMoney: Decimal {
        get { Decimal(money: repaid) }
        set { repaid = newValue.double }
    }
    var repaidPeople: Int = 0
    /// How many others pay you back (0 = not shared, or not said), and whether you pay a part too.
    var splitOthers: Int = 0
    var splitIncludesMe: Bool = true

    init(amount: Decimal, date: Date, note: String, category: BudgetCategory?) {
        self.amount = amount.double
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
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    var date: Date = Date.now
    var accountName: String = ""

    init(externalID: String, amount: Decimal, date: Date, accountName: String) {
        self.externalID = externalID
        self.amount = amount.double
        self.date = date
        self.accountName = accountName
    }
}

// MARK: - Defaults (templates used for every new period)

@Model
final class IncomeSource {
    var key: String = UUID().uuidString
    var name: String = ""
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    var sortOrder: Int = 0

    init(name: String, amount: Decimal, sortOrder: Int) {
        self.key = UUID().uuidString
        self.name = name
        self.amount = amount.double
        self.sortOrder = sortOrder
    }
}

@Model
final class FixedCostTemplate {
    var key: String = UUID().uuidString
    var name: String = ""
    /// Amount per occurrence (per week, month, quarter or year).
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    var frequencyRaw: String = CostFrequency.monthly.rawValue
    var modeRaw: String = ChargeMode.whenDue.rawValue
    /// A date on which this cost is (or was) charged. Used for weekly, quarterly and yearly costs.
    var anchorDate: Date = Date.now
    var isSavings: Bool = false
    var sortOrder: Int = 0
    var category: BudgetCategory?
    /// A subscription, and the last day to cancel it (or its trial).
    var isSubscription: Bool = false
    var cancelBy: Date?
    /// Merchant keys of bank payments that belong to this fixed cost, one per line.
    /// Used so these payments aren't imported as expenses as well.
    var bankKeys: String = ""

    /// When this pays off a loan: what was still owed on `loanDate`, and the interest per year in %.
    private var loanAmount: Double = 0
    var loanMoney: Decimal {
        get { Decimal(money: loanAmount) }
        set { loanAmount = newValue.double }
    }
    var loanDate: Date?
    private var loanRateValue: Double = 0
    var loanRate: Decimal {
        get { Decimal(string: String(loanRateValue), locale: Locale(identifier: "en_US_POSIX")) ?? 0 }
        set { loanRateValue = newValue.double }
    }

    init(name: String, amount: Decimal, frequency: CostFrequency, mode: ChargeMode,
         anchorDate: Date, isSavings: Bool, sortOrder: Int) {
        self.key = UUID().uuidString
        self.name = name
        self.amount = amount.double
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
        FixedCostSpec(amount: money, frequency: frequency, mode: mode, anchorDate: anchorDate)
    }

    var bankKeyList: [String] {
        // Not the key payments without a name had before 1.20.3 (see MerchantKey).
        bankKeys.split(separator: "\n").map(String.init).filter { !$0.isEmpty && $0 != MerchantKey.namelessKey }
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

    var totalIncome: Decimal { (incomes ?? []).reduce(0) { $0 + $1.money } }
    var totalFixedCosts: Decimal { (fixedCosts ?? []).reduce(0) { $0 + $1.money } }
    var totalSavings: Decimal { (fixedCosts ?? []).filter(\.isSavings).reduce(0) { $0 + $1.money } }
}

extension BudgetPeriod {
    /// This period's budget for a category (0 = no budget).
    func budget(for category: BudgetCategory) -> Decimal {
        let id = category.persistentModelID
        return (budgets ?? []).first { $0.category?.persistentModelID == id }?.total ?? 0
    }

    func budgetItem(for category: BudgetCategory) -> PeriodBudget? {
        let id = category.persistentModelID
        return (budgets ?? []).first { $0.category?.persistentModelID == id }
    }

    /// Your usual budget, without what was moved or left over. The next period gets the same.
    func baseBudget(for category: BudgetCategory) -> Decimal {
        budgetItem(for: category)?.money ?? 0
    }

    /// All budgets of this period added up.
    var totalBudgets: Decimal {
        (budgets ?? []).filter { $0.category != nil }.reduce(0) { $0 + $1.total }
    }

    /// One-off payments planned in this period (matched by date).
    var plannedPayments: [PlannedPayment] {
        guard let context = modelContext else { return [] }
        let all = (try? context.fetch(FetchDescriptor<PlannedPayment>(sortBy: [SortDescriptor(\.date)]))) ?? []
        return all.filter { self.contains($0.date) }
    }

    var totalPlanned: Decimal { plannedPayments.reduce(0) { $0 + $1.money } }

    /// Income minus everything that's already spoken for: fixed costs and planned payments.
    var availableToSpend: Decimal { totalIncome - totalFixedCosts - totalPlanned }
}

// MARK: - Budgets per period

/// The budget of one category in one period.
@Model
final class PeriodBudget {
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    /// Moved from or to other budgets, in this period only.
    private var moved: Double = 0
    var movedMoney: Decimal {
        get { Decimal(money: moved) }
        set { moved = newValue.double }
    }
    /// Left over from (or overspent in) the period before, for categories that keep it.
    private var carried: Double = 0
    var carriedMoney: Decimal {
        get { Decimal(money: carried) }
        set { carried = newValue.double }
    }
    /// What you can spend in this period.
    var total: Decimal { max(0, money + movedMoney + carriedMoney) }
    var period: BudgetPeriod?
    var category: BudgetCategory?

    init(amount: Decimal) {
        self.amount = amount.double
    }
}

// MARK: - Planned payments

/// A one-off payment you know is coming, like paying off the credit card or paying someone back.
/// It's deducted from "left to spend" in the period it falls in.
@Model
final class PlannedPayment {
    var key: String = UUID().uuidString
    var name: String = ""
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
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
    /// "cash" when it's paid in cash; otherwise (empty) from the bank.
    var paymentMethod: String = ""
    /// `RepeatRule`; the payments of one series share a key. `repeatDay`: day of the month it's for.
    private var repeatRaw: String = ""
    var seriesKey: String = ""
    var repeatDay: Int = 1

    var repeats: RepeatRule {
        get { RepeatRule(rawValue: repeatRaw) ?? .never }
        set { repeatRaw = newValue.rawValue }
    }

    var isCash: Bool { paymentMethod == "cash" }

    init(name: String, amount: Decimal, date: Date, note: String = "") {
        self.key = UUID().uuidString
        self.name = name
        self.amount = amount.double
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
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    /// Extra income during the period (refund, Tikkie, ...), as opposed to regular income.
    var isExtra: Bool = false
    var date: Date = Date.now
    var sortOrder: Int = 0
    /// Key of the IncomeSource this was copied from, if any.
    var sourceKey: String = ""
    var period: BudgetPeriod?

    init(name: String, amount: Decimal, isExtra: Bool, date: Date, sortOrder: Int, sourceKey: String) {
        self.name = name
        self.amount = amount.double
        self.isExtra = isExtra
        self.date = date
        self.sortOrder = sortOrder
        self.sourceKey = sourceKey
    }
}

@Model
final class PeriodFixedCost {
    static let changedDetail = L("Changed for this period")

    var name: String = ""
    /// Amount for this period.
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    var isSavings: Bool = false
    var sortOrder: Int = 0
    /// Key of the FixedCostTemplate this was copied from, if any.
    var templateKey: String = ""
    /// Short explanation, e.g. "4 × € 10 weekly" or "Yearly, spread".
    var detail: String = ""
    var period: BudgetPeriod?
    var category: BudgetCategory?
    /// Paid so far in this period, from bank payments the app recognised.
    private var paidAmount: Double = 0
    var paidMoney: Decimal {
        get { Decimal(money: paidAmount) }
        set { paidAmount = newValue.double }
    }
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
    func recordPayment(id: String, amount: Decimal) {
        guard !id.isEmpty, !bankPaymentIDList.contains(id) else { return }
        bankPaymentIDs = (bankPaymentIDList + [id]).joined(separator: "\n")
        paidMoney += amount
    }

    /// Takes a wrongly recognised bank payment off again.
    func removePayment(id: String, amount: Decimal) {
        guard bankPaymentIDList.contains(id) else { return }
        bankPaymentIDs = bankPaymentIDList.filter { $0 != id }.joined(separator: "\n")
        paidMoney = max(0, paidMoney - amount)
    }

    init(name: String, amount: Decimal, isSavings: Bool, sortOrder: Int, templateKey: String, detail: String) {
        self.name = name
        self.amount = amount.double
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
        return L("Account")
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
    /// Only for amounts under or over a limit (`Limit`). Empty = any amount.
    var limitRaw: String = ""
    private var limitAmount: Double = 0
    var limitMoney: Decimal {
        get { Decimal(money: limitAmount) }
        set { limitAmount = newValue.double }
    }
    /// Payments this rule puts in a category don't have to be checked by you.
    var isTrusted: Bool = false

    enum Limit: String, CaseIterable, Identifiable {
        case any = "", under, over
        var id: String { rawValue }
        var title: String {
            switch self {
            case .any: return L("Any")
            case .under: return L("Under")
            case .over: return L("Over")
            }
        }
    }

    var limit: Limit {
        get { Limit(rawValue: limitRaw) ?? .any }
        set { limitRaw = newValue.rawValue }
    }

    /// Whether an amount fits. Without an amount only rules for any amount do.
    func allows(_ amount: Decimal?) -> Bool {
        switch limit {
        case .any: return true
        case .under: return amount.map { $0 < limitMoney } ?? false
        case .over: return amount.map { $0 > limitMoney } ?? false
        }
    }

    init(pattern: String) {
        self.pattern = pattern.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        self.createdAt = .now
    }
}

@Model
final class SavingsGoal {
    var name: String = ""
    private var targetAmount: Double = 0
    var target: Decimal {
        get { Decimal(money: targetAmount) }
        set { targetAmount = newValue.double }
    }
    var deadline: Date?
    /// Money put towards the goal by hand (or moved from a period's leftover).
    private var savedAmount: Double = 0
    var saved: Decimal {
        get { Decimal(money: savedAmount) }
        set { savedAmount = newValue.double }
    }
    /// Key of a savings fixed cost whose amounts count towards this goal (empty = none).
    var linkedSavingsKey: String = ""
    var createdAt: Date = Date.now
    var icon: String = "star"
    /// Its own ID, for settings and backups.
    var key: String = ""
    /// The bank account whose balance it follows (`BankAccountLink.uid`); empty = none.
    var accountUID: String = ""
    /// Payees whose payments are savings for this goal, one per line, counted from `transfersSince`.
    var transferKeys: String = ""
    var transfersSince: Date?
    /// Bank payments already added, one per line.
    var countedIDs: String = ""
    var transferKeyList: [String] { transferKeys.split(separator: "\n").map(String.init) }
    var countedIDList: [String] { countedIDs.split(separator: "\n").map(String.init) }

    /// Where the money is (see `Place`); empty when you haven't said.
    var placeRaw: String = ""

    enum Place: String {
        /// On an account that counts on Home, so it comes off what's left at payday.
        case counted
        /// Somewhere Budget doesn't count, like a savings account.
        case elsewhere
    }

    var place: Place? {
        get { Place(rawValue: placeRaw) }
        set { placeRaw = newValue?.rawValue ?? "" }
    }

    init(name: String, targetAmount: Decimal, deadline: Date?, savedAmount: Decimal, linkedSavingsKey: String) {
        self.name = name
        self.targetAmount = targetAmount.double
        self.deadline = deadline
        self.savedAmount = savedAmount.double
        self.linkedSavingsKey = linkedSavingsKey
        self.createdAt = .now
        self.key = UUID().uuidString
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

    static func color(named name: String) -> Color {
        colors.first { $0.name == name }?.color ?? .gray
    }
}

// MARK: - Suggestions for the setup wizard

struct CategorySuggestion {
    let name: String
    let icon: String
    let color: String
    let budget: Decimal
}

enum Suggestions {
    static let categories: [CategorySuggestion] = [
        CategorySuggestion(name: L("Groceries"), icon: "cart", color: "green", budget: 400),
        CategorySuggestion(name: L("Dining out"), icon: "fork.knife", color: "orange", budget: 150),
        CategorySuggestion(name: L("Transport"), icon: "car", color: "blue", budget: 150),
        CategorySuggestion(name: L("Leisure"), icon: "gamecontroller", color: "purple", budget: 100),
        CategorySuggestion(name: L("Clothing"), icon: "tshirt", color: "pink", budget: 75),
        CategorySuggestion(name: L("Other"), icon: "ellipsis.circle", color: "gray", budget: 100),
    ]

    static let incomeNames: [String] = [
        L("Salary"), L("Partner's salary"), L("Healthcare allowance"), L("Rent allowance"),
        L("Child benefit"), L("Side income"),
    ]

    static let fixedCostNames: [String] = [
        L("Rent / mortgage"), L("Energy"), L("Water"), L("Health insurance"), L("Internet & TV"),
        L("Phone"), L("Insurance"), L("Municipal taxes"), L("Car insurance"), L("Road tax"),
        L("Streaming"), L("Gym"), L("Savings"),
    ]
}
