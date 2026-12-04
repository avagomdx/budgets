import SwiftUI
import SwiftData
import Charts

// MARK: - Budget and suggestion (category screen)

/// The category's budget for one period, editable, with a suggestion from your past spending.
struct CategoryBudgetSection: View {
    let category: BudgetCategory
    let period: BudgetPeriod
    let suggestion: SpendingAnalysis.Suggestion?

    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @State private var text: String
    @State private var message: String?

    init(category: BudgetCategory, period: BudgetPeriod, suggestion: SpendingAnalysis.Suggestion?) {
        self.category = category
        self.period = period
        self.suggestion = suggestion
        let budget = period.budget(for: category)
        _text = State(initialValue: budget > 0 ? budget.editableAmount : "")
    }

    private var later: [BudgetPeriod] {
        periods.filter { $0.startDate > period.startDate }
    }

    private var currentBudget: Decimal { period.budget(for: category) }

    var body: some View {
        Section {
            HStack {
                Text("Budget")
                Spacer()
                AmountField(placeholder: "None", text: $text)
                    .frame(maxWidth: 150)
            }

            if let suggestion {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Suggested: \(suggestion.amount.asCurrency)", systemImage: "wand.and.stars")
                            .fontWeight(.medium)
                        Spacer()
                        if suggestion.amount != currentBudget {
                            Button("Use") {
                                text = suggestion.amount > 0 ? suggestion.amount.editableAmount : ""
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    Text(suggestionText(suggestion))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Label("A suggestion appears once Budget has seen two full periods of your payments.",
                      systemImage: "wand.and.stars")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !later.isEmpty {
                Button {
                    for item in later {
                        PeriodManager.setBudget(currentBudget, for: category, in: item, context: context)
                    }
                    message = later.count == 1
                        ? "The next period has this budget too."
                        : "The \(later.count) later periods have this budget too."
                } label: {
                    Label("Use in later periods too", systemImage: "arrow.right.to.line")
                }
            }
        } header: {
            Text("Budget · " + AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
        } footer: {
            Text("Only for this period. A new period starts with the budgets of the period before it.")
        }
        .onChange(of: text) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            if let value = trimmed.isEmpty ? 0 : trimmed.amountValue {
                PeriodManager.setBudget(value, for: category, in: period, context: context)
            }
        }
        .alert("Budget", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func suggestionText(_ suggestion: SpendingAnalysis.Suggestion) -> String {
        var text = "The middle of what you spent in the last \(suggestion.periodCount) periods"
        if suggestion.low != suggestion.high {
            text += " (between \(suggestion.low.asCurrency) and \(suggestion.high.asCurrency))"
        }
        text += ", rounded up."
        if suggestion.toCheckCount > 0 {
            let payments = suggestion.toCheckCount == 1 ? "1 payment" : "\(suggestion.toCheckCount) payments"
            text += " \(payments) to check could still change it."
        }
        return text
    }
}

// MARK: - History per period (category screen)

struct CategoryHistorySection: View {
    struct Row: Identifiable {
        let range: SpendingAnalysis.Range
        let total: SpendingAnalysis.Total
        var id: Date { range.start }
    }

    let category: BudgetCategory
    /// Newest first.
    let rows: [Row]
    let budget: Decimal
    let isComplete: (SpendingAnalysis.Range) -> Bool

    var body: some View {
        Section {
            Chart {
                ForEach(Array(rows.prefix(6).reversed())) { row in
                    BarMark(x: .value("Period", row.range.shortTitle), y: .value("Spent", row.total.counted.double))
                        .foregroundStyle(category.color.opacity(row.range.isCurrent ? 0.5 : 1))
                    if row.total.toCheck > 0 {
                        BarMark(x: .value("Period", row.range.shortTitle), y: .value("Spent", row.total.toCheck.double))
                            .foregroundStyle(Color.orange.opacity(0.45))
                    }
                }
                if budget > 0 {
                    RuleMark(y: .value("Budget", budget.double))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                }
            }
            .chartYAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(Decimal(amount).rounded(scale: 0).asCurrency)
                        }
                    }
                }
            }
            .frame(height: 170)
            .padding(.vertical, 6)

            ForEach(rows) { row in
                NavigationLink {
                    CategoryPeriodPaymentsView(category: category, range: row.range)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.range.title)
                            if row.total.toCheckCount > 0 {
                                Text("+ \(row.total.toCheck.asCurrency) to check")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            } else if !row.range.isCurrent && !isComplete(row.range) {
                                Text("Not all payments known")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(row.total.counted.asCurrency)
                            .monospacedDigit()
                    }
                }
            }
        } header: {
            Text("Spent per period")
        } footer: {
            Text("Includes payments from before you used Budget, from your bank's history. Orange: payments Budget isn't sure about. They count once you check them. The dashed line is this period's budget.")
        }
    }
}

// MARK: - One category in one period

struct CategoryPeriodPaymentsView: View {
    let category: BudgetCategory
    let range: SpendingAnalysis.Range

    @Environment(\.modelContext) private var context
    @Query private var expenses: [Expense]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var rules: [CategoryRule]
    @State private var history = SpendingHistory.shared
    @State private var editing: Expense?

    var body: some View {
        let _ = (history.version, rules.count)
        let data = SpendingAnalysis.Inputs(context: context, expenses: expenses, categories: categories, periods: periods)
        let id = category.persistentModelID
        let entries = SpendingAnalysis.entries(in: range, data: data).filter { $0.category?.persistentModelID == id }
        let counted = entries.filter(\.counts)
        let toCheck = entries.filter(\.needsCheck)

        List {
            if !toCheck.isEmpty {
                Section {
                    ForEach(toCheck) { entry in
                        PaymentCheckRow(name: entry.name, detail: entry.date.dayTitle + " · " + entry.reason,
                                        amount: entry.amount, merchantKey: entry.merchantKey,
                                        suggested: entry.category, categories: categories)
                    }
                } header: {
                    Text("To check")
                } footer: {
                    Text("Your choice counts for every payment to that shop, also later ones.")
                }
            }

            Section {
                if counted.isEmpty {
                    Text("Nothing in this period").foregroundStyle(.secondary)
                }
                ForEach(counted) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name.isEmpty ? "Payment" : entry.name).lineLimit(1)
                            Text(entry.date.dayTitle + (entry.isExpense ? "" : " · " + entry.reason))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(entry.amount.asCurrency).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if case .expense(let expense) = entry.source { editing = expense }
                    }
                    .contextMenu {
                        if !entry.isExpense {
                            CategoryChoiceMenu(merchantKey: entry.merchantKey, categories: categories)
                        }
                    }
                }
            } header: {
                Text("Counted · " + counted.reduce(Decimal(0)) { $0 + $1.amount }.asCurrency)
            } footer: {
                Text("Tap an expense to change it. Touch and hold a payment from your bank's history to put that shop in another category.")
            }
        }
        .navigationTitle(category.name + " · " + range.shortTitle)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { expense in
            ExpenseFormView(expense: expense)
        }
    }
}

/// A payment (or shop) waiting for your OK: belongs to the suggestion, another category, or nothing.
struct PaymentCheckRow: View {
    let name: String
    let detail: String
    let amount: Decimal
    let merchantKey: String
    let suggested: BudgetCategory?
    let categories: [BudgetCategory]

    @Environment(\.modelContext) private var context

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.isEmpty ? "Payment" : name).lineLimit(1)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Text(amount.asCurrency).monospacedDigit()
            }
            HStack(spacing: 8) {
                if let suggested {
                    Button {
                        SpendingAnalysis.assign(merchant: merchantKey, to: suggested, context: context)
                    } label: {
                        Label(suggested.name, systemImage: "checkmark")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Menu {
                    CategoryChoiceMenu(merchantKey: merchantKey, categories: categories)
                } label: {
                    Label(suggested == nil ? "Choose" : "Other", systemImage: "tag")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}

/// Menu items: every category, and "not spending".
struct CategoryChoiceMenu: View {
    let merchantKey: String
    let categories: [BudgetCategory]

    @Environment(\.modelContext) private var context

    var body: some View {
        ForEach(categories) { category in
            Button {
                SpendingAnalysis.assign(merchant: merchantKey, to: category, context: context)
            } label: {
                Label(category.name, systemImage: category.icon)
            }
        }
        Divider()
        Button(role: .destructive) {
            SpendingAnalysis.exclude(merchant: merchantKey, context: context)
        } label: {
            Label("Not spending (don't count)", systemImage: "nosign")
        }
    }
}

// MARK: - Check payments

/// Past payments Budget isn't sure about, per shop, so one tap settles all payments to that shop.
struct CheckPaymentsView: View {
    /// Only payments suggested for this category; nil = all, including ones without a category.
    var category: BudgetCategory?

    @Environment(\.modelContext) private var context
    @Query private var expenses: [Expense]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var rules: [CategoryRule]
    @State private var history = SpendingHistory.shared

    struct Shop: Identifiable {
        let id: String
        let name: String
        let count: Int
        let total: Decimal
        let suggested: BudgetCategory?
        let reason: String
        let last: Date
    }

    var body: some View {
        let _ = (history.version, rules.count)
        let shops = Self.shops(context: context, expenses: expenses, categories: categories, periods: periods,
                               category: category)

        List {
            if shops.isEmpty {
                Section {
                    Label("Nothing to check", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                } footer: {
                    Text("Every payment of the past year has a category Budget is sure about.")
                }
            } else {
                Section {
                    ForEach(shops) { shop in
                        PaymentCheckRow(name: shop.name,
                                        detail: (shop.count == 1 ? "1 payment" : "\(shop.count) payments")
                                            + " · last " + shop.last.formatted(.dateTime.day().month(.abbreviated))
                                            + " · " + shop.reason,
                                        amount: shop.total, merchantKey: shop.id, suggested: shop.suggested,
                                        categories: categories)
                    }
                } footer: {
                    Text("Payments from your bank's history that Budget isn't sure about. They count towards a category, and towards its suggested budget, once you check them. Your choice is remembered for that shop.")
                }
            }
        }
        .navigationTitle(category.map { "Check · " + $0.name } ?? "Check payments")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Payments to check over the last 12 periods, grouped per shop, biggest total first.
    static func shops(context: ModelContext, expenses: [Expense], categories: [BudgetCategory],
                      periods: [BudgetPeriod], category: BudgetCategory?) -> [Shop] {
        let data = SpendingAnalysis.Inputs(context: context, expenses: expenses, categories: categories, periods: periods)
        let ranges = SpendingAnalysis.ranges(periods: periods)
        let entries = ranges.flatMap { SpendingAnalysis.entries(in: $0, data: data) }.filter(\.needsCheck)
        let wanted = category.map { id in entries.filter { $0.category?.persistentModelID == id.persistentModelID } } ?? entries
        return Dictionary(grouping: wanted, by: \.merchantKey).map { key, items in
            Shop(id: key, name: items.first?.name ?? key, count: items.count,
                 total: items.reduce(Decimal(0)) { $0 + $1.amount }, suggested: items.first?.category,
                 reason: items.first?.reason ?? "", last: items.map(\.date).max() ?? .now)
        }
        .sorted { $0.total > $1.total }
    }
}

// MARK: - Suggest all budgets

struct SuggestBudgetsView: View {
    let period: BudgetPeriod

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var expenses: [Expense]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @State private var history = SpendingHistory.shared
    @State private var chosen: Set<PersistentIdentifier>?
    @State private var alsoLater = true

    var body: some View {
        let _ = history.version
        let data = SpendingAnalysis.Inputs(context: context, expenses: expenses, categories: categories, periods: periods)
        let suggestions = SpendingAnalysis.suggestions(for: categories, data: data,
                                                       ranges: SpendingAnalysis.ranges(periods: periods))
        let changes = categories.filter { category in
            guard let suggestion = suggestions[category.persistentModelID] else { return false }
            return suggestion.amount != period.budget(for: category)
        }
        let selected = chosen ?? Set(changes.map(\.persistentModelID))
        let later = periods.filter { $0.startDate > period.startDate }

        List {
            if suggestions.isEmpty {
                Section {
                    Text("Budget needs two full periods of your payments to suggest budgets. Get your bank's history under Plan → Spending per category, or wait until you've used Budget a bit longer.")
                        .foregroundStyle(.secondary)
                }
            } else if changes.isEmpty {
                Section {
                    Label("Your budgets already match the suggestions.", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
            } else {
                Section {
                    ForEach(changes) { category in
                        let suggestion = suggestions[category.persistentModelID]!
                        let id = category.persistentModelID
                        Toggle(isOn: Binding(get: { selected.contains(id) }, set: { on in
                            var next = selected
                            if on { next.insert(id) } else { next.remove(id) }
                            chosen = next
                        })) {
                            HStack(spacing: 12) {
                                CategoryIcon(category: category)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(category.name)
                                    Text("\(budgetText(period.budget(for: category))) → \(budgetText(suggestion.amount))")
                                        .font(.subheadline.weight(.medium))
                                        .monospacedDigit()
                                    Text("Spent \(suggestion.low.asCurrency) – \(suggestion.high.asCurrency) per period"
                                         + (suggestion.toCheckCount > 0 ? " · \(suggestion.toCheckCount) to check" : ""))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Suggested for " + AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
                } footer: {
                    Text("Each suggestion is the middle of what you spent in your last full periods, rounded up. Check uncertain payments first for better suggestions.")
                }

                if !later.isEmpty {
                    Section {
                        Toggle("Also for later periods", isOn: $alsoLater)
                    }
                }
            }

            Section {
                NavigationLink {
                    CheckPaymentsView()
                } label: {
                    Label("Check uncertain payments", systemImage: "checklist")
                }
            }
        }
        .navigationTitle("Suggested budgets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") {
                    for category in changes where selected.contains(category.persistentModelID) {
                        guard let amount = suggestions[category.persistentModelID]?.amount else { continue }
                        PeriodManager.setBudget(amount, for: category, in: period, context: context)
                        if alsoLater {
                            for item in later {
                                PeriodManager.setBudget(amount, for: category, in: item, context: context)
                            }
                        }
                    }
                    dismiss()
                }
                .fontWeight(.semibold)
                .disabled(selected.isEmpty)
            }
        }
    }

    private func budgetText(_ amount: Decimal) -> String {
        amount > 0 ? amount.asCurrency : "None"
    }
}

// MARK: - Spending per category (Plan → Insights)

struct SpendingHistoryView: View {
    @Environment(\.modelContext) private var context
    @Query private var expenses: [Expense]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var connections: [BankConnection]
    @Query private var rules: [CategoryRule]
    @State private var history = SpendingHistory.shared
    @State private var fetching = false
    @State private var message: String?

    private var hasBank: Bool { connections.contains { $0.isValid } }

    var body: some View {
        let _ = (history.version, rules.count)
        let data = SpendingAnalysis.Inputs(context: context, expenses: expenses, categories: categories, periods: periods)
        let ranges = SpendingAnalysis.ranges(periods: periods)
        let complete = ranges.filter { data.isComplete($0) }
        let entriesPerRange = complete.prefix(6).map { SpendingAnalysis.entries(in: $0, data: data) }
        let toCheck = CheckPaymentsView.shops(context: context, expenses: expenses, categories: categories,
                                              periods: periods, category: nil).count
        let current = periods.last { $0.isCurrent } ?? periods.last

        List {
            Section {
                if let coveredFrom = data.coveredFrom {
                    LabeledContent("Payments known from", value: coveredFrom.formatted(date: .abbreviated, time: .omitted))
                }
                LabeledContent("Full periods", value: "\(complete.count)")
                if hasBank {
                    Button {
                        fetchHistory()
                    } label: {
                        HStack {
                            Label("Get history from your bank", systemImage: "arrow.down.circle")
                            Spacer()
                            if fetching { ProgressView() }
                        }
                    }
                    .disabled(fetching)
                }
            } header: {
                Text("History")
            } footer: {
                Text("Right after you connect a bank, it often gives a year or more of payments; later, often only 90 days. Budget fetches the history when you connect a bank. For more history, connect your bank again (Settings → Bank connections) and it's fetched right away.")
            }

            Section {
                NavigationLink {
                    CheckPaymentsView()
                } label: {
                    LabeledContent {
                        Text(toCheck == 0 ? "None" : "\(toCheck)")
                            .foregroundStyle(toCheck == 0 ? Color.secondary : Color.orange)
                    } label: {
                        Label("Shops to check", systemImage: "checklist")
                    }
                }
                if let current {
                    NavigationLink {
                        SuggestBudgetsView(period: current)
                    } label: {
                        Label("Suggest budgets", systemImage: "wand.and.stars")
                    }
                }
            }

            Section {
                ForEach(categories) { category in
                    let values = entriesPerRange.map { SpendingAnalysis.total(for: category, in: $0).counted }
                    if let current {
                        NavigationLink {
                            CategoryDetailView(category: category, period: current)
                        } label: {
                            HStack(spacing: 12) {
                                CategoryIcon(category: category)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(category.name)
                                    if !values.isEmpty {
                                        Text("Usually \(SpendingAnalysis.median(values).asCurrency) per period")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Per category")
            } footer: {
                Text("\"Usually\": the middle of your last \(min(complete.count, 6)) full periods. Tap a category for every period and its payments.")
            }
        }
        .navigationTitle("Spending per category")
        .navigationBarTitleDisplayMode(.inline)
        .alert("History", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func fetchHistory() {
        fetching = true
        Task {
            do {
                let from = try await SpendingHistory.shared.fetchLongHistory(context: context)
                message = from.map { "Budget now knows your payments from \($0.formatted(date: .long, time: .omitted))." }
                    ?? "Your bank didn't send older payments."
            } catch {
                message = error.localizedDescription
            }
            fetching = false
        }
    }
}

// MARK: - Shop types (Settings)

/// Per shop type (merchant category codes the bank sends with card payments): which category it
/// goes to. Your rules per shop still go first.
struct ShopTypesView: View {
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @State private var history = SpendingHistory.shared
    @State private var choices = MerchantCodes.choices

    struct Stat {
        var count = 0
        var names: [String: Int] = [:]

        /// The most frequent shops, e.g. "Shell, Tango".
        var examples: String {
            names.sorted { $0.value > $1.value }.prefix(3).map(\.key).joined(separator: ", ")
        }
    }

    /// Payments per shop type in your history.
    static func stats(_ payments: [HistoryPayment]) -> [String: Stat] {
        var result: [String: Stat] = [:]
        for payment in payments {
            guard let key = MerchantCodes.key(for: payment.mcc) else { continue }
            var stat = result[key, default: Stat()]
            stat.count += 1
            let name = payment.name.isEmpty ? "Payment" : payment.name
            stat.names[name, default: 0] += 1
            result[key] = stat
        }
        return result
    }

    var body: some View {
        let _ = history.version
        let stats = Self.stats(history.payments)
        let otherCodes = stats.keys.filter { $0.hasPrefix("code ") }.sorted()

        List {
            if stats.isEmpty {
                Section {
                    Label("None of your payments has a shop type yet.", systemImage: "info.circle")
                } footer: {
                    Text("Banks send a shop type (merchant category code) with card payments, but not every bank does. Without them, Budget goes by the shop's name and your rules (Settings → Category rules).")
                }
            }

            Section {
                ForEach(MerchantCodes.groups, id: \.description) { group in
                    row(key: group.description,
                        title: MerchantCodes.title(forKey: group.description),
                        codes: "Codes " + MerchantCodes.codesText(group),
                        automatic: AutoCategory.category(for: group.categoryNames, in: categories)?.name,
                        stat: stats[group.description])
                }
            } header: {
                Text("Shop types")
            } footer: {
                Text("Automatic: Budget picks the category whose name fits. Ask me: these payments always wait for your OK. Your rules per shop still go first.")
            }

            if !otherCodes.isEmpty {
                Section {
                    ForEach(otherCodes, id: \.self) { key in
                        row(key: key, title: MerchantCodes.title(forKey: key), codes: nil, automatic: nil, stat: stats[key])
                    }
                } header: {
                    Text("Other codes in your payments")
                } footer: {
                    Text("Codes your banks sent that aren't in a shop type above.")
                }
            }
        }
        .navigationTitle("Shop types")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(key: String, title: String, codes: String?, automatic: String?, stat: Stat?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Picker(title, selection: Binding(get: { choices[key] ?? "auto" }, set: { set($0, for: key) })) {
                    Text(automatic.map { "Automatic (\($0))" } ?? "Automatic (none)").tag("auto")
                    Text("Ask me").tag("ask")
                    ForEach(categories) { category in
                        Text(category.name).tag("category:" + category.name)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            let usage = stat.map { ($0.count == 1 ? "1 payment" : "\($0.count) payments") + " · " + $0.examples }
            let detail = [codes, usage].compactMap { $0 }.joined(separator: " · ")
            if !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func set(_ value: String, for key: String) {
        switch value {
        case "ask": MerchantCodes.setChoice(.ask, forKey: key)
        case let name where name.hasPrefix("category:"):
            MerchantCodes.setChoice(.category(String(name.dropFirst("category:".count))), forKey: key)
        default: MerchantCodes.setChoice(.automatic, forKey: key)
        }
        choices = MerchantCodes.choices
        SpendingHistory.shared.touch()
    }
}
