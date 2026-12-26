import SwiftUI
import SwiftData

@main
struct BudgetApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// Every model the app stores.
    static let schema = Schema([
        BudgetCategory.self, Expense.self,
        IncomeSource.self, FixedCostTemplate.self,
        BudgetPeriod.self, IncomeEntry.self, PeriodFixedCost.self,
        BankConnection.self, BankAccountLink.self,
        CategoryRule.self, SavingsGoal.self,
        PlannedPayment.self, CashWithdrawal.self, PeriodBudget.self,
        IncomingPayment.self, ExpensePart.self, ExpectedIncome.self,
        TripBudget.self,
    ])

    /// A new store name, so data from the first version is not carried over.
    static let configuration = ModelConfiguration("BudgetV2", schema: schema)

    /// Copies the store before a new version first opens it; never crashes when it can't be opened
    /// (see `StoreSafety`).
    static let container: ModelContainer = StoreSafety.openContainer(schema: schema, configuration: configuration)

    init() {
        // Open the store right away, so StoreSafety.openError is known before any screen is shown.
        _ = Self.container
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(Self.container)
    }
}

/// Shows the setup wizard until it has been completed, then the app itself.
struct RootView: View {
    static let setupKey = "didCompleteSetupV2"
    @AppStorage(RootView.setupKey) private var didCompleteSetup = false
    @AppStorage(AppLock.enabledKey) private var lockEnabled = false
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var bankFlow = BankConnectFlow.shared
    @State private var isLocked = AppLock.isEnabled
    @State private var saveProblem = SaveProblem.shared

    var body: some View {
        Group {
            if let storeError = StoreSafety.openError {
                StoreProblemView(error: storeError, storeURL: BudgetApp.configuration.url)
            } else if didCompleteSetup {
                MainView()
            } else {
                SetupWizardView()
            }
        }
        .overlay {
            if isLocked && lockEnabled {
                LockView {
                    isLocked = false
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && lockEnabled {
                isLocked = true
            }
        }
        .onOpenURL { url in
            guard BankLink.isCallback(url) else { return }
            Task {
                await BankConnectFlow.shared.handle(url, context: context)
            }
        }
        .sheet(isPresented: Binding(get: { bankFlow.phase != nil }, set: { if !$0 { bankFlow.phase = nil } })) {
            BankConnectedSheet()
        }
        .background {
            // Separate view, so the alert doesn't clash with the bank alert above.
            Color.clear.alert("Not saved",
                              isPresented: Binding(get: { saveProblem.message != nil },
                                                   set: { if !$0 { saveProblem.message = nil } })) {
                Button("OK", role: .cancel) { saveProblem.message = nil }
            } message: {
                Text(saveProblem.message ?? "")
            }
        }
    }
}

struct MainView: View {
    @Environment(\.modelContext) var context
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \BudgetPeriod.startDate) private var periods: [BudgetPeriod]
    @Query(filter: #Predicate<Expense> { $0.needsReview == true }) private var toReview: [Expense]
    @Query(filter: #Predicate<IncomingPayment> { $0.kindRaw == "" }) private var incomingToCheck: [IncomingPayment]
    @State private var showingAdd = false
    @State private var syncProgress = SyncProgress.shared
    @AppStorage(AppFormat.hidesAmountsKey) private var hidesAmounts = false

    @Query private var expenses: [Expense]

    private var toReviewCount: Int {
        toReview.count + incomingToCheck.count + BalanceGaps.shared.toAsk(expenses: expenses).count
    }

    /// The current period, if its check-in hasn't been done yet.
    private var periodNeedingCheckIn: BudgetPeriod? {
        periods.last { $0.isCurrent && !$0.isCheckedIn }
    }

    var body: some View {
        TabView {
            OverviewView(showingAdd: $showingAdd)
                .id(hidesAmounts)
                .tabItem { Label("Home", systemImage: "house.fill") }

            ExpensesView(showingAdd: $showingAdd)
                .id(hidesAmounts)
                .tabItem { Label("Transactions", systemImage: "list.bullet.rectangle") }
                .badge(toReviewCount)

            PlanView()
                .id(hidesAmounts)
                .tabItem { Label("Plan", systemImage: "calendar") }

            SettingsView()
                .id(hidesAmounts)
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .blur(radius: syncProgress.isCovering ? 7 : 0)
        .animation(.smooth(duration: 0.35), value: syncProgress.isCovering)
        // Syncing by itself: a small button. Pulled down to sync: over the whole app.
        .overlay(alignment: .bottom) {
            SyncButton()
        }
        .overlay(alignment: .top) {
            ToastView()
        }
        .overlay {
            SyncCover()
        }
        .modifier(TrustOfferAlert())
        .sheet(isPresented: $showingAdd) {
            ExpenseFormView()
        }
        .sheet(isPresented: $syncProgress.showsDetails) {
            SyncDetailsView()
        }
        .fullScreenCover(item: Binding(get: { periodNeedingCheckIn }, set: { _ in })) { period in
            CheckInView(period: period)
        }
        .onChange(of: QuickActionState.shared.pendingAdd, initial: true) { _, pending in
            if pending {
                showingAdd = true
                QuickActionState.shared.pendingAdd = false
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refresh()
            } else if phase == .background {
                AutoBackup.shared.flush()
                WidgetFeed.update(context: context)
                Task { await HomeAssistant.send() }
                HomeAssistant.scheduleBackgroundRefresh()
            }
        }
        .background(BudgetCarryWatcher())
        .task {
            QuickActions.register()
            refresh()
        }
    }
}

extension MainView {
    /// On every app start or return: make sure the period is up to date, sync the bank, plan notifications.
    func refresh() {
        PeriodManager.ensureCurrentPeriod(context: context)
        PlannedRepeat.extend(context: context)
        Saving.fillKeys(context: context)
        BudgetCarry.refresh(context: context)
        Notifications.reschedule(context: context)
        Task {
            await BankSync.syncIfNeeded(context: context)
            IncomingPayments.releaseOrphans(context: context)
            Notifications.reschedule(context: context)
            WidgetFeed.update(context: context)
            await HomeAssistant.send()
        }
        Task {
            await AppUpdates.shared.check()
        }
    }
}
