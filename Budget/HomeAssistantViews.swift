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
    @AppStorage(HomeAssistant.localURLKey) private var localURL = ""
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
                Toggle("Send to Home Assistant", isOn: $enabled)
            } footer: {
                Text("Budget sends a summary to Home Assistant after every change, when you open or close the app, and now and then in the background (when iOS allows it). Sent: totals for this period, your budgets per category and your savings goals. Not sent: transactions, shops or bank details.")
            }

            Section {
                TextField("http://homeassistant.local:8123", text: $localURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("https://… (optional)", text: $remoteURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Address")
            } footer: {
                Text("First the address at home, then (optional) the one away from home, such as your Nabu Casa address. Budget tries them in that order. An address away from home must start with https://.")
            }

            Section {
                HStack {
                    TextField("Webhook ID", text: $webhookID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    Button("New") {
                        webhookID = HomeAssistant.makeWebhookID()
                    }
                    .buttonStyle(.borderless)
                }
            } header: {
                Text("Webhook ID")
            } footer: {
                Text("Works like a password: anyone who knows it can send numbers to these sensors. Keep the one made here, or tap New for another one (then copy the configuration again).")
            }

            Section {
                Button {
                    UIPasteboard.general.string = HomeAssistant.configurationYAML()
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy configuration for Home Assistant",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .disabled(webhookID.isEmpty)
                Button {
                    showingYAML = true
                } label: {
                    Label("Show configuration", systemImage: "doc.text")
                }
                .disabled(webhookID.isEmpty)
            } header: {
                Text("Set up Home Assistant")
            } footer: {
                Text("Paste it into configuration.yaml and reload Template entities. You get sensors like sensor.budget_left_to_spend, and three cards for Tessera's Custom card tile: sensor.budget_card_overview, sensor.budget_card_budgets and sensor.budget_card_goals.")
            }

            Section {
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
                .disabled(!enabled || sending || webhookID.isEmpty)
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
            } footer: {
                Text("Home Assistant answers OK even when the webhook ID isn't known, so check the sensors in Home Assistant after the first time.")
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
