import SwiftUI
import SwiftData

// MARK: - Planned payments

/// One-off payments you know are coming. They're deducted from "left to spend"
/// in the period they fall in, and recognised when they show up at your bank.
struct PlannedPaymentsView: View {
    let period: BudgetPeriod

    @Environment(\.modelContext) private var context
    @Query(sort: \PlannedPayment.date) private var payments: [PlannedPayment]
    @State private var editing: PlannedPayment?
    @State private var adding = false
    @State private var deleting: PlannedPayment?

    private var inPeriod: [PlannedPayment] {
        payments.filter { period.contains($0.date) }
    }

    private var later: [PlannedPayment] {
        payments.filter { $0.date >= period.endDate }
    }

    private var periodTitle: String {
        AppFormat.periodTitle(start: period.startDate, lastDay: period.lastDay)
    }

    /// New payments start today in the current period, otherwise on the first day of the period.
    private var defaultDate: Date {
        period.isCurrent ? .now : period.startDate
    }

    var body: some View {
        List {
            Section {
                if inPeriod.isEmpty {
                    Text("Nothing planned in this period.")
                        .foregroundStyle(.secondary)
                }
                ForEach(inPeriod) { payment in
                    row(payment)
                }
                .onDelete { offsets in
                    deleting = offsets.first.map { inPeriod[$0] }
                }
                Button {
                    adding = true
                } label: {
                    Label("Add planned payment", systemImage: "plus")
                }
                if !inPeriod.isEmpty {
                    AmountRow(title: "Total", amount: inPeriod.reduce(Decimal(0)) { $0 + $1.money })
                        .fontWeight(.semibold)
                }
            } header: {
                Text(periodTitle)
            } footer: {
                Text("A payment you know is coming, like paying off a credit card. It's taken off what you have left; when your bank shows it, it's marked as paid.")
            }

            if !later.isEmpty {
                Section {
                    ForEach(later) { payment in
                        row(payment)
                    }
                    .onDelete { offsets in
                        deleting = offsets.first.map { later[$0] }
                    }
                } header: {
                    Text("Later")
                } footer: {
                    Text("These count in the period they fall in.")
                }
            }
        }
        .navigationTitle("Planned payments")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete \(deleting?.name ?? "")?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { payment in
            Button("Delete", role: .destructive) {
                deleting = nil
                delete([payment])
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        }
        .sheet(isPresented: $adding) {
            PlannedPaymentEditView(payment: nil, defaultDate: defaultDate)
        }
        .sheet(item: $editing) { payment in
            PlannedPaymentEditView(payment: payment, defaultDate: payment.date)
        }
    }

    private func row(_ payment: PlannedPayment) -> some View {
        Button {
            editing = payment
        } label: {
            PlannedPaymentRow(payment: payment)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .leading) {
            if payment.isPaid {
                Button {
                    setPaid(payment, false)
                } label: {
                    Label("Not paid", systemImage: "arrow.uturn.backward")
                }
                .tint(.orange)
            } else {
                Button {
                    setPaid(payment, true)
                } label: {
                    Label("Paid", systemImage: "checkmark")
                }
                .tint(.green)
            }
        }
    }

    private func setPaid(_ payment: PlannedPayment, _ paid: Bool) {
        payment.isPaid = paid
        payment.paidDate = paid ? Date.now : nil
        if !paid {
            payment.externalID = ""
        }
        context.saveOrReport()
        Notifications.reschedulePlanned(context: context)
    }

    private func delete(_ items: [PlannedPayment]) {
        for payment in items {
            Notifications.cancelPlanned(key: payment.key)
            context.delete(payment)
        }
        context.saveOrReport()
    }
}

struct PlannedPaymentRow: View {
    let payment: PlannedPayment

    private var icon: String {
        if payment.isPaid { return "checkmark.circle.fill" }
        if payment.isOverdue { return "exclamationmark.circle" }
        return "calendar"
    }

    private var iconColor: Color {
        if payment.isPaid { return .green }
        if payment.isOverdue { return .orange }
        return .accentColor
    }

    private var statusText: String {
        let day = payment.date.formatted(.dateTime.day().month(.abbreviated))
        if payment.isPaid {
            let paidDay = (payment.paidDate ?? payment.date).formatted(.dateTime.day().month(.abbreviated))
            return "Paid on " + paidDay
        }
        if payment.isOverdue {
            return "Planned for " + day + " · not seen at your bank yet"
        }
        return payment.note.isEmpty ? day : day + " · " + payment.note
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(iconColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(payment.name)
                    .lineLimit(1)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Text(payment.money.asCurrency)
                .monospacedDigit()
                .fontWeight(.medium)
        }
        .contentShape(Rectangle())
    }
}

struct PlannedPaymentEditView: View {
    let payment: PlannedPayment?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var name: String
    @State private var amountText: String
    @State private var date: Date
    @State private var note: String
    @State private var payeeName: String
    @State private var isPaid: Bool
    @State private var confirmDelete = false

    init(payment: PlannedPayment?, defaultDate: Date) {
        self.payment = payment
        _name = State(initialValue: payment?.name ?? "")
        _amountText = State(initialValue: payment?.money.editableAmount ?? "")
        _date = State(initialValue: payment?.date ?? defaultDate)
        _note = State(initialValue: payment?.note ?? "")
        _payeeName = State(initialValue: payment?.payeeName ?? "")
        _isPaid = State(initialValue: payment?.isPaid ?? false)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && amountText.parsedAmount != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What for, e.g. Credit card", text: $name)
                    AmountField(placeholder: "0.00", text: $amountText)
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                }

                Section {
                    TextField("Name at the bank (optional)", text: $payeeName)
                        .autocorrectionDisabled()
                } footer: {
                    Text("How the payee shows up on your bank statement. The app uses it to recognise the payment. Left empty, it looks for the exact amount around the date (from € 100).")
                }

                Section {
                    TextField("Note (optional)", text: $note)
                }

                if payment != nil {
                    Section {
                        Toggle("Paid", isOn: $isPaid)
                    } footer: {
                        Text("Set automatically when the payment shows up at your bank.")
                    }
                    Section {
                        Button("Delete planned payment", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
            }
            .navigationTitle(payment == nil ? "New planned payment" : "Planned payment")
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
            .confirmationDialog("Delete this planned payment?", isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) { deletePayment() }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func save() {
        guard let amount = amountText.parsedAmount else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPayee = payeeName.trimmingCharacters(in: .whitespacesAndNewlines)

        let target: PlannedPayment
        if let payment {
            target = payment
            target.name = trimmedName
            target.money = amount
            target.date = date
        } else {
            target = PlannedPayment(name: trimmedName, amount: amount, date: date)
            context.insert(target)
        }
        target.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        target.payeeName = trimmedPayee
        target.payeeKey = MerchantKey.make(trimmedPayee)
        if isPaid != target.isPaid {
            target.isPaid = isPaid
            target.paidDate = isPaid ? Date.now : nil
            if !isPaid {
                target.externalID = ""
            }
        }
        context.saveOrReport()

        // It may already have been imported as an expense.
        PlannedMatcher.absorbImportedExpenses(context: context)
        Notifications.reschedulePlanned(context: context)
        dismiss()
    }

    private func deletePayment() {
        if let payment {
            Notifications.cancelPlanned(key: payment.key)
            context.delete(payment)
            context.saveOrReport()
        }
        dismiss()
    }
}

// MARK: - Linking a bank expense to a planned payment

struct LinkPlannedPaymentView: View {
    let expense: Expense

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<PlannedPayment> { $0.isPaid == false }, sort: \PlannedPayment.date)
    private var openPayments: [PlannedPayment]

    private var expenseName: String {
        expense.note.isEmpty ? "This payment" : expense.note
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("\(expenseName) (\(expense.money.asCurrency)) is then counted as that planned payment instead of as an expense, so it isn't counted twice.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Section {
                    if openPayments.isEmpty {
                        Text("There are no open planned payments.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(openPayments) { payment in
                        Button {
                            PlannedMatcher.link(expense, to: payment, context: context)
                            Notifications.reschedulePlanned(context: context)
                            dismiss()
                        } label: {
                            PlannedPaymentRow(payment: payment)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Which planned payment is it?")
                }
            }
            .navigationTitle("Planned payment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Checking your money

/// Compares the money you actually have with what Budget expects,
/// and can book the difference so "left to spend" matches reality again.
struct CashCheckView: View {
    let period: BudgetPeriod

    @Environment(\.modelContext) private var context
    @Query private var expenses: [Expense]
    @Query(sort: \PlannedPayment.date) private var plannedPayments: [PlannedPayment]
    @Query private var templates: [FixedCostTemplate]
    @Query(sort: \BankConnection.createdAt) private var connections: [BankConnection]

    @Query private var withdrawals: [CashWithdrawal]

    @State private var date: Date = .now
    @State private var bankText = ""
    @State private var cashText = ""
    @State private var didLoadCash = false
    /// The remembered cash as filled in on opening; not a change by you.
    @State private var loadedCashText = ""
    @State private var paidFixed: Set<PersistentIdentifier> = []
    @State private var isLoadingBank = false
    @State private var bankError: String?
    @State private var confirmBooking = false
    @State private var bookedMessage: String?

    private var dateRange: ClosedRange<Date> {
        let last = min(Date.now, period.lastDay)
        return period.startDate...max(period.startDate, last)
    }

    private var endOfCheckDay: Date {
        Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: date)) ?? date
    }

    private var dayText: String {
        Calendar.current.isDateInToday(date) ? "today" : date.formatted(.dateTime.day().month(.abbreviated))
    }

    private var fixedCosts: [PeriodFixedCost] {
        (period.fixedCosts ?? []).sorted { $0.sortOrder < $1.sortOrder }
    }

    /// Planned payments in this period that still have to go out after the check date.
    private var plannedStillToPay: [PlannedPayment] {
        plannedPayments.filter { payment in
            guard period.contains(payment.date) else { return false }
            if payment.isPaid, let paid = payment.paidDate, paid < endOfCheckDay { return false }
            return payment.date >= endOfCheckDay || !payment.isPaid
        }
    }

    private var unpaidFixedTotal: Decimal {
        fixedCosts.filter { !paidFixed.contains($0.persistentModelID) }.reduce(0) { $0 + $1.money }
    }

    private var stillToPay: Decimal {
        unpaidFixedTotal + plannedStillToPay.reduce(0) { $0 + $1.money }
    }

    /// What Budget says you can still spend on the check date.
    private var budgetLeft: Decimal {
        let spentSoFar = expenses
            .filter { period.contains($0.date) && $0.date < endOfCheckDay }
            .reduce(Decimal(0)) { $0 + $1.money }
        let incomeLater = (period.incomes ?? [])
            .filter { $0.date >= endOfCheckDay }
            .reduce(Decimal(0)) { $0 + $1.money }
        let carried = PeriodManager.carriedOver(into: period, expenses: expenses)
        return carried + period.availableToSpend - incomeLater - spentSoFar
    }

    private var bankAmount: Decimal? { bankText.amountValue }
    private var cashAmount: Decimal? { cashText.amountValue }

    /// Bank accounts plus cash. Nil until at least one of them is filled in.
    private var cash: Decimal? {
        if bankAmount == nil && cashAmount == nil { return nil }
        return (bankAmount ?? 0) + (cashAmount ?? 0)
    }

    private var cashFooter: String {
        guard Calendar.current.isDateInToday(date) else {
            return "For a check on an earlier day, enter the cash you had then. It isn't saved as your cash count."
        }
        guard CashWallet.countedAt != nil else {
            return "Saved as your cash count, so Budget can keep track of it from now on."
        }
        return "Filled in from your last count, minus cash expenses and plus ATM withdrawals since. Change it if it's different; it's saved as your new count."
    }

    private var difference: Decimal? {
        cash.map { $0 - stillToPay - budgetLeft }
    }

    private func differenceText(_ value: Decimal) -> String {
        if value == 0 {
            return "Budget matches your money."
        }
        return value > 0
            ? "You have \(value.asCurrency) more than Budget expects, for example income you didn't enter."
            : "You have \((-value).asCurrency) less than Budget expects, for example payments that aren't in Budget yet."
    }

    private func differenceColor(_ value: Decimal) -> Color {
        if value == 0 { return Color.primary }
        return value > 0 ? Color.green : Color.red
    }

    private func bookingTitle(_ value: Decimal) -> String {
        value > 0
            ? "Add \(value.asCurrency) as extra income"
            : "Add \((-value).asCurrency) as an expense"
    }

    var body: some View {
        List {
            Section {
                Text("Enter how much money you have in your bank accounts (without savings accounts) and in cash. Budget compares it with what it expects you to have.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Section {
                DatePicker("On", selection: $date, in: dateRange, displayedComponents: .date)
            }

            Section {
                HStack {
                    Text("Bank accounts")
                    Spacer()
                    AmountField(placeholder: "0.00", text: $bankText)
                }
                if hasBank && Calendar.current.isDateInToday(date) {
                    Button {
                        Task { await fillFromBank() }
                    } label: {
                        if isLoadingBank {
                            ProgressView()
                        } else {
                            Label("Fill in from bank balance", systemImage: "building.columns")
                        }
                    }
                    .disabled(isLoadingBank)
                }
                if let bankError {
                    Text(bankError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Bank")
            }

            Section {
                HStack {
                    Text("Cash")
                    Spacer()
                    AmountField(placeholder: "0.00", text: $cashText)
                }
            } header: {
                Text("Cash")
            } footer: {
                Text(cashFooter)
            }

            if !fixedCosts.isEmpty {
                Section {
                    ForEach(fixedCosts) { cost in
                        Toggle(isOn: paidBinding(for: cost)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cost.name)
                                Text(cost.money.asCurrency)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Fixed costs already paid by \(dayText)?")
                } footer: {
                    Text("Guessed from their usual dates; adjust if needed. Costs that aren't paid yet must still come out of your money.")
                }
            }

            if !plannedStillToPay.isEmpty {
                Section {
                    ForEach(plannedStillToPay) { payment in
                        PlannedPaymentRow(payment: payment)
                    }
                } header: {
                    Text("Planned payments still to go")
                }
            }

            if let cash, let difference {
                Section {
                    AmountRow(title: "Bank accounts", amount: bankAmount ?? 0)
                    AmountRow(title: "Cash", amount: cashAmount ?? 0)
                    AmountRow(title: "Money you have", amount: cash)
                        .fontWeight(.semibold)
                    AmountRow(title: "Still to pay this period", amount: stillToPay, sign: "− ")
                    AmountRow(title: "Free to spend, by your money", amount: cash - stillToPay)
                        .fontWeight(.semibold)
                    AmountRow(title: "Left to spend in Budget", amount: budgetLeft)
                    AmountRow(title: "Difference", amount: difference,
                              color: differenceColor(difference))
                        .fontWeight(.semibold)
                } header: {
                    Text("Result")
                } footer: {
                    Text(differenceText(difference))
                }

                if difference != 0 {
                    Section {
                        Button(bookingTitle(difference)) {
                            confirmBooking = true
                        }
                    } footer: {
                        Text("Booked as \"Money check\" on \(dayText), so \"left to spend\" matches your money again.")
                    }
                }
            }
        }
        .navigationTitle("Check your money")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !dateRange.contains(date) {
                date = dateRange.upperBound
            }
            if !didLoadCash {
                didLoadCash = true
                if CashWallet.countedAt != nil && Calendar.current.isDateInToday(date) {
                    loadedCashText = CashWallet.balance(expenses: expenses, withdrawals: withdrawals).editableAmount
                    cashText = loadedCashText
                }
            }
            guessPaidFixedCosts()
        }
        .onChange(of: cashText) { _, newValue in
            guard didLoadCash, newValue != loadedCashText, Calendar.current.isDateInToday(date) else { return }
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                CashWallet.setCounted(0)
            } else if let value = trimmed.amountValue {
                CashWallet.setCounted(value)
            }
        }
        .onChange(of: date) { _, _ in
            guessPaidFixedCosts()
        }
        .confirmationDialog("Book the difference?", isPresented: $confirmBooking, titleVisibility: .visible) {
            if let difference {
                Button(bookingTitle(difference)) {
                    book(difference)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Booked",
               isPresented: Binding(get: { bookedMessage != nil }, set: { if !$0 { bookedMessage = nil } })) {
            Button("OK") { bookedMessage = nil }
        } message: {
            Text(bookedMessage ?? "")
        }
    }

    private var hasBank: Bool {
        connections.contains { $0.isValid }
    }

    private func paidBinding(for cost: PeriodFixedCost) -> Binding<Bool> {
        let id = cost.persistentModelID
        return Binding(
            get: { paidFixed.contains(id) },
            set: { paid in
                if paid {
                    paidFixed.insert(id)
                } else {
                    paidFixed.remove(id)
                }
            }
        )
    }

    /// Fixed costs charged "when due" whose usual day has passed count as paid.
    /// Spread costs stay unpaid: that money is set aside for later.
    private func guessPaidFixedCosts() {
        var paid: Set<PersistentIdentifier> = []
        for cost in fixedCosts {
            guard let template = templates.first(where: { $0.key == cost.templateKey }),
                  template.mode == .whenDue,
                  template.frequency != .weekly,
                  let due = dueDate(of: template) else { continue }
            if due < endOfCheckDay {
                paid.insert(cost.persistentModelID)
            }
        }
        paidFixed = paid
    }

    /// The first day in this period with the same day of the month as the fixed cost's usual date.
    private func dueDate(of template: FixedCostTemplate) -> Date? {
        let calendar = Calendar.current
        let wantedDay = calendar.component(.day, from: template.anchorDate)
        var day = calendar.startOfDay(for: period.startDate)
        while day < period.endDate {
            let lastDayOfMonth = calendar.range(of: .day, in: .month, for: day)?.count ?? 31
            if calendar.component(.day, from: day) == min(wantedDay, lastDayOfMonth) {
                return day
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return nil
    }

    private func fillFromBank() async {
        isLoadingBank = true
        bankError = nil
        defer { isLoadingBank = false }
        do {
            let client = try EnableBankingClient.fromSettings()
            var total: Decimal = 0
            var found = false
            for connection in connections where connection.isValid {
                for account in connection.accounts ?? [] where account.isEnabled {
                    if let money = try? await client.balance(accountUID: account.uid) {
                        total += money.amount
                        found = true
                    }
                }
            }
            if found {
                bankText = total.editableAmount
            } else {
                bankError = "Your bank didn't return a balance. Enter the amount yourself."
            }
        } catch {
            bankError = error.localizedDescription
        }
    }

    private func book(_ difference: Decimal) {
        let bookingDate = Calendar.current.isDateInToday(date) ? Date.now : date
        if difference > 0 {
            let entry = IncomeEntry(name: "Money check", amount: difference, isExtra: true,
                                    date: bookingDate, sortOrder: 3000, sourceKey: "money-check")
            context.insert(entry)
            entry.period = period
            bookedMessage = "Added \(difference.asCurrency) as extra income."
        } else {
            let expense = Expense(amount: -difference, date: bookingDate, note: "Money check", category: nil)
            expense.source = "money-check"
            context.insert(expense)
            bookedMessage = "Added \((-difference).asCurrency) as an expense without a category. You can give it a category in Transactions."
        }
        context.saveOrReport()
    }
}
