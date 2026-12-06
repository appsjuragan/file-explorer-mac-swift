import SwiftUI

/// First-run panel (also under File Explorer > Replace Finder…): choose how far this app
/// takes over from Finder. Nothing changes until "Apply"; every choice can be undone here,
/// and the menu bar switch suspends all of them at once whenever Finder is wanted back.
///
/// Two pages: the choices, then the macOS permissions those choices need, with every system
/// prompt and the right page of System Settings brought up in one go.
struct FinderReplacementSheet: View {
    @ObservedObject var model: ExplorerModel

    private enum Page { case options, permissions }

    @State private var page = Page.options
    @State private var useAsFileManager = true
    @State private var startAtLogin = true
    @State private var showDialogCompanion = true
    @State private var redirectFinderWindows = true
    @State private var quitFinder = false
    @State private var buildIndex = true
    @State private var problems: [String] = []
    @State private var isApplying = false
    /// The permissions page was reached by applying, so the prompts come up by themselves.
    @State private var requestsPermissionsOnAppear = false

    private var isFirstRun: Bool { !model.prefs.value.setupShown }
    private var isAvailable: Bool { FinderReplacement.isAvailable }

    /// The mini browser and the Finder window takeover only work while the app is running.
    private var chosenOptions: TakeoverOptions {
        TakeoverOptions(routesFileViewerRequests: useAsFileManager && isAvailable,
                        showsDialogCompanion: showDialogCompanion && startAtLogin && isAvailable,
                        redirectsFinderWindows: redirectFinderWindows && startAtLogin && isAvailable,
                        quitsFinderWhileRunning: quitFinder && isAvailable)
    }

    private var neededPermissions: [SystemPermission] {
        SystemPermissions.relevant(to: chosenOptions, startsAtLogin: startAtLogin && isAvailable)
    }

    var body: some View {
        // One container, so the choices are loaded once and not again on every page change.
        VStack(spacing: 0) {
            switch page {
            case .options: optionsPage
            case .permissions: permissionsPage
            }
        }
        .padding(22)
        .frame(width: 520)
        .onAppear(perform: loadCurrentChoices)
    }

    // MARK: - Page 1: choices

    private var optionsPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Make File Explorer your file manager")
                .font(.system(size: 17, weight: .semibold))
            Text("Choose what File Explorer takes over from Finder. The folder icon in the menu bar switches back to Finder, and to File Explorer again, at any time.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Grouped: a view builder takes at most ten views on older SDKs.
            Group {
                option(
                    isOn: $useAsFileManager, isEnabled: isAvailable,
                    title: "Use File Explorer instead of Finder",
                    detail: "“Show in Finder” in other apps and folders you open come here. Apps pick this up when they next start; log out and in to apply it everywhere.")
                option(
                    isOn: $startAtLogin, isEnabled: isAvailable,
                    title: "Start at login and stay ready in the background",
                    detail: "File Explorer starts hidden when you log in and keeps running after its last window closes, so windows open instantly.")
                option(
                    isOn: $showDialogCompanion, isEnabled: isAvailable && startAtLogin,
                    title: "Show a mini browser beside Open and Save dialogs",
                    detail: "In any app, a small File Explorer window stands next to the dialog. Pick a folder or file there and the dialog goes to it. Needs the Accessibility permission and “stay ready in the background”.")
                option(
                    isOn: $redirectFinderWindows, isEnabled: isAvailable && startAtLogin,
                    title: "Bring folders that Finder opens into File Explorer",
                    detail: "Covers apps that talk to Finder directly, folders opened from the Dock or the desktop, and the Finder icon in the Dock. Needs permission to control Finder and “stay ready in the background”.")
                option(
                    isOn: $buildIndex, isEnabled: true,
                    title: "Index my home folder for instant search",
                    detail: "File names are kept in memory only (about 30 MB per million items) and refreshed when you search. macOS may ask for access to Documents, Desktop and Downloads.")
                option(
                    isOn: $quitFinder, isEnabled: isAvailable,
                    title: "Quit Finder while File Explorer is running",
                    detail: "Desktop icons are drawn by Finder and disappear with it. Finder comes back when File Explorer quits, when you switch back to Finder, or when you click its Dock icon.")
            }

            if !isAvailable {
                note("System integration needs the built app (File Explorer.app); it is not available when running with “swift run”.")
            }
            ForEach(problems, id: \.self) { note($0) }

            HStack {
                if !isFirstRun {
                    Button("Permissions…") {
                        requestsPermissionsOnAppear = false
                        page = .permissions
                    }
                }
                Spacer()
                Button(isFirstRun ? "Not Now" : "Cancel") { model.declineSetup() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isApplying)
            }
        }
    }

    // MARK: - Page 2: permissions

    private var permissionsPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Allow File Explorer in System Settings")
                .font(.system(size: 17, weight: .semibold))
            Text("macOS asks for each permission separately and only you can switch them on. Everything File Explorer needs for your choices is listed here; each line ticks itself once its switch is on.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            PermissionsChecklist(permissions: neededPermissions, requestsOnAppear: requestsPermissionsOnAppear)

            ForEach(problems, id: \.self) { note($0) }

            HStack {
                Button("Back") { page = .options }
                Spacer()
                Button("Done") { model.isSetupPresented = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - Pieces

    private func option(isOn: Binding<Bool>, isEnabled: Bool, title: String, detail: String) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(!isEnabled)
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.system(size: 11)).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Loading and applying

    /// The first run shows the recommended setup; later visits show what is chosen now
    /// (also while switched back to Finder, when the choices are suspended, not gone).
    private func loadCurrentChoices() {
        guard !isFirstRun else {
            useAsFileManager = isAvailable
            startAtLogin = isAvailable
            showDialogCompanion = isAvailable
            redirectFinderWindows = isAvailable
            return
        }
        let prefs = model.prefs.value
        let options = prefs.takeoverOptions
        useAsFileManager = options.routesFileViewerRequests || FinderReplacement.isDefaultFileViewer
        startAtLogin = isAvailable && FinderReplacement.launchesAtLogin
        showDialogCompanion = options.showsDialogCompanion
        redirectFinderWindows = options.redirectsFinderWindows
        quitFinder = options.quitsFinderWhileRunning
        buildIndex = prefs.indexingEnabled
    }

    private func apply() {
        isApplying = true
        problems = []
        let wasFirstRun = isFirstRun
        Task { @MainActor in
            var messages: [String] = []
            if isAvailable, let message = FinderReplacement.setLaunchAtLogin(startAtLogin) { messages.append(message) }
            model.applyServiceSettings(keepRunningInBackground: startAtLogin && isAvailable, indexingEnabled: buildIndex)
            messages += await FinderTakeover.shared.apply(chosenOptions)
            let missing = await SystemPermissions.missing(among: neededPermissions)
            isApplying = false
            problems = messages
            // Straight on to the permissions, with every prompt brought up at once: always
            // after the first setup, later only when a choice still lacks its permission.
            if isAvailable && (wasFirstRun ? !missing.isEmpty : missing.contains(where: { !$0.isOptional })) {
                requestsPermissionsOnAppear = true
                page = .permissions
            } else if messages.isEmpty {
                model.isSetupPresented = false
            }
        }
    }
}
