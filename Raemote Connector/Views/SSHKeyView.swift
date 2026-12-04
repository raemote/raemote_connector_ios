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
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let keyInfo {
                        identityCard(keyInfo)
                        publicKeySection
                        installSection
                        dangerSection
                    } else if let errorMessage {
                        errorCard(errorMessage)
                    } else {
                        loadingCard
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(uiColor: .systemGroupedBackground))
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
            .alert("Replace SSH Key?", isPresented: $showReplace) {
                Button("Cancel", role: .cancel) {}
                Button("Replace", role: .destructive) {
                    Task { await regenerate() }
                }
            } message: {
                Text("The old key stops working everywhere you installed it.")
            }
        }
    }

    // MARK: - Sections

    private func identityCard(_ info: SSHKeyInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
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
            Text("The private key never leaves this device.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(cardBackground)
    }

    private var publicKeySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Public Key")

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fingerprint")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(keyInfo?.fingerprint ?? "")
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("authorized_keys line")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(authorizedKey)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(cardBackground)

            VStack(spacing: 10) {
                Button {
                    copy(authorizedKey, as: .key)
                } label: {
                    Text(copied == .key ? "Copied" : "Copy Public Key")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    showShare = true
                } label: {
                    Text("Share")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    private var installSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Install on Server")

            VStack(alignment: .leading, spacing: 6) {
                Text("Add this line to the account you want to reach:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("~/.ssh/authorized_keys")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(cardBackground)

            Button {
                copy(installCommand, as: .command)
            } label: {
                Text(copied == .command ? "Copied" : "Copy Install Command")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Text("Verify with `ssh-keygen -lf ~/.ssh/authorized_keys`.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var dangerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Danger Zone")
                .font(.headline)
                .foregroundStyle(.red)

            Button(role: .destructive) {
                showReplace = true
            } label: {
                Group {
                    if isWorking {
                        ProgressView()
                    } else {
                        Text("Replace Key…")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .tint(.red)
            .disabled(isLoading || isWorking)

            Text("Replacing the key signs out every server that trusts the current one.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private var loadingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text("Preparing SSH key…")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(cardBackground)
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message)
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)

            Button("Try Again") {
                Task { await load() }
            }
            .buttonStyle(.bordered)
            .disabled(isWorking)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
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
