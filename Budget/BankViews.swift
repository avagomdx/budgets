import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit

// MARK: - Bank setup (used in Settings and in the setup wizard)

/// Bank sections, used in Settings and in the setup wizard: your banks (or one button to set up
/// the connection), and the technical details under "Advanced". Put inside a List or Form.
struct BankSetupSections: View {
    /// The key, application ID and redirect URL. Off in the setup wizard: the guide handles them.
    var showsAdvanced = true

    @Environment(\.modelContext) private var context
    @Query(sort: \BankConnection.createdAt) private var connections: [BankConnection]

    @AppStorage(BankSettings.appIDKey) private var appID = ""
    @AppStorage(BankSettings.redirectURLKey) private var redirectURL = ""

    @State private var hasKey = BankSettings.hasPrivateKey
    @State private var importingKey = false
    @State private var pickedKeyURL: URL?
    @State private var message: String?
    @State private var showingGuide = false
    @State private var disconnecting: BankConnection?
    @State private var reconnecting: String?
    @Environment(\.openURL) private var openURL

    private var isReady: Bool {
        !appID.trimmingCharacters(in: .whitespaces).isEmpty && hasKey
    }

    var body: some View {
        Section {
            if isReady {
                ForEach(connections) { connection in
                    connectionRow(connection)
                }
                .onDelete { offsets in
                    disconnecting = offsets.first.map { connections[$0] }
                }
                NavigationLink {
                    BankPickerView()
                } label: {
                    Label(connections.isEmpty ? "Connect a bank" : "Connect another bank", systemImage: "plus")
                }
            } else {
                Button {
                    showingGuide = true
                } label: {
                    Label("Connect my bank", systemImage: "building.columns")
                        .fontWeight(.semibold)
                }
            }
        } header: {
            Text("Your banks")
        } footer: {
            Text(isReady
                 ? "Tap an expired bank to connect it again."
                 : "A step-by-step guide: about 10 minutes, all on this iPhone.")
        }
        .sheet(isPresented: $showingGuide, onDismiss: {
            hasKey = BankSettings.hasPrivateKey
        }) {
            BankSetupGuideView()
        }
        .confirmationDialog("Disconnect \(disconnecting?.bankName ?? "")?",
                            isPresented: Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } }),
                            titleVisibility: .visible, presenting: disconnecting) { connection in
            Button("Disconnect", role: .destructive) {
                disconnecting = nil
                context.delete(connection)
                context.saveOrReport()
            }
            Button("Cancel", role: .cancel) { disconnecting = nil }
        } message: { _ in
            Text("Syncing and balances for this bank stop. Payments already imported stay.")
        }
        .alert("Bank connections",
               isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }

        if showsAdvanced {
            Section {
                DisclosureGroup("Advanced") {
                    Button {
                        showingGuide = true
                    } label: {
                        Label("Set up step by step", systemImage: "list.number")
                    }
                    Button {
                        importingKey = true
                    } label: {
                        HStack {
                            Label(hasKey ? "Private key imported" : "Import private key (.pem)", systemImage: "key")
                            Spacer()
                            if hasKey {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                        }
                    }
                    LabeledContent("Application ID") {
                        TextField("From Enable Banking", text: $appID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .font(.system(.footnote, design: .monospaced))
                    }
                    LabeledContent("Redirect URL") {
                        TextField("Default", text: $redirectURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .multilineTextAlignment(.trailing)
                            .font(.footnote)
                    }
                    Link(destination: URL(string: "https://enablebanking.com")!) {
                        Label("Open Enable Banking", systemImage: "safari")
                    }
                }
            } footer: {
                Text("Your Enable Banking key and application. The redirect URL is \(BankSettings.defaultRedirectURL) unless you fill in another.")
            }
            .sheet(isPresented: $importingKey, onDismiss: {
                if let url = pickedKeyURL {
                    pickedKeyURL = nil
                    importKey(from: url)
                }
            }) {
                DocumentPicker(contentTypes: [.item]) { url in
                    pickedKeyURL = url
                }
                .ignoresSafeArea()
            }
        }
    }

    private func connectionRow(_ connection: BankConnection) -> some View {
        Button {
            if !connection.isValid || endsSoon(connection) { reconnect(connection) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(connection.bankName).font(.headline).foregroundStyle(.primary)
                    Spacer()
                    if reconnecting == connection.bankName {
                        ProgressView()
                    } else if endsSoon(connection) {
                        Label("Ends \(connection.validUntil.formatted(date: .abbreviated, time: .omitted)) · Connect again",
                              systemImage: "arrow.clockwise")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if connection.isValid {
                        Text("Until \(connection.validUntil.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Label("Expired · Connect again", systemImage: "arrow.clockwise")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                ForEach(connection.accounts ?? []) { account in
                    Text(account.iban.isEmpty ? account.displayName : "\(account.displayName) · \(account.iban)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func endsSoon(_ connection: BankConnection) -> Bool {
        connection.isValid && !BankAccess.ending([connection]).isEmpty
    }

    /// Opens the same bank's login again; the new connection replaces the expired one.
    private func reconnect(_ connection: BankConnection) {
        reconnecting = connection.bankName
        Task {
            do {
                openURL(try await BankAccess.reconnectURL(connection))
            } catch {
                message = error.localizedDescription
            }
            reconnecting = nil
        }
    }

    private func importKey(from url: URL) {
        do {
            let result = try BankKeyImport.importKey(from: url)
            hasKey = true
            var text = L("Private key imported.")
            if let id = result.appIDFromFileName {
                appID = id
                text += L(" The application ID was filled in from the file name.")
            }
            message = text + L(" You can delete the .pem file from Files now.")
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - Settings → Bank connections

struct BankSettingsView: View {
    @Query private var connections: [BankConnection]
    @AppStorage(BankSync.autoSyncKey) private var autoSync = true
    @AppStorage(BankSync.backgroundKey) private var backgroundSync = true

    private var hasValidConnection: Bool {
        connections.contains { $0.isValid }
    }

    var body: some View {
        List {
            BankSetupSections()

            Section {
                Toggle("Sync when opening the app", isOn: $autoSync)
                if autoSync {
                    Toggle("Also when Budget is closed", isOn: $backgroundSync)
                }
            } footer: {
                Text("While Budget is closed, your iPhone decides when it may sync: at most a few times a day. That way budget alerts can come before you open the app.\n\nEvery time you open Budget, new payments are added as expenses with a category, in a \"To check\" list; payments your bank hasn't booked yet show as \"Pending\". Transfers between your own accounts and fixed costs are skipped. You can also pull down on Transactions to sync.")
            }

            Section {
                NavigationLink {
                    FixedCostImportView()
                } label: {
                    Label("Import fixed costs", systemImage: "repeat")
                }
                NavigationLink {
                    IncomeImportView()
                } label: {
                    Label("Import income", systemImage: "arrow.down.circle")
                }
                NavigationLink {
                    TransactionImportView()
                } label: {
                    Label("Import transactions", systemImage: "list.bullet.rectangle")
                }
            } header: {
                Text("Import")
            } footer: {
                Text("Fixed costs and income: finds recurring payments and income in the last six months. Transactions: adds your payments as expenses after you've reviewed them, with categories filled in for well-known shops. You can also start these from the Plan tab (fixed costs, income) and the + button in Transactions.")
            }
            .disabled(!hasValidConnection)
        }
        .navigationTitle("Bank connections")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Choose a bank

struct BankPickerView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var flow = BankConnectFlow.shared

    private struct Country: Identifiable {
        let code: String
        let name: String
        var id: String { code }
    }

    private static let countries: [Country] = [
        Country(code: "NL", name: "Netherlands"), Country(code: "BE", name: "Belgium"),
        Country(code: "DE", name: "Germany"), Country(code: "LT", name: "Lithuania"),
        Country(code: "FR", name: "France"), Country(code: "ES", name: "Spain"),
        Country(code: "IE", name: "Ireland"), Country(code: "GB", name: "United Kingdom"),
    ]

    @State private var country = "NL"
    @State private var banks: [ASPSP] = []
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var connectingID: String?
    @State private var message: String?

    private var filteredBanks: [ASPSP] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return banks }
        return banks.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            Section {
                Picker("Country", selection: $country) {
                    ForEach(Self.countries) { item in
                        Text(item.name).tag(item.code)
                    }
                }
            } footer: {
                Text("Revolut may be listed under Lithuania (LT) if you don't find it under your own country.")
            }

            Section {
                if isLoading {
                    HStack {
                        ProgressView()
                        Text("Loading banks…").foregroundStyle(.secondary)
                    }
                }
                ForEach(filteredBanks) { bank in
                    Button {
                        connect(bank)
                    } label: {
                        HStack {
                            Text(bank.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if connectingID == bank.id {
                                ProgressView()
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .disabled(connectingID != nil)
                }
            } footer: {
                Text("Your bank's login opens in Safari. After you approve access, you're sent back to Budget.")
            }
        }
        .navigationTitle("Connect a bank")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: L("Search banks"))
        .task(id: country) {
            await loadBanks()
        }
        .onChange(of: flow.continueCount) {
            // "Continue" after connecting: back to where you came from.
            dismiss()
        }
        .alert("Couldn't connect",
               isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func loadBanks() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let client = try EnableBankingClient.fromSettings()
            banks = try await client.banks(country: country)
        } catch {
            banks = []
            message = error.localizedDescription
        }
    }

    private func connect(_ bank: ASPSP) {
        connectingID = bank.id
        Task {
            do {
                let url = try await BankLink.start(bank: bank)
                openURL(url)
            } catch {
                message = error.localizedDescription
            }
            connectingID = nil
        }
    }
}

// MARK: - Small category menu for import rows

struct CategoryMenu: View {
    let categories: [BudgetCategory]
    @Binding var selection: BudgetCategory?
    @State private var addingCategory = false

    var body: some View {
        Menu {
            Button("None") { selection = nil }
            ForEach(categories) { category in
                Button {
                    selection = category
                } label: {
                    Label(category.name, systemImage: category.icon)
                }
            }
            Divider()
            Button {
                addingCategory = true
            } label: {
                Label("New category…", systemImage: "plus")
            }
        } label: {
            HStack(spacing: 4) {
                if let selection {
                    CategoryIcon(category: selection, size: 20)
                    Text(selection.name)
                        .lineLimit(1)
                } else {
                    Text("Category")
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
            }
            .font(.caption)
        }
        .newCategorySheet(isPresented: $addingCategory) { category in
            selection = category
        }
    }
}

// MARK: - Import: fixed costs

struct FixedCostImportRow: Identifiable {
    let id: String
    var include: Bool
    var name: String
    var amountText: String
    var frequency: CostFrequency
    var category: BudgetCategory?
    var isSavings: Bool
    var anchorDate: Date
    let info: String
    let warning: Bool
    let alreadyExists: Bool
    /// The bank's merchant key, so these payments are recognised as this fixed cost later.
    var merchantKey: String = ""

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && amountText.parsedAmount != nil
    }
}

struct FixedCostImportView: View {
    /// Set by the setup wizard: selected items are handed back as drafts instead of being saved.
    var onAddDrafts: (([DraftFixedCost]) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    @State private var rows: [FixedCostImportRow] = []
    @State private var merchants: [MerchantSummary] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var addToCurrentPeriod = true
    @State private var resultMessage: String?
    @State private var showingMerchants = false

    private var isWizard: Bool { onAddDrafts != nil }

    private var selectedCount: Int {
        rows.filter { $0.include && $0.isValid }.count
    }

    private var addButtonTitle: String {
        selectedCount == 1 ? L("Add 1 fixed cost") : L("Add \(selectedCount) fixed costs")
    }

    var body: some View {
        let newIndices = rows.indices.filter { !rows[$0].alreadyExists }
        let existingIndices = rows.indices.filter { rows[$0].alreadyExists }
        let allNewSelected = newIndices.allSatisfy { rows[$0].include }

        List {
            if isLoading {
                HStack {
                    ProgressView()
                    Text("Looking for recurring payments…").foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            } else {
                Section {
                    Text("Tick the payments you want as fixed costs. Tap a name or amount to change it, and pick how often it's charged.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if newIndices.isEmpty {
                        Text("No new recurring payments found.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(newIndices, id: \.self) { index in
                        FixedCostImportRowView(row: $rows[index], categories: categories, showsCategory: !isWizard)
                    }
                } header: {
                    HStack {
                        Text("Found (\(newIndices.count))")
                        Spacer()
                        if !newIndices.isEmpty {
                            Button(allNewSelected ? "Deselect all" : "Select all") {
                                for index in newIndices {
                                    rows[index].include = !allNewSelected
                                }
                            }
                            .font(.caption)
                            .textCase(nil)
                        }
                    }
                }

                Section {
                    Button {
                        showingMerchants = true
                    } label: {
                        Label("Add a payment that's missing", systemImage: "plus.circle")
                    }
                } footer: {
                    Text("Choose any payment from your bank and add it as a fixed cost.")
                }

                if !existingIndices.isEmpty {
                    Section {
                        ForEach(existingIndices, id: \.self) { index in
                            FixedCostImportRowView(row: $rows[index], categories: categories, showsCategory: !isWizard)
                        }
                    } header: {
                        Text("Already in your fixed costs")
                    } footer: {
                        Text("These match fixed costs you already have, so they're not ticked. Tick one only if it's really a separate cost.")
                    }
                }

                if !isWizard {
                    Section {
                        Toggle("Also add them to the current period", isOn: $addToCurrentPeriod)
                    }
                }
            }
        }
        .navigationTitle("Import fixed costs")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if !rows.isEmpty {
                Button {
                    addSelected()
                } label: {
                    Text(addButtonTitle)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(selectedCount == 0)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showingMerchants) {
            NavigationStack {
                MerchantPickerView(merchants: merchants) { merchant in
                    addManual(merchant)
                }
            }
        }
        .task {
            await load()
        }
        .alert("Fixed costs added",
               isPresented: Binding(get: { resultMessage != nil }, set: { if !$0 { resultMessage = nil } })) {
            Button("OK") {
                resultMessage = nil
                dismiss()
            }
        } message: {
            Text(resultMessage ?? "")
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let from = Calendar.current.date(byAdding: .day, value: -185, to: .now) ?? .now
            let fetched = try await BankLink.fetchTransactions(context: context, from: from)
            let suggestions = RecurringDetector.detect(fetched.transactions, ownIBANs: fetched.ownIBANs)
            merchants = RecurringDetector.merchants(fetched.transactions, ownIBANs: fetched.ownIBANs)

            rows = suggestions.map { suggestion in
                let exists = alreadyExists(suggestion)
                var info = L("\(suggestion.count)× in 6 months · last \(suggestion.lastDate.formatted(.dateTime.day().month(.abbreviated)))")
                if suggestion.amountVaries {
                    info += L(" · amount varies, typical amount shown")
                }
                // Irregular amounts with only a few payments are often shops, not fixed costs.
                let likelyFixed = !suggestion.amountVaries || suggestion.count >= 5
                return FixedCostImportRow(id: suggestion.id,
                                          include: !exists && likelyFixed,
                                          name: suggestion.name,
                                          amountText: suggestion.amount.editableAmount,
                                          frequency: suggestion.frequency,
                                          category: isWizard ? nil : AutoCategory.suggest(for: suggestion.name, in: categories),
                                          isSavings: false,
                                          anchorDate: suggestion.lastDate,
                                          info: info,
                                          warning: suggestion.amountVaries,
                                          alreadyExists: exists,
                                          merchantKey: suggestion.merchantKey)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Same merchant and a similar amount as a fixed cost you already have.
    private func alreadyExists(_ suggestion: RecurringSuggestion) -> Bool {
        if isWizard { return false }
        return templates.contains { template in
            if template.name.localizedCaseInsensitiveCompare(suggestion.name) == .orderedSame { return true }
            if template.bankKeyList.contains(suggestion.merchantKey) { return true }
            guard MerchantKey.make(template.name) == suggestion.merchantKey else { return false }
            return abs(template.money - suggestion.amount) <= max(2, suggestion.amount / 4)
        }
    }

    private func addManual(_ merchant: MerchantSummary) {
        let id = "manual-" + merchant.id
        if let index = rows.firstIndex(where: { $0.id == id }) {
            rows[index].include = true
            return
        }
        rows.append(FixedCostImportRow(id: id,
                                       include: true,
                                       name: merchant.name,
                                       amountText: merchant.lastAmount.editableAmount,
                                       frequency: .monthly,
                                       category: nil,
                                       isSavings: false,
                                       anchorDate: merchant.lastDate,
                                       info: L("Added by you · last paid \(merchant.lastDate.formatted(.dateTime.day().month(.abbreviated)))"),
                                       warning: false,
                                       alreadyExists: false,
                                       merchantKey: MerchantKey.make(merchant.name)))
    }

    private func addSelected() {
        let chosen = rows.filter { $0.include && $0.isValid }

        if let onAddDrafts {
            let drafts = chosen.map { row in
                DraftFixedCost(name: row.name.trimmingCharacters(in: .whitespacesAndNewlines),
                               amountText: row.amountText,
                               frequency: row.frequency,
                               mode: .whenDue,
                               anchorDate: row.anchorDate,
                               isSavings: row.isSavings,
                               bankKey: row.merchantKey)
            }
            onAddDrafts(drafts)
            dismiss()
            return
        }

        var order = (templates.map(\.sortOrder).max() ?? -1) + 1
        for row in chosen {
            let template = FixedCostTemplate(name: row.name.trimmingCharacters(in: .whitespacesAndNewlines),
                                             amount: row.amountText.parsedAmount ?? 0,
                                             frequency: row.frequency, mode: .whenDue,
                                             anchorDate: row.anchorDate, isSavings: row.isSavings,
                                             sortOrder: order)
            template.addBankKey(row.merchantKey)
            context.insert(template)
            template.category = row.category
            order += 1
        }
        context.saveOrReport()

        var periodNote = ""
        if addToCurrentPeriod, let current = periods.last(where: { $0.isCurrent }) {
            let count = PeriodManager.addMissingDefaultFixedCosts(to: current, context: context)
            periodNote = L(" \(count) of them were added to the current period.")
        }
        let added = chosen.count
        resultMessage = L("Added \(added) fixed \(added == 1 ? L("cost") : L("costs")) to your defaults.") + periodNote
    }
}

struct FixedCostImportRowView: View {
    @Binding var row: FixedCostImportRow
    let categories: [BudgetCategory]
    let showsCategory: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                row.include.toggle()
            } label: {
                Image(systemName: row.include ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(row.include ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)

            VStack(alignment: .leading, spacing: 8) {
                TextField("Name", text: $row.name)
                    .font(.headline)

                HStack(spacing: 8) {
                    AmountField(placeholder: "0.00", text: $row.amountText)
                        .frame(width: 120)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: .tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Menu {
                        Picker("How often", selection: $row.frequency) {
                            ForEach(CostFrequency.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(row.frequency.title)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .font(.subheadline)
                    }
                }

                Text(row.info)
                    .font(.caption)
                    .foregroundStyle(row.warning ? Color.orange : Color.secondary)

                HStack {
                    if showsCategory {
                        CategoryMenu(categories: categories, selection: $row.category)
                    }
                    Spacer()
                    Toggle("Savings", isOn: $row.isSavings)
                        .toggleStyle(.button)
                        .font(.caption)
                }
            }
        }
        .padding(.vertical, 4)
        .opacity(row.include ? 1 : 0.7)
    }
}

/// Every payment you made, to add a missing fixed cost by hand.
struct MerchantPickerView: View {
    let merchants: [MerchantSummary]
    let onPick: (MerchantSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filtered: [MerchantSummary] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return merchants }
        return merchants.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            if merchants.isEmpty {
                Text("No payments found.").foregroundStyle(.secondary)
            }
            ForEach(filtered) { merchant in
                Button {
                    onPick(merchant)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(merchant.name)
                                .foregroundStyle(.primary)
                            Text("\(merchant.count)× · last \(merchant.lastDate.formatted(.dateTime.day().month(.abbreviated)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(merchant.lastAmount.asCurrency)
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .searchable(text: $searchText, prompt: L("Search payments"))
        .navigationTitle("Choose a payment")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
    }
}

// MARK: - Import: all transactions

struct TransactionImportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query private var expenses: [Expense]
    @Query private var incomeSources: [IncomeSource]
    @Query private var rules: [CategoryRule]

    private struct Row: Identifiable {
        let transaction: FetchedTransaction
        var include: Bool
        var category: BudgetCategory?
        let note: String?
        var id: String { transaction.id }
    }

    @State private var fromDate: Date = .now
    @State private var didSetFromDate = false
    @State private var rows: [Row] = []
    @State private var skippedDuplicates = 0
    @State private var skippedFixed = 0
    @State private var skippedPlanned = 0
    @State private var skippedWithdrawals = 0
    @State private var includeIncoming = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var resultMessage: String?

    private var visibleRows: [Row] {
        rows.filter { $0.transaction.isDebit || includeIncoming }
    }

    private var selectedCount: Int {
        visibleRows.filter(\.include).count
    }

    private var emptyText: String {
        hiddenText.isEmpty ? L("No transactions in this period.") : L("No new transactions. ") + hiddenText
    }

    private var hiddenText: String {
        var parts: [String] = []
        if skippedFixed > 0 {
            parts.append(skippedFixed == 1
                ? L("1 payment is one of your fixed costs and is hidden.")
                : L("\(skippedFixed) payments are fixed costs and are hidden."))
        }
        if skippedPlanned > 0 {
            parts.append(skippedPlanned == 1
                ? L("1 payment is a planned payment and is hidden.")
                : L("\(skippedPlanned) payments are planned payments and are hidden."))
        }
        if skippedWithdrawals > 0 {
            parts.append(skippedWithdrawals == 1
                ? L("1 ATM withdrawal went to your cash and is hidden.")
                : L("\(skippedWithdrawals) ATM withdrawals went to your cash and are hidden."))
        }
        if skippedDuplicates > 0 {
            parts.append(L("\(skippedDuplicates) transactions were already imported and are hidden."))
        }
        return parts.joined(separator: " ")
    }

    private var importButtonTitle: String {
        selectedCount == 1 ? L("Import 1 transaction") : L("Import \(selectedCount) transactions")
    }

    var body: some View {
        List {
            Section {
                DatePicker("From", selection: $fromDate, in: ...Date.now, displayedComponents: .date)
                Toggle("Include incoming money (as extra income)", isOn: $includeIncoming)
            } footer: {
                Text("Fixed costs are already deducted from your period, so their payments are hidden. Transfers between your own accounts and other recurring payments are unticked. Transactions you imported before are skipped.")
            }

            if isLoading {
                HStack {
                    ProgressView()
                    Text("Loading transactions…").foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            } else if visibleRows.isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach($rows) { $row in
                        if row.transaction.isDebit || includeIncoming {
                            transactionRow($row)
                        }
                    }
                } header: {
                    Text("\(visibleRows.count) transactions")
                } footer: {
                    if !hiddenText.isEmpty {
                        Text(hiddenText)
                    }
                }
            }
        }
        .navigationTitle("Import transactions")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if !visibleRows.isEmpty {
                Button {
                    importSelected()
                } label: {
                    Text(importButtonTitle)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(selectedCount == 0)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
        .onAppear {
            if !didSetFromDate {
                fromDate = periods.last(where: { $0.isCurrent })?.startDate ?? .now
                didSetFromDate = true
            }
        }
        .task(id: fromDate) {
            guard didSetFromDate else { return }
            await load()
        }
        .alert("Import finished",
               isPresented: Binding(get: { resultMessage != nil }, set: { if !$0 { resultMessage = nil } })) {
            Button("OK") {
                resultMessage = nil
                dismiss()
            }
        } message: {
            Text(resultMessage ?? "")
        }
    }

    private func transactionRow(_ row: Binding<Row>) -> some View {
        let transaction = row.wrappedValue.transaction
        return HStack(alignment: .top, spacing: 10) {
            Button {
                row.wrappedValue.include.toggle()
            } label: {
                Image(systemName: row.wrappedValue.include ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(row.wrappedValue.include ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)

            VStack(alignment: .leading, spacing: 4) {
                Text(NiceName.make(transaction.counterparty))
                    .lineLimit(1)
                Text("\(transaction.date.formatted(.dateTime.day().month(.abbreviated))) · \(transaction.accountName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let note = row.wrappedValue.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if transaction.isDebit {
                    CategoryMenu(categories: categories, selection: row.category)
                }
            }

            Spacer()

            Text((transaction.isDebit ? "− " : "+ ") + transaction.amount.asCurrency)
                .monospacedDigit()
                .fontWeight(.medium)
                .foregroundStyle(transaction.isDebit ? Color.primary : Color.green)
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // Look back further than the chosen date, to recognise recurring payments.
            let fetched = try await BankLink.fetchTransactions(context: context,
                                                               from: min(fromDate, FixedCostMatcher.learningStart))
            FixedCostMatcher.learn(from: (fetched.transactions, fetched.ownIBANs), context: context)
            let plannedIDs = PlannedMatcher.match(fetched.transactions, context: context)
            let withdrawalIDs = CashWallet.recordWithdrawals(fetched.transactions, context: context)
            CashWallet.removeImportedWithdrawals(ids: withdrawalIDs, context: context)
            // Pending expenses whose booked payment is here take it over, so it isn't offered again.
            // Nothing is removed: this fetch has no pending payments to compare with.
            PendingPayments.reconcile(pending: [], booked: fetched.transactions,
                                      allAccountsFetched: false, context: context)
            let alreadyImported = Set(expenses.map(\.externalID).filter { !$0.isEmpty })
            let dismissed = BankSync.dismissedValues

            // Remember which category you used for a merchant before.
            var remembered: [String: BudgetCategory] = [:]
            for expense in expenses.sorted(by: { $0.date < $1.date }) where expense.source == "bank" && !expense.hasParts {
                if let category = expense.category {
                    remembered[MerchantKey.make(expense.note)] = category
                }
            }
            remembered[""] = nil  // payments without a name

            let fixedKeys = FixedCostMatcher.fixedKeys(context: context)
            let recurringKeys = Set(RecurringDetector.detect(fetched.transactions, ownIBANs: fetched.ownIBANs)
                .map(\.merchantKey))
            let incomeKeys = Set(incomeSources.map { MerchantKey.make($0.name) })
                .union(RecurringDetector.detect(fetched.transactions, ownIBANs: fetched.ownIBANs, incoming: true)
                    .map(\.merchantKey))

            var newRows: [Row] = []
            var duplicates = 0
            var fixedCount = 0
            var plannedCount = 0
            var withdrawalCount = 0
            for transaction in fetched.transactions where transaction.date >= Calendar.current.startOfDay(for: fromDate) {
                if alreadyImported.contains(transaction.id) {
                    duplicates += 1
                    continue
                }
                if plannedIDs.contains(transaction.id) {
                    plannedCount += 1
                    continue
                }
                if withdrawalIDs.contains(transaction.id) {
                    withdrawalCount += 1
                    continue
                }
                let isOwnTransfer = fetched.ownIBANs.contains(transaction.counterpartyIBAN)
                let wasRemoved = dismissed.contains(transaction.id)
                    || dismissed.contains(BankSync.fingerprint(of: transaction))
                let isFixed = transaction.isDebit && fixedKeys.contains(transaction.merchantKey)
                    && !fetched.ownIBANs.contains(transaction.counterpartyIBAN)
                if isFixed {
                    // Already deducted at the start of the period: don't show it at all.
                    fixedCount += 1
                    continue
                }
                let looksRecurring = transaction.isDebit && recurringKeys.contains(transaction.merchantKey)
                let looksLikeIncome = !transaction.isDebit && incomeKeys.contains(transaction.merchantKey)
                var note: String?
                if isOwnTransfer {
                    note = L("Transfer between your own accounts")
                } else if wasRemoved {
                    note = L("You removed this before")
                } else if looksRecurring {
                    note = L("Looks like a recurring payment")
                } else if looksLikeIncome {
                    note = L("Regular income, already counted in your period's income")
                }
                let category = transaction.isDebit
                    ? (remembered[transaction.merchantKey]
                        ?? AutoCategory.suggest(for: transaction.categoryText, mcc: transaction.mcc, amount: transaction.amount,
                                                in: categories, rules: rules))
                    : nil
                newRows.append(Row(transaction: transaction,
                                   include: !isOwnTransfer && !wasRemoved && !looksRecurring && !looksLikeIncome,
                                   category: category,
                                   note: note))
            }
            rows = newRows
            skippedDuplicates = duplicates
            skippedFixed = fixedCount
            skippedPlanned = plannedCount
            skippedWithdrawals = withdrawalCount
        } catch {
            rows = []
            errorMessage = error.localizedDescription
        }
    }

    private func importSelected() {
        var expenseCount = 0
        var incomeCount = 0
        for row in visibleRows where row.include {
            let transaction = row.transaction
            if transaction.isDebit {
                let expense = Expense(amount: transaction.amount, date: transaction.date,
                                      note: transaction.counterparty, category: nil)
                expense.externalID = transaction.id
                expense.source = "bank"
                expense.accountName = transaction.accountName
                expense.originalCurrency = transaction.originalCurrency
                expense.originalMoney = transaction.originalAmount
                context.insert(expense)
                expense.category = row.category
                expenseCount += 1
            } else if let period = periods.first(where: { $0.contains(transaction.date) }) {
                let entry = IncomeEntry(name: transaction.counterparty, amount: transaction.amount, isExtra: true,
                                        date: transaction.date, sortOrder: 2000, sourceKey: "bank:" + transaction.id)
                context.insert(entry)
                entry.period = period
                incomeCount += 1
            }
        }
        context.saveOrReport()

        var text = L("Imported \(expenseCount) \(expenseCount == 1 ? L("expense") : L("expenses"))")
        if incomeCount > 0 {
            text += L(" and \(incomeCount) extra income \(incomeCount == 1 ? L("entry") : L("entries"))")
        }
        resultMessage = text + "."
    }
}

// MARK: - Import: recurring income

struct IncomeImportRow: Identifiable {
    let id: String
    var include: Bool
    var name: String
    var amountText: String
    let info: String
    let warning: Bool
    let alreadyExists: Bool

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && amountText.parsedAmount != nil
    }
}

struct IncomeImportView: View {
    /// Set by the setup wizard: selected items are handed back as drafts instead of being saved.
    var onAddDrafts: (([DraftIncome]) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \IncomeSource.sortOrder) private var sources: [IncomeSource]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    @State private var rows: [IncomeImportRow] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var addToCurrentPeriod = true
    @State private var resultMessage: String?

    private var isWizard: Bool { onAddDrafts != nil }

    private var selectedCount: Int {
        rows.filter { $0.include && $0.isValid }.count
    }

    private var addButtonTitle: String {
        selectedCount == 1 ? L("Add 1 income") : L("Add \(selectedCount) incomes")
    }

    var body: some View {
        let newIndices = rows.indices.filter { !rows[$0].alreadyExists }
        let existingIndices = rows.indices.filter { rows[$0].alreadyExists }

        List {
            if isLoading {
                HStack {
                    ProgressView()
                    Text("Looking for regular income…").foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            } else {
                Section {
                    Text("Tick the income you get every period, like your salary or allowances. Amounts are per period; you can change them.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if newIndices.isEmpty {
                        Text("No new regular income found.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(newIndices, id: \.self) { index in
                        IncomeImportRowView(row: $rows[index])
                    }
                } header: {
                    Text("Found (\(newIndices.count))")
                }

                if !existingIndices.isEmpty {
                    Section {
                        ForEach(existingIndices, id: \.self) { index in
                            IncomeImportRowView(row: $rows[index])
                        }
                    } header: {
                        Text("Already in your income")
                    }
                }

                if !isWizard {
                    Section {
                        Toggle("Also add them to the current period", isOn: $addToCurrentPeriod)
                    }
                }
            }
        }
        .navigationTitle("Import income")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if !rows.isEmpty {
                Button {
                    addSelected()
                } label: {
                    Text(addButtonTitle)
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(selectedCount == 0)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
        .task {
            await load()
        }
        .alert("Income added",
               isPresented: Binding(get: { resultMessage != nil }, set: { if !$0 { resultMessage = nil } })) {
            Button("OK") {
                resultMessage = nil
                dismiss()
            }
        } message: {
            Text(resultMessage ?? "")
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let from = Calendar.current.date(byAdding: .day, value: -185, to: .now) ?? .now
            let fetched = try await BankLink.fetchTransactions(context: context, from: from)
            let suggestions = RecurringDetector.detect(fetched.transactions, ownIBANs: fetched.ownIBANs,
                                                       incoming: true)
            rows = suggestions.map { suggestion in
                let perPeriod = FixedCostSpec(amount: suggestion.amount, frequency: suggestion.frequency,
                                              mode: .spread, anchorDate: suggestion.lastDate).averagePerPeriod
                let exists = alreadyExists(name: suggestion.name, key: suggestion.merchantKey, amount: perPeriod)
                var info = L("\(suggestion.frequency.title) · \(suggestion.count)× in 6 months · last \(suggestion.lastDate.formatted(.dateTime.day().month(.abbreviated)))")
                if suggestion.frequency != .monthly {
                    info += L(" · \(suggestion.amount.asCurrency) each time")
                }
                if suggestion.amountVaries {
                    info += L(" · amount varies, typical amount shown")
                }
                return IncomeImportRow(id: suggestion.id,
                                       include: !exists,
                                       name: suggestion.name,
                                       amountText: perPeriod.editableAmount,
                                       info: info,
                                       warning: suggestion.amountVaries,
                                       alreadyExists: exists)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func alreadyExists(name: String, key: String, amount: Decimal) -> Bool {
        if isWizard { return false }
        return sources.contains { source in
            if source.name.localizedCaseInsensitiveCompare(name) == .orderedSame { return true }
            guard MerchantKey.make(source.name) == key else { return false }
            return abs(source.money - amount) <= max(2, amount / 4)
        }
    }

    private func addSelected() {
        let chosen = rows.filter { $0.include && $0.isValid }

        if let onAddDrafts {
            onAddDrafts(chosen.map {
                DraftIncome(name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines), amountText: $0.amountText)
            })
            dismiss()
            return
        }

        var order = (sources.map(\.sortOrder).max() ?? -1) + 1
        var added: [IncomeSource] = []
        for row in chosen {
            let source = IncomeSource(name: row.name.trimmingCharacters(in: .whitespacesAndNewlines),
                                      amount: row.amountText.parsedAmount ?? 0, sortOrder: order)
            context.insert(source)
            added.append(source)
            order += 1
        }

        var periodNote = ""
        if addToCurrentPeriod, let current = periods.last(where: { $0.isCurrent }) {
            let entryOrder = ((current.incomes ?? []).map(\.sortOrder).max() ?? -1) + 1
            for (offset, source) in added.enumerated() {
                let entry = IncomeEntry(name: source.name, amount: source.money, isExtra: false,
                                        date: current.startDate, sortOrder: entryOrder + offset, sourceKey: source.key)
                context.insert(entry)
                entry.period = current
            }
            if !added.isEmpty {
                periodNote = L(" They were also added to the current period.")
            }
        }
        context.saveOrReport()
        resultMessage = L("Added \(added.count) \(added.count == 1 ? L("income") : L("incomes")) to your defaults.") + periodNote
    }
}

struct IncomeImportRowView: View {
    @Binding var row: IncomeImportRow

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                row.include.toggle()
            } label: {
                Image(systemName: row.include ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(row.include ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)

            VStack(alignment: .leading, spacing: 8) {
                TextField("Name", text: $row.name)
                    .font(.headline)
                AmountField(placeholder: "0.00", text: $row.amountText)
                    .frame(width: 140)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(uiColor: .tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(row.info)
                    .font(.caption)
                    .foregroundStyle(row.warning ? Color.orange : Color.secondary)
            }
        }
        .padding(.vertical, 4)
        .opacity(row.include ? 1 : 0.7)
    }
}

// MARK: - Linking a fixed cost to its bank payments

/// Shows which bank payees belong to a fixed cost, so you can name the fixed cost however you like
/// and its payments still don't show up as expenses.
struct FixedCostBankSection: View {
    let template: FixedCostTemplate

    @Environment(\.modelContext) private var context
    @Query private var connections: [BankConnection]
    @State private var picking = false

    private var hasBank: Bool { connections.contains { $0.isValid } }

    var body: some View {
        if hasBank || !template.bankKeyList.isEmpty {
            Section {
                ForEach(template.bankKeyList, id: \.self) { key in
                    Label(key.capitalized, systemImage: "building.columns")
                }
                .onDelete { offsets in
                    let keys = template.bankKeyList
                    for index in offsets {
                        template.removeBankKey(keys[index])
                    }
                    context.saveOrReport()
                }
                if hasBank {
                    Button {
                        picking = true
                    } label: {
                        Label("Link a payment from your bank", systemImage: "link")
                    }
                }
            } header: {
                Text("At your bank")
            } footer: {
                Text("Payments to these payees count as this fixed cost, so they don't show up as expenses. The name you give the fixed cost doesn't matter.")
            }
            .sheet(isPresented: $picking) {
                NavigationStack {
                    BankPayeePicker { merchant in
                        template.addBankKey(MerchantKey.make(merchant.name))
                        context.saveOrReport()
                        FixedCostMatcher.removeUncheckedFixedCosts(context: context)
                    }
                }
            }
        }
    }
}

/// Loads who you paid in the last six months and lets you pick one.
struct BankPayeePicker: View {
    let onPick: (MerchantSummary) -> Void

    @Environment(\.modelContext) private var context
    @State private var merchants: [MerchantSummary] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading payments…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .padding()
            } else {
                MerchantPickerView(merchants: merchants, onPick: onPick)
            }
        }
        .navigationTitle("Choose a payment")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let from = Calendar.current.date(byAdding: .day, value: -185, to: .now) ?? .now
            let fetched = try await BankLink.fetchTransactions(context: context, from: from)
            merchants = RecurringDetector.merchants(fetched.transactions, ownIBANs: fetched.ownIBANs)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
