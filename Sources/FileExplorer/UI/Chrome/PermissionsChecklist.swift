import SwiftUI

/// Every macOS permission the chosen options need, in one list: what it is for, whether it
/// is on, and a button straight to its switch in System Settings.
///
/// macOS grants permissions one by one and only by the user's own hand. This list makes
/// that a single pass: "Request All" brings up each system prompt and opens System Settings
/// where a switch is still off, and each row ticks itself as soon as its switch is on.
struct PermissionsChecklist: View {
    let permissions: [SystemPermission]
    /// Request everything as soon as the list appears (right after first setup).
    let requestsOnAppear: Bool

    @State private var statuses: [SystemPermission: SystemPermission.Status] = [:]
    @State private var isRequesting = false

    /// Only while the list is on screen: switches flipped in System Settings show up here
    /// without the user coming back first.
    private let refreshTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(permissions) { permission in row(permission) }
            HStack {
                Button("Request All") { requestAll() }
                    .disabled(isRequesting || allGranted)
                Button("Open Privacy & Security") { SystemPermissions.openPrivacySettings() }
                Spacer()
                if allGranted {
                    Label("All set", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12)).foregroundStyle(.green)
                }
            }
            .padding(.top, 4)
        }
        .task {
            await refresh()
            if requestsOnAppear && !allGranted { requestAll() }
        }
        .onReceive(refreshTimer) { _ in Task { @MainActor in await refresh() } }
    }

    private var allGranted: Bool {
        !permissions.isEmpty && permissions.allSatisfy { statuses[$0] == .granted }
    }

    private func row(_ permission: SystemPermission) -> some View {
        let status = statuses[permission] ?? .unknown
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol(for: status))
                .foregroundStyle(color(for: status))
                .font(.system(size: 15))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(permission.title).font(.system(size: 13, weight: .medium))
                Text(permission.purpose).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if status != .granted {
                Button("Open") { open(permission) }.controlSize(.small)
            }
        }
    }

    private func symbol(for status: SystemPermission.Status) -> String {
        switch status {
        case .granted: return "checkmark.circle.fill"
        case .notGranted: return "circle"
        case .unknown: return "questionmark.circle"
        }
    }

    private func color(for status: SystemPermission.Status) -> Color {
        status == .granted ? .green : .secondary
    }

    private func open(_ permission: SystemPermission) {
        Task { @MainActor in
            await SystemPermissions.request(permission)
            if await SystemPermissions.status(of: permission) != .granted {
                SystemPermissions.openSettings(for: permission)
            }
            await refresh()
        }
    }

    private func requestAll() {
        guard !isRequesting else { return }
        isRequesting = true
        Task { @MainActor in
            await SystemPermissions.requestAll(permissions)
            await refresh()
            isRequesting = false
        }
    }

    private func refresh() async {
        var current: [SystemPermission: SystemPermission.Status] = [:]
        for permission in permissions { current[permission] = await SystemPermissions.status(of: permission) }
        if current != statuses { statuses = current }
    }
}
