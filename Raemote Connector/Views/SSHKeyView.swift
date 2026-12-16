import SwiftUI
import UIKit

/// This device's SSH identity: the key type, plus the OpenSSH public key to
/// install on a server. No key is minted silently — creating one always goes
/// through `SSHKeyPickerView`.
struct SSHKeyView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var keyInfo: SSHKeyInfo?
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var showShare = false
    @State private var showPicker = false
    @State private var copied: CopyTarget?

    private enum CopyTarget: Equatable {
        case key
        case command
    }

    var body: some View {
        NavigationStack {
            List {
                if let keyInfo {
                    identitySection(keyInfo)
                    publicKeySection
                    installSection
                    changeSection(keyInfo)
                } else if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .lineLimit(3)
                        RaemoteSecondaryButton("Try Again") {
                            Task { await load() }
                        }
                        .disabled(isLoading)
                    }
                } else if isLoading {
                    Section {
                        HStack(spacing: RaemoteMetrics.spacing) {
                            ProgressView()
                            Text("Preparing SSH key…")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    emptySection
                }
            }
            .raemoteListStyle()
            .navigationTitle("SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await load()
            }
            .sheet(isPresented: $showShare) {
                ActivityView(items: [authorizedKey])
            }
            .sheet(isPresented: $showPicker) {
                SSHKeyPickerView(currentKey: keyInfo) { info in
                    keyInfo = info
                    errorMessage = nil
                }
            }
        }
    }

    private var emptySection: some View {
        Section {
            VStack(spacing: RaemoteMetrics.spacing) {
                RaemoteIcon(
                    systemName: "key.fill",
                    color: .blue,
                    size: RaemoteMetrics.iconSizeLarge
                )
                Text("No SSH Key Yet")
                    .font(.headline)
                Text("Pick a key type to start.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                RaemotePrimaryButton("Choose Key…") {
                    showPicker = true
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    private func identitySection(_ info: SSHKeyInfo) -> some View {
        Section("Identity") {
            HStack(spacing: RaemoteMetrics.spacing) {
                RaemoteIcon(
                    systemName: "key.fill",
                    color: .blue,
                    size: RaemoteMetrics.iconSizeLarge
                )
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(info.algorithm.title)
                            .font(.headline)
                        Text(info.algorithm.isPostQuantum ? "Post-quantum" : "Classic")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (info.algorithm.isPostQuantum ? Color.green : Color.orange).opacity(0.15),
                                in: Capsule()
                            )
                            .foregroundStyle(info.algorithm.isPostQuantum ? .green : .orange)
                    }
                    Text("\(info.openSSHName) · \(info.protection.label)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 2)
            RaemoteNote(
                info.protection == .secureEnclave
                    ? "Stored in the Secure Enclave."
                    : "Stored in the Keychain.",
                helpTitle: "Key storage",
                helpMessage: info.protection == .secureEnclave
                    ? "The private key never leaves this device's Secure Enclave."
                    : "The private key is a software key kept in this device's Keychain."
            )
        }
    }

    private var publicKeySection: some View {
        Section("Public Key") {
            VStack(alignment: .leading, spacing: 4) {
                Text("Fingerprint")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(keyInfo?.fingerprint ?? "")
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("authorized_keys line")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(authorizedKey)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            RaemotePrimaryButton(
                copied == .key ? "Copied" : "Copy Public Key",
                systemImage: copied == .key ? "checkmark" : "doc.on.doc"
            ) {
                copy(authorizedKey, as: .key)
            }
            RaemoteSecondaryButton("Share", systemImage: "square.and.arrow.up") {
                showShare = true
            }
        }
    }

    private var installSection: some View {
        Section("Install on Server") {
            RaemoteNote(
                "Add this line to ~/.ssh/authorized_keys on the server.",
                helpTitle: "Manual install",
                helpMessage: "Add the authorized_keys line to the account you want to reach: ~/.ssh/authorized_keys. Verify with `ssh-keygen -lf ~/.ssh/authorized_keys`."
            )
            RaemoteSecondaryButton(
                copied == .command ? "Copied" : "Copy Install Command",
                systemImage: copied == .command ? "checkmark" : "doc.on.doc"
            ) {
                copy(installCommand, as: .command)
            }
        }
    }

    private func changeSection(_ info: SSHKeyInfo) -> some View {
        Section {
            RaemoteSecondaryButton("Change Key…", systemImage: "arrow.triangle.2.circlepath") {
                showPicker = true
            }
            .disabled(isLoading)
            RaemoteNote(
                "Rotating signs out servers that trust the old key.",
                helpTitle: "Change SSH key",
                helpMessage: info.algorithm.isPostQuantum
                    ? "Choosing a classic key asks for confirmation first; changing the key signs out every server that trusts the current one."
                    : "Post-quantum (ML-DSA-44 + Ed25519) is preferred, but this build cannot create one yet. Changing the key signs out every server that trusts the current one."
            )
        }
    }

    // MARK: - Actions

    private var keyComment: String {
        let name = DeviceNameStore.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return "raemote@\(name.isEmpty ? "iphone" : name)"
    }

    private var authorizedKey: String {
        keyInfo?.authorizedKey(comment: keyComment) ?? ""
    }

    private var installCommand: String {
        let key = authorizedKey.replacingOccurrences(of: "'", with: "'\\''")
        return "mkdir -p ~/.ssh && chmod 700 ~/.ssh && printf '%s\\n' '\(key)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            keyInfo = try await SSHKeyStore.shared.keyInfo()
        } catch {
            keyInfo = nil
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func copy(_ string: String, as target: CopyTarget) {
        guard !string.isEmpty else { return }
        UIPasteboard.general.string = string
        copied = target
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == target {
                copied = nil
            }
        }
    }
}

#Preview {
    SSHKeyView()
}
