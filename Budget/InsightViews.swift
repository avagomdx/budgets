import SwiftUI
import SwiftData

// MARK: - Fixed cost check and yearly overview

struct FixedCostCheckView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var connections: [BankConnection]

    @State private var changes: [FixedCostChange] = []
    @State private var newPayments: [RecurringSuggestion] = []
    @State private var isChecking = false
    @State private var hasChecked = false
    @State private var errorMessage: String?
    @State private var updatedMessage: String?
    @State private var editing: FixedCostTemplate?

    private var hasBank: Bool { connections.contains { $0.isValid } }

    var body: some View {
        let sorted = templates.sorted { FixedCostMonitor.yearlyAmount($0) > FixedCostMonitor.yearlyAmount($1) }
        let yearlyTotal = templates.reduce(Decimal(0)) { $0 + FixedCostMonitor.yearlyAmount($1) }

        List {
            if hasBank {
                Section {
                    Button {
                        Task { await check() }
                    } label: {
                        HStack {
                            Label(hasChecked ? "Check again" : "Check with my bank", systemImage: "arrow.triangle.2.circlepath")
                            if isChecking {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isChecking)

                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                    if hasChecked && changes.isEmpty && newPayments.isEmpty && errorMessage == nil {
                        Label("Everything matches your bank.", systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                    }

                    ForEach(changes) { change in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(change.template.name)
                                Text("\(change.template.money.asCurrency) → \(change.newAmount.asCurrency)")
                                    .font(.caption)
                                    .foregroundStyle(change.newAmount > change.template.money ? Color.orange : Color.green)
                            }
                            Spacer()
                            Button("Update") {
                                update(change)
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    ForEach(newPayments) { suggestion in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(suggestion.name)
                                Text("New · \(suggestion.frequency.title.lowercased()) · \(suggestion.amount.asCurrency)")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            Spacer()
                            Button("Add") {
                                add(suggestion)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                } header: {
                    Text("Changes")
                } footer: {
                    Text("Compares the last six months at your bank with your fixed costs: price changes and new recurring payments. This also runs once a week by itself if notifications for fixed cost changes are on.")
                }
            }

            Section {
                ForEach(sorted) { template in
                    Button {
                        editing = template
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(template.name)
                                Text("\(template.money.asCurrency) \(template.frequency.perLabel)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(FixedCostMonitor.yearlyAmount(template).asCurrency)
                                .monospacedDigit()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Per year")
            } footer: {
                Text("Total \(yearlyTotal.asCurrency) a year, about \((yearlyTotal / 12).asCurrency) a month.")
            }
        }
        .navigationTitle("Fixed costs check")
        .alert("Updated", isPresented: Binding(get: { updatedMessage != nil }, set: { if !$0 { updatedMessage = nil } })) {
            Button("OK", role: .cancel) { updatedMessage = nil }
        } message: {
            Text(updatedMessage ?? "")
        }
        .sheet(item: $editing) { template in
            if let period = periods.last(where: { $0.isCurrent }) ?? periods.last {
                FixedCostEditView(period: period, target: .template(template))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func check() async {
        isChecking = true
        errorMessage = nil
        defer {
            isChecking = false
            hasChecked = true
        }
        do {
            let result = try await FixedCostMonitor.check(context: context)
            changes = result.changes
            newPayments = result.newPayments
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Same as changing the amount "from now on" in the fixed cost screen.
    private func update(_ change: FixedCostChange) {
        change.template.money = change.newAmount
        if let current = periods.last(where: { $0.isCurrent }) ?? periods.last {
            PeriodManager.applyFromNowOn(change.template, startingAt: current, context: context)
        }
        context.saveOrReport()
        changes.removeAll { $0.id == change.id }
        updatedMessage = L("\(change.template.name) is now \(change.newAmount.asCurrency), from this period on.")
    }

    private func add(_ suggestion: RecurringSuggestion) {
        let order = (templates.map(\.sortOrder).max() ?? -1) + 1
        let template = FixedCostTemplate(name: suggestion.name, amount: suggestion.amount,
                                         frequency: suggestion.frequency, mode: .whenDue,
                                         anchorDate: suggestion.lastDate, isSavings: false, sortOrder: order)
        template.addBankKey(suggestion.merchantKey)
        context.insert(template)
        template.category = AutoCategory.suggest(for: suggestion.name, in: categories)
        context.saveOrReport()
        if let current = periods.last(where: { $0.isCurrent }) {
            PeriodManager.addMissingDefaultFixedCosts(to: current, context: context)
        }
        newPayments.removeAll { $0.id == suggestion.id }
    }
}
