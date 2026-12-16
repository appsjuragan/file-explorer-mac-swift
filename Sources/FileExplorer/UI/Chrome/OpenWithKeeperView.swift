import SwiftUI
import UniformTypeIdentifiers

/// Sheet for managing per-extension default applications and the OpenWith Keeper guard service.
struct OpenWithKeeperSheet: View {
    @ObservedObject var model: ExplorerModel
    @ObservedObject private var keeper = OpenWithKeeperService.shared
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var isAddingExtension = false

    private var visibleRules: [AssociationRule] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return keeper.rules }
        return keeper.rules.filter {
            $0.fileExtension.contains(query)
                || ($0.contentType?.localizedDescription?.lowercased().contains(query) ?? false)
        }
    }

    private var errorIsPresented: Binding<Bool> {
        Binding(
            get: { keeper.errorMessage != nil },
            set: { if !$0 { keeper.errorMessage = nil } }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            rulesBody
            Divider()
            footerBar
        }
        .frame(width: 620, height: 460)
        .sheet(isPresented: $isAddingExtension) {
            AddExtensionSheet(keeper: keeper)
        }
        .alert("OpenWith Keeper", isPresented: errorIsPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(keeper.errorMessage ?? "")
        }
        .onAppear { keeper.refreshFromSystem() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            keeper.refreshFromSystem()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: keeper.isEnabled ? "lock.shield.fill" : "lock.shield")
                .font(.system(size: 22))
                .foregroundStyle(keeper.isEnabled ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("OpenWith Keeper")
                    .font(.system(size: 16, weight: .semibold))
                Text("Lock default applications per file extension and restore them if another app takes over.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                isAddingExtension = true
            } label: {
                Label("Add File Type", systemImage: "plus")
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var rulesBody: some View {
        if keeper.rules.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "app.badge.checkmark")
                    .font(.system(size: 40))
                    .foregroundStyle(.secondary)
                Text("No File Types Yet")
                    .font(.title3.weight(.semibold))
                Text("Add a file extension, pick the application that opens it, and turn on Keep.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Add File Type…") { isAddingExtension = true }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search extensions", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                Divider()

                List(visibleRules) { rule in
                    OpenWithRuleRow(keeper: keeper, rule: rule)
                        .contextMenu {
                            Button("Restore Default Now") {
                                Task {
                                    if let app = keeper.appChoice(forBundleID: rule.appBundleID) {
                                        _ = await keeper.assign(app, toExtension: rule.fileExtension)
                                    }
                                }
                            }
                            .disabled(rule.appBundleID == nil)
                            Divider()
                            Button("Remove from List") { keeper.remove(rule) }
                        }
                }
                .listStyle(.inset)
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: keeper.isEnabled ? "checkmark.shield.fill" : "pause.circle")
                .foregroundStyle(keeper.isEnabled ? Color.accentColor : Color.secondary)
            Text(statusText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            Toggle("OpenWith Keeper Service", isOn: serviceBinding)
                .toggleStyle(.switch)
                .controlSize(.small)
                .fixedSize()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var statusText: String {
        guard keeper.isEnabled else {
            return "Service is off. Turn it on here or from the File Explorer menu to protect locked defaults."
        }
        let lockedCount = keeper.rules.filter(\.isLocked).count
        let background = model.prefs.value.keepRunningInBackground
        if lockedCount == 0 {
            return "Service is watching Launch Services (no locked file types yet)."
        }
        return background
            ? "Watching \(lockedCount) locked type\(lockedCount == 1 ? "" : "s") continuously (including when windows close)."
            : "Watching \(lockedCount) locked type\(lockedCount == 1 ? "" : "s") while File Explorer is open."
    }

    private var serviceBinding: Binding<Bool> {
        Binding(
            get: { keeper.isEnabled },
            set: { keeper.setEnabled($0) }
        )
    }
}

private struct OpenWithRuleRow: View {
    @ObservedObject var keeper: OpenWithKeeperService
    let rule: AssociationRule
    @State private var suggestedApps: [AppChoice] = []

    private var isLockedBinding: Binding<Bool> {
        Binding(
            get: { rule.isLocked },
            set: { keeper.setLocked($0, for: rule) }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(".\(rule.fileExtension)")
                    .font(.headline)
                Text(rule.contentType?.localizedDescription ?? "Unknown type")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            AppPickerMenu(
                keeper: keeper,
                current: keeper.appChoice(forBundleID: rule.appBundleID),
                suggestedApps: suggestedApps
            ) { app in
                Task { _ = await keeper.assign(app, toExtension: rule.fileExtension) }
            }
            .frame(width: 210)

            HStack(spacing: 6) {
                Label {
                    Text("Keep")
                        .foregroundStyle(rule.appBundleID == nil ? .tertiary : .primary)
                } icon: {
                    Image(systemName: rule.isLocked ? "lock.fill" : "lock.open")
                        .foregroundStyle(rule.appBundleID == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor))
                }
                Toggle("Keep", isOn: isLockedBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(rule.appBundleID == nil)
            }
            .fixedSize()
            .help("Keep this app as the default, even if another app tries to take over")
        }
        .padding(.vertical, 4)
        .onAppear { suggestedApps = keeper.suggestedApps(forExtension: rule.fileExtension) }
        .onChange(of: rule.fileExtension) { newExt in
            suggestedApps = keeper.suggestedApps(forExtension: newExt)
        }
    }
}

/// Pop-up menu of candidate applications plus "Other…" for any installed app.
struct AppPickerMenu: View {
    @ObservedObject var keeper: OpenWithKeeperService
    let current: AppChoice?
    let suggestedApps: [AppChoice]
    let onSelect: (AppChoice) -> Void

    var body: some View {
        Menu {
            ForEach(suggestedApps) { app in
                Button {
                    onSelect(app)
                } label: {
                    Label {
                        Text(app.name)
                    } icon: {
                        Image(nsImage: app.icon)
                    }
                }
            }
            if !suggestedApps.isEmpty { Divider() }
            Button("Other…") {
                if let app = keeper.chooseAnyApp() {
                    onSelect(app)
                }
            }
        } label: {
            Group {
                if let current {
                    Label {
                        Text(current.name)
                    } icon: {
                        Image(nsImage: current.icon)
                    }
                } else {
                    Text("Choose App")
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Sheet opened via "Always Open With…" for setting & optionally locking a file's extension default.
struct PermanentOpenWithSheet: View {
    @ObservedObject var model: ExplorerModel
    @ObservedObject private var keeper = OpenWithKeeperService.shared
    @Environment(\.dismiss) private var dismiss

    let request: OpenWithRequest

    @State private var suggestedApps: [AppChoice] = []
    @State private var selectedApp: AppChoice?
    @State private var keepIt = true
    @State private var openAfterApplying = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Always open .\(request.fileExtension) files with:")
                .font(.headline)

            AppPickerMenu(
                keeper: keeper,
                current: selectedApp,
                suggestedApps: suggestedApps
            ) { selectedApp = $0 }
            .frame(width: 320)

            Toggle("Keep it this way if another app tries to take over", isOn: $keepIt)

            if keepIt && !keeper.isEnabled {
                Text("Tip: Turn on “OpenWith Keeper Service” in the File Explorer menu to actively guard kept defaults.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if request.fileURL != nil {
                Toggle("Open selected file now", isOn: $openAfterApplying)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Always Open With") {
                    guard let selectedApp else { return }
                    let targetURL = request.fileURL
                    let shouldOpen = openAfterApplying
                    let ext = request.fileExtension
                    let keep = keepIt
                    dismiss()
                    Task {
                        if let error = await keeper.assign(selectedApp, toExtension: ext, keep: keep) {
                            model.flash(error)
                            return
                        }
                        if shouldOpen, let targetURL {
                            if let openError = await SystemActions.openWithApplication(targetURL.path, appURL: selectedApp.url) {
                                model.flash(openError)
                            }
                        } else {
                            model.flash("Default app for .\(ext) set to \(selectedApp.name).")
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedApp == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            suggestedApps = keeper.suggestedApps(forExtension: request.fileExtension)
            let ruleBundleID = keeper.rules.first { $0.fileExtension == request.fileExtension }?.appBundleID
            let systemBundleID = UTType(filenameExtension: request.fileExtension)
                .flatMap { LaunchServicesClient.currentDefaultBundleID(for: $0) }
            selectedApp = keeper.appChoice(forBundleID: ruleBundleID ?? systemBundleID)
        }
    }
}

private struct AddExtensionSheet: View {
    @ObservedObject var keeper: OpenWithKeeperService
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add File Type").font(.headline)
            TextField("File extension, for example pdf or md", text: $input)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .onSubmit(add)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(AssociationRule.normalizedExtension(from: input) == nil)
            }
        }
        .padding(20)
    }

    private func add() {
        keeper.addRule(forExtension: input)
        dismiss()
    }
}
