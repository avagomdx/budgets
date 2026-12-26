import Charts
import SwiftData
import SwiftUI

// MARK: - Numbers

/// What went out in a stretch of time, for one or more periods.
@MainActor
struct SpendingReport {
    struct Category: Identifiable {
        let id: String
        let category: BudgetCategory?
        let name: String
        let icon: String
        let color: Color
        var variable: Decimal
        var fixed: Decimal
        var total: Decimal { variable + fixed }
    }

    struct Shop: Identifiable, Equatable {
        let id: String
        let name: String
        let count: Int
        let total: Decimal
    }

    let periods: [BudgetPeriod]
    let income: Decimal
    let fixed: Decimal
    let savings: Decimal
    let spent: Decimal
    let categories: [Category]
    let shops: [Shop]
    /// The highest payments, biggest first.
    let biggest: [Expense]

    /// Income minus everything that went out (savings aren't gone, but they aren't left to spend).
    var left: Decimal { income - fixed - savings - spent }

    init(periods: [BudgetPeriod], expenses all: [Expense], categories: [BudgetCategory]) {
        self.periods = periods
        let expenses = all.filter { expense in periods.contains { $0.contains(expense.date) } }
        income = periods.reduce(Decimal(0)) { $0 + $1.totalIncome }
        savings = periods.reduce(Decimal(0)) { $0 + $1.totalSavings }
        fixed = periods.reduce(Decimal(0)) { $0 + $1.totalFixedCosts } - savings
        spent = expenses.reduce(Decimal(0)) { $0 + $1.netMoney }

        var rows = categories.map { category in
            Category(id: "\(category.persistentModelID.hashValue)", category: category, name: category.name,
                     icon: category.icon, color: category.color,
                     variable: expenses.reduce(Decimal(0)) { $0 + ($1.counted(in: category) ?? 0) },
                     fixed: periods.reduce(Decimal(0)) { $0 + PeriodManager.fixedCosts(in: $1, category: category) })
        }
        let loose = periods.flatMap { $0.fixedCosts ?? [] }.filter { $0.category == nil }
        let looseFixed = loose.filter { !$0.isSavings }.reduce(Decimal(0)) { $0 + $1.money }
        let looseSavings = loose.filter(\.isSavings).reduce(Decimal(0)) { $0 + $1.money }
        let looseSpent = periods.reduce(Decimal(0)) { $0 + PeriodManager.spentWithoutCategory(in: $1, expenses: expenses) }
        rows.append(Category(id: "none", category: nil, name: L("No category"), icon: "questionmark", color: .gray,
                             variable: looseSpent, fixed: looseFixed))
        rows.append(Category(id: "savings", category: nil, name: L("Savings"), icon: "banknote", color: .gray,
                             variable: 0, fixed: looseSavings))
        self.categories = rows.filter { $0.total > 0 }.sorted { $0.total > $1.total }

        let named = expenses.filter { !MerchantKey.make($0.note).isEmpty && $0.netMoney > 0 }
        shops = Dictionary(grouping: named) { MerchantKey.make($0.note) }.map { key, items in
            Shop(id: key, name: items.max { $0.date < $1.date }?.title ?? key, count: items.count,
                 total: items.reduce(Decimal(0)) { $0 + $1.netMoney })
        }
        .sorted { $0.total == $1.total ? $0.id < $1.id : $0.total > $1.total }
        biggest = Array(expenses.sorted { $0.netMoney > $1.netMoney }.prefix(3))
    }
}

/// Spending day by day in a period, against the period before it.
@MainActor
struct PaceComparison {
    struct Point: Identifiable {
        let day: Int
        let total: Decimal
        var id: Int { day }
    }

    let now: [Point]
    let before: [Point]
    /// This period minus the one before, up to the same day.
    let difference: Decimal

    init?(period: BudgetPeriod, previous: BudgetPeriod?, expenses: [Expense], today: Date = .now) {
        guard let previous, !period.isUpcoming else { return nil }
        let calendar = Calendar.current
        func points(_ item: BudgetPeriod, until end: Date) -> [Point] {
            let first = calendar.startOfDay(for: item.startDate)
            let count = (calendar.dateComponents([.day], from: first, to: calendar.startOfDay(for: end)).day ?? 0) + 1
            guard count > 0 else { return [] }
            var perDay = Array(repeating: Decimal(0), count: count)
            for expense in expenses where item.contains(expense.date) {
                let day = calendar.dateComponents([.day], from: first,
                                                  to: calendar.startOfDay(for: expense.date)).day ?? 0
                if perDay.indices.contains(day) { perDay[day] += expense.netMoney }
            }
            var total: Decimal = 0
            return perDay.enumerated().map { index, amount in
                total += amount
                return Point(day: index + 1, total: total)
            }
        }
        now = points(period, until: min(calendar.startOfDay(for: today), period.lastDay))
        before = points(previous, until: previous.lastDay)
        guard let last = now.last, before.contains(where: { $0.total > 0 }) else { return nil }
        let same = before.last { $0.day <= last.day }?.total ?? 0
        difference = last.total - same
    }

    func text(isCurrent: Bool) -> String {
        guard difference != 0 else { return L("Exactly as much as the period before.") }
        return L("\(abs(difference).asCurrency) \(difference > 0 ? L("more") : L("less")) than ")
            + (isCurrent ? L("on the same day last period") : L("the period before"))
    }
}

// MARK: - The one insights screen

struct InsightsView: View {
    enum Span: String, CaseIterable, Identifiable {
        case period, year, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .period: return L("Period")
            case .year: return L("Year")
            case .all: return L("All periods")
            }
        }
    }

    @State var span: Span = .period

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $span.animation(.budgetChange)) {
                    ForEach(Span.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            switch span {
            case .period: PeriodInsights()
            case .year: YearInsights()
            case .all: AllPeriodsInsights()
            }
            Section {
                NavigationLink {
                    ShopsAndRulesView()
                } label: {
                    IconLabel(L("Shops and rules"), icon: "wand.and.stars", color: .purple,
                              subtitle: L("A payment in the wrong category?"))
                }
            }
        }
        .navigationTitle("Insights")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PeriodInsights: View {
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var expenses: [Expense]
    @State private var selectedID: PersistentIdentifier?

    var body: some View {
        let started = periods.filter { !$0.isUpcoming }
        Section {
            PeriodSwitcher(periods: started, selectedID: $selectedID)
        }
        if let period = PeriodManager.resolve(selectedID, in: started) {
            let report = SpendingReport(periods: [period], expenses: expenses, categories: categories)
            if let pace = PaceComparison(period: period, previous: PeriodManager.previous(of: period, in: periods), expenses: expenses) {
                PaceSection(pace: pace, isCurrent: period.isCurrent)
            }
            let notable = Insights.categoryInsights(current: period, periods: periods, expenses: expenses, categories: categories)
            if !notable.isEmpty {
                Section {
                    ForEach(notable, id: \.self) { Label($0, systemImage: "lightbulb").font(.subheadline) }
                } header: {
                    Text("Stands out")
                }
            }
            CategoryReportSection(report: report, period: period)
            TopShopsSection(shops: report.shops)
        }
    }
}

private struct PaceSection: View {
    let pace: PaceComparison
    let isCurrent: Bool

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isCurrent ? "Spent so far" : "Spent").font(.subheadline).foregroundStyle(.secondary)
                    AmountText(amount: pace.now.last?.total ?? 0)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text(pace.text(isCurrent: isCurrent))
                        .font(.subheadline)
                        .foregroundStyle(pace.difference > 0 ? Color.orange : Color.green)
                }
                Chart {
                    ForEach(pace.before) { point in
                        LineMark(x: .value("Day", point.day), y: .value("Spent", point.total.double),
                                 series: .value("Period", "Before"))
                            .foregroundStyle(Color.secondary.opacity(0.6))
                            .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 4]))
                    }
                    ForEach(pace.now) { point in
                        LineMark(x: .value("Day", point.day), y: .value("Spent", point.total.double),
                                 series: .value("Period", "This one"))
                            .foregroundStyle(Color.accentColor)
                            .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                    if let last = pace.now.last {
                        PointMark(x: .value("Day", last.day), y: .value("Spent", last.total.double))
                            .foregroundStyle(Color.accentColor)
                            .symbolSize(70)
                    }
                }
                .chartXAxisLabel("Day of the period")
                .privateAxis()
                .frame(height: 180)
                HStack(spacing: 16) {
                    legend(isCurrent ? L("This period") : L("That period"), color: .accentColor)
                    legend(L("The one before"), color: .secondary)
                }
                .font(.caption)
            }
            .padding(.vertical, 6)
        }
    }

    private func legend(_ title: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 14, height: 3)
            Text(title).foregroundStyle(.secondary)
        }
    }
}

/// Where the money went, with fixed and variable in one bar.
private struct CategoryReportSection: View {
    let report: SpendingReport
    var period: BudgetPeriod?

    var body: some View {
        let most = report.categories.first?.total ?? 0
        let unassigned = report.categories.contains { $0.id == "none" && $0.fixed > 0 }
        Section {
            if report.categories.isEmpty {
                Text("Nothing went out yet.").foregroundStyle(.secondary)
            }
            ForEach(report.categories) { row in
                if let category = row.category, let period {
                    NavigationLink {
                        CategoryDetailView(category: category, period: period)
                    } label: {
                        content(row, most: most)
                    }
                } else {
                    content(row, most: most)
                }
            }
            if unassigned {
                NavigationLink {
                    AssignCategoriesView()
                } label: {
                    Label("Give your fixed costs a category", systemImage: "tag")
                }
            }
        } header: {
            Text("Where it went")
        } footer: {
            Text("Payments, and fixed costs in a lighter shade.")
        }
    }

    private func content(_ row: SpendingReport.Category, most: Decimal) -> some View {
        HStack(spacing: 12) {
            CategoryIcon(icon: row.icon, color: row.color, size: 30)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(row.name)
                    Spacer()
                    AmountText(amount: row.total).fontWeight(.medium)
                }
                GeometryReader { geometry in
                    let unit = most > 0 ? geometry.size.width / most.double : 0
                    HStack(spacing: 2) {
                        if row.variable > 0 {
                            Capsule().fill(row.color).frame(width: max(4, row.variable.double * unit - 1))
                        }
                        if row.fixed > 0 {
                            Capsule().fill(row.color.opacity(0.4)).frame(width: max(4, row.fixed.double * unit - 1))
                        }
                    }
                }
                .frame(height: 7)
                if row.fixed > 0, row.variable > 0 {
                    Text("\(row.variable.asCurrency) payments · \(row.fixed.asCurrency) fixed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct TopShopsSection: View {
    let shops: [SpendingReport.Shop]

    var body: some View {
        if !shops.isEmpty {
            Section {
                ForEach(Array(shops.prefix(10).enumerated()), id: \.element.id) { index, shop in
                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shop.name).lineLimit(1)
                            Text(shop.count == 1 ? "1 payment"
                                 : "\(shop.count) payments · \((shop.total / Decimal(shop.count)).roundedToCents.asCurrency) on average")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer()
                        AmountText(amount: shop.total).fontWeight(.medium)
                    }
                }
            } header: {
                Text("Top \(min(10, shops.count)) shops")
            }
        }
    }
}

private struct YearInsights: View {
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var expenses: [Expense]
    @State private var chosen: Int?

    /// The year most of its days are in.
    static func year(of period: BudgetPeriod) -> Int {
        let middle = period.startDate.addingTimeInterval(period.endDate.timeIntervalSince(period.startDate) / 2)
        return Calendar.current.component(.year, from: middle)
    }

    private struct Bar: Identifiable {
        let period: BudgetPeriod
        let kind: String
        let amount: Decimal
        var id: String { "\(period.startDate.timeIntervalSince1970)\(kind)" }
    }

    var body: some View {
        let started = periods.filter { !$0.isUpcoming }
        let years = Array(Set(started.map(Self.year))).sorted()
        let year = chosen.flatMap { years.contains($0) ? $0 : nil } ?? years.last
        if let year {
            let mine = started.filter { Self.year(of: $0) == year }
            let report = SpendingReport(periods: mine, expenses: expenses, categories: categories)
            Section {
                HStack {
                    arrow("chevron.left", L("Year before"), years.last { $0 < year })
                    Spacer()
                    VStack(spacing: 2) {
                        Text(String(year)).font(.headline)
                        Text(mine.count == 1 ? "1 period" : "\(mine.count) periods")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    arrow("chevron.right", L("Year after"), years.first { $0 > year })
                }
            }
            Section {
                AmountRow(title: L("Income"), amount: report.income, sign: "+ ")
                AmountRow(title: L("Fixed costs"), amount: report.fixed, sign: "− ")
                AmountRow(title: L("Payments"), amount: report.spent, sign: "− ")
                AmountRow(title: L("Saved"), amount: report.savings, sign: "− ")
                AmountRow(title: L("Left over"), amount: report.left, color: report.left < 0 ? .red : .green)
                    .fontWeight(.semibold)
            }
            Section {
                chart(mine)
            } header: {
                Text("Per period")
            }
            CategoryReportSection(report: report)
            TopShopsSection(shops: report.shops)
            if !report.biggest.isEmpty {
                Section {
                    ForEach(report.biggest) { ExpenseRow(expense: $0, showDate: true) }
                } header: {
                    Text("Highest payments")
                }
            }
        } else {
            Text("Your first year starts with your first period.").foregroundStyle(.secondary)
        }
    }

    private func chart(_ periods: [BudgetPeriod]) -> some View {
        let bars = periods.flatMap { period in
            [Bar(period: period, kind: L("Fixed"), amount: period.totalFixedCosts),
             Bar(period: period, kind: L("Payments"), amount: PeriodManager.spent(in: period, expenses: expenses))]
        }
        return Chart(bars) { bar in
            BarMark(x: .value("Period", bar.period.startDate.formatted(.dateTime.day().month(.abbreviated))),
                    y: .value("Amount", bar.amount.double), width: .ratio(0.6))
                .foregroundStyle(by: .value("Kind", bar.kind))
                .cornerRadius(3)
        }
        .chartForegroundStyleScale([L("Fixed"): Color("ChartFixed"), L("Payments"): Color("ChartVariable")])
        .privateAxis()
        .frame(height: 200)
        .padding(.vertical, 6)
    }

    private func arrow(_ icon: String, _ label: String, _ target: Int?) -> some View {
        Button {
            if let target { withAnimation(.budgetChange) { chosen = target } }
        } label: {
            Image(systemName: icon)
                .fontWeight(.semibold)
                .frame(width: 40, height: 40)
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
        }
        .buttonStyle(PressableStyle())
        .disabled(target == nil)
        .opacity(target == nil ? 0.35 : 1)
        .accessibilityLabel(label)
    }
}

/// Every period next to each other: a chart per category, and the periods themselves.
private struct AllPeriodsInsights: View {
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var expenses: [Expense]
    @State private var categoryID: PersistentIdentifier?

    private struct Point: Identifiable {
        let id: Date
        let label: String
        let amount: Decimal
        let isCurrent: Bool
    }

    var body: some View {
        let category = categories.first { $0.persistentModelID == categoryID }
        let points = periods.filter { !$0.isUpcoming }.suffix(12).map { period in
            Point(id: period.startDate, label: period.startDate.formatted(.dateTime.day().month(.abbreviated)),
                  amount: category.map { PeriodManager.spent(in: period, category: $0, expenses: expenses) }
                      ?? PeriodManager.spent(in: period, expenses: expenses),
                  isCurrent: period.isCurrent)
        }
        let finished = points.filter { !$0.isCurrent }
        let average: Decimal = finished.isEmpty ? 0
            : (finished.reduce(Decimal(0)) { $0 + $1.amount } / Decimal(finished.count)).roundedToCents
        Section {
            Picker("Category", selection: $categoryID) {
                Text("All payments").tag(PersistentIdentifier?.none)
                ForEach(categories) { Text($0.name).tag(PersistentIdentifier?.some($0.persistentModelID)) }
            }
            if !points.isEmpty {
                chart(points, average: average, color: category?.color ?? Color("ChartVariable"))
            }
        } footer: {
            Text("Without fixed costs. The current period is lighter, because it isn't finished.")
        }
        HistorySections()
    }

    private func chart(_ points: [Point], average: Decimal, color: Color) -> some View {
        Chart {
            ForEach(points) { point in
                BarMark(x: .value("Period", point.label), y: .value("Spent", point.amount.double), width: .ratio(0.6))
                    .foregroundStyle(color.opacity(point.isCurrent ? 0.5 : 1))
                    .cornerRadius(4)
            }
            if average > 0 {
                RuleMark(y: .value("Average", average.double))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .foregroundStyle(Color.secondary)
                    .annotation(position: .top, alignment: .leading) {
                        Text("avg \(average.asCurrency)").font(.caption2).foregroundStyle(.secondary)
                    }
            }
        }
        .privateAxis()
        .frame(height: 220)
        .padding(.vertical, 8)
    }
}

// MARK: - Looking back at payday

/// How the last period went, in a few lines. Shown at every payday and per period in Insights.
struct LookBackView: View {
    let period: BudgetPeriod

    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var expenses: [Expense]

    /// Budgets that were kept and broken, and categories that changed most.
    @MainActor
    struct Facts {
        struct Change: Identifiable {
            let category: BudgetCategory
            let amount: Decimal
            var id: PersistentIdentifier { category.persistentModelID }
        }

        let kept: Int
        let budgeted: Int
        let over: [Change]
        /// Compared with the period before: at least 10% and 10 more or less.
        let changes: [Change]

        init(period: BudgetPeriod, previous: BudgetPeriod?, expenses: [Expense], categories: [BudgetCategory]) {
            let spent = categories.map { ($0, PeriodManager.spent(in: period, category: $0, expenses: expenses)) }
            let withBudget = spent.filter { period.budget(for: $0.0) > 0 }
            budgeted = withBudget.count
            over = withBudget.map { Change(category: $0.0, amount: $0.1 - period.budget(for: $0.0)) }
                .filter { $0.amount > 0 }.sorted { $0.amount > $1.amount }
            kept = budgeted - over.count
            guard let previous else {
                changes = []
                return
            }
            changes = spent.compactMap { category, amount in
                let before = PeriodManager.spent(in: previous, category: category, expenses: expenses)
                let difference = amount - before
                guard before > 0, abs(difference) >= 10, abs(difference) >= before / 10 else { return nil }
                return Change(category: category, amount: difference)
            }
            .sorted { abs($0.amount) > abs($1.amount) }
        }
    }

    var body: some View {
        let previous = PeriodManager.previous(of: period, in: periods)
        let report = SpendingReport(periods: [period], expenses: expenses, categories: categories)
        let facts = Facts(period: period, previous: previous, expenses: expenses, categories: categories)
        let left = PeriodManager.leftToSpend(in: period, expenses: expenses)
        List {
            Section {
                AmountHeader(title: left < 0 ? L("Short at the end") : L("Left at the end"), amount: abs(left),
                             note: AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
                if facts.budgeted > 0 {
                    fact(facts.kept == facts.budgeted ? L("All \(facts.budgeted) budgets kept") : L("\(facts.kept) of \(facts.budgeted) budgets kept"),
                         icon: "checkmark.seal.fill", color: facts.kept == facts.budgeted ? .green : .orange)
                }
                if report.savings > 0 {
                    fact(L("\(report.savings.asCurrency) saved"), icon: "star.fill", color: .yellow)
                }
            }
            if !facts.over.isEmpty {
                Section {
                    ForEach(facts.over) { change in
                        row(change, text: change.amount.asCurrency + L(" over"), color: .red)
                    }
                } header: {
                    Text("Over budget")
                }
            }
            if !facts.changes.isEmpty {
                Section {
                    ForEach(facts.changes.prefix(4)) { change in
                        row(change, text: abs(change.amount).asCurrency + (change.amount > 0 ? L(" more") : L(" less")),
                            color: change.amount > 0 ? .orange : .green)
                    }
                } header: {
                    Text("Compared with the period before")
                }
            }
            if let shop = report.shops.first {
                Section {
                    AmountRow(title: shop.name, subtitle: shop.count == 1 ? L("1 payment") : L("\(shop.count) payments"), amount: shop.total)
                } header: {
                    Text("Most money went to")
                }
            }
            if !report.biggest.isEmpty {
                Section {
                    ForEach(report.biggest) { ExpenseRow(expense: $0, showDate: true) }
                } header: {
                    Text("Highest payments")
                }
            }
        }
        .navigationTitle("Looking back")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func fact(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 12) {
            CategoryIcon(icon: icon, color: color, size: 30)
            Text(text)
        }
    }

    private func row(_ change: Facts.Change, text: String, color: Color) -> some View {
        NavigationLink {
            CategoryDetailView(category: change.category, period: period)
        } label: {
            HStack(spacing: 12) {
                CategoryIcon(category: change.category, size: 30)
                Text(change.category.name)
                Spacer()
                Text(text).foregroundStyle(color).monospacedDigit()
            }
        }
    }
}

// MARK: - Shops and rules

/// Everything that decides which category a bank payment gets, in one place.
struct ShopsAndRulesView: View {
    @Environment(\.modelContext) private var context
    @Query private var expenses: [Expense]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var connections: [BankConnection]
    @Query private var rules: [CategoryRule]
    @State private var history = SpendingHistory.shared
    @State private var fetching = false
    @State private var message: String?

    var body: some View {
        let _ = history.version
        let toCheck = CheckPaymentsView.shops(context: context, expenses: expenses, categories: categories,
                                              periods: periods, category: nil).count
        let changedTypes = MerchantCodes.choices.count
        List {
            Section {
                NavigationLink {
                    CheckPaymentsView()
                } label: {
                    row(L("Uncertain shops"), icon: "questionmark.circle.fill", color: .orange,
                        subtitle: L("Shops the app isn't sure about"), value: toCheck == 0 ? L("None") : "\(toCheck)")
                }
                NavigationLink {
                    RulesView()
                } label: {
                    row(L("Rules"), icon: "wand.and.stars", color: .purple,
                        subtitle: L("Always this category for a shop"), value: "\(rules.count)")
                }
                NavigationLink {
                    ShopTypesView()
                } label: {
                    row(L("Shop types"), icon: "storefront.fill", color: .teal,
                        subtitle: L("Like fuel or restaurants"),
                        value: changedTypes == 0 ? L("Automatic") : L("\(changedTypes) changed"))
                }
            } footer: {
                Text("Your rules go first, then what you chose before for the shop, then its type.")
            }

            Section {
                if let from = history.coveredFrom {
                    LabeledContent("Payments known from", value: from.formatted(date: .abbreviated, time: .omitted))
                }
                if connections.contains(where: \.isValid) {
                    Button {
                        fetchHistory()
                    } label: {
                        HStack {
                            Label("Get older payments from your bank", systemImage: "arrow.down.circle")
                            Spacer()
                            if fetching { ProgressView() }
                        }
                    }
                    .disabled(fetching)
                }
            } header: {
                Text("Payment history")
            } footer: {
                Text("Used for averages and suggested budgets. Banks give the most right after you connect them; later often only 90 days.")
            }
        }
        .navigationTitle("Shops and rules")
        .navigationBarTitleDisplayMode(.inline)
        .alert("History", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func row(_ title: String, icon: String, color: Color, subtitle: String, value: String) -> some View {
        LabeledContent {
            Text(value)
        } label: {
            IconLabel(title, icon: icon, color: color, subtitle: subtitle)
        }
    }

    private func fetchHistory() {
        fetching = true
        Task {
            do {
                let from = try await SpendingHistory.shared.fetchLongHistory(context: context)
                message = from.map { L("Budget now knows your payments from \($0.formatted(date: .long, time: .omitted)).") }
                    ?? L("Your bank didn't send older payments.")
            } catch {
                message = error.localizedDescription
            }
            fetching = false
        }
    }
}
