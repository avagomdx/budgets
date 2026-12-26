import SwiftUI
import SwiftData
import UIKit

/// The one screen to create or change a category: name, icon, color and budget. Opened the same
/// way everywhere (Home, Plan, Settings, and "New category…" in category menus), as a sheet.
struct CategoryEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]

    private let category: BudgetCategory?
    /// The period whose budget is shown; nil = the current period.
    private let period: BudgetPeriod?
    private let onSave: ((BudgetCategory) -> Void)?

    @State private var name: String
    @State private var icon: String
    @State private var colorName: String
    @State private var budgetText: String?
    @State private var alsoLater = true
    @State private var carries: Bool
    @State private var subNames: [String]
    /// Picked by you: then typing a name no longer changes the icon.
    @State private var iconChosen: Bool
    @FocusState private var budgetFocused: Bool
    @FocusState private var nameFocused: Bool
    @State private var confirmingDelete = false
    private let focusBudget: Bool
    private let allowsDelete: Bool

    /// Filled into the budget field instead of the current budget (e.g. a suggestion).
    private let startBudget: Decimal?

    init(category: BudgetCategory?, period: BudgetPeriod? = nil, name: String = "", focusBudget: Bool = false,
         budget: Decimal? = nil, allowsDelete: Bool = true, onSave: ((BudgetCategory) -> Void)? = nil) {
        self.startBudget = budget
        self.allowsDelete = allowsDelete
        self.category = category
        self.period = period
        self.onSave = onSave
        self.focusBudget = focusBudget
        _name = State(initialValue: category?.name ?? name)
        _icon = State(initialValue: category?.icon ?? CategoryFactory.icon(for: name))
        _colorName = State(initialValue: category?.colorName ?? "")
        _iconChosen = State(initialValue: category != nil)
        _carries = State(initialValue: category?.carryOver == true && category?.carrySince != nil)
        _subNames = State(initialValue: category?.subList ?? [])
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var targetPeriod: BudgetPeriod? {
        period ?? periods.last(where: \.isCurrent) ?? periods.last
    }

    private var laterPeriods: [BudgetPeriod] {
        guard let targetPeriod else { return [] }
        return periods.filter { $0.startDate > targetPeriod.startDate }
    }

    private var currentBudget: Decimal {
        guard let category, let targetPeriod else { return 0 }
        return targetPeriod.baseBudget(for: category)
    }

    private var budgetValue: Decimal? {
        let text = (budgetText ?? "").trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? 0 : text.amountValue
    }

    private var nameTaken: Bool {
        categories.contains {
            $0.persistentModelID != category?.persistentModelID
                && $0.name.localizedCaseInsensitiveCompare(trimmedName) == .orderedSame
        }
    }

    /// Picking an icon yourself stops it from following the name.
    private var chosenIcon: Binding<String> {
        Binding(get: { icon }, set: { icon = $0; iconChosen = true })
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !nameTaken && budgetValue != nil
    }

    var body: some View {
        Form {
            Section {
                CategoryStyleHeader(name: $name, icon: chosenIcon, colorName: colorName, focused: $nameFocused)
                    .onChange(of: name) { _, newValue in
                        if !iconChosen { icon = CategoryFactory.icon(for: newValue) }
                    }
            } footer: {
                if nameTaken {
                    Text("You already have a category with this name.")
                        .foregroundStyle(.red)
                }
            }

            budgetSection

            ChangeScopePicker(fromNowOn: $alsoLater, isNew: category == nil)

            Section {
                Toggle("Keep what's left", isOn: $carries)
            } footer: {
                Text("What you don't spend is added to next period's budget. If you spend more, it's taken off. Handy for things like clothes or the car.")
            }

            SubcategorySection(names: $subNames)

            CategoryStylePicker(icon: chosenIcon, colorName: $colorName, name: trimmedName)

            if category != nil && allowsDelete {
                Section {
                    Button("Delete category", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .confirmationDialog("Delete \(category?.name ?? "")?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete category", role: .destructive) {
                if let category {
                    dismiss()
                    CategoryFactory.delete(category, context: context)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its payments and fixed costs stay, without a category.")
        }
        .navigationTitle(category == nil ? "New category" : "Edit category")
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
        .onAppear {
            if colorName.isEmpty {
                let used = Set(categories.map(\.colorName))
                colorName = CategoryPalette.colors.first { !used.contains($0.name) }?.name ?? "teal"
            }
            if budgetText == nil {
                let start = startBudget ?? currentBudget
                budgetText = start > 0 ? start.editableAmount : ""
            }
            if focusBudget {
                budgetFocused = true
            } else if category == nil, trimmedName.isEmpty {
                nameFocused = true
            }
        }
    }

    private var budgetSection: some View {
        let suggestion = category.flatMap { category -> SpendingAnalysis.Suggestion? in
            let data = SpendingAnalysis.Inputs(context: context, expenses: expenses, categories: categories, periods: periods)
            return SpendingAnalysis.suggestion(for: category, data: data, ranges: SpendingAnalysis.ranges(periods: periods))
        }
        return Section {
            HStack {
                Text("Budget")
                Spacer()
                AmountField(placeholder: L("None"), text: Binding(get: { budgetText ?? "" }, set: { budgetText = $0 }))
                    .focused($budgetFocused)
                    .frame(maxWidth: 150)
            }
            if let suggestion, suggestion.amount != budgetValue {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Suggested: \(suggestion.amount.asCurrency)", systemImage: "wand.and.stars")
                        Text("You spent \(suggestion.low.asCurrency) – \(suggestion.high.asCurrency) in your last \(suggestion.periodCount) periods.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Use") {
                        budgetText = suggestion.amount > 0 ? suggestion.amount.editableAmount : ""
                    }
                    .buttonStyle(.bordered)
                }
            }
        } header: {
            if let targetPeriod {
                Text(L("Budget · ") + AppFormat.periodTitle(start: targetPeriod.startDate, lastDay: targetPeriod.lastDay))
            } else {
                Text("Budget")
            }
        } footer: {
            Text("Leave it empty for no budget.")
        }
    }

    private func save() {
        guard canSave, let budget = budgetValue else { return }
        let target: BudgetCategory
        if let category {
            MerchantCodes.renameCategory(from: category.name, to: trimmedName)
            category.name = trimmedName
            category.icon = icon
            category.colorName = colorName
            target = category
        } else {
            let nextOrder = (categories.map(\.sortOrder).max() ?? -1) + 1
            target = BudgetCategory(name: trimmedName, icon: icon, colorName: colorName,
                                    budget: budget, sortOrder: nextOrder)
            context.insert(target)
        }
        if let targetPeriod, category == nil ? budget > 0 : budget != currentBudget {
            PeriodManager.setBudget(budget, for: target, in: targetPeriod, context: context)
            if alsoLater {
                for later in laterPeriods {
                    PeriodManager.setBudget(budget, for: target, in: later, context: context)
                }
            }
        }
        target.subList = subNames
        BudgetCarry.set(carries, for: target, context: context)
        context.saveOrReport()
        SpendingHistory.shared.touch()
        Haptics.success()
        Toast.shared.show(category == nil ? L("\(trimmedName) added") : L("\(trimmedName) saved"), icon: icon, color: target.color)
        onSave?(target)
        dismiss()
    }
}

/// The category editor in its own navigation bar, for showing as a sheet.
struct CategoryEditSheet: View {
    let category: BudgetCategory?
    var period: BudgetPeriod? = nil
    var name: String = ""
    var focusBudget = false
    var budget: Decimal? = nil
    /// Off where the screen behind it shows this category (it would be gone).
    var allowsDelete = true
    var onSave: ((BudgetCategory) -> Void)? = nil

    var body: some View {
        NavigationStack {
            CategoryEditView(category: category, period: period, name: name, focusBudget: focusBudget,
                             budget: budget, allowsDelete: allowsDelete, onSave: onSave)
        }
    }
}

/// Color and icon for a category. Used when editing a category and in the setup wizard.
struct CategoryStylePicker: View {
    @Binding var icon: String
    @Binding var colorName: String
    /// Icons that go with the name are offered first.
    let name: String

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)

    var body: some View {
        Section {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(CategoryPalette.colors) { item in
                    colorButton(item)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Color")
        }

        IconChoiceSection(icon: $icon, color: CategoryPalette.color(named: colorName), name: name)
    }

    private func colorButton(_ item: PaletteColor) -> some View {
        let isSelected = item.name == colorName
        return Button {
            colorName = item.name
            Haptics.selection()
        } label: {
            Circle()
                .fill(item.color.gradient)
                .frame(width: 34, height: 34)
                .padding(4)
                .overlay {
                    Circle().strokeBorder(item.color, lineWidth: isSelected ? 2 : 0)
                }
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .scaleEffect(isSelected ? 1 : 0.2)
                        .opacity(isSelected ? 1 : 0)
                }
        }
        .buttonStyle(PressableStyle())
        .animation(.budgetTap, value: isSelected)
        .accessibilityLabel(item.name.capitalized)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The top of the category editor: the icon as it'll look (tap it to change it) and the name.
struct CategoryStyleHeader: View {
    @Binding var name: String
    @Binding var icon: String
    let colorName: String
    var focused: FocusState<Bool>.Binding? = nil
    @State private var choosingIcon = false

    var body: some View {
        VStack(spacing: 14) {
            Button {
                Keyboard.dismiss()
                choosingIcon = true
            } label: {
                CategoryIcon(icon: icon, color: CategoryPalette.color(named: colorName), size: 76)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.budgetChange, value: icon)
                    .animation(.budgetChange, value: colorName)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.primary)
                            .frame(width: 26, height: 26)
                            .background(.regularMaterial, in: Circle())
                            .offset(x: 7, y: 7)
                    }
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Change the icon")

            nameField
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .submitLabel(.done)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .sheet(isPresented: $choosingIcon) {
            IconPickerSheet(icon: $icon, color: CategoryPalette.color(named: colorName), name: name)
        }
    }

    @ViewBuilder
    private var nameField: some View {
        if let focused {
            TextField("Name", text: $name).focused(focused)
        } else {
            TextField("Name", text: $name)
        }
    }
}
