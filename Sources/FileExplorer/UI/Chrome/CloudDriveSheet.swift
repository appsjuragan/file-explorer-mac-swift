import SwiftUI

/// Sheet for mounting and managing Google Drive and OneDrive cloud drives.
struct CloudDriveSheet: View {
    @ObservedObject var model: ExplorerModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedProvider: CloudProvider = .googledrive
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var customName = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "icloud.and.arrow.down")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cloud Drive")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Mount Google Drive or OneDrive directly inside File Explorer.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if !model.cloudMounts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Connected Drives")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(model.cloudMounts) { mount in
                                mountRow(mount)
                            }
                        }
                    }
                    .frame(maxHeight: 170)
                }
                Divider()
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Mount New Cloud Drive")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                Picker("Provider", selection: $selectedProvider) {
                    ForEach(CloudProvider.mountableProviders) { provider in
                        Label(provider.displayName, systemImage: provider.symbol).tag(provider)
                    }
                }
                .pickerStyle(.segmented)

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("OAuth Client ID")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField(selectedProvider == .googledrive ? "Google Desktop OAuth Client ID" : "Microsoft Entra App (Client) ID", text: $clientID)
                            .textFieldStyle(.roundedBorder)
                    }
                    if selectedProvider == .googledrive {
                        GridRow {
                            Text("Client Secret")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            SecureField("Optional (if required by your Google OAuth client)", text: $clientSecret)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    GridRow {
                        Text("Drive Name")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField("Optional (defaults to your account email)", text: $customName)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                Text(helperNote)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
            }

            HStack {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if isConnecting {
                    ProgressView().controlSize(.small).padding(.trailing, 4)
                    Text("Waiting for browser sign-in…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Button("Connect & Mount") { connect() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isConnecting || clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task { await loadSavedDefaults() }
        .onChange(of: selectedProvider) { _ in
            errorMessage = nil
            Task { await loadSavedDefaults() }
        }
    }

    private func mountRow(_ mount: CloudMount) -> some View {
        HStack(spacing: 10) {
            Image(systemName: mount.provider.symbol)
                .font(.system(size: 18))
                .foregroundStyle(mount.isMounted ? Color.accentColor : Color.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(mount.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text(mount.isMounted ? "Mounted" : "Unmounted")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            Capsule().fill(mount.isMounted ? Color.green.opacity(0.16) : Color.secondary.opacity(0.15))
                        )
                        .foregroundStyle(mount.isMounted ? Color.green : Color.secondary)
                }
                if !mount.accountEmail.isEmpty {
                    Text(mount.accountEmail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button(mount.isMounted ? "Open" : "Mount") {
                model.openCloudDrive(mount)
                dismiss()
            }
            .controlSize(.small)

            Button(mount.isMounted ? "Unmount" : "Mount") {
                model.toggleCloudMount(mount)
            }
            .controlSize(.small)
            .opacity(mount.isMounted ? 1 : 0)
            .disabled(!mount.isMounted)

            Button {
                model.removeCloudMount(mount)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Disconnect and remove credentials")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    private var helperNote: String {
        switch selectedProvider {
        case .googledrive:
            return "Uses OAuth 2.0 + PKCE with a local loopback redirect (http://127.0.0.1). Create a Desktop App OAuth Client ID in Google Cloud Console with the Google Drive API enabled. Tokens are stored in your macOS Keychain."
        case .onedrive:
            return "Uses OAuth 2.0 + PKCE with a local loopback redirect (http://127.0.0.1). Register a Mobile/Desktop public client in Microsoft Entra ID with Files.ReadWrite.All & User.Read permissions. Tokens are stored in your macOS Keychain."
        default:
            return ""
        }
    }

    private func loadSavedDefaults() async {
        let defaults = await CloudMountService.shared.clientDefaults()
        if selectedProvider == .googledrive {
            clientID = defaults.googleClientID
            clientSecret = defaults.googleClientSecret
        } else if selectedProvider == .onedrive {
            clientID = defaults.oneDriveClientID
            clientSecret = ""
        }
    }

    private func connect() {
        errorMessage = nil
        isConnecting = true
        let provider = selectedProvider
        let cid = clientID
        let csecret = selectedProvider == .googledrive ? clientSecret : nil
        let name = customName
        Task {
            do {
                let mount = try await model.connectCloudDrive(
                    provider: provider,
                    clientID: cid,
                    clientSecret: csecret,
                    customName: name
                )
                isConnecting = false
                model.navigate(to: mount.rootPath)
                dismiss()
            } catch {
                isConnecting = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
