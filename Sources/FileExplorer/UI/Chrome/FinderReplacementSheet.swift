import SwiftUI

/// First-run panel (also under File Explorer > Replace Finder…): choose how far this app
/// takes over from Finder. Nothing changes until "Apply"; every choice can be undone here.
struct FinderReplacementSheet: View {
    @ObservedObject var model: ExplorerModel

    @State private var useAsFileManager = true
    @State private var startAtLogin = true
    @State private var quitFinder = false
    @State private var buildIndex = true
    @State private var problems: [String] = []
    @State private var isApplying = false

    private var isFirstRun: Bool { !model.prefs.value.setupShown }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Make File Explorer your file manager")
                .font(.system(size: 17, weight: .semibold))
            Text("Choose what File Explorer takes over from Finder. You can change this any time under File Explorer › Replace Finder…")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            option(
                isOn: $useAsFileManager, isEnabled: FinderReplacement.isAvailable,
                title: "Use File Explorer instead of Finder",
                detail: "“Show in Finder” in other apps and folders you open come here. Apps pick this up when they next start; log out and in to apply it everywhere.")
            option(
                isOn: $startAtLogin, isEnabled: FinderReplacement.isAvailable,
                title: "Start at login and stay ready in the background",
                detail: "File Explorer starts hidden when you log in and keeps running after its last window closes, so windows open instantly.")
            option(
                isOn: $buildIndex, isEnabled: true,
                title: "Index my home folder for instant search",
                detail: "File names are kept in memory only (about 30 MB per million items) and refreshed when you search. macOS may ask for access to Documents, Desktop and Downloads.")
            option(
                isOn: $quitFinder, isEnabled: FinderReplacement.isAvailable,
                title: "Quit Finder while File Explorer is running",
                detail: "Desktop icons are drawn by Finder and disappear with it. Finder comes back when File Explorer quits, or when you click its Dock icon.")

            if !FinderReplacement.isAvailable {
                note("System integration needs the built app (File Explorer.app); it is not available when running with “swift run”.")
            }
            ForEach(problems, id: \.self) { note($0) }

            HStack {
                Spacer()
                Button(isFirstRun ? "Not Now" : "Cancel") { model.declineSetup() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isApplying)
            }
        }
        .padding(22)
        .frame(width: 500)
        .onAppear(perform: loadCurrentChoices)
    }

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

    /// The first run shows the recommended setup; later visits show what is in effect.
    private func loadCurrentChoices() {
        guard !isFirstRun else {
            useAsFileManager = FinderReplacement.isAvailable
            startAtLogin = FinderReplacement.isAvailable
            return
        }
        let prefs = model.prefs.value
        useAsFileManager = FinderReplacement.isDefaultFileViewer
        startAtLogin = FinderReplacement.isAvailable && FinderReplacement.launchesAtLogin
        quitFinder = prefs.quitFinderWhileRunning
        buildIndex = prefs.indexingEnabled
    }

    private func apply() {
        isApplying = true
        problems = []
        Task { @MainActor in
            var messages: [String] = []
            if FinderReplacement.isAvailable {
                if useAsFileManager != FinderReplacement.isDefaultFileViewer,
                   let message = await FinderReplacement.setDefaultFileViewer(useAsFileManager) {
                    messages.append(message)
                }
                if let message = FinderReplacement.setLaunchAtLogin(startAtLogin) { messages.append(message) }
            }
            model.applyServiceSettings(
                keepRunningInBackground: startAtLogin && FinderReplacement.isAvailable,
                quitFinderWhileRunning: quitFinder && FinderReplacement.isAvailable,
                indexingEnabled: buildIndex)
            isApplying = false
            // Stay open when macOS refused something, so the reason can be read.
            if messages.isEmpty { model.isSetupPresented = false } else { problems = messages }
        }
    }
}
