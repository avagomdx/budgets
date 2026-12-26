import SwiftUI
import SwiftData
import UIKit
import AuthenticationServices

/// Row in Settings that opens the Home Assistant settings.
struct HomeAssistantSection: View {
    @AppStorage(HomeAssistant.enabledKey) private var enabled = false
    @AppStorage(HomeAssistant.connectionChangedKey) private var connectionChanged: Double = 0

    var body: some View {
        Section {
            NavigationLink {
                HomeAssistantSettingsView()
            } label: {
                LabeledContent {
                    Text(status)
                } label: {
                    IconLabel(L("Home Assistant"), icon: "house.fill", color: .cyan)
                }
            }
        } footer: {
            Text("Show your budget on a Home Assistant dashboard or touch screen.")
        }
    }

    private var status: String {
        _ = connectionChanged
        guard HomeAssistant.isConnected else { return L("Off") }
        return enabled ? L("On") : L("Paused")
    }
}

struct HomeAssistantSettingsView: View {
    @AppStorage(HomeAssistant.enabledKey) private var enabled = false
    @AppStorage(HomeAssistant.localURLKey) private var localURL = HomeAssistant.defaultLocalURL
    @AppStorage(HomeAssistant.remoteURLKey) private var remoteURL = ""
    @AppStorage(HomeAssistant.lastSentKey) private var lastSent: Double = 0
    @AppStorage(HomeAssistant.lastErrorKey) private var lastError = ""
    @AppStorage(HomeAssistant.connectionChangedKey) private var connectionChanged: Double = 0
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @AppStorage(HomeAssistant.splitMoneyKey) private var splitMoney = true
    @AppStorage(HomeAssistant.sendTransactionsKey) private var sendTransactions = false
    @AppStorage(HomeAssistant.hiddenCategoriesKey) private var hiddenCategories = ""
    @State private var token = ""
    @State private var showingToken = false
    @State private var working = false
    @State private var result: String?
    @State private var confirmingDisconnect = false

    private var isConnected: Bool {
        _ = connectionChanged
        return HomeAssistant.isConnected
    }

    var body: some View {
        List {
            if isConnected {
                connectedSections
                addressSections
            } else {
                stepsSection
                addressSections
                loginSection
            }
            if isConnected {
                Section {
                    Button("Disconnect", role: .destructive) {
                        confirmingDisconnect = true
                    }
                } footer: {
                    Text("Budget stops sending. To remove it from Home Assistant as well: Settings → Devices & services → Mobile App → Budget → Delete.")
                }
            }
        }
        .navigationTitle("Home Assistant")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: splitMoney) { _, _ in HomeAssistant.dataChanged() }
        .onChange(of: sendTransactions) { _, _ in HomeAssistant.dataChanged() }
        .onChange(of: enabled) { _, on in
            // Not while connecting: that sends by itself.
            if on && !working {
                sendNow()
            }
            HomeAssistant.scheduleBackgroundRefresh()
        }
        .confirmationDialog("Disconnect from Home Assistant?", isPresented: $confirmingDisconnect,
                            titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                HomeAssistant.disconnect()
                result = nil
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Not connected yet

    private var stepsSection: some View {
        Section {
            step(1, L("Check the address of Home Assistant below."))
            step(2, L("Tap Log in to Home Assistant, and log in with your Home Assistant username and password."))
            step(3, L("In Tessera: add a Custom card tile with sensor.budget_card_overview."))
        } header: {
            Text("How it works")
        } footer: {
            Text("Budget adds itself to Home Assistant as a device called Budget, with sensors for what's left to spend, your budgets and your savings goals. Sent: totals for this period, your budgets and your savings goals. Transactions only if you turn on Send transactions. Never sent: bank details.")
        }
    }

    @ViewBuilder private var loginSection: some View {
        Section {
            Button {
                logIn()
            } label: {
                HStack {
                    Label("Log in to Home Assistant", systemImage: "person.badge.key")
                        .font(.headline)
                    if working {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(working)
            if let result {
                Text(result)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } footer: {
            Text("You log in on Home Assistant's own page: Budget never sees your password. Budget only keeps what it needs to send its numbers.")
        }

        Section {
            DisclosureGroup("Use a token instead", isExpanded: $showingToken) {
                Text("In Home Assistant: click your name at the bottom left → Security → Long-lived access tokens → Create token. Copy it and paste it here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                SecureField("Paste the token here", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Connect") {
                    connect()
                }
                .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
        } footer: {
            Text("Only if logging in doesn't work. Budget uses the token once and doesn't keep it.")
        }
    }

    // MARK: Connected

    @ViewBuilder private var connectedSections: some View {
        Section {
            LabeledContent {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } label: {
                Text("Connected")
            }
            Toggle("Send to Home Assistant", isOn: $enabled)
            Button {
                sendNow()
            } label: {
                HStack {
                    Label("Send now", systemImage: "paperplane")
                    if working {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(!enabled || working)
            if lastSent > 0 {
                LabeledContent("Last sent",
                               value: Date(timeIntervalSince1970: lastSent).formatted(date: .abbreviated, time: .shortened))
            }
            if let result {
                Text(result)
                    .font(.footnote)
                    .foregroundStyle(result == L("Sent.") ? Color.secondary : Color.red)
            } else if !lastError.isEmpty {
                Text(lastError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } footer: {
            Text("Budget sends after every change, when you open or close the app, and now and then in the background. In Home Assistant it's the device Budget (Settings → Devices & services → Mobile App).")
        }

        Section {
            Toggle("Bank and cash separately", isOn: $splitMoney)
            Toggle("Send transactions", isOn: $sendTransactions)
            NavigationLink {
                TesseraCategoriesView()
            } label: {
                LabeledContent("Budgets on the card", value: shownCategoriesText)
            }
        } header: {
            Text("On the screen")
        } footer: {
            Text("The overview card shows what Home shows: left at payday, per day, days to payday, your money, what's still going out and the rest of your budgets. With Send transactions on, this period's expenses (shop and amount) go to Home Assistant too: the 24 newest on three cards for Tessera, all of them in sensor.budget_transactions.")
        }

        Section {
            ForEach(HomeAssistantSensors.entityIDs(), id: \.self) { id in
                Text(id)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }
        } header: {
            Text("Sensors")
        } footer: {
            Text("For Tessera: add a Custom card tile and pick sensor.budget_card_overview, sensor.budget_card_budgets or sensor.budget_card_goals. If Home Assistant named them differently, look for the device Budget.")
        }
    }

    // MARK: Addresses

    @ViewBuilder private var addressSections: some View {
        Section {
            TextField(HomeAssistant.defaultLocalURL, text: $localURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if localURL.trimmingCharacters(in: .whitespaces) != HomeAssistant.defaultLocalURL {
                Button("Use \(HomeAssistant.defaultLocalURL)") {
                    localURL = HomeAssistant.defaultLocalURL
                }
            }
        } header: {
            Text("Address at home")
        } footer: {
            Text("The address you open Home Assistant with at home, with its port (usually 8123). homeassistant.local works in most homes. If it doesn't, use its IP address, like http://192.168.1.10:8123 (in Home Assistant: Settings → System → Network). The first time, allow Budget to find devices on your local network.")
        }

        Section {
            TextField("http://100.x.x.x:8123 (optional)", text: $remoteURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Address away from home (optional)")
        } footer: {
            Text("Only if you reach Home Assistant outside your home without Home Assistant Cloud (with Home Assistant Cloud, Budget finds the way by itself). For Tailscale: the address of Home Assistant in the Tailscale app, with its port, like http://100.101.102.103:8123. Tailscale has to be on on your iPhone.")
        }
    }

    private var shownCategoriesText: String {
        hiddenCategories.isEmpty ? L("All") : L("Your choice")
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.footnote.bold())
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor))
            Text(text)
                .font(.subheadline)
        }
    }

    private func logIn() {
        working = true
        result = nil
        Task {
            defer { working = false }
            guard let base = await HomeAssistant.reachableBase() else {
                result = L("Budget can't reach Home Assistant. Check the address, that your iPhone is on your Wi-Fi, and that Budget may use the local network (iPhone Settings → Privacy & Security → Local Network).")
                return
            }
            guard let login = HomeAssistant.login(base: base) else {
                result = L("Check the address of Home Assistant.")
                return
            }
            do {
                let callback = try await webAuthenticationSession.authenticate(
                    using: login.url, callbackURLScheme: HomeAssistant.callbackScheme,
                    preferredBrowserSession: .ephemeral)
                result = await HomeAssistant.finishLogin(callback, login)
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                result = nil
            } catch {
                result = error.localizedDescription
            }
        }
    }

    private func connect() {
        working = true
        result = nil
        let pasted = token
        Task {
            let problem = await HomeAssistant.connect(token: pasted)
            working = false
            if problem == nil {
                token = ""
                result = L("Sent.")
            } else if HomeAssistant.isConnected {
                // Connected, but the first numbers didn't arrive: shown in the connected screen.
                token = ""
                result = problem
            } else {
                result = problem
            }
        }
    }

    private func sendNow() {
        working = true
        result = nil
        Task {
            let problem = await HomeAssistant.send(force: true)
            working = false
            result = problem ?? L("Sent.")
        }
    }
}

/// Which categories the budgets card on the screen shows.
struct TesseraCategoriesView: View {
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @AppStorage(HomeAssistant.hiddenCategoriesKey) private var hiddenText = ""

    private var hidden: Set<String> {
        Set(hiddenText.split(separator: "\n").map(String.init))
    }

    private var shownCount: Int {
        categories.filter { !hidden.contains($0.name) }.count
    }

    var body: some View {
        List {
            Section {
                ForEach(categories) { category in
                    let isShown = !hidden.contains(category.name)
                    Button {
                        toggle(category.name)
                    } label: {
                        HStack {
                            Label(category.name, systemImage: category.icon)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: isShown ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isShown ? Color.accentColor : Color.secondary)
                        }
                    }
                    .disabled(!isShown && shownCount >= TesseraCard.maxParts)
                }
            } footer: {
                Text("At most \(TesseraCard.maxParts) fit on the card, in the order of your categories on Home. A category only shows when it has a budget this period.")
            }
        }
        .navigationTitle("Budgets on the card")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ name: String) {
        var set = hidden
        if set.contains(name) {
            set.remove(name)
        } else {
            set.insert(name)
        }
        hiddenText = set.sorted().joined(separator: "\n")
        HomeAssistant.dataChanged()
    }
}
