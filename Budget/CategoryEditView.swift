import SwiftUI
import SwiftData
import UIKit

/// Create or edit a category (name, budget, color, icon).
struct CategoryEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]

    private let category: BudgetCategory?

    @State private var name: String
    @State private var icon: String
    @State private var colorName: String

    init(category: BudgetCategory?) {
        self.category = category
        _name = State(initialValue: category?.name ?? "")
        _icon = State(initialValue: category?.icon ?? "tag")
        _colorName = State(initialValue: category?.colorName ?? "blue")
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    CategoryIcon(icon: icon, color: CategoryPalette.color(named: colorName), size: 44)
                    TextField("Name", text: $name)
                        .font(.title3)
                }
            }

            Section {
                Text("Budgets are set per period: Home → Change budgets for this period, or Plan → Budgets this period.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            CategoryStylePicker(icon: $icon, colorName: $colorName)
        }
        .navigationTitle(category == nil ? "New category" : "Edit category")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
            }
        }
    }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        if let category {
            MerchantCodes.renameCategory(from: category.name, to: trimmedName)
            category.name = trimmedName
            category.icon = icon
            category.colorName = colorName
        } else {
            let nextOrder = (categories.map(\.sortOrder).max() ?? -1) + 1
            context.insert(BudgetCategory(name: trimmedName, icon: icon, colorName: colorName,
                                          budget: 0, sortOrder: nextOrder))
        }
        context.saveOrReport()
        dismiss()
    }
}

/// Color and icon grids for a category. Used when editing a category and in the setup wizard.
struct CategoryStylePicker: View {
    @Binding var icon: String
    @Binding var colorName: String

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)

    var body: some View {
        Section {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(CategoryPalette.colors) { item in
                    Button {
                        colorName = item.name
                    } label: {
                        Circle()
                            .fill(item.color.gradient)
                            .frame(width: 34, height: 34)
                            .overlay {
                                if item.name == colorName {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Color")
        }

        Section {
            LazyVGrid(columns: gridColumns, spacing: 10) {
                ForEach(CategoryPalette.icons, id: \.self) { symbol in
                    let isSelected = symbol == icon
                    Button {
                        icon = symbol
                    } label: {
                        Image(systemName: symbol)
                            .font(.title3)
                            .frame(width: 42, height: 42)
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .background(isSelected ? CategoryPalette.color(named: colorName) : Color(uiColor: .secondarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Icon")
        }
    }
}
