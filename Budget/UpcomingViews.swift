import Charts
import SwiftData
import SwiftUI

// MARK: - Day by day

/// Your money until payday as a line, with everything that comes in and goes out; or a calendar
/// for the months ahead.
struct DayByDayView: View {
    let period: BudgetPeriod
    @State var showsCalendar = false

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $showsCalendar.animation(.budgetChange)) {
                    Text("Until payday").tag(false)
                    Text("Calendar").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if showsCalendar {
                CalendarSections()
            } else {
                UntilPaydaySections(period: period)
            }
        }
        .navigationTitle(showsCalendar ? "Calendar" : "Day by day")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct UntilPaydaySections: View {
    let period: BudgetPeriod

    @Environment(\.modelContext) private var context
    @Query private var templates: [FixedCostTemplate]
    @Query(sort: \PlannedPayment.date) private var planned: [PlannedPayment]
    @Query private var connections: [BankConnection]
    @Query private var expenses: [Expense]
    @AppStorage("surviveCurrentUsesBudgets") private var usesBudgets = true

    var body: some View {
        let numbers = SurvivalNumbers.load(context: context)?.numbers
        let events = Timeline.events(in: period, planned: planned, templates: templates,
                                     hasBank: connections.contains { $0.isValid })
        if let numbers, Money.isKnown(connections: connections) {
            let days = Timeline.days(start: numbers.moneyNow - numbers.setAside, events: events,
                                     dailySpending: usesBudgets ? numbers.restOfBudgets : 0, until: period.lastDay)
            chartSection(days, setAside: numbers.setAside)
        }
        eventsSection(events)
    }

    private func chartSection(_ days: [Timeline.Day], setAside: Decimal) -> some View {
        let lowest = days.min { $0.balance < $1.balance }
        let isShort = (lowest?.balance ?? 0) < 0
        let color: Color = isShort ? .red : .accentColor
        return Section {
            VStack(alignment: .leading, spacing: 12) {
                if let lowest {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isShort ? "You run short on" : "Lowest point")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        HStack(alignment: .firstTextBaseline) {
                            Text(isShort ? (days.first { $0.balance < 0 } ?? lowest).date.shortDayTitle : lowest.balance.asCurrency)
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(isShort ? Color.red : Color.primary)
                            Text(isShort ? L("at worst ") + lowest.balance.asCurrency : L("on ") + lowest.date.shortDayTitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Chart {
                    ForEach(days) { day in
                        AreaMark(x: .value("Day", day.date, unit: .day), y: .value("Money", day.balance.double))
                            .interpolationMethod(.stepEnd)
                            .foregroundStyle(LinearGradient(colors: [color.opacity(0.28), color.opacity(0.03)],
                                                            startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("Day", day.date, unit: .day), y: .value("Money", day.balance.double))
                            .interpolationMethod(.stepEnd)
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                            .foregroundStyle(color)
                    }
                    if let lowest, days.count > 1 {
                        PointMark(x: .value("Day", lowest.date, unit: .day), y: .value("Money", lowest.balance.double))
                            .symbolSize(70)
                            .foregroundStyle(color)
                    }
                    if isShort {
                        RuleMark(y: .value("Nothing left", 0))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(Color.secondary)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let amount = value.as(Double.self) {
                                Text(AppFormat.hidesAmounts ? "" : amount.formatted(.number.precision(.fractionLength(0))))
                            }
                        }
                    }
                }
                .frame(height: 200)
                Picker("Until payday", selection: $usesBudgets.animation(.budgetChange)) {
                    Text("Use my budgets").tag(true)
                    Text("Spend nothing more").tag(false)
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 6)
        } footer: {
            Text((usesBudgets ? L("What's left of your budgets is spread over the days until payday.") : L("Without any more spending."))
                 + (setAside > 0 ? L(" Money you set aside isn't in the line.") : ""))
        }
    }

    private func eventsSection(_ events: [MoneyEvent]) -> some View {
        Section {
            if events.isEmpty {
                Text("Nothing more comes in or goes out before payday.")
                    .foregroundStyle(.secondary)
            }
            ForEach(events) { MoneyEventRow(event: $0) }
            HStack(spacing: 12) {
                CategoryIcon(icon: "banknote.fill", color: .green, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Payday").fontWeight(.medium)
                    Text(period.endDate.shortDayTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("What's coming")
        }
    }
}

struct MoneyEventRow: View {
    let event: MoneyEvent
    var showsDate = true

    private var color: Color {
        switch event.kind {
        case .fixed: return .indigo
        case .planned: return .orange
        case .income, .payday: return .green
        }
    }

    private var subtitle: String {
        var parts = showsDate ? [event.date.shortDayTitle] : []
        if event.isPaid { parts.append(L("Paid")) }
        if !event.note.isEmpty { parts.append(event.note) }
        if parts.isEmpty {
            switch event.kind {
            case .fixed: parts = [L("Fixed cost")]
            case .planned: parts = [L("Planned payment")]
            case .income: parts = [L("Extra income")]
            case .payday: parts = [L("Your income")]
            }
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(icon: event.isPaid ? "checkmark" : event.icon, color: event.isPaid ? .gray : color, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.name).lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            AmountText(amount: abs(event.amount), sign: event.amount < 0 ? "− " : "+ ")
                .foregroundStyle(event.isPaid ? Color.secondary : (event.amount > 0 ? Color.green : Color.primary))
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Calendar

private struct CalendarSections: View {
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var templates: [FixedCostTemplate]
    @Query private var planned: [PlannedPayment]
    @Query private var expected: [ExpectedIncome]
    @Query private var connections: [BankConnection]
    @State private var month = Calendar.current.dateInterval(of: .month, for: .now)?.start ?? .now
    @State private var selected: Date?

    private let calendar = Calendar.current

    private func monthStart(_ offset: Int) -> Date {
        calendar.date(byAdding: .month, value: offset, to: month) ?? month
    }

    var body: some View {
        let events = Timeline.calendarEvents(from: month, to: monthStart(1), periods: periods, planned: planned,
                                             templates: templates, expected: expected,
                                             hasBank: connections.contains { $0.isValid })
        let shown = selected.map { day in events.filter { calendar.isDate($0.date, inSameDayAs: day) } } ?? events
        Section {
            VStack(spacing: 12) {
                header
                grid(events)
            }
            .padding(.vertical, 6)
        }
        Section {
            if shown.isEmpty {
                Text(selected == nil ? "Nothing this month." : "Nothing on this day.")
                    .foregroundStyle(.secondary)
            }
            ForEach(shown) { MoneyEventRow(event: $0, showsDate: selected == nil) }
        } header: {
            HStack {
                Text(selected?.shortDayTitle ?? L("This whole month"))
                Spacer()
                if selected != nil {
                    Button("Whole month") { withAnimation(.budgetChange) { selected = nil } }
                        .font(.footnote)
                }
            }
            .textCase(nil)
        } footer: {
            let out = shown.filter { $0.amount < 0 }.reduce(Decimal(0)) { $0 - $1.amount }
            Text("\(out.asCurrency) goes out: fixed costs and planned payments.")
        }
    }

    private var header: some View {
        HStack {
            arrow("chevron.left", L("Month before"), -1)
            Spacer()
            Text(month.formatted(.dateTime.month(.wide).year().locale(AppFormat.locale)).capitalizedFirst)
                .font(.headline)
            Spacer()
            arrow("chevron.right", L("Month after"), 1)
        }
    }

    private func arrow(_ icon: String, _ label: String, _ offset: Int) -> some View {
        Button {
            withAnimation(.budgetChange) {
                month = monthStart(offset)
                selected = nil
            }
        } label: {
            Image(systemName: icon)
                .fontWeight(.semibold)
                .frame(width: 40, height: 40)
                .background(Color(uiColor: .tertiarySystemFill), in: Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }

    private func grid(_ events: [MoneyEvent]) -> some View {
        let byDay = Dictionary(grouping: events) { calendar.component(.day, from: $0.date) }
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 30
        let blanks = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4) {
            ForEach(0..<7, id: \.self) { index in
                Text(symbols[(index + calendar.firstWeekday - 1) % 7])
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ForEach(0..<(blanks + count), id: \.self) { index in
                if index < blanks {
                    Color.clear.frame(height: 44)
                } else {
                    dayCell(index - blanks + 1, events: byDay[index - blanks + 1] ?? [])
                }
            }
        }
    }

    private func dayCell(_ number: Int, events: [MoneyEvent]) -> some View {
        let date = calendar.date(byAdding: .day, value: number - 1, to: month) ?? month
        let isSelected = selected.map { calendar.isDate($0, inSameDayAs: date) } ?? false
        let out = events.contains { $0.amount < 0 && !$0.isPaid }
        let paid = events.contains(where: \.isPaid)
        let comesIn = events.contains { $0.amount > 0 || $0.kind == .payday }
        return Button {
            withAnimation(.budgetTap) { selected = isSelected ? nil : date }
            Haptics.selection()
        } label: {
            VStack(spacing: 3) {
                Text("\(number)")
                    .font(.callout.weight(calendar.isDateInToday(date) ? .bold : .regular))
                    .foregroundStyle(isSelected ? Color.white : (calendar.isDateInToday(date) ? Color.accentColor : Color.primary))
                HStack(spacing: 3) {
                    if comesIn { dot(.green) }
                    if out { dot(.orange) }
                    if paid { dot(.gray) }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(isSelected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(date.shortDayTitle), \(events.count) items")
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 6, height: 6)
    }
}

// MARK: - Can I afford it?

/// Type an amount and see what it does to what you have left, before you spend it.
struct AffordView: View {
    @Environment(\.modelContext) private var context
    @AppStorage("surviveNextUsesBudgets") private var nextUsesBudgets = true
    @State private var amountText: String
    @State private var isNext = false
    @State private var planning = false
    @FocusState private var isFocused: Bool

    init(amountText: String = "") {
        _amountText = State(initialValue: amountText)
    }

    /// What it does to a payday: comfortable, only by spending less, or not at all.
    enum Verdict: Equatable {
        case yes, tight, no

        /// `withBudgets`: left if you also use your budgets. `free`: left if you spend nothing more.
        static func make(price: Decimal, withBudgets: Decimal, free: Decimal) -> Verdict {
            if withBudgets - price >= 0 { return .yes }
            return free - price >= 0 ? .tight : .no
        }
    }

    var body: some View {
        let loaded = SurvivalNumbers.load(context: context)
        let price = amountText.parsedAmount ?? 0
        List {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(AppFormat.currencySymbol)
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    TextField(Decimal(0).editableAmount, text: $amountText)
                        .keyboardType(.decimalPad)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .focused($isFocused)
                        .minimumScaleFactor(0.5)
                }
                .padding(.vertical, 4)
                if loaded?.next != nil {
                    Picker("When", selection: $isNext.animation(.budgetChange)) {
                        Text("Before payday").tag(false)
                        Text("After payday").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            } header: {
                Text("What does it cost?")
            }

            if let loaded, price > 0 {
                result(loaded.numbers, current: loaded.current, next: loaded.next, price: price)
                Section {
                    Button {
                        planning = true
                    } label: {
                        Label("Plan this payment", systemImage: "calendar.badge.plus")
                    }
                } footer: {
                    Text("Then Home already counts with it.")
                }
            }
        }
        .navigationTitle("Can I afford it?")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $planning) {
            PlannedPaymentEditView(payment: nil, defaultDate: isNext ? loaded?.current.endDate ?? .now : .now, amount: price)
        }
        .task {
            if amountText.isEmpty {
                try? await Task.sleep(for: .milliseconds(400))
                isFocused = true
            }
        }
    }

    @ViewBuilder
    private func result(_ numbers: SurvivalNumbers, current: BudgetPeriod, next: BudgetPeriod?, price: Decimal) -> some View {
        let isLater = isNext && next != nil
        let free = isLater ? numbers.leftAtNextPayday(currentUsesBudgets: true, nextUsesBudgets: false)
                           : numbers.leftAtPayday(useBudgets: false)
        let withBudgets = isLater ? numbers.leftAtNextPayday(currentUsesBudgets: true, nextUsesBudgets: true)
                                  : numbers.leftAtPayday(useBudgets: true)
        let verdict = Verdict.make(price: price, withBudgets: withBudgets, free: free)
        let payday = isLater ? next?.endDate ?? current.endDate : current.endDate

        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: icon(verdict))
                        .font(.title)
                        .foregroundStyle(color(verdict))
                        .contentTransition(.symbolEffect(.replace))
                    Text(title(verdict))
                        .font(.title2.bold())
                }
                Text(explanation(verdict, price: price, withBudgets: withBudgets, free: free))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 6)
            .animation(.budgetChange, value: verdict)
        }
        Section {
            change(L("If you use your budgets"), withBudgets, price)
            change(L("If you spend nothing more"), free, price)
            if !isLater {
                let days = Decimal(max(PeriodManager.daysLeft(in: current), 1))
                change(L("Free to spend per day"), max(free, 0) / days, price / days)
            }
        } header: {
            Text(L("Left at payday, ") + payday.shortDayTitle)
        }
    }

    private func change(_ title: String, _ before: Decimal, _ price: Decimal) -> some View {
        let after = before - price
        return HStack {
            Text(title)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                AmountText(amount: after.roundedToCents)
                    .fontWeight(.semibold)
                    .foregroundStyle(after < 0 ? Color.red : Color.primary)
                Text(L("now ") + before.roundedToCents.asCurrency)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private func icon(_ verdict: Verdict) -> String {
        switch verdict {
        case .yes: return "checkmark.circle.fill"
        case .tight: return "exclamationmark.circle.fill"
        case .no: return "xmark.circle.fill"
        }
    }

    private func color(_ verdict: Verdict) -> Color {
        switch verdict {
        case .yes: return .green
        case .tight: return .orange
        case .no: return .red
        }
    }

    private func title(_ verdict: Verdict) -> String {
        switch verdict {
        case .yes: return L("Yes")
        case .tight: return L("Only if you spend less")
        case .no: return L("Not before payday")
        }
    }

    private func explanation(_ verdict: Verdict, price: Decimal, withBudgets: Decimal, free: Decimal) -> String {
        switch verdict {
        case .yes:
            return L("You can use all your budgets and still have \((withBudgets - price).asCurrency) left.")
        case .tight:
            return L("You'd have to spend \((price - withBudgets).asCurrency) less than your budgets allow.")
        case .no:
            return L("You'd be \((price - free).asCurrency) short, even if you spend nothing else.")
        }
    }
}

// MARK: - Too little on one account

/// On Home: enough together, but not on the account a fixed cost is taken from.
struct AccountShortSection: View {
    let period: BudgetPeriod
    let onTap: () -> Void

    @Query private var templates: [FixedCostTemplate]
    @Query private var connections: [BankConnection]
    @AppStorage("bankBalanceUpdated") private var bankUpdated: Double = 0

    var body: some View {
        let _ = bankUpdated
        let found = AccountCheck.shortfalls(period: period, templates: templates, connections: connections,
                                            balances: Money.accountBalances, history: SpendingHistory.shared.payments)
        if !found.isEmpty {
            Section {
                ForEach(found) { item in
                    Button(action: onTap) {
                        HStack(alignment: .top, spacing: 12) {
                            CategoryIcon(icon: "arrow.left.arrow.right", color: .orange, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Move money to \(item.account)")
                                    .fontWeight(.medium)
                                Text(item.text)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Expected income

struct ExpectedIncomeEditView: View {
    let item: ExpectedIncome?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var name: String
    @State private var amountText: String
    @State private var date: Date
    @State private var repeatsYearly: Bool

    init(item: ExpectedIncome?) {
        self.item = item
        _name = State(initialValue: item?.name ?? "")
        _amountText = State(initialValue: item?.money.editableAmount ?? "")
        _date = State(initialValue: item?.date ?? Calendar.current.date(byAdding: .month, value: 1, to: .now) ?? .now)
        _repeatsYearly = State(initialValue: item?.repeatsYearly ?? false)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && amountText.parsedAmount != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. Holiday pay", text: $name)
                    AmountField(placeholder: "0.00", text: $amountText)
                    DatePicker("Expected on", selection: $date, displayedComponents: .date)
                    Toggle("Every year", isOn: $repeatsYearly)
                } footer: {
                    Text("Until its date, it counts as money still to come in the period it falls in.")
                }
                if let item {
                    Section {
                        Button("Delete", role: .destructive) {
                            dismiss()
                            context.delete(item)
                            context.saveOrReport()
                        }
                    }
                }
            }
            .navigationTitle("Expected income")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
        }
    }

    private func save() {
        guard let amount = amountText.parsedAmount else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let item {
            item.name = trimmed
            item.money = amount
            item.date = date
            item.repeatsYearly = repeatsYearly
        } else {
            context.insert(ExpectedIncome(name: trimmed, amount: amount, date: date, repeatsYearly: repeatsYearly))
        }
        dismiss()
        context.saveOrReport()
        ExpectedIncomes.place(context: context)
        Haptics.success()
        Toast.shared.show(L("\(trimmed) saved"))
    }
}
