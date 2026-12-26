import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Picks a folder in Files (for example in iCloud Drive). The app keeps access to it.
struct FolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                onPick(url)
            }
        }
    }
}

/// Settings → Automatic backup.
struct AutoBackupView: View {
    @Environment(\.modelContext) private var context
    @State private var backup = AutoBackup.shared
    @State private var pickingFolder = false
    @State private var pickedFolder: URL?
    /// A picked folder that already has a backup: restore it or replace it?
    @State private var existing: (url: URL, date: Date)?
    @State private var pendingRestore: BackupFile?
    @State private var pendingRestoreFolder: URL?
    @State private var confirmingTurnOff = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            if backup.isOn {
                statusSection
                actionsSection
            } else {
                Section {
                    Button {
                        pickingFolder = true
                    } label: {
                        Label("Choose a folder", systemImage: "folder.badge.plus")
                    }
                } footer: {
                    Text("Pick a folder in iCloud Drive, for example iCloud Drive itself. Budget makes a \"Budget backup\" folder in it and keeps it up to date: a few seconds after every change, only the part that changed is written.")
                }
            }
        }
        .navigationTitle("Automatic backup")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $pickingFolder, onDismiss: folderPicked) {
            FolderPicker { url in pickedFolder = url }
                .ignoresSafeArea()
        }
        .confirmationDialog("This folder already has a backup",
                            isPresented: Binding(get: { existing != nil }, set: { if !$0 { existing = nil } }),
                            titleVisibility: .visible, presenting: existing) { item in
            Button("Restore that backup") {
                do {
                    pendingRestore = try backup.readBackup(folder: item.url)
                    pendingRestoreFolder = item.url
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            Button("Replace it with this iPhone's data", role: .destructive) {
                backup.use(folder: item.url, backUpNow: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("Made \(item.date.formatted(date: .abbreviated, time: .shortened)). Restore it here, or replace it with the data on this iPhone?")
        }
        .alert("Restore backup?",
               isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
               presenting: pendingRestore) { file in
            Button("Restore", role: .destructive) {
                BackupManager.restore(file, context: context)
                if let folder = pendingRestoreFolder {
                    backup.use(folder: folder, backUpNow: false)
                }
                pendingRestore = nil
                pendingRestoreFolder = nil
            }
            Button("Cancel", role: .cancel) {
                pendingRestore = nil
                pendingRestoreFolder = nil
            }
        } message: { file in
            Text("All current data is replaced with the backup from \(file.createdAt.formatted(date: .abbreviated, time: .shortened)) (\(file.expenses.count) payments).")
        }
        .alert("Turn off automatic backup?", isPresented: $confirmingTurnOff) {
            Button("Turn off", role: .destructive) { backup.turnOff() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The backup that's already in the folder stays there.")
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var statusSection: some View {
        Section {
            LabeledContent("Folder", value: backup.folderDisplayName ?? "?")
            LabeledContent("Last backup") {
                if backup.isBackingUp {
                    ProgressView()
                } else if let last = backup.lastBackup {
                    Text(last, format: .relative(presentation: .named))
                } else {
                    Text("Not yet")
                }
            }
            if let count = backup.lastWrittenCount, backup.lastError == nil {
                LabeledContent("Files updated last time", value: "\(count)")
            }
            if let error = backup.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        } footer: {
            Text("Budget keeps the \"Budget backup\" folder up to date by itself, a few seconds after every change. Only the part that changed is written: your settings, one year of periods or one month of payments. Once a week a full copy goes to Snapshots (the last 4 are kept).")
        }
    }

    private var actionsSection: some View {
        Section {
            Button {
                if let error = backup.backUp(context: context) {
                    errorMessage = error
                }
            } label: {
                Label("Back up now", systemImage: "arrow.clockwise.icloud")
            }
            Button {
                do {
                    pendingRestore = try backup.readBackup()
                } catch {
                    errorMessage = error.localizedDescription
                }
            } label: {
                Label("Restore from this backup", systemImage: "externaldrive.badge.timemachine")
            }
            Button {
                pickingFolder = true
            } label: {
                Label("Choose another folder", systemImage: "folder")
            }
            Button(role: .destructive) {
                confirmingTurnOff = true
            } label: {
                Label("Turn off", systemImage: "xmark.icloud")
            }
        }
    }

    private func folderPicked() {
        guard let url = pickedFolder else { return }
        pickedFolder = nil
        switch backup.check(folder: url) {
        case .empty:
            backup.use(folder: url, backUpNow: true)
            if let error = backup.lastError {
                errorMessage = error
            }
        case .hasBackup(let date):
            existing = (url, date)
        }
    }
}

/// In the setup wizard: start from a backup instead of setting everything up again.
struct RestoreAtSetupButton: View {
    @Environment(\.modelContext) private var context
    @AppStorage(RootView.setupKey) private var didCompleteSetup = false
    @State private var choosing = false
    @State private var pickingFolder = false
    @State private var pickingFile = false
    @State private var pickedURL: URL?
    @State private var pendingRestore: BackupFile?
    @State private var pendingFolder: URL?
    @State private var errorMessage: String?

    var body: some View {
        Button {
            choosing = true
        } label: {
            Label("Restore a backup", systemImage: "externaldrive.badge.timemachine")
        }
        .confirmationDialog("Restore a backup", isPresented: $choosing, titleVisibility: .visible) {
            Button("Automatic backup folder") { pickingFolder = true }
            Button("Backup file (.json)") { pickingFile = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("For the automatic backup, choose the \"Budget backup\" folder or the folder it's in.")
        }
        .sheet(isPresented: $pickingFolder, onDismiss: folderPicked) {
            FolderPicker { url in pickedURL = url }
                .ignoresSafeArea()
        }
        .sheet(isPresented: $pickingFile, onDismiss: filePicked) {
            DocumentPicker(contentTypes: [.json]) { url in pickedURL = url }
                .ignoresSafeArea()
        }
        .alert("Restore backup?",
               isPresented: Binding(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
               presenting: pendingRestore) { file in
            Button("Restore") {
                BackupManager.restore(file, context: context)
                didCompleteSetup = true
                if let folder = pendingFolder {
                    // Keep backing up to the same folder.
                    AutoBackup.shared.use(folder: folder, backUpNow: false)
                }
                pendingRestore = nil
                pendingFolder = nil
            }
            Button("Cancel", role: .cancel) {
                pendingRestore = nil
                pendingFolder = nil
            }
        } message: { file in
            Text("The backup from \(file.createdAt.formatted(date: .abbreviated, time: .shortened)) with \(file.expenses.count) payments.")
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func folderPicked() {
        guard let url = pickedURL else { return }
        pickedURL = nil
        do {
            pendingRestore = try AutoBackup.shared.readBackup(folder: url)
            pendingFolder = url
        } catch {
            errorMessage = L("There's no backup Budget can read in this folder.")
        }
    }

    private func filePicked() {
        guard let url = pickedURL else { return }
        pickedURL = nil
        do {
            let data = try Data(contentsOf: url)
            try? FileManager.default.removeItem(at: url)  // the picker gave us a temporary copy
            pendingRestore = try BackupManager.decode(data)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
