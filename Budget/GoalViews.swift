import SwiftUI
import SwiftData
import UIKit

struct GoalsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \SavingsGoal.createdAt) private var goals: [SavingsGoal]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @State private var adding = false
    @State private var editing: SavingsGoal?
    @State private var deleting: SavingsGoal?

    var body: some View {
        List {
            if goals.isEmpty {
                ContentUnavailableView("No savings goals", systemImage: "star",
                                       description: Text("Save towards something, like a holiday or a new bike."))
                    .listRowBackground(Color.clear)
            }
            ForEach(goals) { goal in
                Button {
                    editing = goal
                } label: {
                    GoalRow(goal: goal, progress: GoalMath.progress(of: goal, periods: periods))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                deleting = offsets.first.map { goals[$0] }
            }

            Section {
                Button {
                    adding = true
                } label: {
                    Label("New savings goal", systemImage: "plus")
                }
            }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "")?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { goal in
            Button("Delete", role: .destructive) {
                deleting = nil
                context.delete(goal)
                context.saveOrReport()
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { _ in
            Text("The money you saved stays where it is; only the goal goes.")
        }
        .navigationTitle("Savings goals")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) {
            GoalEditView(goal: nil)
        }
        .sheet(item: $editing) { goal in
            GoalEditView(goal: goal)
        }
    }
}

struct GoalRow: View {
    let goal: SavingsGoal
    let progress: Decimal
    /// Only the essentials, as on Home.
    var isCompact = false

    private var fraction: Double {
        min(max(progress.fraction(of: goal.target), 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                CategoryIcon(icon: goal.icon, color: fraction >= 1 ? .green : .accentColor)
                Text(goal.name)
                    .font(.headline)
                Spacer()
                Text("\(Int((fraction * 100).rounded()))%")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            FillBar(fraction: fraction, color: fraction >= 1 ? .green : .accentColor)
            HStack {
                Text("\(progress.asCurrency) of \(goal.target.asCurrency)")
                Spacer()
                if isCompact {
                    Text((goal.target - progress).asCurrency + L(" to go"))
                } else if let needed = GoalMath.neededPerPeriod(for: goal, progress: progress), needed > 0 {
                    Text("\(needed.asCurrency) per period needed")
                } else if let deadline = goal.deadline {
                    Text(deadline.formatted(date: .abbreviated, time: .omitted))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            if progress > 0, !isCompact {
                if goal.place == .counted {
                    Text("Kept out of what's left at payday")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if goal.place == nil {
                    Label("Tap to say where this money is", systemImage: "questionmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct GoalEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]

    private let goal: SavingsGoal?
    @State private var name: String
    @State private var targetText: String
    @State private var savedText: String
    @State private var hasDeadline: Bool
    @State private var deadline: Date
    @State private var linkedKey: String
    @State private var icon: String
    @State private var placeRaw: String
    @State private var addText = ""
    @State private var accountUID: String
    @State private var transferKeys: [String]
    @State private var pickingPayee = false
    @Query private var connections: [BankConnection]

    init(goal: SavingsGoal?) {
        self.goal = goal
        _name = State(initialValue: goal?.name ?? "")
        _targetText = State(initialValue: goal?.target.editableAmountOrEmpty ?? "")
        _savedText = State(initialValue: goal?.saved.editableAmountOrEmpty ?? "")
        _hasDeadline = State(initialValue: goal?.deadline != nil)
        _deadline = State(initialValue: goal?.deadline
            ?? Calendar.current.date(byAdding: .month, value: 6, to: .now) ?? .now)
        _linkedKey = State(initialValue: goal?.linkedSavingsKey ?? "")
        _icon = State(initialValue: goal?.icon ?? "star")
        // Accounts left out of your money: then savings are probably there.
        let usual: SavingsGoal.Place = Money.excludedAccounts.isEmpty ? .counted : .elsewhere
        _placeRaw = State(initialValue: goal?.placeRaw ?? usual.rawValue)
        _accountUID = State(initialValue: goal?.accountUID ?? "")
        _transferKeys = State(initialValue: goal?.transferKeyList ?? [])
    }

    private var savingsTemplates: [FixedCostTemplate] {
        templates.filter(\.isSavings)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && targetText.parsedAmount != nil
            && savedText.parsedNonNegativeAmount != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. Holiday", text: $name)
                    HStack {
                        Text("Target")
                        Spacer()
                        AmountField(placeholder: "0.00", text: $targetText)
                            .frame(maxWidth: 160)
                    }
                    if accountUID.isEmpty {
                        HStack {
                            Text("Already saved")
                            Spacer()
                            AmountField(placeholder: "0.00", text: $savedText)
                                .frame(maxWidth: 160)
                        }
                    } else {
                        LabeledContent("Already saved", value: (Money.accountBalances[accountUID] ?? 0).asCurrency)
                    }
                }

                bankSection

                if goal != nil, accountUID.isEmpty {
                    Section {
                        HStack {
                            AmountField(placeholder: L("Amount"), text: $addText)
                            Button("Add") {
                                if let amount = addText.parsedAmount {
                                    let current = savedText.parsedNonNegativeAmount ?? 0
                                    savedText = (current + amount).editableAmount
                                    addText = ""
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(addText.parsedAmount == nil)
                        }
                    } header: {
                        Text("Put money aside")
                    } footer: {
                        Text("Adds to \"Already saved\". Tap Save to keep it.")
                    }
                }

                if accountUID.isEmpty {
                    Section {
                        Picker("Where is this money?", selection: $placeRaw) {
                            if placeRaw.isEmpty {
                                Text("Choose").tag("")
                            }
                            Text("With my money").tag(SavingsGoal.Place.counted.rawValue)
                            Text("Savings account").tag(SavingsGoal.Place.elsewhere.rawValue)
                        }
                    } footer: {
                        Text(placeRaw == SavingsGoal.Place.counted.rawValue
                             ? "It's on an account that counts in \"Money now\", so it comes off what's left at payday."
                             : "\"With my money\": on an account that counts in \"Money now\". Then it comes off what's left at payday, so you don't spend it by accident.")
                    }
                }

                Section {
                    Toggle("Deadline", isOn: $hasDeadline)
                    if hasDeadline {
                        DatePicker("Date", selection: $deadline, in: Date.now..., displayedComponents: .date)
                    }
                } footer: {
                    Text("With a deadline the app shows how much you need to save per period.")
                }

                Section {
                    Picker("Savings fixed cost", selection: $linkedKey) {
                        Text("None").tag("")
                        ForEach(savingsTemplates) { template in
                            Text("\(template.name) (\(template.money.asCurrency))").tag(template.key)
                        }
                    }
                } footer: {
                    Text(savingsTemplates.isEmpty
                         ? "Mark a fixed cost as savings to count it towards this goal automatically."
                         : "Every period, this savings amount counts towards the goal automatically.")
                }

                IconChoiceSection(icon: $icon, color: .accentColor, name: name)
            }
            .sheet(isPresented: $pickingPayee) {
                NavigationStack {
                    BankPayeePicker { merchant in
                        let key = MerchantKey.make(merchant.name)
                        if !key.isEmpty, key != MerchantKey.namelessKey, !transferKeys.contains(key) { transferKeys.append(key) }
                    }
                }
            }
            .navigationTitle(goal == nil ? "New goal" : "Savings goal")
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

    private var accounts: [BankAccountLink] {
        connections.filter(\.isValid).flatMap { $0.accounts ?? [] }.filter { Money.accountBalances[$0.uid] != nil }
    }

    /// Lets the bank keep it up to date: a savings account of its own, or transfers to a payee.
    @ViewBuilder
    private var bankSection: some View {
        if connections.contains(where: \.isValid) || !accountUID.isEmpty || !transferKeys.isEmpty {
            Section {
                Picker("Follow an account", selection: $accountUID.animation(.budgetChange)) {
                    Text("None").tag("")
                    ForEach(accounts) { Text($0.displayName).tag($0.uid) }
                }
                if accountUID.isEmpty {
                    ForEach(transferKeys, id: \.self) { key in
                        Label(L("Payments to ") + key.capitalized, systemImage: "arrow.right.circle")
                    }
                    .onDelete { transferKeys.remove(atOffsets: $0) }
                    Button {
                        pickingPayee = true
                    } label: {
                        Label("Count payments to…", systemImage: "link")
                    }
                }
            } header: {
                Text("Keep it up to date by itself")
            } footer: {
                Text(accountUID.isEmpty
                     ? "Follow a savings account that's only for this goal, or count every transfer to a payee from now on."
                     : "The goal shows what's on this account.")
            }
        }
    }

    /// A followed account counts on Home, or it doesn't.
    private func saveBank(_ goal: SavingsGoal) {
        goal.accountUID = accountUID
        if !accountUID.isEmpty {
            goal.place = Money.excludedAccounts.contains(accountUID) ? .elsewhere : .counted
        }
        let old = goal.transferKeyList
        goal.transferKeys = transferKeys.filter { old.contains($0) }.joined(separator: "\n")
        for key in transferKeys { Saving.link(key, to: goal) }
    }

    private func save() {
        guard let target = targetText.parsedAmount else { return }
        let saved = savedText.parsedNonNegativeAmount ?? 0
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let goal {
            goal.name = trimmed
            goal.target = target
            goal.saved = saved
            goal.deadline = hasDeadline ? deadline : nil
            goal.linkedSavingsKey = linkedKey
            goal.icon = icon
            goal.placeRaw = placeRaw
            saveBank(goal)
        } else {
            let newGoal = SavingsGoal(name: trimmed, targetAmount: target, deadline: hasDeadline ? deadline : nil,
                                      savedAmount: saved, linkedSavingsKey: linkedKey)
            newGoal.icon = icon
            newGoal.placeRaw = placeRaw
            context.insert(newGoal)
            saveBank(newGoal)
        }
        context.saveOrReport()
        Haptics.success()
        dismiss()
    }
}
