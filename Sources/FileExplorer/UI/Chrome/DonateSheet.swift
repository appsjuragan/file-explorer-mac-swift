import CoreImage.CIFilterBuiltins
import SwiftUI

/// Donate & Supporter key activation sheet supporting backend QRIS checkout,
/// Email + PIN key recall, and manual supporter key activation via secured key exchange.
struct DonateSheet: View {
    @ObservedObject var model: ExplorerModel
    @Environment(\.dismiss) private var dismiss

    private enum SheetTab: String, CaseIterable, Identifiable {
        case qris = "QRIS"
        case recall = "Recall Key"
        case enterKey = "Enter Key"
        var id: String { rawValue }
    }

    @State private var tab: SheetTab = .qris
    @State private var isBusy = false
    @State private var statusMessage: String?
    @State private var isError = false

    // QRIS state
    @State private var amountIdrText = "25000"
    @State private var emailInput = ""
    @State private var pinInput = ""
    @State private var qrisSession: QrisDonationSession?
    @State private var qrisPollTask: Task<Void, Never>?
    @State private var justIssuedKey: String?

    // Recall state
    @State private var recallEmail = ""
    @State private var recallPin = ""
    @State private var recalledKeys: [RecalledDonationKey] = []

    // Manual key state
    @State private var keyInput = ""

    private static let presetAmounts = [15_000, 25_000, 50_000]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()

            if model.isDonationSupporter, let license = model.storedDonationLicense {
                activeSupporterView(license: license)
            } else {
                Picker("Donation Method", selection: $tab) {
                    ForEach(SheetTab.allCases) { t in
                        Text(t.rawValue).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: tab) { _ in
                    statusMessage = nil
                    isError = false
                }

                switch tab {
                case .qris: qrisTab
                case .recall: recallTab
                case .enterKey: enterKeyTab
                }
            }
        }
        .padding(20)
        .frame(width: 470)
        .onDisappear { qrisPollTask?.cancel() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: model.isDonationSupporter ? "checkmark.seal.fill" : "heart.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(model.isDonationSupporter ? Color.green : Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.isDonationSupporter ? "Supporter License Active" : "Support File Explorer")
                    .font(.system(size: 15, weight: .semibold))
                Text(model.isDonationSupporter
                     ? "Donate reminders are removed on this Mac."
                     : "Donate via QRIS to get your supporter key right after payment, or recall an existing key with Email & PIN.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Active Supporter

    private func activeSupporterView(license: StoredDonationLicense) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let justIssuedKey {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Your Supporter Key (save or recall later via Email + PIN):")
                        .font(.system(size: 12, weight: .medium))
                    HStack {
                        Text(justIssuedKey)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button("Copy") {
                            SystemActions.copyText(justIssuedKey)
                            statusMessage = "Copied key to clipboard."
                            isError = false
                        }
                    }
                    .padding(10)
                    .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }
            }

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

            statusLine

            HStack {
                Button("Deactivate on this Mac") { deactivate() }
                    .disabled(isBusy)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - QRIS Tab

    @ViewBuilder
    private var qrisTab: some View {
        if let session = qrisSession {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    if let qrImg = makeQRImage(from: session.qrisContent) {
                        Image(nsImage: qrImg)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 170, height: 170)
                            .padding(8)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.25), lineWidth: 1))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Scan QRIS to Pay").font(.system(size: 13, weight: .semibold))
                        Text(formatIdr(session.amountIdr))
                            .font(.system(size: 16, weight: .bold))
                        Text("Invoice: \(session.qrisInvoiceId)")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        if !session.qrisNmid.isEmpty {
                            Text("NMID: \(session.qrisNmid)")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Text("Expires: \(Formatting.dateTime(TimeInterval(session.expiresAt)))")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Text("Recall: \(session.emailMasked)")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }

                statusLine

                HStack {
                    Button("Back") { resetQrisSession() }
                        .disabled(isBusy)
                    Spacer()
                    if session.isDemo {
                        Button("Simulate Paid (Demo)") { completeDemoQris(sessionId: session.sessionId) }
                            .disabled(isBusy)
                    }
                    Button("Check Payment Status") { checkQrisStatus(sessionId: session.sessionId, silent: false) }
                        .buttonStyle(.borderedProminent)
                        .disabled(isBusy)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Amount (IDR)").font(.system(size: 12, weight: .medium))
                HStack(spacing: 8) {
                    ForEach(Self.presetAmounts, id: \.self) { amt in
                        let selected = Int(amountIdrText) == amt
                        Button(formatIdr(amt)) { amountIdrText = String(amt) }
                            .buttonStyle(.bordered)
                            .tint(selected ? .accentColor : .secondary)
                    }
                    TextField("Custom IDR", text: $amountIdrText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                }

                Text("Email & PIN (to recall your key anytime)").font(.system(size: 12, weight: .medium))
                TextField("you@example.com", text: $emailInput)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isBusy)
                SecureField("PIN (4–32 characters, no spaces)", text: $pinInput)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isBusy)
                    .onSubmit { createQris() }

                statusLine

                HStack {
                    Button("Not Now") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Web Checkout…") { model.openDonateCheckout() }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    Spacer()
                    if isBusy { ProgressView().controlSize(.small).padding(.trailing, 4) }
                    Button("Generate QRIS Code") { createQris() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isBusy || !canSubmitQris)
                }
            }
        }
    }

    // MARK: - Recall Key Tab

    private var recallTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Enter the Email and PIN used during QRIS donation to retrieve your supporter key:")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("you@example.com", text: $recallEmail)
                .textFieldStyle(.roundedBorder)
                .disabled(isBusy)
            SecureField("PIN", text: $recallPin)
                .textFieldStyle(.roundedBorder)
                .disabled(isBusy)
                .onSubmit { recallKeys() }

            if !recalledKeys.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(recalledKeys) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.key)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .textSelection(.enabled)
                                Text("\(item.tier.capitalized) tier · \(item.devicesCount)/\(item.maxDevices) Macs active")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Copy") {
                                SystemActions.copyText(item.key)
                                statusMessage = "Copied \(item.keyPreview)."
                                isError = false
                            }
                            Button("Activate") {
                                activateKey(item.key)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isBusy)
                        }
                        .padding(8)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            statusLine

            HStack {
                Button("Not Now") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if isBusy { ProgressView().controlSize(.small).padding(.trailing, 4) }
                Button("Recall Key") { recallKeys() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusy || recallEmail.trimmingCharacters(in: .whitespaces).isEmpty || recallPin.trimmingCharacters(in: .whitespaces).count < 4)
            }
        }
    }

    // MARK: - Manual Enter Key Tab

    private var enterKeyTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Enter your supporter key (validated over secured ECDH + ECDSA key exchange):")
                .font(.system(size: 12, weight: .medium))
            TextField("FE-DONATE-XXXX-XXXX-XXXX-XXXX", text: $keyInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
                .disabled(isBusy)
                .onSubmit { activateKey(keyInput) }

            statusLine

            HStack {
                Button("Not Now") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open Web Checkout…") { model.openDonateCheckout() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                Spacer()
                if isBusy { ProgressView().controlSize(.small).padding(.trailing, 4) }
                Button("Activate Key") { activateKey(keyInput) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusy || keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let statusMessage {
            Text(statusMessage)
                .font(.system(size: 12))
                .foregroundStyle(isError ? Color.red : Color.green)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    private var canSubmitQris: Bool {
        guard let amt = Int(amountIdrText), amt >= 1_000 else { return false }
        let e = emailInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = pinInput.trimmingCharacters(in: .whitespacesAndNewlines)
        return e.contains("@") && p.count >= 4 && p.count <= 32
    }

    private func createQris() {
        guard let amt = Int(amountIdrText), amt >= 1_000, !isBusy else { return }
        isBusy = true
        isError = false
        statusMessage = "Creating QRIS invoice via backend…"
        Task { @MainActor in
            do {
                let created = try await model.createQrisDonation(amountIdr: amt, email: emailInput, pin: pinInput)
                qrisSession = created
                isBusy = false
                statusMessage = "Scan the QRIS code with your banking or e-wallet app, then check payment status."
                if !created.isDemo {
                    startAutoPoll(sessionId: created.sessionId)
                }
            } catch {
                isBusy = false
                isError = true
                statusMessage = error.localizedDescription
            }
        }
    }

    private func startAutoPoll(sessionId: String) {
        qrisPollTask?.cancel()
        qrisPollTask = Task { @MainActor in
            for _ in 0..<24 {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if Task.isCancelled || qrisSession?.sessionId != sessionId { return }
                checkQrisStatus(sessionId: sessionId, silent: true)
            }
        }
    }

    private func checkQrisStatus(sessionId: String, silent: Bool) {
        if !silent {
            guard !isBusy else { return }
            isBusy = true
            isError = false
            statusMessage = "Checking QRIS payment status…"
        }
        Task { @MainActor in
            do {
                let res = try await model.checkQrisDonationStatus(sessionId: sessionId)
                if res.paid, let key = res.key {
                    await handlePaidKey(key)
                    return
                }
                if res.status == "expired" {
                    qrisPollTask?.cancel()
                }
                if !silent {
                    isBusy = false
                    isError = res.status == "expired"
                    statusMessage = res.message ?? "Payment not confirmed yet."
                }
            } catch {
                if !silent {
                    isBusy = false
                    isError = true
                    statusMessage = error.localizedDescription
                }
            }
        }
    }

    private func completeDemoQris(sessionId: String) {
        guard !isBusy else { return }
        isBusy = true
        isError = false
        statusMessage = "Completing sandbox QRIS payment…"
        Task { @MainActor in
            do {
                let res = try await model.completeDemoQrisDonation(sessionId: sessionId)
                if res.paid, let key = res.key {
                    await handlePaidKey(key)
                } else {
                    isBusy = false
                    isError = true
                    statusMessage = res.message ?? "Demo completion did not return a key."
                }
            } catch {
                isBusy = false
                isError = true
                statusMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func handlePaidKey(_ key: String) async {
        qrisPollTask?.cancel()
        justIssuedKey = key
        keyInput = key
        qrisSession = nil
        do {
            let result = try await model.activateDonationKey(key)
            isBusy = false
            isError = !result.valid
            statusMessage = result.message
        } catch {
            isBusy = false
            isError = true
            statusMessage = "Key issued (\(key)), but auto-activation failed: \(error.localizedDescription)"
        }
    }

    private func resetQrisSession() {
        qrisPollTask?.cancel()
        qrisSession = nil
        statusMessage = nil
        isError = false
    }

    private func recallKeys() {
        guard !isBusy else { return }
        isBusy = true
        isError = false
        recalledKeys = []
        statusMessage = "Looking up supporter key via secured backend…"
        Task { @MainActor in
            do {
                let keys = try await model.recallDonationKeys(email: recallEmail, pin: recallPin)
                isBusy = false
                recalledKeys = keys
                statusMessage = "Found \(keys.count) key\(keys.count == 1 ? "" : "s"). Click Activate to enable on this Mac."
            } catch {
                isBusy = false
                isError = true
                statusMessage = error.localizedDescription
            }
        }
    }

    private func activateKey(_ rawKey: String) {
        let entered = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty, !isBusy else { return }
        isBusy = true
        isError = false
        statusMessage = "Exchanging keys and verifying with server…"
        Task { @MainActor in
            do {
                let result = try await model.activateDonationKey(entered)
                isBusy = false
                isError = !result.valid
                if result.valid { justIssuedKey = entered }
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
                justIssuedKey = nil
                isBusy = false
            } catch {
                isBusy = false
                isError = true
                statusMessage = error.localizedDescription
            }
        }
    }

    private func formatIdr(_ value: Int) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.groupingSeparator = "."
        return "Rp " + (nf.string(from: NSNumber(value: value)) ?? String(value))
    }

    private func makeQRImage(from content: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
