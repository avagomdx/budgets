import SwiftUI
import SwiftData

/// The Home tab: what you have left, what needs checking, what's coming up, and your budgets.
/// Details are one tap away (tap the big number).
struct OverviewView: View {
    @Binding var showingAdd: Bool

    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var bankConnections: [BankConnection]
    @Query(filter: #Predicate<Expense> { $0.needsReview == true }) private var toReview: [Expense]
    @Query(sort: \PlannedPayment.date) private var plannedPayments: [PlannedPayment]
    @AppStorage("bankPromptDismissed") private var bankPromptDismissed = false
    @State private var asking: BalanceGap?
    @State private var selectedPeriodID: PersistentIdentifier?
    @State private var showingBreakdown = false
    @State private var confirmingEarlyStart = false
    @State private var confirmingRemovePlanned = false
    @State private var showingBankSetup = false
    @State private var destination: HomeDestination?
    @State private var editingPlanned: PlannedPayment?
    @State private var deletingCategory: BudgetCategory?
    @State private var editingCategory: BudgetCategory?
    @State private var addingCategory = false
    @State private var updates = AppUpdates.shared

    private var hasBank: Bool {
        bankConnections.contains { $0.isValid }
    }

    var body: some View {
        let period = PeriodManager.resolve(selectedPeriodID, in: periods)

        NavigationStack {
            List {
                if let update = updates.available {
                    UpdateBanner(update: update)
                }

                ForEach(BankAccess.ending(bankConnections)) { connection in
                    Section {
                        BankAccessBanner(connection: connection)
                    }
                }

                Section {
                    PeriodSwitcher(periods: periods, selectedID: $selectedPeriodID, allowsPlanning: true)
                }

                if let period {
                    content(for: period)
                } else {
                    Text("No period yet.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Home")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    menu
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        AppFormat.hidesAmounts.toggle()
                        Haptics.selection()
                    } label: {
                        Image(systemName: AppFormat.hidesAmounts ? "eye.slash" : "eye")
                    }
                    .accessibilityLabel(AppFormat.hidesAmounts ? "Show amounts" : "Hide amounts")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add a payment")
                }
            }
            .refreshable {
                BankSync.syncNow(context: context)
                await AppUpdates.shared.check(force: true)
            }
            .confirmationDialog("Start the next period today?", isPresented: $confirmingEarlyStart,
                                titleVisibility: .visible) {
                Button("Start new period today") { startEarly() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The current period ends yesterday, and a new period starts today with a check-in. Expenses from today onwards count for the new period.")
            }
            .confirmationDialog("Remove this planned period?", isPresented: $confirmingRemovePlanned,
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) { removePlannedPeriod() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The changes you made to its income and fixed costs are removed. Planned payments stay. The period is created again on payday.")
            }
            .navigationDestination(isPresented: $showingBankSetup) {
                BankSettingsView()
            }
            .navigationDestination(item: $destination) { place in
                switch place {
                case .money: MoneyNowView()
                case .stillToPay(let period): StillToPayView(period: period)
                case .budgets(let period): PeriodBudgetsView(period: period)
                case .setAside(let period): SetAsideView(period: period)
                case .afford: AffordView()
                case .dayByDay(let period): DayByDayView(period: period)
                }
            }
            .sheet(item: $asking) { ExpenseFormView(gap: $0) }
            .sheet(isPresented: $addingCategory) {
                CategoryEditSheet(category: nil, period: period)
            }
            .sheet(item: $editingCategory) { category in
                CategoryEditSheet(category: category, period: period)
            }
            .sheet(item: $editingPlanned) { payment in
                PlannedPaymentEditView(payment: payment, defaultDate: payment.date)
            }
            .confirmationDialog("Delete \(deletingCategory?.name ?? "")?",
                                isPresented: Binding(get: { deletingCategory != nil }, set: { if !$0 { deletingCategory = nil } }),
                                titleVisibility: .visible, presenting: deletingCategory) { category in
                Button("Delete category", role: .destructive) {
                    deletingCategory = nil
                    CategoryFactory.delete(category, context: context)
                }
                Button("Cancel", role: .cancel) { deletingCategory = nil }
            } message: { _ in
                Text("Its payments and fixed costs stay, without a category.")
            }
            .sheet(isPresented: $showingBreakdown) {
                if let period {
                    PeriodBreakdownView(period: period)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !hasBank {
                    AddExpenseButton { showingAdd = true }
                }
            }
        }
    }

    private var menu: some View {
        Menu {
            Button {
                confirmingEarlyStart = true
            } label: {
                Label("Salary came early", systemImage: "forward.end")
            }
            .disabled(!canStartEarly)
            Button {
                destination = .money
            } label: {
                Label("Money now (bank and cash)", systemImage: "banknote")
            }
            Button {
                showingBankSetup = true
            } label: {
                Label("Bank connections", systemImage: "building.columns")
            }
            if !SyncProgress.shared.steps.isEmpty {
                Button {
                    SyncProgress.shared.showsDetails = true
                } label: {
                    Label("Last bank sync", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private var bankPrompt: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label("Connect your bank", systemImage: "building.columns")
                    .font(.headline)
                Text("Budget works best with your bank connected: payments come in by themselves and you only check their category.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Set up") {
                        showingBankSetup = true
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Not now") {
                        bankPromptDismissed = true
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(for period: BudgetPeriod) -> some View {
        let spent = PeriodManager.spent(in: period, expenses: expenses)
        let carried = PeriodManager.carriedOver(into: period, expenses: expenses)

        if period.isUpcoming {
            Section {
                Label("Planned period", systemImage: "calendar.badge.clock")
                    .font(.headline)
                Text("Starts on \(period.startDate.formatted(.dateTime.day().month(.wide))). Change its income and fixed costs in Plan.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Remove this planned period", role: .destructive) {
                    confirmingRemovePlanned = true
                }
            }
        }

        if period.isCurrent || period.isUpcoming {
            SurvivalSections(destination: $destination, showsNextOpen: period.isUpcoming)
            if period.isCurrent {
                AccountShortSection(period: period) { destination = .money }
            }
        } else {
            Section {
                Button {
                    showingBreakdown = true
                } label: {
                    LeftToSpendCard(period: period, spent: spent, planned: period.totalPlanned, carried: carried,
                                    carriedIfNothingMore: nil)
                }
                .buttonStyle(.plain)
            }
        }

        let gaps = period.isCurrent ? BalanceGaps.shared.toAsk(expenses: expenses) : []
        if (!toReview.isEmpty || !gaps.isEmpty) && !period.isUpcoming {
            Section {
                if !toReview.isEmpty { ReviewBanner(count: toReview.count) }
                ForEach(gaps) { gap in
                    MoneyOutRow(gap: gap) { asking = gap }
                }
            }
        }

        upcomingSection(for: period)

        // Your weekly average and your budget per week: only for the current period.
        let weekly = period.isCurrent
            ? WeeklySpending.make(period: period, categories: categories,
                                  data: SpendingAnalysis.Inputs(context: context, expenses: expenses,
                                                                categories: categories, periods: periods))
            : [:]

        let perCategory = categories.map { PeriodManager.spent(in: period, category: $0, expenses: expenses) }
        let withoutCategory = PeriodManager.spentWithoutCategory(in: period, expenses: expenses)
        let countsTwice = expenses.filter { $0.hasAlso && period.contains($0.date) && !$0.alsoCounted.isEmpty }

        if period.isCurrent { TripsHomeSection() }
        // Where you'd be today if you spend evenly, as a line in the bars.
        let today: Double? = period.isCurrent ? Insights.elapsedFraction(of: period) : nil

        Section {
            ForEach(Array(categories.enumerated()), id: \.element.persistentModelID) { index, category in
                NavigationLink {
                    CategoryDetailView(category: category, period: period)
                } label: {
                    BudgetRow(category: category,
                              budget: period.budget(for: category),
                              spent: perCategory[index],
                              fixed: PeriodManager.fixedCosts(in: period, category: category),
                              alsoNote: alsoNote(for: category, in: countsTwice),
                              week: weekly[category.persistentModelID],
                              today: today)
                }
                // Swipe left to change or delete (asks first).
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        deletingCategory = category
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    Button {
                        editingCategory = category
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .tint(.blue)
                }
            }
            // Touch and hold a category, then drag it to reorder.
            .onMove(perform: moveCategories)

            // Otherwise the rows wouldn't add up to the total above them.
            if withoutCategory != 0 {
                NavigationLink {
                    UncategorizedPaymentsView(period: period)
                } label: {
                    HStack(spacing: 12) {
                        CategoryIcon(category: nil)
                        Text("No category")
                        Spacer()
                        AmountText(amount: withoutCategory)
                            .font(.subheadline.weight(.medium))
                    }
                }
            }

            Button {
                addingCategory = true
            } label: {
                Label("Add category", systemImage: "plus")
            }
        } header: {
            BudgetsHeader(spent: spent, budget: period.totalBudgets, today: today) { destination = .budgets(period) }
        } footer: {
            if today != nil, period.totalBudgets > 0 {
                Text(L("The line in a bar is today: where you'd be if you spend evenly.")
                     + (countsTwice.isEmpty ? "" : L(" Payments that count for more than one category are in each of them, but once in the total.")))
            } else if !countsTwice.isEmpty {
                Text("Payments that count for more than one category are in each of them, but once in the total.")
            }
        }

        if period.isCurrent { GoalsHomeSection() }

        if bankConnections.isEmpty && !bankPromptDismissed {
            bankPrompt
        }
    }

    /// "$100.00 also in Vacation": the part of a category that's another category's money too.
    private func alsoNote(for category: BudgetCategory, in countsTwice: [Expense]) -> String? {
        let id = category.persistentModelID
        let items = countsTwice.filter { $0.alsoCounted.contains { $0.persistentModelID == id } }
        guard !items.isEmpty else { return nil }
        var names: [String] = []
        for name in items.flatMap({ $0.shares.map { $0.category?.name ?? L("No category") } }) where !names.contains(name) {
            names.append(name)
        }
        let amount = items.reduce(Decimal(0)) { $0 + $1.netMoney }
        return amount.asCurrency + L(" also in ") + (names.count > 2 ? L("other categories") : names.joined(separator: L(" and ")))
    }

    /// Planned payments in this period that haven't gone out yet.
    @ViewBuilder
    private func upcomingSection(for period: BudgetPeriod) -> some View {
        let open = plannedPayments.filter { period.contains($0.date) && !$0.isPaid }
        if !open.isEmpty {
            Section {
                ForEach(open.prefix(3)) { payment in
                    Button {
                        editingPlanned = payment
                    } label: {
                        PlannedPaymentRow(payment: payment)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                NavigationLink {
                    PlannedPaymentsView(period: period)
                } label: {
                    Text("All planned payments")
                }
            } header: {
                Text("Coming up")
            }
        }
    }

    // MARK: - Periods

    private var currentPeriod: BudgetPeriod? {
        periods.last { $0.isCurrent }
    }

    private var canStartEarly: Bool {
        guard let current = currentPeriod else { return false }
        return !Calendar.current.isDateInToday(current.startDate)
    }

    private func removePlannedPeriod() {
        guard let period = PeriodManager.resolve(selectedPeriodID, in: periods), period.isUpcoming else { return }
        selectedPeriodID = nil
        PeriodManager.removePlannedPeriod(period, context: context)
    }

    private func moveCategories(from source: IndexSet, to destination: Int) {
        var reordered = categories
        reordered.move(fromOffsets: source, toOffset: destination)
        for (index, category) in reordered.enumerated() {
            category.sortOrder = index
        }
        context.saveOrReport()
    }

    private func startEarly() {
        guard let current = currentPeriod else { return }
        PeriodManager.startNextPeriodEarly(current: current, context: context)
        selectedPeriodID = nil
    }
}

// MARK: - Left to spend

private struct LeftToSpendCard: View {
    let period: BudgetPeriod
    let spent: Decimal
    /// Passed in (instead of read from the period) so the card updates when planned payments change.
    let planned: Decimal
    let carried: Decimal
    /// For a planned period: what carries over if you don't spend anything more before payday.
    var carriedIfNothingMore: Decimal? = nil

    private var left: Decimal { carried + period.totalIncome - period.totalFixedCosts - planned - spent }

    private var title: String {
        if period.isUpcoming { return L("Left to spend, if you use this period's budgets") }
        return period.endDate <= .now ? L("Left over") : L("Left to spend")
    }

    private var bestCaseLeft: Decimal? {
        carriedIfNothingMore.map { left - carried + $0 }
    }

    private func forecastText(_ left: Decimal) -> String {
        left >= 0
            ? L("At this pace you'll have about \(left.asCurrency) left at payday")
            : L("At this pace you'll be about \((-left).asCurrency) short at payday")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Label("Details", systemImage: "chevron.right")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            AmountText(amount: left)
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .foregroundStyle(left < 0 ? Color.red : Color.primary)

            if let bestCaseLeft {
                Label("If you don't spend anything more before payday: \(bestCaseLeft.asCurrency)",
                      systemImage: "arrow.up.right")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if period.isCurrent {
                let days = PeriodManager.daysLeft(in: period)
                let dayWord = days == 1 ? L("day") : L("days")
                if left > 0 {
                    Label("About \((left / Decimal(days)).asCurrency) a day for \(days) \(dayWord)",
                          systemImage: "calendar")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let forecast = Insights.forecast(period: period, spent: spent, carried: carried) {
                    Label(forecastText(forecast.left), systemImage: "chart.line.uptrend.xyaxis")
                        .font(.caption)
                        .foregroundStyle(forecast.left < 0 ? Color.red : Color.secondary)
                }
                Label("Next payday: \(period.endDate.shortDayTitle)", systemImage: "banknote")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .animation(.default, value: left)
    }
}

/// "Budgets", with what you spent of all budgets together next to it. Tap it to change them all.
private struct BudgetsHeader: View {
    let spent: Decimal
    let budget: Decimal
    var today: Double? = nil
    let action: () -> Void

    private var isOver: Bool { budget > 0 && spent > budget }

    private var note: String {
        guard budget > 0 else { return L("No budgets yet") }
        return isOver ? L("\((spent - budget).asCurrency) over") : L("\((budget - spent).asCurrency) left")
    }

    var body: some View {
        VStack(spacing: 8) {
            titleRow
            if budget > 0 {
                FillBar(fraction: spent.fraction(of: budget), color: isOver ? .red : .accentColor, height: 6, marker: today)
            }
        }
        .textCase(nil)
        .padding(.bottom, 4)
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Budgets")
            Spacer()
            Button(action: action) {
                HStack(spacing: 6) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(budget > 0 ? spent.asCurrency + L(" of ") + budget.asCurrency : spent.asCurrency + L(" spent"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isOver ? Color.red : Color.primary)
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(isOver ? Color.red : Color.secondary)
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows all budgets")
        }
    }
}

private struct BudgetRow: View {
    let category: BudgetCategory
    /// This period's budget for the category.
    let budget: Decimal
    let spent: Decimal
    let fixed: Decimal
    /// Money that's counted in another category too.
    var alsoNote: String? = nil
    /// Your weekly average and budget per week; nil for other periods.
    var week: WeeklySpending.Numbers? = nil
    var today: Double? = nil

    private var isOver: Bool { budget > 0 && spent > budget }

    private var fixedNote: String {
        L("Fixed \(fixed.asCurrency) · Total \((spent + fixed).asCurrency)")
    }

    private var amountText: String {
        budget > 0 ? spent.asCurrency + L(" of ") + budget.asCurrency : spent.asCurrency
    }

    /// You usually spend more in a week than this budget allows.
    private var averageIsHigh: Bool {
        guard let average = week?.average, let weeklyBudget = week?.weeklyBudget else { return false }
        return average > weeklyBudget
    }

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(category: category)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(category.name)
                    Spacer()
                    Text(amountText)
                        .monospacedDigit()
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isOver ? Color.red : Color.primary)
                }
                if budget > 0 {
                    FillBar(fraction: spent.fraction(of: budget), color: isOver ? .red : category.color, marker: today)
                }
                HStack(alignment: .top, spacing: 8) {
                    if budget > 0 {
                        number(isOver ? L("Over by") : L("Left"), abs(budget - spent), color: isOver ? .red : .primary)
                    }
                    if let average = week?.average {
                        number(L("Average / week"), average, color: averageIsHigh ? .orange : .primary)
                    }
                    if let weeklyBudget = week?.weeklyBudget {
                        number(L("Budget / week"), weeklyBudget)
                    }
                }
                if let alsoNote {
                    Text(alsoNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if fixed > 0 {
                    Text(fixedNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// A small label with its amount under it; the columns line up from row to row.
    private func number(_ title: String, _ amount: Decimal, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            AmountText(amount: amount)
                .font(.footnote.weight(.medium))
                .foregroundStyle(color)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - How "left to spend" is made up

struct PeriodBreakdownView: View {
    let period: BudgetPeriod

    @Environment(\.dismiss) private var dismiss
    @Query private var expenses: [Expense]
    /// Not used directly; makes the numbers update when planned payments change.
    @Query private var plannedPayments: [PlannedPayment]

    var body: some View {
        let spent = PeriodManager.spent(in: period, expenses: expenses)
        let carriedNow = PeriodManager.carriedOver(into: period, expenses: expenses)
        let carried = period.isUpcoming
            ? PeriodManager.expectedCarryOver(into: period, expenses: expenses)
            : carriedNow
        let left = carried + period.availableToSpend - spent

        NavigationStack {
            List {
                Section {
                    if carried != 0 || period.isUpcoming {
                        AmountRow(title: period.isUpcoming ? L("From this period") : L("From last period"),
                                  subtitle: period.isUpcoming
                                      ? L("If you use your budgets before payday")
                                      : L("What was left, moves on automatically"),
                                  amount: carried)
                    }
                    NavigationLink {
                        PeriodIncomeView(period: period)
                    } label: {
                        AmountRow(title: L("Income"), amount: period.totalIncome, sign: "+ ")
                    }
                    NavigationLink {
                        PeriodFixedCostsView(period: period)
                    } label: {
                        AmountRow(title: L("Fixed costs"), subtitle: savingsNote, amount: period.totalFixedCosts, sign: "− ")
                    }
                    NavigationLink {
                        PlannedPaymentsView(period: period)
                    } label: {
                        AmountRow(title: L("Planned payments"), amount: period.totalPlanned, sign: "− ")
                    }
                    AmountRow(title: L("Spent"), amount: spent, sign: "− ")
                    AmountRow(title: L("Left to spend"), amount: left,
                              color: left < 0 ? Color.red : Color.primary)
                        .fontWeight(.semibold)
                    if period.isUpcoming {
                        AmountRow(title: L("If you spend nothing more before payday"),
                                  amount: left - carried + carriedNow)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Tap a line to see or change it.")
                }

            }
            .navigationTitle(AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var savingsNote: String? {
        period.totalSavings > 0 ? L("incl. ") + period.totalSavings.asCurrency + L(" savings") : nil
    }
}
