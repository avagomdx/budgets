import SwiftData
import SwiftUI

/// A budget of its own for a while: a trip, a renovation, a party. Its payments still count in their
/// own categories; this adds up what the whole thing costs.
@Model
final class TripBudget {
    var key: String = UUID().uuidString
    var name: String = ""
    var icon: String = "airplane"
    var colorName: String = "blue"
    private var amount: Double = 0
    var money: Decimal {
        get { Decimal(money: amount) }
        set { amount = newValue.double }
    }
    var startDate: Date = Date.now
    /// The last day.
    var endDate: Date = Date.now
    /// Every payment in these days belongs to it, unless you say it doesn't.
    var countsAll: Bool = true
    /// What's left of it comes off what's left at payday.
    var reserves: Bool = true

    init(name: String, icon: String, colorName: String, amount: Decimal, startDate: Date, endDate: Date) {
        self.name = name
        self.icon = icon
        self.colorName = colorName
        self.amount = amount.double
        self.startDate = startDate
        self.endDate = endDate
    }

    var color: Color { CategoryPalette.color(named: colorName) }

    func contains(_ date: Date) -> Bool {
        let calendar = Calendar.current
        return date >= calendar.startOfDay(for: startDate)
            && date < (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: endDate)) ?? endDate)
    }

    func isOver(now: Date = .now) -> Bool { Calendar.current.startOfDay(for: now) > endDate }

    var dates: String { AppFormat.periodTitle(start: startDate, lastDay: endDate) }
}

@MainActor
enum Trips {
    /// `Expense.tripKey` for a payment that belongs to none, although its date says so.
    static let none = "-"

    static func includes(_ expense: Expense, in trip: TripBudget) -> Bool {
        if !expense.tripKey.isEmpty { return expense.tripKey == trip.key }
        return trip.countsAll && trip.contains(expense.date)
    }

    static func trip(of expense: Expense, in trips: [TripBudget]) -> TripBudget? {
        trips.first { includes(expense, in: $0) }
    }

    static func spent(_ trip: TripBudget, expenses: [Expense]) -> Decimal {
        expenses.reduce(Decimal(0)) { includes($1, in: trip) ? $0 + $1.netMoney : $0 }
    }

    /// Busy now, or starting within two weeks.
    static func active(_ trips: [TripBudget], now: Date = .now) -> [TripBudget] {
        let soon = Calendar.current.date(byAdding: .day, value: 14, to: now) ?? now
        return trips.filter { !$0.isOver(now: now) && $0.startDate <= soon }.sorted { $0.startDate < $1.startDate }
    }

    /// What's kept free for trips that start before the next payday.
    static func reserved(_ trips: [TripBudget], until payday: Date, expenses: [Expense], now: Date = .now)
        -> [(trip: TripBudget, amount: Decimal)] {
        trips.filter { $0.reserves && !$0.isOver(now: now) && $0.startDate < payday }.compactMap { trip in
            let rest = trip.money - spent(trip, expenses: expenses)
            return rest > 0 ? (trip, rest) : nil
        }
    }

    static func delete(_ trip: TripBudget, context: ModelContext) {
        let key = trip.key
        for expense in (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.tripKey == key }))) ?? [] {
            expense.tripKey = ""
        }
        context.delete(trip)
        context.saveOrReport()
    }
}

struct TripsView: View {
    @Query(sort: \TripBudget.startDate, order: .reverse) private var trips: [TripBudget]
    @Query private var expenses: [Expense]
    @State private var adding = false

    var body: some View {
        List {
            if trips.isEmpty {
                ContentUnavailableView("No trips or projects", systemImage: "airplane",
                                       description: Text("Give a holiday or a renovation its own budget, and see what it costs in total."))
                    .listRowBackground(Color.clear)
            }
            Section {
                ForEach(trips) { trip in
                    NavigationLink {
                        TripDetailView(trip: trip)
                    } label: {
                        TripRow(trip: trip, spent: Trips.spent(trip, expenses: expenses))
                    }
                }
                Button {
                    adding = true
                } label: {
                    Label("New trip or project", systemImage: "plus")
                }
            }
        }
        .navigationTitle("Trips and projects")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) { TripEditView(trip: nil) }
    }
}

struct TripRow: View {
    let trip: TripBudget
    let spent: Decimal

    private var isShort: Bool { spent > trip.money }

    var body: some View {
        HStack(spacing: 12) {
            CategoryIcon(icon: trip.icon, color: trip.color)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(trip.name)
                    Spacer()
                    Text(spent.asCurrency + L(" of ") + trip.money.asCurrency)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(isShort ? Color.red : Color.primary)
                }
                FillBar(fraction: spent.fraction(of: trip.money), color: isShort ? .red : trip.color)
                HStack {
                    Text(trip.dates)
                    Spacer()
                    Text(isShort ? (spent - trip.money).asCurrency + L(" over") : (trip.money - spent).asCurrency + L(" left"))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
        .padding(.vertical, 4)
    }
}

struct TripDetailView: View {
    let trip: TripBudget

    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @State private var editing = false
    @State private var editingPayment: Expense?

    private var perDay: String? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        guard !trip.isOver() else { return nil }
        let from = max(today, calendar.startOfDay(for: trip.startDate))
        let days = (calendar.dateComponents([.day], from: from, to: calendar.startOfDay(for: trip.endDate)).day ?? 0) + 1
        let left = trip.money - Trips.spent(trip, expenses: expenses)
        guard left > 0, days > 0 else { return nil }
        return L("\((left / Decimal(days)).roundedToCents.asCurrency) a day for \(days == 1 ? L("1 day") : L("\(days) days"))")
    }

    var body: some View {
        let items = expenses.filter { Trips.includes($0, in: trip) }
        let spent = items.reduce(Decimal(0)) { $0 + $1.netMoney }
        let groups = Dictionary(grouping: items.flatMap(\.shares), by: { $0.category?.name ?? L("No category") })
            .map { (name: $0.key, category: $0.value.first?.category, amount: $0.value.reduce(Decimal(0)) { $0 + $1.amount }) }
            .sorted { $0.amount > $1.amount }
        List {
            Section {
                AmountHeader(title: spent > trip.money ? L("Over budget") : L("Left"), amount: abs(trip.money - spent),
                             note: perDay ?? trip.dates)
                FillBar(fraction: spent.fraction(of: trip.money), color: spent > trip.money ? .red : trip.color, height: 10)
                AmountRow(title: L("Spent"), subtitle: L("of ") + trip.money.asCurrency, amount: spent)
            }
            if groups.count > 1 {
                Section {
                    ForEach(groups, id: \.name) { group in
                        HStack(spacing: 12) {
                            CategoryIcon(category: group.category, size: 30)
                            Text(group.name)
                            Spacer()
                            AmountText(amount: group.amount)
                        }
                    }
                } header: {
                    Text("Where it went")
                }
            }
            Section {
                if items.isEmpty {
                    Text(trip.countsAll ? "Payments from \(trip.dates) show up here."
                         : "Open a payment and choose \(trip.name) under Trip or project.")
                        .foregroundStyle(.secondary)
                }
                ForEach(items) { expense in
                    Button {
                        editingPayment = expense
                    } label: {
                        ExpenseRow(expense: expense, showDate: true)
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Leave out") {
                            expense.tripKey = Trips.none
                            expense.modelContext?.saveOrReport()
                        }
                        .tint(.orange)
                    }
                }
            } header: {
                Text("Payments")
            } footer: {
                if !items.isEmpty { Text("They count in their own categories too. Swipe to leave one out here.") }
            }
        }
        .navigationTitle(trip.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = true } }
        .sheet(isPresented: $editing) { TripEditView(trip: trip, onDelete: { dismiss() }) }
        .sheet(item: $editingPayment) { ExpenseFormView(expense: $0) }
    }
}

struct TripEditView: View {
    let trip: TripBudget?
    var onDelete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var name: String
    @State private var icon: String
    @State private var colorName: String
    @State private var amountText: String
    @State private var start: Date
    @State private var end: Date
    @State private var countsAll: Bool
    @State private var reserves: Bool
    @State private var confirmingDelete = false

    init(trip: TripBudget?, onDelete: (() -> Void)? = nil) {
        self.trip = trip
        self.onDelete = onDelete
        _name = State(initialValue: trip?.name ?? "")
        _icon = State(initialValue: trip?.icon ?? "airplane")
        _colorName = State(initialValue: trip?.colorName ?? "blue")
        _amountText = State(initialValue: trip?.money.editableAmount ?? "")
        _start = State(initialValue: trip?.startDate ?? .now)
        _end = State(initialValue: trip?.endDate ?? Calendar.current.date(byAdding: .day, value: 7, to: .now) ?? .now)
        _countsAll = State(initialValue: trip?.countsAll ?? true)
        _reserves = State(initialValue: trip?.reserves ?? true)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    CategoryStyleHeader(name: $name, icon: $icon, colorName: colorName)
                }
                Section {
                    HStack {
                        Text("Budget")
                        Spacer()
                        AmountField(placeholder: "0.00", text: $amountText)
                            .frame(maxWidth: 150)
                    }
                    DatePicker("From", selection: $start, displayedComponents: .date)
                    DatePicker("Up to and including", selection: $end, in: start..., displayedComponents: .date)
                }
                Section {
                    Toggle("Count every payment in these days", isOn: $countsAll)
                } footer: {
                    Text(countsAll ? "You can still leave payments out, or add earlier ones like the flight."
                         : "Open a payment to add it.")
                }
                Section {
                    Toggle("Keep the money free", isOn: $reserves)
                } footer: {
                    Text("What's left of this budget comes off what's left at payday, on top of your usual budgets.")
                }
                CategoryStylePicker(icon: $icon, colorName: $colorName, name: trimmed)
                if trip != nil {
                    Section {
                        Button("Delete", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .navigationTitle(trip == nil ? "New trip or project" : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(trimmed.isEmpty || amountText.parsedAmount == nil)
                }
            }
            .confirmationDialog("Delete \(trimmed)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    dismiss()
                    onDelete?()
                    if let trip { Trips.delete(trip, context: context) }
                }
            } message: {
                Text("Its payments stay in your transactions.")
            }
        }
    }

    private func save() {
        guard let amount = amountText.parsedAmount else { return }
        let item = trip ?? TripBudget(name: "", icon: icon, colorName: colorName, amount: 0, startDate: start, endDate: end)
        if trip == nil { context.insert(item) }
        item.name = trimmed
        item.icon = icon
        item.colorName = colorName
        item.money = amount
        item.startDate = start
        item.endDate = max(start, end)
        item.countsAll = countsAll
        item.reserves = reserves
        context.saveOrReport()
        Haptics.success()
        dismiss()
    }
}
