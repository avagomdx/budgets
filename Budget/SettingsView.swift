import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct SettingsView: View {
    @State private var language = AppLanguage.chosen
    @State private var languageChanged = false
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query(sort: \Expense.date) private var expenses: [Expense]
    @Query(sort: \IncomeSource.sortOrder) private var incomeSources: [IncomeSource]
    @Query(sort: \FixedCostTemplate.sortOrder) private var templates: [FixedCostTemplate]
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]

    @AppStorage(PaydayRule.dayKey) private var paydayDay = PaydayRule.standard.day
    @AppStorage(PaydayRule.saturdayKey) private var saturdayRaw = PaydayRule.standard.saturday.rawValue
    @AppStorage(PaydayRule.sundayKey) private var sundayRaw = PaydayRule.standard.sunday.rawValue
    @AppStorage(RootView.setupKey) private var didCompleteSetup = true

    @State private var confirmingReset = false
    @State private var shareFile: ShareFile?
    @State private var importing = false
    @State private var pickedBackupURL: URL?
    @State private var pendingRestore: BackupFile?
    @State private var errorMessage: String?
    @Environment(\.openURL) private var openURL
    @State private var checkingUpdates = false
    @State private var updateResult: String?
    @State private var changingPayday = false

    private var rule: PaydayRule {
        PaydayRule(day: paydayDay,
                   saturday: WeekendShift(rawValue: saturdayRaw) ?? PaydayRule.standard.saturday,
                   sunday: WeekendShift(rawValue: sundayRaw) ?? PaydayRule.standard.sunday)
    }

    private var currentPeriod: BudgetPeriod? {
        periods.last { $0.isCurrent }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            listWithHandlers
            .sheet(item: $shareFile) { file in
                ActivityView(items: [file.url])
            }
            .sheet(isPresented: $importing, onDismiss: {
                if let url = pickedBackupURL {
                    pickedBackupURL = nil
                    readBackup(from: url)
                }
            }) {
                DocumentPicker(contentTypes: [.json]) { url in
                    pickedBackupURL = url
                }
                .ignoresSafeArea()
            }
            .alert("Restore backup?",
                   isPresented: Binding(get: { pendingRestore != nil },
                                        set: { if !$0 { pendingRestore = nil } }),
                   presenting: pendingRestore) { backup in
                Button("Restore", role: .destructive) {
                    BackupManager.restore(backup, context: context)
                    pendingRestore = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingRestore = nil
                }
            } message: { backup in
                Text("All current data is replaced with the backup from \(backup.createdAt.formatted(date: .abbreviated, time: .shortened)).")
            }
            .alert("Something went wrong",
                   isPresented: Binding(get: { errorMessage != nil },
                                        set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("Reset everything?", isPresented: $confirmingReset) {
                Button("Reset", role: .destructive) {
                    PeriodManager.resetAllData(context: context)
                    didCompleteSetup = false
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All expenses, periods, income, fixed costs and categories are deleted, and the setup wizard starts again.")
            }
        }
    }

    /// Split up from `body` so the compiler can type-check it in reasonable time.
    private var listWithHandlers: some View {
        settingsList
            .navigationTitle("Settings")
            .sheet(isPresented: $changingPayday) {
                PaydaySheet(rule: rule, current: currentPeriod) { newRule in
                    newRule.save()
                    paydayDay = newRule.day
                    saturdayRaw = newRule.saturday.rawValue
                    sundayRaw = newRule.sunday.rawValue
                    applyRule()
                }
            }
    }

    private var settingsList: some View {
        List {
            paydaySection
            bankSection
            appSection
            HomeAssistantSection()
            dataSection
            aboutSection
        }
    }

    private var appSection: some View {
        Section {
            NavigationLink {
                CategoriesSettingsView()
            } label: {
                IconLabel(L("Categories"), icon: "tag.fill", color: .orange)
            }
            NavigationLink {
                NotificationsSecurityView()
            } label: {
                IconLabel(L("Notifications & Face ID"), icon: "bell.badge.fill", color: .red)
            }
            Picker(selection: $language) {
                ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
            } label: {
                IconLabel(L("Language"), icon: "globe", color: .blue)
            }
            .onChange(of: language) { _, new in
                AppLanguage.choose(new)
                languageChanged = true
            }
        } footer: {
            if languageChanged {
                Text("Close Budget (swipe it away) and open it again to see the new language.")
                    .foregroundStyle(.orange)
            } else {
                Text("Income, fixed costs and budgets are in the Plan tab.")
            }
        }
    }

    private var bankSection: some View {
        Section {
            NavigationLink {
                BankSettingsView()
            } label: {
                IconLabel(L("Bank connections"), icon: "building.columns.fill", color: .blue)
            }
            NavigationLink {
                ShopsAndRulesView()
            } label: {
                IconLabel(L("Shops and rules"), icon: "wand.and.stars", color: .purple,
                          subtitle: L("Which category a payment gets"))
            }
        } header: {
            Text("Bank")
        } footer: {
            Text("Connect ABN AMRO, Revolut and other banks through Enable Banking to import fixed costs or transactions.")
        }
    }

    private var dataSection: some View {
        Section {
            NavigationLink {
                AutoBackupView()
            } label: {
                LabeledContent {
                    Text(AutoBackup.shared.isOn ? "On" : "Off")
                } label: {
                    IconLabel(L("Automatic backup"), icon: "icloud.fill", color: .cyan)
                }
            }
            Button {
                share { try BackupManager.writeBackupFile(context: context) }
            } label: {
                IconLabel(L("Back up all data"), icon: "arrow.up.doc.fill", color: .indigo)
            }
            Button {
                importing = true
            } label: {
                IconLabel(L("Restore from backup"), icon: "arrow.counterclockwise", color: .indigo)
            }
            Button {
                share { try BackupManager.writeCSV(context: context) }
            } label: {
                IconLabel(L("Export to CSV (Excel)"), icon: "tablecells.fill", color: .green)
            }

            Button(role: .destructive) {
                confirmingReset = true
            } label: {
                HStack(spacing: 12) {
                    CategoryIcon(icon: "trash.fill", color: .red, size: 30)
                    Text("Reset all data and run setup")
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("Data")
        } footer: {
            Text("Your data is only on this iPhone. Turn on Automatic backup to keep a copy in iCloud Drive that updates by itself.")
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent("Version", value: appVersion)
            LabeledContent("Payments", value: "\(expenses.count)")
            Button {
                checkForUpdates()
            } label: {
                HStack {
                    IconLabel(L("Check for updates"), icon: "arrow.down.app.fill", color: .blue)
                    Spacer()
                    if checkingUpdates { ProgressView() }
                }
            }
            .disabled(checkingUpdates)
        }
        .alert("Updates", isPresented: Binding(get: { updateResult != nil }, set: { if !$0 { updateResult = nil } })) {
            if AppUpdates.shared.available != nil {
                Button("Update in AltStore") {
                    openURL(AppUpdates.altStoreURL) { opened in
                        if !opened { openURL(AppUpdates.fallbackURL) }
                    }
                }
                Button("Later", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: {
            Text(updateResult ?? "")
        }
    }

    private func checkForUpdates() {
        checkingUpdates = true
        updateResult = nil
        Task {
            await AppUpdates.shared.check(force: true)
            if let available = AppUpdates.shared.available {
                updateResult = L("Version \(available.version) is available. You have \(AppUpdates.installedVersion).")
                    + (available.notes.isEmpty ? "" : "\n\n" + available.notes)
            } else if let error = AppUpdates.shared.lastError {
                updateResult = error
            } else {
                updateResult = L("You have the latest version (\(AppUpdates.installedVersion)).")
            }
            checkingUpdates = false
        }
    }

    private var paydaySection: some View {
        Section {
            Button {
                changingPayday = true
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text("\(paydayDay)")
                        Image(systemName: "pencil").foregroundStyle(.secondary)
                    }
                } label: {
                    IconLabel(L("Salary arrives on day"), icon: "calendar", color: .green)
                }
            }
            .buttonStyle(.plain)
        } header: {
            Text("Payday")
        } footer: {
            if let currentPeriod {
                Text("Current period: \(AppFormat.periodTitle(start: currentPeriod.startDate, lastDay: currentPeriod.lastDay)). Next payday: \(currentPeriod.endDate.shortDayTitle).")
            }
        }
    }

    private func applyRule() {
        PeriodManager.applyRuleToCurrentPeriod(context: context, rule: rule)
        Notifications.reschedule(context: context)
    }

    private func share(_ makeFile: () throws -> URL) {
        do {
            shareFile = ShareFile(url: try makeFile())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func readBackup(from url: URL) {
        do {
            let data = try Data(contentsOf: url)
            try? FileManager.default.removeItem(at: url)  // the picker gave us a temporary copy
            pendingRestore = try BackupManager.decode(data)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Notifications & Face ID

struct NotificationsSecurityView: View {
    @Environment(\.modelContext) private var context
    @AppStorage(Notifications.Kind.payday.rawValue) private var notifyPayday = false
    @AppStorage(Notifications.Kind.budget.rawValue) private var notifyBudget = false
    @AppStorage(Notifications.Kind.weekly.rawValue) private var notifyWeekly = false
    @AppStorage(Notifications.Kind.fixedCostChanges.rawValue) private var notifyFixedChanges = false
    @AppStorage(Notifications.Kind.planned.rawValue) private var notifyPlanned = false
    @AppStorage(Notifications.Kind.bankAccess.rawValue) private var notifyBankAccess = true
    @AppStorage(Notifications.Kind.accountShort.rawValue) private var notifyAccountShort = true
    @AppStorage(Notifications.Kind.subscriptions.rawValue) private var notifySubscriptions = true
    @AppStorage(Notifications.Kind.fixedCosts.rawValue) private var notifyFixedCosts = false
    @AppStorage(Notifications.fixedCostDaysKey) private var fixedCostDays = 1
    @AppStorage(AppLock.enabledKey) private var lockEnabled = false

    var body: some View {
        List {
            notificationsSection
            fixedCostsSection
            securitySection
        }
        .navigationTitle("Notifications & Face ID")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: notifyPayday) { _, on in notificationsChanged(on) }
        .onChange(of: notifyBudget) { _, on in notificationsChanged(on) }
        .onChange(of: notifyWeekly) { _, on in notificationsChanged(on) }
        .onChange(of: notifyFixedChanges) { _, on in notificationsChanged(on) }
        .onChange(of: notifyPlanned) { _, on in notificationsChanged(on) }
        .onChange(of: notifyBankAccess) { _, on in notificationsChanged(on) }
        .onChange(of: notifyAccountShort) { _, on in notificationsChanged(on) }
        .onChange(of: notifySubscriptions) { _, on in notificationsChanged(on) }
        .onChange(of: notifyFixedCosts) { _, on in notificationsChanged(on) }
        .onChange(of: fixedCostDays) { _, _ in notificationsChanged(false) }
    }

    private var notificationsSection: some View {
        Section {
            Toggle("Payday reminder", isOn: $notifyPayday)
            Toggle("Budget at 80% and 100%", isOn: $notifyBudget)
            Toggle("Weekly summary (Sunday)", isOn: $notifyWeekly)
            Toggle("Fixed cost changes", isOn: $notifyFixedChanges)
            Toggle("Planned payments (day before)", isOn: $notifyPlanned)
            Toggle("Bank access ends soon", isOn: $notifyBankAccess)
            Toggle("Too little on an account for a fixed cost", isOn: $notifyAccountShort)
            Toggle("Last days to cancel a subscription", isOn: $notifySubscriptions)
        } header: {
            Text("Notifications")
        } footer: {
            Text("The weekly summary uses your numbers from the last sync.")
        }
    }

    private var fixedCostsSection: some View {
        Section {
            Toggle("Fixed costs before they're charged", isOn: $notifyFixedCosts)
            if notifyFixedCosts {
                Stepper(value: $fixedCostDays, in: Notifications.fixedCostDaysRange) {
                    LabeledContent("When", value: fixedCostDaysText)
                }
            }
        } footer: {
            Text("A reminder at 9:00 for every fixed cost and savings, based on its usual date and frequency. Fixed costs you've already paid this period are skipped.")
        }
    }

    private var fixedCostDaysText: String {
        switch fixedCostDays {
        case 0: return L("On the day")
        case 1: return L("1 day before")
        default: return L("\(fixedCostDays) days before")
        }
    }

    private var securitySection: some View {
        Section {
            Toggle("Lock with Face ID", isOn: Binding(get: { lockEnabled }, set: { newValue in
                if newValue {
                    Task {
                        if await AppLock.authenticate(reason: L("Turn on the app lock")) {
                            lockEnabled = true
                        }
                    }
                } else {
                    lockEnabled = false
                }
            }))
        } header: {
            Text("Security")
        } footer: {
            Text("Asks for Face ID (or your passcode) when you open Budget.")
        }
    }

    private func notificationsChanged(_ turnedOn: Bool) {
        Task {
            if turnedOn {
                _ = await Notifications.requestPermission()
            }
            Notifications.reschedule(context: context)
        }
    }
}

// MARK: - Categories

struct CategoriesSettingsView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @Query private var expenses: [Expense]
    @Query private var rules: [CategoryRule]
    @State private var pendingDelete: BudgetCategory?
    @State private var autoMessage: String?
    @State private var editing: BudgetCategory?
    @State private var adding = false

    private var uncategorized: [Expense] {
        expenses.filter { $0.category == nil }
    }

    var body: some View {
        List {
            Section {
                ForEach(categories) { category in
                    Button {
                        editing = category
                    } label: {
                        HStack(spacing: 12) {
                            CategoryIcon(category: category)
                            Text(category.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "pencil")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove(perform: move)
                .onDelete { offsets in
                    if let index = offsets.first {
                        pendingDelete = categories[index]
                    }
                }

                Button {
                    adding = true
                } label: {
                    Label("Add category", systemImage: "plus")
                }
            } footer: {
                Text("Tap to change, swipe to delete, Edit to reorder.")
            }
            .sheet(item: $editing) { category in
                CategoryEditSheet(category: category)
            }
            .sheet(isPresented: $adding) {
                CategoryEditSheet(category: nil)
            }

            Section {
                Button {
                    autoCategorize()
                } label: {
                    Label("Auto-categorize \(uncategorized.count) payments", systemImage: "wand.and.stars")
                }
                .disabled(uncategorized.isEmpty)
            } footer: {
                Text("Gives payments without a category one, based on the shop.")
            }
        }
        .alert("Auto-categorize",
               isPresented: Binding(get: { autoMessage != nil }, set: { if !$0 { autoMessage = nil } })) {
            Button("OK", role: .cancel) { autoMessage = nil }
        } message: {
            Text(autoMessage ?? "")
        }
        .navigationTitle("Categories")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            EditButton()
        }
        .alert("Delete category?",
               isPresented: Binding(get: { pendingDelete != nil },
                                    set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { category in
            Button("Delete", role: .destructive) {
                CategoryFactory.delete(category, context: context)
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDelete = nil
            }
        } message: { category in
            Text("Its \(category.expenses?.count ?? 0) payments and its fixed costs stay, without a category.")
        }
    }

    private func autoCategorize() {
        let candidates = uncategorized
        let total = candidates.count
        var count = 0
        for expense in candidates {
            if let category = AutoCategory.suggest(for: expense.note, amount: expense.money, in: categories, rules: rules) {
                expense.category = category
                count += 1
            }
        }
        context.saveOrReport()
        autoMessage = count == 0
            ? L("No known shops found among \(total) expenses without a category.")
            : L("\(count) of \(total) expenses got a category. The rest weren't recognized.")
    }

    private func move(from source: IndexSet, to destination: Int) {
        var reordered = categories
        reordered.move(fromOffsets: source, toOffset: destination)
        for (index, category) in reordered.enumerated() {
            category.sortOrder = index
        }
        context.saveOrReport()
    }
}


/// Change your pay day, with what it does to the current period before you save.
struct PaydaySheet: View {
    @Environment(\.dismiss) private var dismiss
    let current: BudgetPeriod?
    let onSave: (PaydayRule) -> Void
    @State private var rule: PaydayRule

    init(rule: PaydayRule, current: BudgetPeriod?, onSave: @escaping (PaydayRule) -> Void) {
        self.current = current
        self.onSave = onSave
        _rule = State(initialValue: rule)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Salary arrives on day", selection: $rule.day) {
                        ForEach(1...31, id: \.self) { day in
                            Text("\(day)").tag(day)
                        }
                    }
                    Picker("If it's a Saturday", selection: $rule.saturday) {
                        ForEach(WeekendShift.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    Picker("If it's a Sunday", selection: $rule.sunday) {
                        ForEach(WeekendShift.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                }
                if let current {
                    let end = rule.nextPayday(after: current.startDate)
                    let lastDay = Calendar.current.date(byAdding: .day, value: -1, to: end) ?? end
                    Section {
                        LabeledContent("Current period",
                                       value: AppFormat.periodTitle(start: current.startDate, lastDay: lastDay))
                        LabeledContent("Next payday", value: end.shortDayTitle)
                    } header: {
                        Text("After saving")
                    } footer: {
                        Text("Periods you planned ahead move along.")
                    }
                }
            }
            .navigationTitle("Payday")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(rule)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
