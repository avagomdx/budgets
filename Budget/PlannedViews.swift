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
                    AmountRow(title: L("Total"), amount: inPeriod.reduce(Decimal(0)) { $0 + $1.money })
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
            if payment.repeats != .never {
                Button("Only this one", role: .destructive) {
                    deleting = nil
                    PlannedRepeat.skip(payment, context: context)
                }
                Button("This one and all later ones", role: .destructive) {
                    deleting = nil
                    PlannedRepeat.stop(at: payment, context: context)
                }
            } else {
                Button("Delete", role: .destructive) {
                    deleting = nil
                    delete([payment])
                }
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
        return payment.isCash ? "banknote" : "calendar"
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
            return L("Paid on ") + paidDay + (payment.isCash ? L(" · cash") : "")
        }
        if payment.isOverdue {
            return L("Planned for ") + day + (payment.isCash ? L(" · cash, not marked as paid yet") : L(" · not seen at your bank yet"))
        }
        let start = day + (payment.isCash ? L(" · cash") : "")
            + (payment.repeats == .never ? "" : " · " + payment.repeats.title.lowercased())
        return payment.note.isEmpty ? start : start + " · " + payment.note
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
    @State private var paymentMethod: String
    @State private var confirmDelete = false
    @State private var repeats: RepeatRule
    /// The date before you changed it.
    private let originalDate: Date

    init(payment: PlannedPayment?, defaultDate: Date, amount: Decimal? = nil) {
        self.payment = payment
        originalDate = payment?.date ?? defaultDate
        _name = State(initialValue: payment?.name ?? "")
        _amountText = State(initialValue: (payment?.money ?? amount)?.editableAmount ?? "")
        _repeats = State(initialValue: payment?.repeats ?? .never)
        _date = State(initialValue: payment?.date ?? defaultDate)
        _note = State(initialValue: payment?.note ?? "")
        _payeeName = State(initialValue: payment?.payeeName ?? "")
        _isPaid = State(initialValue: payment?.isPaid ?? false)
        _paymentMethod = State(initialValue: payment?.isCash == true ? "cash" : "bank")
    }

    private var isCash: Bool { paymentMethod == "cash" }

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
                    Picker("Repeat", selection: $repeats) {
                        ForEach(RepeatRule.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    if repeats != .never {
                        Text("The next one is planned by itself, with the same amount. What you change here also counts for the ones after it.")
                    }
                }

                Section {
                    Picker("Paid with", selection: $paymentMethod) {
                        Text("Bank").tag("bank")
                        Text("Cash").tag("cash")
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Paid with")
                } footer: {
                    if isCash {
                        Text("Mark it as paid when you've paid it; then it comes off your cash.")
                    }
                }

                if !isCash {
                    Section {
                        TextField("Name at the bank (optional)", text: $payeeName)
                            .autocorrectionDisabled()
                    } footer: {
                        Text("How the payee shows up on your bank statement. The app uses it to recognise the payment. Left empty, it looks for the exact amount around the date (from € 100).")
                    }
                }

                Section {
                    TextField("Note (optional)", text: $note)
                }

                if payment != nil {
                    Section {
                        Toggle("Paid", isOn: $isPaid)
                    } footer: {
                        if isCash {
                            Text("Paid in cash: it comes off your cash.")
                        } else {
                            Text("Set automatically when the payment shows up at your bank.")
                        }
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
                if let payment, payment.repeats != .never {
                    Button("Only this one", role: .destructive) {
                        dismiss()
                        PlannedRepeat.skip(payment, context: context)
                    }
                    Button("This one and all later ones", role: .destructive) {
                        dismiss()
                        PlannedRepeat.stop(at: payment, context: context)
                    }
                } else {
                    Button("Delete", role: .destructive) { deletePayment() }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    /// The later ones follow what you changed. With another rhythm or day they're made again.
    private func saveRepeat(of target: PlannedPayment) {
        let from = min(originalDate, date)
        let later = target.seriesKey.isEmpty ? [] : ((try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? [])
            .filter { $0.seriesKey == target.seriesKey && $0.key != target.key && $0.date > from && !$0.isPaid }
        let day = Calendar.current.component(.day, from: date)
        let isSameRhythm = target.repeats == repeats && (payment == nil || movedDays == 0)
        if isSameRhythm {
            for item in later {
                item.name = target.name
                item.money = target.money
                item.note = target.note
                item.payeeKey = target.payeeKey
                item.payeeName = target.payeeName
                item.paymentMethod = target.paymentMethod
            }
        } else {
            for item in later {
                Notifications.cancelPlanned(key: item.key)
                context.delete(item)
            }
        }
        if repeats != .never, target.seriesKey.isEmpty { target.seriesKey = UUID().uuidString }
        if !isSameRhythm || payment == nil { target.repeatDay = day }
        target.repeats = repeats
    }

    private var movedDays: Int {
        let calendar = Calendar.current
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: originalDate), to: calendar.startOfDay(for: date)).day ?? 0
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
        target.paymentMethod = isCash ? "cash" : ""
        target.payeeName = isCash ? "" : trimmedPayee
        target.payeeKey = isCash ? "" : MerchantKey.make(trimmedPayee)
        if isPaid != target.isPaid {
            target.isPaid = isPaid
            target.paidDate = isPaid ? Date.now : nil
            if !isPaid {
                target.externalID = ""
            }
        }
        saveRepeat(of: target)
        context.saveOrReport()
        PlannedRepeat.extend(context: context)

        // It may already have been imported as an expense.
        PlannedMatcher.absorbImportedExpenses(context: context)
        Notifications.reschedulePlanned(context: context)
        Haptics.success()
        Toast.shared.show(L("Planned payment saved"))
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
        expense.note.isEmpty ? L("This payment") : expense.note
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
