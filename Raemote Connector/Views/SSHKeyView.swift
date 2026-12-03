import SwiftUI
import UIKit

/// This device's SSH identity: a Secure Enclave-backed ECDSA P-256 key whose
/// private half never leaves the phone, plus the OpenSSH public key the user
/// can install on a server through an existing shell or console.
struct SSHKeyView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var keyInfo: SSHKeyInfo?
    @State private var errorMessage: String?
    @State private var isLoading = true
    @State private var isWorking = false
    @State private var showShare = false
    @State private var showReplace = false
    @State private var copied: CopyTarget?

    private enum CopyTarget: Equatable {
        case key
        case command
    }

    var body: some View {
        NavigationStack {
            List {
                if let keyInfo {
                    headerSection(keyInfo)
                    keySection(keyInfo)
                    installSection
                } else if let errorMessage {
                    errorSection(errorMessage)
                } else {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Generating SSH key…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Replace Key…", systemImage: "arrow.triangle.2.circlepath", role: .destructive) {
                            showReplace = true
                        }
                    } label: {
                        if isWorking {
                            ProgressView()
                        } else {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                    .disabled(isLoading || isWorking)
                    .accessibilityLabel("SSH key actions")
                }
            }
            .task {
                await load()
            }
            .sheet(isPresented: $showShare) {
                ActivityView(items: [authorizedKey])
            }
            .alert("Replace SSH Key?", isPresented: $showReplace) {
                Button("Cancel", role: .cancel) {}
                Button("Replace", role: .destructive) {
                    Task { await regenerate() }
                }
            } message: {
                Text("The old public key will stop working everywhere you installed it. You'll need to add the new public key to every account that should still trust this device.")
            }
        }
    }

    // MARK: - Sections

    private func headerSection(_ info: SSHKeyInfo) -> some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "key.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)
                    .frame(width: 44, height: 44)
                    .background(.blue.opacity(0.14), in: .circle)

                VStack(alignment: .leading, spacing: 3) {
                    Text(info.algorithm)
                        .font(.headline)
                    Text(info.protection.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("The private key is generated on this device and never leaves it. Only the public key below is exported.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func keySection(_ info: SSHKeyInfo) -> some View {
        Section("Public key") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Fingerprint")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(info.fingerprint)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("authorized_keys line")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(authorizedKey)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)

            HStack(spacing: 12) {
                Button {
                    copy(authorizedKey, as: .key)
                } label: {
                    Label(
                        copied == .key ? "Copied" : "Copy Public Key",
                        systemImage: copied == .key ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.borderedProminent)

                Button {
                    showShare = true
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, 2)
        }
    }

    private var installSection: some View {
        Section("Install on the server") {
            Text("Use your existing SSH key, console, or provider's recovery console to add this line to the account you want to log in as:")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text("~/.ssh/authorized_keys")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)

            Button {
                copy(installCommand, as: .command)
            } label: {
                Label(
                    copied == .command ? "Copied" : "Copy Install Command",
                    systemImage: copied == .command ? "checkmark" : "terminal"
                )
            }
            .buttonStyle(.bordered)

            Text("Verify the installed fingerprint with `ssh-keygen -lf ~/.ssh/authorized_keys`. It must match the fingerprint above.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Raemote does not upload this key or write to the server. The trust decision stays with the account owner.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func errorSection(_ message: String) -> some View {
        Section {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)

            Button("Try Again") {
                Task { await load() }
            }
            .disabled(isWorking)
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

    private func regenerate() async {
        isWorking = true
        errorMessage = nil
        do {
            keyInfo = try await SSHKeyStore.shared.regenerate()
        } catch {
            keyInfo = nil
            errorMessage = error.localizedDescription
        }
        isLoading = false
        isWorking = false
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
