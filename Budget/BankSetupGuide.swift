import SwiftUI
import SwiftData
import UIKit

// MARK: - Importing the key (shared by the guide and Settings)

enum BankKeyImport {
    struct Result {
        /// Application ID taken from the file name, if the file was named after it.
        let appIDFromFileName: String?
    }

    /// Reads a .pem file, checks the key can be used, and stores it in the keychain.
    /// Enable Banking names the file after the application ID; that ID is saved too.
    static func importKey(from url: URL) throws -> Result {
        let data = try Data(contentsOf: url)
        try? FileManager.default.removeItem(at: url)  // the picker gave us a temporary copy
        guard let pem = String(data: data, encoding: .utf8) else {
            throw BankError.invalidKey(L("the file isn't text. Pick the .pem file Enable Banking downloaded."))
        }
        _ = try PrivateKeyLoader.secKey(fromPEM: pem)  // check it's usable before saving
        try Keychain.save(Data(pem.utf8), account: BankSettings.keychainAccount)

        let fileName = url.deletingPathExtension().lastPathComponent
        if UUID(uuidString: fileName) != nil {
            UserDefaults.standard.set(fileName, forKey: BankSettings.appIDKey)
            return Result(appIDFromFileName: fileName)
        }
        return Result(appIDFromFileName: nil)
    }
}

// MARK: - Checking the key with Enable Banking

enum BankSetupCheck {
    enum Outcome: Equatable {
        case works(bankCount: Int)
        case problem(String)
    }

    /// Asks Enable Banking for the list of Dutch banks: that only works with a matching
    /// application ID and key.
    static func run() async -> Outcome {
        do {
            let client = try EnableBankingClient.fromSettings()
            let banks = try await client.banks(country: "NL")
            return .works(bankCount: banks.count)
        } catch let error as BankError {
            return .problem(explain(error))
        } catch let error as URLError {
            return .problem(L("No connection with Enable Banking (\(error.localizedDescription)). Check your internet and try again."))
        } catch {
            return .problem(error.localizedDescription)
        }
    }

    static func explain(_ error: BankError) -> String {
        switch error {
        case .missingAppID:
            return L("The application ID is missing. Fill it in above: it's the long code shown with your application in the Control Panel (and the name of the .pem file).")
        case .missingKey:
            return L("Import the .pem file first.")
        case .http(let status, _) where status == 401 || status == 403:
            return L("Enable Banking doesn't accept this key. Check that the application ID matches the .pem file, and that the application is in Production and active in the Control Panel.")
        case .http(let status, let body) where status == 404 || status == 422 || status == 400:
            return L("Enable Banking couldn't use this application (\(String(status))). Check the application in the Control Panel. Details: \(body)")
        default:
            return error.localizedDescription
        }
    }
}

// MARK: - The guide

/// Step-by-step setup of a free Enable Banking application, so Budget can read your bank accounts.
struct BankSetupGuideView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BankSettings.appIDKey) private var appID = ""

    @State private var step = 0
    @State private var hasKey = BankSettings.hasPrivateKey
    @State private var importingKey = false
    @State private var pickedKeyURL: URL?
    @State private var importMessage: String?
    @State private var checking = false
    @State private var outcome: BankSetupCheck.Outcome?
    @State private var copied = false

    private static let enableBankingURL = URL(string: "https://enablebanking.com")!
    private let steps = [L("Start"), L("Account"), L("Application"), L("Accounts"), L("Key"), L("Banks")]

    private var redirectURL: String { BankSettings.redirectURL }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ProgressView(value: Double(step + 1), total: Double(steps.count))
                    .padding(.horizontal)
                    .padding(.top, 8)
                Text("Step \(step + 1) of \(steps.count) · \(steps[step])")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)

                List {
                    switch step {
                    case 0: introStep
                    case 1: accountStep
                    case 2: applicationStep
                    case 3: linkAccountsStep
                    case 4: keyStep
                    default: banksStep
                    }
                }
                .animation(.default, value: step)

                navigationButtons
            }
            .navigationTitle("Connect your bank")
            .onChange(of: BankConnectFlow.shared.continueCount) {
                // "Continue" after connecting a bank: the guide is done.
                dismiss()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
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

    // MARK: Steps

    private var introStep: some View {
        Group {
            Section {
                Label("Budget reads your accounts, like ING and Revolut, through Enable Banking. You make your own free Enable Banking application for that. It takes about 10 minutes, all on this iPhone.", systemImage: "building.columns")
                Label("Nobody else sees your bank data: Budget talks to Enable Banking directly from this iPhone, with a key only you have.", systemImage: "lock")
            }
            Section("You need") {
                Label("An e-mail address", systemImage: "envelope")
                Label("The app or login of each bank you want to connect", systemImage: "iphone")
            }
            Section {
                Text("Tip: keep this screen open. Switch to Safari for the steps at Enable Banking and come back here; Budget remembers which step you're at while it stays open.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var accountStep: some View {
        Group {
            Section {
                instruction(1, L("Open Enable Banking with the button below."))
                instruction(2, L("Sign up with your e-mail address and confirm it with the link they send you."))
                instruction(3, L("Sign in and open the Control Panel."))
            }
            Section {
                Link(destination: Self.enableBankingURL) {
                    Label("Open Enable Banking", systemImage: "safari")
                }
            } footer: {
                Text("Enable Banking is a licensed company that connects apps to European banks. A personal application for your own accounts is free.")
            }
        }
    }

    private var applicationStep: some View {
        Group {
            Section {
                instruction(1, L("In the Control Panel, go to Applications and register a new application."))
                instruction(2, L("Environment: choose Production."))
                instruction(3, L("Name: anything, for example \"Budget\"."))
                instruction(4, L("Allowed redirect URL: paste the address below. It must be exactly the same."))
                instruction(5, L("Let Enable Banking generate the private key in the browser. A .pem file is downloaded: it's in the Files app, under Downloads."))
            }
            Section {
                Text(redirectURL)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = redirectURL
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy redirect URL", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
            } header: {
                Text("Redirect URL")
            } footer: {
                Text("After you log in at your bank, Enable Banking sends you to this page, which takes you straight back to Budget.")
            }
            Section {
                Link(destination: Self.enableBankingURL) {
                    Label("Open Enable Banking", systemImage: "safari")
                }
            }
        }
    }

    private var linkAccountsStep: some View {
        Group {
            Section {
                instruction(1, L("In the Control Panel, open your new application."))
                instruction(2, L("Choose to link accounts, pick your bank (Revolut may be under Lithuania) and log in."))
                instruction(3, L("Do this for every bank you want in Budget, for example ING and Revolut."))
            } footer: {
                Text("A free application can only read accounts you've linked here. You'll log in at your bank once more in Budget, in the last step.")
            }
            Section {
                Link(destination: Self.enableBankingURL) {
                    Label("Open Enable Banking", systemImage: "safari")
                }
            }
        }
    }

    private var keyStep: some View {
        Group {
            Section {
                Button {
                    importingKey = true
                } label: {
                    HStack {
                        Label(hasKey ? "Key imported" : "Choose the .pem file", systemImage: "key")
                        Spacer()
                        if hasKey {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                }
                if let importMessage {
                    Text(importMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("The file is in Files → Downloads (or wherever Safari saved it). The key is stored in this iPhone's keychain; you can delete the file afterwards.")
            }

            Section {
                TextField("Application ID", text: $appID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.footnote, design: .monospaced))
            } header: {
                Text("Application ID")
            } footer: {
                Text("Filled in from the file name. If it's empty, copy the ID of your application from the Control Panel.")
            }

            Section {
                Button {
                    runCheck()
                } label: {
                    HStack {
                        Label("Check with Enable Banking", systemImage: "checkmark.shield")
                        Spacer()
                        if checking { ProgressView() }
                    }
                }
                .disabled(checking || !hasKey || appID.trimmingCharacters(in: .whitespaces).isEmpty)

                switch outcome {
                case .works(let count)?:
                    Label("It works. Enable Banking accepts your key (\(count) Dutch banks available).", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .problem(let text)?:
                    Label(text, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                case nil:
                    EmptyView()
                }
            }
        }
    }

    private var banksStep: some View {
        Group {
            Section {
                instruction(1, L("Tap \"Connect a bank\" and choose your bank."))
                instruction(2, L("Log in at your bank in Safari and give permission. You're sent back to Budget."))
                instruction(3, L("Repeat for your other banks."))
            } footer: {
                Text("Access lasts 90–180 days. After that, Budget shows \"Expired, reconnect\" and you log in at your bank again.")
            }
            Section {
                NavigationLink {
                    BankPickerView()
                } label: {
                    Label("Connect a bank", systemImage: "plus")
                }
                .disabled(!isKeyWorking)
            } footer: {
                if !isKeyWorking {
                    Text("Go back one step and check your key first.")
                }
            }
        }
    }

    // MARK: Parts

    private var isKeyWorking: Bool {
        if case .works = outcome { return true }
        return false
    }

    private func instruction(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.accentColor, in: Circle())
            Text(text)
        }
    }

    private var navigationButtons: some View {
        HStack {
            if step > 0 {
                Button("Back") { step -= 1 }
                    .buttonStyle(.bordered)
            }
            Spacer()
            if step < steps.count - 1 {
                Button(step == 0 ? "Start" : "Next") {
                    step += 1
                    if step == 4 && hasKey && outcome == nil {
                        runCheck()
                    }
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .background(.bar)
    }

    // MARK: Actions

    private func importKey(from url: URL) {
        do {
            let result = try BankKeyImport.importKey(from: url)
            hasKey = true
            if let id = result.appIDFromFileName {
                appID = id
                importMessage = L("Key imported. The application ID was filled in from the file name.")
            } else {
                importMessage = L("Key imported. Fill in the application ID below.")
            }
            outcome = nil
            runCheck()
        } catch {
            importMessage = error.localizedDescription
        }
    }

    private func runCheck() {
        guard !checking else { return }
        checking = true
        Task {
            outcome = await BankSetupCheck.run()
            checking = false
        }
    }
}
