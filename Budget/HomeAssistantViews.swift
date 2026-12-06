import SwiftUI
import UIKit

/// Row in Settings that opens the Home Assistant settings.
struct HomeAssistantSection: View {
    @AppStorage(HomeAssistant.enabledKey) private var enabled = false

    var body: some View {
        Section {
            NavigationLink {
                HomeAssistantSettingsView()
            } label: {
                LabeledContent {
                    Text(enabled ? "On" : "Off")
                } label: {
                    Label("Home Assistant", systemImage: "house.circle")
                }
            }
        } footer: {
            Text("Show your budget on a Home Assistant dashboard or touch screen.")
        }
    }
}

struct HomeAssistantSettingsView: View {
    @AppStorage(HomeAssistant.enabledKey) private var enabled = false
    @AppStorage(HomeAssistant.localURLKey) private var localURL = HomeAssistant.defaultLocalURL
    @AppStorage(HomeAssistant.remoteURLKey) private var remoteURL = ""
    @AppStorage(HomeAssistant.lastSentKey) private var lastSent: Double = 0
    @AppStorage(HomeAssistant.lastErrorKey) private var lastError = ""
    @State private var webhookID = HomeAssistant.webhookID
    @State private var sending = false
    @State private var result: String?
    @State private var copied = false
    @State private var showingYAML = false

    var body: some View {
        List {
            Section {
                step(1, "Check the address of Home Assistant below.")
                step(2, "Copy the configuration and paste it into configuration.yaml in Home Assistant.")
                step(3, "In Home Assistant: Developer tools → YAML → Template entities.")
                step(4, "Turn on Send to Home Assistant at the bottom.")
                step(5, "In Tessera: add a Custom card tile with sensor.budget_card_overview.")
            } header: {
                Text("How it works")
            } footer: {
                Text("Budget sends its numbers to Home Assistant, and Home Assistant shows them on a dashboard or a Tessera screen. Sent: totals for this period, your budgets and your savings goals. Not sent: transactions, shops or bank details.")
            }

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
                Text("1. Address at home")
            } footer: {
                Text("The address you open Home Assistant with at home, with its port (usually 8123). homeassistant.local works in most homes. If it doesn't, use its IP address, like http://192.168.1.10:8123 (in Home Assistant: Settings → System → Network). The first time, allow Budget to find devices on your local network.")
            }

            Section {
                TextField("https://… (optional)", text: $remoteURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Address away from home (optional)")
            } footer: {
                Text("Only if you also reach Home Assistant outside your home, like with Nabu Casa (https://….ui.nabu.casa). Leave empty otherwise: then your numbers are only sent at home.")
            }

            Section {
                Button {
                    UIPasteboard.general.string = HomeAssistant.configurationYAML()
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy configuration",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                Button {
                    showingYAML = true
                } label: {
                    Label("Show configuration", systemImage: "doc.text")
                }
            } header: {
                Text("2. Configuration for Home Assistant")
            } footer: {
                Text("Paste it into configuration.yaml (with the File editor or Studio Code Server add-on). Already have a \"template:\" line? Put everything from \"- trigger:\" under it. Then reload Template entities (step 3). The webhook ID is already in it.")
            }

            Section {
                Toggle("Send to Home Assistant", isOn: $enabled)
                Button {
                    sendNow()
                } label: {
                    HStack {
                        Label("Send now", systemImage: "paperplane")
                        if sending {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(!enabled || sending)
                if lastSent > 0 {
                    LabeledContent("Last sent",
                                   value: Date(timeIntervalSince1970: lastSent).formatted(date: .abbreviated, time: .shortened))
                }
                if let result {
                    Text(result)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if !lastError.isEmpty {
                    Text(lastError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("4. Send")
            } footer: {
                Text("From now on Budget sends after every change, when you open or close the app, and now and then in the background. After the first time, check in Home Assistant (Developer tools → States) that sensor.budget_left_to_spend has an amount: Home Assistant says OK even when something is wrong.")
            }

            Section {
                HStack {
                    Text(webhookID)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("New") {
                        webhookID = HomeAssistant.makeWebhookID()
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                Text("Webhook ID")
            } footer: {
                Text("You don't have to do anything with this: it's already in the configuration you copy. It's the secret code that lets Budget send to your Home Assistant, like a password. Only tap New if someone else got it, and then copy the configuration again.")
            }
        }
        .navigationTitle("Home Assistant")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if webhookID.isEmpty {
                webhookID = HomeAssistant.makeWebhookID()
            }
        }
        .onChange(of: webhookID) { _, value in
            HomeAssistant.webhookID = value
            copied = false
        }
        .onChange(of: enabled) { _, on in
            if on {
                // Saves the generated ID even if it wasn't edited.
                HomeAssistant.webhookID = webhookID
                sendNow()
            }
            HomeAssistant.scheduleBackgroundRefresh()
        }
        .sheet(isPresented: $showingYAML) {
            NavigationStack {
                ScrollView {
                    Text(HomeAssistant.configurationYAML())
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle("Configuration")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingYAML = false }
                    }
                }
            }
        }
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

    private func sendNow() {
        HomeAssistant.webhookID = webhookID
        sending = true
        result = nil
        Task {
            let problem = await HomeAssistant.send(force: true)
            sending = false
            result = problem ?? "Sent."
        }
    }
}
