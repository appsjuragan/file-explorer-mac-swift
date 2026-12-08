import SwiftUI

/// "Replace or Skip Files" — shown when a copy/move would overwrite existing names.
struct ConflictSheet: View {
    @ObservedObject var model: ExplorerModel
    let transfer: PendingTransfer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(transfer.conflicts.count) item\(transfer.conflicts.count == 1 ? "" : "s") already exist\(transfer.conflicts.count == 1 ? "s" : "") in the destination")
                .font(.system(size: 14, weight: .semibold))
            Text(Formatting.abbreviatingHome(transfer.destination, home: model.homeDir))
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(transfer.conflicts.prefix(6), id: \.self) { Text($0).font(.system(size: 12)).lineLimit(1) }
                if transfer.conflicts.count > 6 {
                    Text("and \(transfer.conflicts.count - 6) more…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Text("Replaced items are moved to the Trash, so they can be recovered.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { model.resolveConflict(nil) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Skip") { model.resolveConflict(.skip) }
                Button("Keep both") { model.resolveConflict(.keepBoth) }
                Button("Replace") { model.resolveConflict(.replace) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Asks for the password of an encrypted archive. The text lives in this view's state only
/// until it is handed to the model; it is not echoed, logged or saved.
struct ArchivePasswordSheet: View {
    @ObservedObject var model: ExplorerModel
    let request: ArchivePasswordRequest

    @State private var password = ""
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill").font(.system(size: 26)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Password required").font(.system(size: 14, weight: .semibold))
                    Text(request.archiveName).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit(submit)
            if request.isRetry {
                Label("That password didn't work. Try again.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(.red)
            }
            Text("The password is used to read this archive and is not saved.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { model.cancelArchivePassword() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Unlock", action: submit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { isFieldFocused = true }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        let entered = password
        password = ""
        model.submitArchivePassword(entered)
    }
}

/// Properties dialog (⌘I).
struct PropertiesSheet: View {
    @ObservedObject var model: ExplorerModel
    let path: String
    @Environment(\.dismiss) private var dismiss

    @State private var info: PropertyInfo?
    @State private var folderSize: FolderSize?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let info {
                HStack(spacing: 12) {
                    Image(nsImage: IconProvider.shared.icon(for: item(info))).resizable().frame(width: 40, height: 40)
                    Text(info.name).font(.system(size: 14, weight: .semibold)).lineLimit(2).textSelection(.enabled)
                }
                Divider()
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                    row("Type", info.typeLabel)
                    row("Location", info.parent)
                    row("Size", sizeText(info))
                    row("Created", Formatting.dateTime(info.created))
                    row("Modified", Formatting.dateTime(info.modified))
                    row("Accessed", Formatting.dateTime(info.accessed))
                    row("Permissions", info.mode)
                    if let target = info.symlinkTarget { row("Links to", target) }
                }
            } else if failed {
                Text("Properties are not available for this item.").foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .task {
            info = await model.loadProperties(path)
            failed = info == nil
            if let info, info.isDirectory { folderSize = await model.loadFolderSize(path) }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).font(.system(size: 12)).textSelection(.enabled).lineLimit(3)
        }
    }

    private func sizeText(_ info: PropertyInfo) -> String {
        if !info.isDirectory { return "\(Formatting.bytes(info.size)) (\(Formatting.grouped(info.size)) bytes)" }
        guard let folderSize else { return "Calculating…" }
        let contents = "\(Formatting.grouped(Int64(folderSize.files))) files, \(Formatting.grouped(Int64(folderSize.folders))) folders"
        return "\(Formatting.bytes(folderSize.size))\(folderSize.complete ? "" : "+") — \(contents)"
    }

    private func item(_ info: PropertyInfo) -> FileItem {
        model.item(at: info.path) ?? FileItem(
            name: info.name, path: info.path, isDirectory: info.isDirectory, isSymbolicLink: info.isSymbolicLink,
            size: info.size, modified: info.modified, created: info.created,
            ext: (info.name as NSString).pathExtension.lowercased(), isHidden: false, kind: info.kind)
    }
}

/// "Compress Items" dialog — select format (zip, tar.gz, 7z) and compression level (low, medium, compact, maximum).
struct CompressionDialog: View {
    @ObservedObject var model: ExplorerModel
    let pending: PendingCompression
    @Environment(\.dismiss) private var dismiss

    @State private var archiveName: String
    @State private var selectedFormat: ArchiveFormat
    @State private var selectedLevel: CompressionLevel
    @FocusState private var isNameFocused: Bool

    init(model: ExplorerModel, pending: PendingCompression) {
        self.model = model
        self.pending = pending
        _archiveName = State(initialValue: pending.baseName)
        _selectedFormat = State(initialValue: pending.format)
        _selectedLevel = State(initialValue: pending.level)
    }

    private var fullFilename: String {
        var base = archiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "Archive" }
        for ext in [".tar.gz", ".tgz", ".zip", ".7z", ".tar"] {
            if base.lowercased().hasSuffix(ext) {
                base = String(base.dropLast(ext.count))
                break
            }
        }
        if base.isEmpty { base = "Archive" }
        return base + selectedFormat.extensionName
    }

    private var levelDescription: String {
        switch selectedLevel {
        case .low: return "Fastest speed, larger file size"
        case .medium: return "Balanced speed and compression (recommended)"
        case .compact: return "Higher compression ratio, slower speed"
        case .maximum: return "Smallest file size, maximum compression"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compress Items")
                        .font(.system(size: 14, weight: .semibold))
                    Text("\(pending.sources.count) item\(pending.sources.count == 1 ? "" : "s") selected • \(Formatting.abbreviatingHome(pending.destination, home: model.homeDir))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Archive name")
                    .font(.system(size: 12, weight: .medium))
                HStack(spacing: 6) {
                    TextField("Archive Name", text: $archiveName)
                        .textFieldStyle(.roundedBorder)
                        .focused($isNameFocused)
                    Text(selectedFormat.extensionName)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .cornerRadius(4)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Format")
                    .font(.system(size: 12, weight: .medium))
                Picker("Format", selection: $selectedFormat) {
                    ForEach(ArchiveFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Compression level")
                    .font(.system(size: 12, weight: .medium))
                Picker("Compression Level", selection: $selectedLevel) {
                    ForEach(CompressionLevel.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.segmented)

                Text(levelDescription)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Button("Cancel") {
                    model.pendingCompression = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Compress") {
                    let name = fullFilename
                    let format = selectedFormat
                    let level = selectedLevel
                    model.pendingCompression = nil
                    dismiss()
                    model.startCompression(
                        sources: pending.sources,
                        destination: pending.destination,
                        name: name,
                        format: format,
                        level: level
                    )
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            isNameFocused = true
        }
    }
}

/// Donate & Supporter key activation sheet. Keys are validated exclusively via the secured
/// backend key-exchange service (`DonationService`).
struct DonateSheet: View {
    @ObservedObject var model: ExplorerModel
    @Environment(\.dismiss) private var dismiss

    @State private var keyInput = ""
    @State private var isBusy = false
    @State private var statusMessage: String?
    @State private var isError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: model.isDonationSupporter ? "checkmark.seal.fill" : "heart.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(model.isDonationSupporter ? Color.green : Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.isDonationSupporter ? "Supporter License Active" : "Support File Explorer")
                        .font(.system(size: 15, weight: .semibold))
                    Text(model.isDonationSupporter
                         ? "Donate reminders are removed on this Mac."
                         : "Donate a small amount to receive a supporter key and remove reminders across File Explorer.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            if model.isDonationSupporter, let license = model.storedDonationLicense {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("Key").font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(license.entitlement.keyId).font(.system(size: 12, design: .monospaced))
                    }
                    GridRow {
                        Text("Tier").font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(license.entitlement.tier.capitalized).font(.system(size: 12))
                    }
                    GridRow {
                        Text("Activated").font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(Formatting.dateTime(TimeInterval(license.entitlement.issuedAt))).font(.system(size: 12))
                    }
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(isError ? Color.red : Color.green)
                }

                HStack {
                    Button("Deactivate on this Mac") { deactivate() }
                        .disabled(isBusy)
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Donate to receive a supporter key")
                        .font(.system(size: 12, weight: .medium))
                    HStack {
                        Button {
                            model.openDonateCheckout()
                        } label: {
                            Label("Open Donation Checkout…", systemImage: "heart")
                        }
                        if let url = model.donationCheckoutURL {
                            Text(url.absoluteString)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("2. Enter your key (validated over secured key exchange)")
                        .font(.system(size: 12, weight: .medium))
                    TextField("FE-DONATE-XXXX-XXXX-XXXX-XXXX", text: $keyInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, design: .monospaced))
                        .disabled(isBusy)
                        .onSubmit { activate() }
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(isError ? Color.red : Color.green)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Button("Not Now") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    if isBusy {
                        ProgressView().controlSize(.small).padding(.trailing, 4)
                    }
                    Button("Activate Key") { activate() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isBusy || keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 450)
    }

    private func activate() {
        let entered = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty, !isBusy else { return }
        isBusy = true
        isError = false
        statusMessage = "Exchanging keys and verifying with server…"
        Task { @MainActor in
            do {
                let result = try await model.activateDonationKey(entered)
                isBusy = false
                isError = !result.valid
                statusMessage = result.message
            } catch {
                isBusy = false
                isError = true
                statusMessage = error.localizedDescription
            }
        }
    }

    private func deactivate() {
        guard !isBusy else { return }
        isBusy = true
        isError = false
        statusMessage = "Deactivating via server…"
        Task { @MainActor in
            do {
                statusMessage = try await model.deactivateDonationKey()
                isBusy = false
            } catch {
                isBusy = false
                isError = true
                statusMessage = error.localizedDescription
            }
        }
    }
}
