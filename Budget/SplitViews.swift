import SwiftUI
import SwiftData

// MARK: - From the payment: who paid you back

/// A payment you made for others: how many people pay you back, who already did, and the money
/// that came in to link to it (several in a row, one tap each).
struct SplitExpenseView: View {
    let expense: Expense

    @Environment(\.modelContext) private var context
    @Query(sort: \IncomingPayment.date, order: .reverse) private var incoming: [IncomingPayment]
    @State private var addingCash = false
    @AppStorage("paymentRequestAccount") private var payTo = ""

    private var linked: [IncomingPayment] {
        let id = expense.persistentModelID
        return incoming.filter { $0.expense?.persistentModelID == id }
    }

    /// Money in around this payment that isn't something else already. What fits comes first.
    private func candidates(paidAlready: [Decimal]) -> (fitting: [IncomingPayment], others: [IncomingPayment]) {
        let open = incoming.filter { payment in
            guard payment.expense == nil, IncomingPayments.isInTime(payment, for: expense) else { return false }
            switch payment.kind {
            case nil, .extra, .transfer: return payment.money <= expense.money
            default: return false
            }
        }
        let fitting = open.filter {
            $0.kind != .transfer && IncomingPayments.fits($0.money, expense, paidAlready: paidAlready)
        }
        let ids = Set(fitting.map(\.persistentModelID))
        return (fitting, open.filter { !ids.contains($0.persistentModelID) })
    }

    var body: some View {
        let linked = linked
        let found = candidates(paidAlready: linked.map(\.money))

        List {
            summarySection
            peopleSection
            requestSection

            if !linked.isEmpty {
                Section {
                    ForEach(linked) { payment in
                        linkedRow(payment)
                    }
                    .onDelete { offsets in
                        for payment in offsets.map({ linked[$0] }) {
                            IncomingPayments.unlink(payment, context: context)
                        }
                    }
                } header: {
                    Text("Paid back")
                } footer: {
                    Text("Swipe left if it wasn't for this payment.")
                }
            }

            if !found.fitting.isEmpty {
                Section {
                    ForEach(found.fitting) { candidateRow($0) }
                    if found.fitting.count > 1 {
                        Button {
                            for payment in found.fitting {
                                link(payment)
                            }
                        } label: {
                            Label("Link all \(found.fitting.count)", systemImage: "checkmark.circle")
                        }
                    }
                } header: {
                    Text("Probably for this")
                }
            }

            Section {
                if found.others.isEmpty && found.fitting.isEmpty {
                    Text("No other money came in since this payment.")
                        .foregroundStyle(.secondary)
                }
                ForEach(found.others) { candidateRow($0) }
                Button {
                    addingCash = true
                } label: {
                    Label("Someone paid in cash", systemImage: "banknote")
                }
            } header: {
                Text("Money that came in")
            } footer: {
                Text("Tap everyone who paid you back. New money from your bank shows up here by itself.")
            }
        }
        .navigationTitle("Shared with others")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $addingCash) {
            AmountSheet(title: L("Paid in cash"), message: L("It's added to your cash and counts as paid back."),
                        initial: expense.perPerson) { amount in
                IncomingPayments.addCashPayback(amount, for: expense, context: context)
            }
        }
    }

    // MARK: Parts

    private var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(expense.title)
                        .font(.headline)
                        .lineLimit(2)
                    Spacer()
                    Text(expense.money.asCurrency)
                        .font(.headline)
                        .monospacedDigit()
                }
                if let perPerson = expense.perPerson {
                    let expected = perPerson * Decimal(expense.splitOthers)
                    FillBar(fraction: expense.repaidMoney.fraction(of: expected), color: .green)
                    HStack {
                        Text(expense.sharedText ?? "")
                        Spacer()
                        if expense.isWaitingForOthers, expected > expense.repaidMoney {
                            Text("\((expected - expense.repaidMoney).asCurrency) to come")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.subheadline)
                    .monospacedDigit()
                } else if let text = expense.sharedText {
                    Text(text).font(.subheadline)
                }
            }
            .padding(.vertical, 4)
            AmountRow(title: L("Paid back"), amount: expense.repaidMoney, sign: "+ ", color: .green)
            AmountRow(title: L("It costs you now"), subtitle: L("This is what counts for your budget"),
                      amount: expense.netMoney)
        }
    }

    /// "Can you pay me back?", ready to send.
    static func requestText(title: String, date: Date, total: Decimal, perPerson: Decimal, payTo: String) -> String {
        let account = payTo.trimmingCharacters(in: .whitespacesAndNewlines)
        return L("Hi! I paid \(total.realCurrency) for \(title) on \(date.formatted(.dateTime.day().month(.wide))). ")
            + L("Your part is \(perPerson.realCurrency).")
            + (account.isEmpty ? "" : L(" You can send it to: \(account)"))
    }

    @ViewBuilder
    private var requestSection: some View {
        if let perPerson = expense.perPerson, expense.isWaitingForOthers {
            let text = Self.requestText(title: expense.title, date: expense.date, total: expense.money,
                                        perPerson: perPerson, payTo: payTo)
            Section {
                TextField("Your IBAN or payment link (optional)", text: $payTo)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                ShareLink(item: text) {
                    Label("Send a message", systemImage: "square.and.arrow.up")
                }
                Button {
                    UIPasteboard.general.string = text
                    Haptics.success()
                    Toast.shared.show(L("Copied"), icon: "doc.on.doc")
                } label: {
                    Label("Copy the message", systemImage: "doc.on.doc")
                }
            } header: {
                Text("Ask for it")
            } footer: {
                Text("\"" + text + "\"")
            }
        }
    }

    private var peopleSection: some View {
        Section {
            Stepper(value: Binding(get: { expense.splitOthers },
                                   set: { expense.splitOthers = $0; context.saveOrReport() }), in: 0...99) {
                LabeledContent("People paying you back",
                               value: expense.splitOthers == 0 ? L("Not set") : "\(expense.splitOthers)")
            }
            if expense.splitOthers > 0 {
                Toggle("I pay a part too", isOn: Binding(get: { expense.splitIncludesMe },
                                                         set: { expense.splitIncludesMe = $0; context.saveOrReport() }))
                if let perPerson = expense.perPerson {
                    LabeledContent("Each person pays") {
                        Text(perPerson.asCurrency).monospacedDigit()
                    }
                }
            }
        } footer: {
            Text("Optional. With the number of people, Budget shows how many still have to pay and recognises their payments. It's fine if someone pays a different amount.")
        }
    }

    private func linkedRow(_ payment: IncomingPayment) -> some View {
        HStack {
            Image(systemName: payment.isCashPayback ? "banknote.fill" : "checkmark.circle.fill")
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(payment.name.isEmpty ? L("Incoming") : payment.name)
                    .lineLimit(1)
                Text(payment.date.dayTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("+ " + payment.money.asCurrency)
                    .monospacedDigit()
                // Someone can pay for more people at once.
                Menu {
                    Picker("Pays for", selection: Binding(get: { payment.people },
                                                          set: { IncomingPayments.setPeople($0, for: payment, context: context) })) {
                        ForEach(1...max(10, payment.people), id: \.self) { count in
                            Text(count == 1 ? "1 person" : "\(count) people").tag(count)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(payment.people == 1 ? "for 1 person" : "for \(payment.people) people")
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .font(.caption)
                }
            }
        }
    }

    private func candidateRow(_ payment: IncomingPayment) -> some View {
        Button {
            link(payment)
        } label: {
            HStack {
                Image(systemName: "circle")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(payment.name.isEmpty ? L("Incoming") : payment.name)
                        .lineLimit(1)
                    Text(payment.date.dayTitle + (payment.kind.map { L(" · now: ") + $0.shortTitle } ?? ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("+ " + payment.money.asCurrency)
                    .monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Links it to this payment")
    }

    private func link(_ payment: IncomingPayment) {
        IncomingPayments.set(payment, to: .payback, expense: expense, context: context)
    }
}

/// `SplitExpenseView` as a sheet (from a swipe in Transactions).
struct SplitExpenseSheet: View {
    let expense: Expense
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SplitExpenseView(expense: expense)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

// MARK: - From the money that came in: which payment it's for

/// The payments incoming money can be for: shared ones that wait for others first, then recent
/// ones it can be a part of. Everything else is one tap away, with search.
struct PaidBackForSection: View {
    let payment: IncomingPayment
    @Binding var selection: Expense?
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]

    private var options: [Expense] {
        let possible = expenses.filter {
            $0.source != "refund" && $0.money >= payment.money && IncomingPayments.isInTime(payment, for: $0)
        }
        return possible.filter(\.isWaitingForOthers) + possible.filter { !$0.isWaitingForOthers }
    }

    var body: some View {
        let options = options
        let short = Array(options.prefix(5))
        let isElsewhere = selection.map { item in
            !short.contains { $0.persistentModelID == item.persistentModelID }
        } ?? false

        Section {
            if isElsewhere, let selection {
                PaidBackForRow(expense: selection, isSelected: true) {}
            }
            ForEach(short) { expense in
                PaidBackForRow(expense: expense,
                               isSelected: selection?.persistentModelID == expense.persistentModelID) {
                    selection = expense
                }
            }
            NavigationLink {
                PaidBackForPicker(selection: $selection)
            } label: {
                Text(short.isEmpty ? "Choose a payment" : "Another payment…")
            }
        } header: {
            Text("For which payment?")
        } footer: {
            Text("Did more people pay? After saving, open that payment and tap \"Shared with others\" to link the rest in one go.")
        }
    }
}

private struct PaidBackForRow: View {
    let expense: Expense
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                CategoryIcon(category: expense.category)
                VStack(alignment: .leading, spacing: 2) {
                    Text(expense.title)
                        .lineLimit(1)
                    Text([expense.date.dayTitle, expense.sharedText].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(expense.money.asCurrency)
                    .monospacedDigit()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PaidBackForPicker: View {
    @Binding var selection: Expense?
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @State private var searchText = ""

    var body: some View {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let items = expenses.filter {
            $0.source != "refund" && $0.matches(query)
        }
        List(items.prefix(200)) { expense in
            PaidBackForRow(expense: expense,
                           isSelected: selection?.persistentModelID == expense.persistentModelID) {
                selection = expense
                dismiss()
            }
        }
        .searchable(text: $searchText, prompt: L("Search names or categories"))
        .navigationTitle("For which payment?")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Splitting a payment over categories (in the payment form)

/// One extra category in the payment form while you're editing.
struct PartDraft: Identifiable {
    let id = UUID()
    var category: BudgetCategory?
    var amountText = ""

    var amount: Decimal? { amountText.parsedAmount }
    var isEmpty: Bool { category == nil && amountText.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// More than one category, under the category grid, in two ways:
/// - it also counts for another one: the full amount in both (a dinner with someone on vacation);
/// - split it: each gets a part. You only type what goes to the others; the main category keeps
///   the rest, so it always adds up.
struct CategoryPartsSection: View {
    let total: Decimal?
    let main: BudgetCategory?
    let categories: [BudgetCategory]
    @Binding var drafts: [PartDraft]
    @Binding var also: [BudgetCategory]

    /// The ones it can also count for: not its own category or a part.
    private var alsoOptions: [BudgetCategory] {
        let taken = Set(([main] + drafts.map(\.category)).compactMap { $0?.persistentModelID })
        return categories.filter { !taken.contains($0.persistentModelID) }
    }

    private var chosenAlso: [BudgetCategory] {
        let ids = Set(also.map(\.persistentModelID))
        return alsoOptions.filter { ids.contains($0.persistentModelID) }
    }

    private var alsoRow: some View {
        Menu {
            ForEach(alsoOptions) { category in
                Toggle(isOn: Binding(
                    get: { also.contains { $0.persistentModelID == category.persistentModelID } },
                    set: { isOn in
                        also.removeAll { $0.persistentModelID == category.persistentModelID }
                        if isOn { also.append(category) }
                    })) {
                    Label(category.name, systemImage: category.icon)
                }
            }
        } label: {
            HStack {
                Label("Also counts for", systemImage: "square.on.square")
                Spacer()
                Text(chosenAlso.isEmpty ? L("None") : chosenAlso.map(\.name).joined(separator: ", "))
                    .foregroundStyle(chosenAlso.isEmpty ? Color.secondary : Color.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .disabled(main == nil || alsoOptions.isEmpty)
    }

    static func rest(total: Decimal?, drafts: [PartDraft]) -> Decimal {
        (total ?? 0) - drafts.reduce(Decimal(0)) { $0 + ($1.amount ?? 0) }
    }

    /// Every extra category is complete, not used twice, and something is left for the main one.
    static func isValid(total: Decimal?, main: BudgetCategory?, drafts: [PartDraft]) -> Bool {
        let filled = drafts.filter { !$0.isEmpty }
        guard !filled.isEmpty else { return true }
        let ids = ([main] + filled.map(\.category)).map { $0?.persistentModelID }
        return filled.allSatisfy { $0.category != nil && $0.amount != nil }
            && Set(ids).count == ids.count
            && rest(total: total, drafts: filled) > 0
    }

    var body: some View {
        Section {
            alsoRow
            if !drafts.isEmpty {
                HStack {
                    CategoryIcon(category: main, size: 24)
                    Text(main?.name ?? L("Category"))
                    Spacer()
                    Text(Self.rest(total: total, drafts: drafts).asCurrency)
                        .monospacedDigit()
                        .foregroundStyle(Self.rest(total: total, drafts: drafts) > 0 ? Color.secondary : Color.red)
                }
                ForEach($drafts) { $draft in
                    HStack {
                        CategoryMenu(categories: categories.filter { $0.persistentModelID != main?.persistentModelID },
                                     selection: $draft.category)
                        Spacer()
                        AmountField(placeholder: "0.00", text: $draft.amountText)
                            .frame(maxWidth: 120)
                        Button {
                            drafts.removeAll { $0.id == draft.id }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove this category")
                    }
                }
            }
            Button {
                drafts.append(PartDraft())
            } label: {
                Label(drafts.isEmpty ? "Split over more categories" : "Add another category",
                      systemImage: drafts.isEmpty ? "square.split.2x1" : "plus")
            }
        } footer: {
            if !drafts.isEmpty {
                if Self.rest(total: total, drafts: drafts) <= 0 {
                    Text("That's the whole amount or more. Leave something for \(main?.name ?? L("the first category")), or pick another one above.")
                        .foregroundStyle(.red)
                } else {
                    Text("Type what goes to the other categories; \(main?.name ?? L("the first one")) gets the rest.")
                }
            } else if !chosenAlso.isEmpty {
                Text("The full amount counts for \(([main].compactMap { $0 } + chosenAlso).map(\.name).joined(separator: " and ")), and once in your total.")
            } else {
                Text("Also counts for: the full amount in both. Split: each gets a part.")
            }
        }
    }
}
