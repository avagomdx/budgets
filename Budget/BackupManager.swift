import Foundation
import SwiftData

// MARK: - Backup file format (JSON)

struct BackupFile: Codable {
    var version: Int
    var createdAt: Date
    var payday: PaydayBackup
    var categories: [CategoryBackup]
    var incomeSources: [IncomeSourceBackup]
    var fixedCostTemplates: [FixedCostTemplateBackup]
    var periods: [PeriodBackup]
    var expenses: [ExpenseBackup]
    var rules: [RuleBackup]?
    var goals: [GoalBackup]?
    var plannedPayments: [PlannedPaymentBackup]?
    var cash: CashBackup?
    /// Settings → Shop types (shop type → "ask" or "category:<name>").
    var shopTypes: [String: String]?
    /// Money that came in at the bank, and what it is. Missing in backups from before 1.16.
    var incoming: [IncomingBackup]?
    /// Extra income you expect later (from 1.23).
    var expectedIncome: [ExpectedIncomeBackup]?
    /// Trips and projects (from 1.24).
    var trips: [TripBackup]?
}

struct TripBackup: Codable {
    var key: String
    var name: String
    var icon: String
    var colorName: String
    var amount: Decimal
    var startDate: Date
    var endDate: Date
    var countsAll: Bool
    var reserves: Bool
}

struct ExpectedIncomeBackup: Codable {
    var key: String
    var name: String
    var amount: Decimal
    var date: Date
    var repeatsYearly: Bool
}

struct IncomingBackup: Codable {
    var externalID: String
    var name: String
    var amount: Decimal
    var date: Date
    var accountName: String
    var details: String
    var kind: String
    /// For how many people it paid back a payment.
    var people: Int?
}

struct PlannedPaymentBackup: Codable {
    var key: String
    var name: String
    var amount: Decimal
    var date: Date
    var note: String
    var isPaid: Bool
    var paidDate: Date?
    var payeeKey: String
    var payeeName: String
    var externalID: String
    /// "cash" or empty (bank). Missing in backups from before 1.15.
    var paymentMethod: String?
    /// Only for ones that repeat (from 1.23).
    var repeats: RepeatRule?
    var seriesKey: String?
    var repeatDay: Int?
}

struct RuleBackup: Codable {
    var pattern: String
    var categoryID: String?
    /// Only under or over an amount, and "check by itself" (from 1.22).
    var limit: String?
    var limitAmount: Decimal?
    var isTrusted: Bool?
}

struct GoalBackup: Codable {
    var name: String
    var targetAmount: Decimal
    var deadline: Date?
    var savedAmount: Decimal
    var linkedSavingsKey: String?
    var createdAt: Date
    var icon: String
    /// Where the money is (from 1.21).
    var place: String?
    /// How the bank keeps it up to date (from 1.24).
    var key: String?
    var transferKeys: String?
    var transfersSince: Date?
    var countedIDs: String?
}

struct PaydayBackup: Codable {
    var day: Int
    var saturday: String
    var sunday: String
}

struct CategoryBackup: Codable {
    var id: String
    var name: String
    var icon: String
    var colorName: String
    var budget: Decimal
    var carryOver: Bool
    var sortOrder: Int
    /// From which period what's left moves on, and the subcategories (from 1.24).
    var carrySince: Date?
    var subcategories: [String]?
}

struct IncomeSourceBackup: Codable {
    var key: String
    var name: String
    var amount: Decimal
    var sortOrder: Int
}

struct FixedCostTemplateBackup: Codable {
    var key: String
    var name: String
    var amount: Decimal
    var frequency: String
    var mode: String
    var anchorDate: Date
    var isSavings: Bool
    var sortOrder: Int
    var categoryID: String?
    var bankKeys: String?
    /// A loan you pay off with it (from 1.23).
    var loanAmount: Decimal?
    var loanDate: Date?
    var loanRate: Decimal?
    /// A subscription, and the last day to cancel it (from 1.24).
    var isSubscription: Bool?
    var cancelBy: Date?
}

struct PeriodBackup: Codable {
    var startDate: Date
    var endDate: Date
    var isCheckedIn: Bool
    var incomes: [IncomeEntryBackup]
    var fixedCosts: [PeriodFixedCostBackup]
    var budgets: [PeriodBudgetBackup]?
}

struct PeriodBudgetBackup: Codable {
    var categoryID: String?
    var amount: Decimal
    /// Moved between budgets in this period (from 1.24).
    var moved: Decimal?
}

struct IncomeEntryBackup: Codable {
    var name: String
    var amount: Decimal
    var isExtra: Bool
    var date: Date
    var sortOrder: Int
    var sourceKey: String
}

struct PeriodFixedCostBackup: Codable {
    var name: String
    var amount: Decimal
    var isSavings: Bool
    var sortOrder: Int
    var templateKey: String
    var detail: String
    var categoryID: String?
    var paidAmount: Decimal?
    var bankPaymentIDs: String?
    var markedPaid: Bool?
}

struct ExpenseBackup: Codable {
    var amount: Decimal
    var date: Date
    var note: String
    var createdAt: Date
    var categoryID: String?
    /// Your own note with a bank payment (from 1.20.3).
    var memo: String?
    var namedByYou: Bool?
    /// Your own name for the shop, and the account it was paid from (from 1.22).
    var shownName: String?
    var accountName: String?
    /// What was paid in another currency (from 1.21).
    var originalAmount: Decimal?
    var originalCurrency: String?
    var externalID: String?
    var source: String?
    var needsReview: Bool?
    var paymentMethod: String?
    /// Parts in other categories, and what it has to do with others. Missing before 1.17 and
    /// for ordinary payments.
    var parts: [ExpensePartBackup]?
    /// Categories it also counts for in full (from 1.19).
    var alsoCategoryIDs: [String]?
    var splitOthers: Int?
    var splitIncludesMe: Bool?
    /// Bank IDs (`IncomingBackup.externalID`) of the money that paid it back.
    var repaymentIDs: [String]?
    /// Its subcategory and trip (from 1.24).
    var subcategory: String?
    var tripKey: String?
}

struct ExpensePartBackup: Codable {
    var categoryID: String?
    var amount: Decimal
}

struct CashBackup: Codable {
    var counted: Decimal
    var countedAt: Date?
    var withdrawals: [CashWithdrawalBackup]
}

struct CashWithdrawalBackup: Codable {
    var externalID: String
    var amount: Decimal
    var date: Date
    var accountName: String
}

enum BackupError: LocalizedError {
    case unreadable

    var errorDescription: String? {
        switch self {
        case .unreadable: return L("This file isn't a Budget backup, or it's damaged.")
        }
    }
}

// MARK: - Backup, restore and CSV export

@MainActor
enum BackupManager {
    /// `stableIDs`: give each category the same ID every time (derived from its database ID), so an
    /// automatic backup only sees a change when something really changed.
    static func makeBackup(context: ModelContext, stableIDs: Bool = false) -> BackupFile {
        let categories = (try? context.fetch(FetchDescriptor<BudgetCategory>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        var ids: [PersistentIdentifier: String] = [:]
        for category in categories {
            ids[category.persistentModelID] = stableIDs ? BackupParts.stableID(for: category.persistentModelID)
                                                        : UUID().uuidString
        }
        func categoryID(of category: BudgetCategory?) -> String? {
            guard let category else { return nil }
            return ids[category.persistentModelID]
        }

        let sources = (try? context.fetch(FetchDescriptor<IncomeSource>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let templates = (try? context.fetch(FetchDescriptor<FixedCostTemplate>(sortBy: [SortDescriptor(\.sortOrder)]))) ?? []
        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let expenses = (try? context.fetch(FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.date)]))) ?? []
        let rule = PaydayRule.saved

        var categoryItems: [CategoryBackup] = []
        for category in categories {
            categoryItems.append(CategoryBackup(id: ids[category.persistentModelID] ?? UUID().uuidString,
                                                name: category.name, icon: category.icon,
                                                colorName: category.colorName, budget: category.startingBudget,
                                                carryOver: category.carryOver, sortOrder: category.sortOrder,
                                                carrySince: category.carrySince,
                                                subcategories: category.subList.isEmpty ? nil : category.subList))
        }

        var sourceItems: [IncomeSourceBackup] = []
        for source in sources {
            sourceItems.append(IncomeSourceBackup(key: source.key, name: source.name,
                                                  amount: source.money, sortOrder: source.sortOrder))
        }

        var templateItems: [FixedCostTemplateBackup] = []
        for template in templates {
            templateItems.append(FixedCostTemplateBackup(key: template.key, name: template.name,
                                                         amount: template.money,
                                                         frequency: template.frequencyRaw, mode: template.modeRaw,
                                                         anchorDate: template.anchorDate,
                                                         isSavings: template.isSavings,
                                                         sortOrder: template.sortOrder,
                                                         categoryID: categoryID(of: template.category),
                                                         bankKeys: template.bankKeys,
                                                         loanAmount: template.isLoan ? template.loanMoney : nil,
                                                         loanDate: template.isLoan ? template.loanDate : nil,
                                                         loanRate: template.isLoan ? template.loanRate : nil,
                                                         isSubscription: template.isSubscription ? true : nil,
                                                         cancelBy: template.cancelBy))
        }

        var periodItems: [PeriodBackup] = []
        for period in periods {
            var incomeItems: [IncomeEntryBackup] = []
            for income in period.incomes ?? [] {
                incomeItems.append(IncomeEntryBackup(name: income.name, amount: income.money,
                                                     isExtra: income.isExtra, date: income.date,
                                                     sortOrder: income.sortOrder, sourceKey: income.sourceKey))
            }
            var fixedItems: [PeriodFixedCostBackup] = []
            for cost in period.fixedCosts ?? [] {
                fixedItems.append(PeriodFixedCostBackup(name: cost.name, amount: cost.money,
                                                        isSavings: cost.isSavings, sortOrder: cost.sortOrder,
                                                        templateKey: cost.templateKey, detail: cost.detail,
                                                        categoryID: categoryID(of: cost.category),
                                                        paidAmount: cost.paidMoney,
                                                        bankPaymentIDs: cost.bankPaymentIDs,
                                                        markedPaid: cost.markedPaid))
            }
            let budgetItems = (period.budgets ?? []).map { item in
                PeriodBudgetBackup(categoryID: categoryID(of: item.category), amount: item.money,
                                   moved: item.movedMoney == 0 ? nil : item.movedMoney)
            }
            periodItems.append(PeriodBackup(startDate: period.startDate, endDate: period.endDate,
                                            isCheckedIn: period.isCheckedIn,
                                            incomes: incomeItems, fixedCosts: fixedItems,
                                            budgets: budgetItems))
        }

        let incomingModels = (try? context.fetch(FetchDescriptor<IncomingPayment>(sortBy: [SortDescriptor(\.date)]))) ?? []
        var repaymentIDs: [PersistentIdentifier: [String]] = [:]
        for payment in incomingModels {
            if let expense = payment.expense {
                repaymentIDs[expense.persistentModelID, default: []].append(payment.externalID)
            }
        }

        var expenseItems: [ExpenseBackup] = []
        for expense in expenses {
            let parts = expense.sortedParts.map {
                ExpensePartBackup(categoryID: categoryID(of: $0.category), amount: $0.money)
            }
            let also = expense.alsoCounted.compactMap { categoryID(of: $0) }
            expenseItems.append(ExpenseBackup(amount: expense.money, date: expense.date, note: expense.note,
                                              createdAt: expense.createdAt,
                                              categoryID: categoryID(of: expense.category),
                                              memo: expense.memo.isEmpty ? nil : expense.memo,
                                              namedByYou: expense.namedByYou ? true : nil,
                                              shownName: expense.shownName.isEmpty ? nil : expense.shownName,
                                              accountName: expense.accountName.isEmpty ? nil : expense.accountName,
                                              originalAmount: expense.originalCurrency.isEmpty ? nil : expense.originalMoney,
                                              originalCurrency: expense.originalCurrency.isEmpty ? nil : expense.originalCurrency,
                                              externalID: expense.externalID, source: expense.source,
                                              needsReview: expense.needsReview,
                                              paymentMethod: expense.paymentMethod,
                                              parts: parts.isEmpty ? nil : parts,
                                              alsoCategoryIDs: also.isEmpty ? nil : also,
                                              splitOthers: expense.splitOthers > 0 ? expense.splitOthers : nil,
                                              splitIncludesMe: expense.splitOthers > 0 ? expense.splitIncludesMe : nil,
                                              repaymentIDs: repaymentIDs[expense.persistentModelID]?.sorted(),
                                              subcategory: expense.subName.isEmpty ? nil : expense.subName,
                                              tripKey: expense.tripKey.isEmpty ? nil : expense.tripKey))
        }

        let ruleModels = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
        var ruleItems: [RuleBackup] = []
        for item in ruleModels {
            ruleItems.append(RuleBackup(pattern: item.pattern, categoryID: categoryID(of: item.category),
                                        limit: item.limit == .any ? nil : item.limitRaw,
                                        limitAmount: item.limit == .any ? nil : item.limitMoney,
                                        isTrusted: item.isTrusted ? true : nil))
        }

        let goalModels = (try? context.fetch(FetchDescriptor<SavingsGoal>())) ?? []
        var goalItems: [GoalBackup] = []
        for goal in goalModels {
            goalItems.append(GoalBackup(name: goal.name, targetAmount: goal.target, deadline: goal.deadline,
                                        savedAmount: goal.saved, linkedSavingsKey: goal.linkedSavingsKey,
                                        createdAt: goal.createdAt, icon: goal.icon,
                                        place: goal.placeRaw.isEmpty ? nil : goal.placeRaw,
                                        key: goal.key.isEmpty ? nil : goal.key,
                                        transferKeys: goal.transferKeys.isEmpty ? nil : goal.transferKeys,
                                        transfersSince: goal.transfersSince,
                                        countedIDs: goal.countedIDs.isEmpty ? nil : goal.countedIDs))
        }

        let plannedModels = (try? context.fetch(FetchDescriptor<PlannedPayment>(sortBy: [SortDescriptor(\.date)]))) ?? []
        let plannedItems = plannedModels.map { item in
            PlannedPaymentBackup(key: item.key, name: item.name, amount: item.money, date: item.date,
                                 note: item.note, isPaid: item.isPaid, paidDate: item.paidDate,
                                 payeeKey: item.payeeKey, payeeName: item.payeeName, externalID: item.externalID,
                                 paymentMethod: item.paymentMethod,
                                 repeats: item.repeats == .never ? nil : item.repeats,
                                 seriesKey: item.seriesKey.isEmpty ? nil : item.seriesKey,
                                 repeatDay: item.repeats == .never ? nil : item.repeatDay)
        }

        let withdrawalModels = (try? context.fetch(FetchDescriptor<CashWithdrawal>())) ?? []
        let withdrawalItems = withdrawalModels.map { item in
            CashWithdrawalBackup(externalID: item.externalID, amount: item.money, date: item.date,
                                 accountName: item.accountName)
        }

        let incomingItems = incomingModels.map { item in
            IncomingBackup(externalID: item.externalID, name: item.name, amount: item.money, date: item.date,
                           accountName: item.accountName, details: item.details, kind: item.kindRaw,
                           people: item.people > 1 ? item.people : nil)
        }

        let payday = PaydayBackup(day: rule.day, saturday: rule.saturday.rawValue, sunday: rule.sunday.rawValue)
        let expectedItems = ((try? context.fetch(FetchDescriptor<ExpectedIncome>())) ?? []).map { item in
            ExpectedIncomeBackup(key: item.key, name: item.name, amount: item.money, date: item.date,
                                 repeatsYearly: item.repeatsYearly)
        }

        let tripItems = ((try? context.fetch(FetchDescriptor<TripBudget>())) ?? []).map { item in
            TripBackup(key: item.key, name: item.name, icon: item.icon, colorName: item.colorName, amount: item.money,
                       startDate: item.startDate, endDate: item.endDate, countsAll: item.countsAll, reserves: item.reserves)
        }

        return BackupFile(version: 1, createdAt: .now, payday: payday,
                          categories: categoryItems, incomeSources: sourceItems,
                          fixedCostTemplates: templateItems, periods: periodItems, expenses: expenseItems,
                          rules: ruleItems, goals: goalItems, plannedPayments: plannedItems,
                          cash: CashBackup(counted: CashWallet.counted, countedAt: CashWallet.countedAt,
                                           withdrawals: withdrawalItems),
                          shopTypes: MerchantCodes.choices,
                          incoming: incomingItems,
                          expectedIncome: expectedItems.isEmpty ? nil : expectedItems,
                          trips: tripItems.isEmpty ? nil : tripItems)
    }

    /// Writes a backup to a temporary file and returns its URL (for the share sheet).
    static func writeBackupFile(context: ModelContext) throws -> URL {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(makeBackup(context: context))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Budget backup \(todayStamp).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    static func decode(_ data: Data) throws -> BackupFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(BackupFile.self, from: data)
        } catch {
            throw BackupError.unreadable
        }
    }

    /// Replaces all data with the backup.
    static func restore(_ backup: BackupFile, context: ModelContext) {
        PeriodManager.resetAllData(context: context)

        PaydayRule(day: backup.payday.day,
                   saturday: WeekendShift(rawValue: backup.payday.saturday) ?? PaydayRule.standard.saturday,
                   sunday: WeekendShift(rawValue: backup.payday.sunday) ?? PaydayRule.standard.sunday)
            .save()

        var categories: [String: BudgetCategory] = [:]
        for item in backup.categories {
            let category = BudgetCategory(name: item.name, icon: item.icon, colorName: item.colorName,
                                          budget: item.budget, carryOver: item.carryOver, sortOrder: item.sortOrder)
            category.carrySince = item.carrySince
            category.subList = item.subcategories ?? []
            context.insert(category)
            categories[item.id] = category
        }
        func categoryFor(_ id: String?) -> BudgetCategory? {
            guard let id else { return nil }
            return categories[id]
        }

        for item in backup.incomeSources {
            let source = IncomeSource(name: item.name, amount: item.amount, sortOrder: item.sortOrder)
            source.key = item.key
            context.insert(source)
        }

        for item in backup.fixedCostTemplates {
            let template = FixedCostTemplate(name: item.name, amount: item.amount,
                                             frequency: CostFrequency(rawValue: item.frequency) ?? .monthly,
                                             mode: ChargeMode(rawValue: item.mode) ?? .whenDue,
                                             anchorDate: item.anchorDate, isSavings: item.isSavings,
                                             sortOrder: item.sortOrder)
            template.key = item.key
            template.bankKeys = item.bankKeys ?? ""
            template.loanMoney = item.loanAmount ?? 0
            template.loanDate = item.loanDate
            template.loanRate = item.loanRate ?? 0
            template.isSubscription = item.isSubscription ?? false
            template.cancelBy = item.cancelBy
            context.insert(template)
            template.category = categoryFor(item.categoryID)
        }

        for item in backup.periods {
            let period = BudgetPeriod(startDate: item.startDate, endDate: item.endDate, isCheckedIn: item.isCheckedIn)
            context.insert(period)
            for budget in item.budgets ?? [] {
                guard let category = categoryFor(budget.categoryID) else { continue }
                let periodBudget = PeriodBudget(amount: budget.amount)
                periodBudget.movedMoney = budget.moved ?? 0
                context.insert(periodBudget)
                periodBudget.period = period
                periodBudget.category = category
            }
            for income in item.incomes {
                let entry = IncomeEntry(name: income.name, amount: income.amount, isExtra: income.isExtra,
                                        date: income.date, sortOrder: income.sortOrder, sourceKey: income.sourceKey)
                context.insert(entry)
                entry.period = period
            }
            for fixed in item.fixedCosts {
                let cost = PeriodFixedCost(name: fixed.name, amount: fixed.amount, isSavings: fixed.isSavings,
                                           sortOrder: fixed.sortOrder, templateKey: fixed.templateKey,
                                           detail: fixed.detail)
                cost.paidMoney = fixed.paidAmount ?? 0
                cost.bankPaymentIDs = fixed.bankPaymentIDs ?? ""
                cost.markedPaid = fixed.markedPaid ?? false
                context.insert(cost)
                cost.period = period
                cost.category = categoryFor(fixed.categoryID)
            }
        }

        var repaid: [String: Expense] = [:]
        for item in backup.expenses {
            let expense = Expense(amount: item.amount, date: item.date, note: item.note,
                                  category: nil)
            expense.createdAt = item.createdAt
            expense.externalID = item.externalID ?? ""
            expense.memo = item.memo ?? ""
            expense.namedByYou = item.namedByYou ?? false
            expense.shownName = item.shownName ?? ""
            expense.accountName = item.accountName ?? ""
            expense.originalMoney = item.originalAmount ?? 0
            expense.originalCurrency = item.originalCurrency ?? ""
            expense.source = item.source ?? ""
            expense.needsReview = item.needsReview ?? false
            expense.paymentMethod = item.paymentMethod ?? ""
            expense.splitOthers = item.splitOthers ?? 0
            expense.splitIncludesMe = item.splitIncludesMe ?? true
            expense.subName = item.subcategory ?? ""
            expense.tripKey = item.tripKey ?? ""
            context.insert(expense)
            expense.category = categoryFor(item.categoryID)
            for (index, part) in (item.parts ?? []).enumerated() {
                let model = ExpensePart(amount: part.amount, sortOrder: index)
                context.insert(model)
                model.expense = expense
                model.category = categoryFor(part.categoryID)
                expense.hasParts = true
            }
            let also = (item.alsoCategoryIDs ?? []).compactMap { categoryFor($0) }
            if !also.isEmpty {
                expense.setAlso(also)
            }
            for id in item.repaymentIDs ?? [] {
                repaid[id] = expense
            }
        }

        for item in backup.rules ?? [] {
            let rule = CategoryRule(pattern: item.pattern)
            context.insert(rule)
            rule.category = categoryFor(item.categoryID)
            rule.limitRaw = item.limit ?? ""
            rule.limitMoney = item.limitAmount ?? 0
            rule.isTrusted = item.isTrusted ?? false
        }

        for item in backup.goals ?? [] {
            let goal = SavingsGoal(name: item.name, targetAmount: item.targetAmount, deadline: item.deadline,
                                   savedAmount: item.savedAmount, linkedSavingsKey: item.linkedSavingsKey ?? "")
            goal.createdAt = item.createdAt
            goal.icon = item.icon
            goal.placeRaw = item.place ?? ""
            if let key = item.key { goal.key = key }
            goal.transferKeys = item.transferKeys ?? ""
            goal.transfersSince = item.transfersSince
            goal.countedIDs = item.countedIDs ?? ""
            context.insert(goal)
        }

        for item in backup.plannedPayments ?? [] {
            let payment = PlannedPayment(name: item.name, amount: item.amount, date: item.date, note: item.note)
            payment.key = item.key
            payment.isPaid = item.isPaid
            payment.paidDate = item.paidDate
            payment.payeeKey = item.payeeKey
            payment.payeeName = item.payeeName
            payment.externalID = item.externalID
            payment.paymentMethod = item.paymentMethod ?? ""
            payment.repeats = item.repeats ?? .never
            payment.seriesKey = item.seriesKey ?? ""
            payment.repeatDay = item.repeatDay ?? 1
            context.insert(payment)
        }

        for item in backup.trips ?? [] {
            let trip = TripBudget(name: item.name, icon: item.icon, colorName: item.colorName, amount: item.amount,
                                  startDate: item.startDate, endDate: item.endDate)
            trip.key = item.key
            trip.countsAll = item.countsAll
            trip.reserves = item.reserves
            context.insert(trip)
        }

        for item in backup.expectedIncome ?? [] {
            let income = ExpectedIncome(name: item.name, amount: item.amount, date: item.date,
                                        repeatsYearly: item.repeatsYearly)
            income.key = item.key
            context.insert(income)
        }

        // Their income entries, cash and refunds are restored above with the rest.
        for item in backup.incoming ?? [] {
            let payment = IncomingPayment(externalID: item.externalID, name: item.name, amount: item.amount,
                                          date: item.date, accountName: item.accountName, details: item.details)
            payment.kindRaw = item.kind
            payment.people = item.people ?? 1
            context.insert(payment)
            if let expense = repaid[item.externalID] {
                payment.expense = expense
                expense.repaidMoney += payment.money
                expense.repaidPeople += payment.people
            }
        }

        if let shopTypes = backup.shopTypes {
            MerchantCodes.choices = shopTypes
        }

        if let cash = backup.cash {
            CashWallet.restore(counted: cash.counted, countedAt: cash.countedAt)
            for item in cash.withdrawals {
                context.insert(CashWithdrawal(externalID: item.externalID, amount: item.amount,
                                              date: item.date, accountName: item.accountName))
            }
        }

        context.saveOrReport()
        PeriodManager.ensureCurrentPeriod(context: context)
        BudgetCarry.refresh(context: context)
    }

    /// Expenses and fixed costs as CSV. Uses ";" when the device uses a decimal comma,
    /// so Excel/Numbers open it correctly.
    static func writeCSV(context: ModelContext) throws -> URL {
        func field(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let separator = AppFormat.locale.decimalSeparator == "," ? ";" : ","
        let dateStyle = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()

        let periods = (try? context.fetch(FetchDescriptor<BudgetPeriod>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
        let expenses = (try? context.fetch(FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.date)]))) ?? []

        func periodTitle(for date: Date) -> String {
            guard let period = periods.first(where: { $0.contains(date) }) else { return "" }
            return AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay)
        }

        var rows: [(date: Date, line: String)] = []
        for expense in expenses {
            // One line per category, for what it cost you there (so without what others paid back).
            for share in expense.shares {
                let line = [
                    expense.date.formatted(dateStyle),
                    "Variable",
                    share.amount.editableAmount,
                    field(share.category?.name ?? ""),
                    field(expense.note),
                    field(periodTitle(for: expense.date)),
                ].joined(separator: separator)
                rows.append((expense.date, line))
            }
        }
        for period in periods {
            let title = AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay)
            for cost in period.sortedFixedCosts {
                let line = [
                    period.startDate.formatted(dateStyle),
                    cost.isSavings ? "Savings" : "Fixed",
                    cost.money.editableAmount,
                    field(cost.category?.name ?? ""),
                    field(cost.name),
                    field(title),
                ].joined(separator: separator)
                rows.append((period.startDate, line))
            }
        }
        rows.sort { $0.date < $1.date }

        let header = ["Date", "Type", "Amount", "Category", "Description", "Period"].joined(separator: separator)
        let csv = "\u{FEFF}" + ([header] + rows.map { $0.line }).joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Budget expenses \(todayStamp).csv")
        try csv.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static var todayStamp: String {
        Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }
}
