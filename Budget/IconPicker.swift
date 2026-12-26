import SwiftUI

/// Every icon, by subject, with search. Tap one to choose it.
struct IconPickerSheet: View {
    @Binding var icon: String
    let color: Color
    /// The name of the category or goal: icons that go with it come first.
    let name: String

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String
    @State private var picked = 0

    private let columns = [GridItem(.adaptive(minimum: 52), spacing: 10)]

    init(icon: Binding<String>, color: Color, name: String = "", searchText: String = "") {
        _icon = icon
        self.color = color
        self.name = name
        _searchText = State(initialValue: searchText)
    }

    var body: some View {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    if query.isEmpty {
                        everything
                    } else {
                        results(IconCatalog.search(query), query: query)
                    }
                }
                .scrollDismissesKeyboard(.immediately)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if query.isEmpty {
                        groupBar(proxy)
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Icon")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: L("Search, like coffee or car"))
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: picked)
    }

    private var everything: some View {
        LazyVStack(alignment: .leading, spacing: 22) {
            let suggested = IconCatalog.suggestions(for: name, limit: 12)
            if !suggested.isEmpty {
                section(L("For \(name)"), suggested)
            }
            ForEach(IconCatalog.groups) { group in
                section(group.name.localizedText, group.icons)
                    .id(group.name)
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private func results(_ icons: [IconCatalog.Icon], query: String) -> some View {
        if icons.isEmpty {
            ContentUnavailableView("No icon for \"\(query)\"", systemImage: "magnifyingglass",
                                   description: Text("Try another word, in English or Dutch."))
                .padding(.top, 60)
        } else {
            section(icons.count == 1 ? L("1 icon") : L("\(icons.count) icons"), icons)
                .padding(16)
        }
    }

    private func section(_ title: String, _ icons: [IconCatalog.Icon]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(icons) { item in
                    IconCell(symbol: item.symbol, title: item.title, color: color, isSelected: item.symbol == icon) {
                        icon = item.symbol
                        picked += 1
                        dismiss()
                    }
                }
            }
        }
    }

    private func groupBar(_ proxy: ScrollViewProxy) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(IconCatalog.groups) { group in
                    Button {
                        withAnimation(.budgetChange) { proxy.scrollTo(group.name, anchor: .top) }
                    } label: {
                        Label(group.name.localizedText, systemImage: group.symbol)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }
}

/// One icon in a grid.
struct IconCell: View {
    let symbol: String
    var title = ""
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isSelected ? AnyShapeStyle(color.gradient)
                                         : AnyShapeStyle(Color(uiColor: .secondarySystemFill)))
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .animation(.budgetTap, value: isSelected)
        .accessibilityLabel(title.isEmpty ? symbol.replacingOccurrences(of: ".", with: " ") : title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A few icons that go with the name, and a button to all of them. For in a form.
struct IconChoiceSection: View {
    @Binding var icon: String
    let color: Color
    let name: String
    @State private var showingAll = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)
    private static let common = ["cart", "fork.knife", "house", "car", "bag", "tshirt", "gift", "heart",
                                 "airplane", "gamecontroller", "banknote"]

    /// The chosen one first, then what goes with the name, then common ones.
    private var choices: [String] {
        var result = [icon]
        for symbol in IconCatalog.suggestions(for: name).map(\.symbol) + Self.common
        where !result.contains(symbol) && result.count < 11 {
            result.append(symbol)
        }
        return result
    }

    var body: some View {
        Section {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(choices, id: \.self) { symbol in
                    IconCell(symbol: symbol, color: color, isSelected: symbol == icon) { icon = symbol }
                }
                Button {
                    showingAll = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.title3.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .foregroundStyle(Color.accentColor)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Search all icons")
            }
            .padding(.vertical, 4)
            Button {
                showingAll = true
            } label: {
                Label("Search all \(IconCatalog.all.count) icons", systemImage: "square.grid.3x3")
            }
        } header: {
            Text("Icon")
        }
        .sheet(isPresented: $showingAll) {
            IconPickerSheet(icon: $icon, color: color, name: name)
        }
    }
}
