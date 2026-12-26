import Foundation
import OSLog
import SwiftData
import SwiftUI

/// Protects your data around app updates.
///
/// - Before a new version opens the data store for the first time, the store files are copied
///   to Application Support/StoreCopies, so a failed update can never take your data with it.
/// - If the store can't be opened, the app shows `StoreProblemView` instead of crashing.
enum StoreSafety {
    private static let log = Logger(subsystem: "com.anthony.budget", category: "store")
    private static let lastVersionKey = "storeOpenedByVersion"
    private static let keepCopies = 3

    /// Set when the data store couldn't be opened; the app then runs on an empty in-memory store.
    nonisolated(unsafe) static var openError: String?

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    static var copiesFolder: URL {
        URL.applicationSupportDirectory.appending(path: "StoreCopies", directoryHint: .isDirectory)
    }

    /// The SQLite file and its -wal/-shm companions.
    static func storeFiles(of storeURL: URL) -> [URL] {
        let path = storeURL.path(percentEncoded: false)
        return [path, path + "-wal", path + "-shm"].map { URL(filePath: $0) }
    }

    /// Copies the store before this version opens it for the first time.
    static func copyBeforeFirstOpen(storeURL: URL) {
        let defaults = UserDefaults.standard
        let version = appVersion
        guard defaults.string(forKey: lastVersionKey) != version else { return }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: storeURL.path(percentEncoded: false)) else {
            defaults.set(version, forKey: lastVersionKey)  // fresh install, nothing to protect
            return
        }
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let previous = defaults.string(forKey: lastVersionKey) ?? "older version"
        let folder = copiesFolder.appending(path: "\(stamp) before \(version) from \(previous)", directoryHint: .isDirectory)
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in storeFiles(of: storeURL) where fileManager.fileExists(atPath: file.path(percentEncoded: false)) {
                try fileManager.copyItem(at: file, to: folder.appending(path: file.lastPathComponent))
            }
            defaults.set(version, forKey: lastVersionKey)
            removeOldCopies()
            log.info("Copied the data store before version \(version, privacy: .public) opened it")
        } catch {
            // Not fatal: the app still opens, it just tries to make the copy again next time.
            log.error("Could not copy the data store: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Copies, newest first.
    static var copies: [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: copiesFolder, includingPropertiesForKeys: nil)) ?? []
        return items.filter(\.hasDirectoryPath).sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private static func removeOldCopies() {
        for old in copies.dropFirst(keepCopies) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    /// Puts a copy back in place of the current store. Takes effect when the app opens again.
    static func restore(copy folder: URL, storeURL: URL) throws {
        let fileManager = FileManager.default
        for file in storeFiles(of: storeURL) where fileManager.fileExists(atPath: file.path(percentEncoded: false)) {
            try fileManager.removeItem(at: file)
        }
        for file in storeFiles(of: storeURL) {
            let source = folder.appending(path: file.lastPathComponent)
            if fileManager.fileExists(atPath: source.path(percentEncoded: false)) {
                try fileManager.copyItem(at: source, to: file)
            }
        }
    }

    /// Opens the store. On failure the app gets an empty in-memory store and shows what went wrong.
    static func openContainer(schema: Schema, configuration: ModelConfiguration) -> ModelContainer {
        copyBeforeFirstOpen(storeURL: configuration.url)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            log.fault("Could not open the data store: \(String(describing: error), privacy: .public)")
            openError = String(describing: error)
            let memory = ModelConfiguration(isStoredInMemoryOnly: true)
            do {
                return try ModelContainer(for: schema, configurations: [memory])
            } catch {
                fatalError("Could not create even an empty data store: \(error)")
            }
        }
    }
}

/// Shown instead of the app when the data store couldn't be opened. Nothing is deleted.
struct StoreProblemView: View {
    let error: String
    let storeURL: URL

    @State private var shareItems: [URL]?
    @State private var restored = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Budget couldn't open your data", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Text("Nothing has been deleted. Your data is still on this iPhone, and a copy was made before this version opened it.")
                    Text("You can install the previous version again in AltStore (long-press Budget → Previous versions) to get your data back, or save the files below and send them along with this screen.")
                        .foregroundStyle(.secondary)
                }

                Section("What went wrong") {
                    Text(error)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    LabeledContent("Version", value: StoreSafety.appVersion)
                }

                Section {
                    Button {
                        shareItems = StoreSafety.storeFiles(of: storeURL)
                            .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
                    } label: {
                        Label("Save the data files", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text("Save them in Files, so you have them no matter what.")
                }

                if !StoreSafety.copies.isEmpty {
                    Section {
                        ForEach(StoreSafety.copies, id: \.self) { copy in
                            Button(copy.lastPathComponent) {
                                do {
                                    try StoreSafety.restore(copy: copy, storeURL: storeURL)
                                    restored = true
                                    message = L("The copy is back in place. Close Budget completely (swipe it away) and open it again.")
                                } catch {
                                    message = L("The copy couldn't be put back: \(error.localizedDescription)")
                                }
                            }
                            .disabled(restored)
                        }
                    } header: {
                        Text("Copies from before an update")
                    } footer: {
                        Text("Only useful when the data itself is damaged. If this version can't read your data, putting a copy back doesn't help: install the previous version instead.")
                    }
                }
            }
            .navigationTitle("Budget")
            .sheet(item: Binding(get: { shareItems.map { ShareFiles(urls: $0) } }, set: { if $0 == nil { shareItems = nil } })) { files in
                ActivityView(items: files.urls)
            }
            .alert("Data", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
    }

    private struct ShareFiles: Identifiable {
        let id = UUID()
        let urls: [URL]
    }
}
