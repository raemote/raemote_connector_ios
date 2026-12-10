import SwiftUI
import UIKit

/// This device's SSH identity: the key type the user picked (post-quantum when
/// this build can create one, otherwise a classic type they confirmed), plus the
/// OpenSSH public key they can install on a server through an existing shell or
/// console.
///
/// With no key on the device yet this screen does not create one — it offers the
/// chooser (`SSHKeyPickerView`), which is where the "a classic key is not
/// post-quantum safe" confirmation lives.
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
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let keyInfo {
                        identityCard(keyInfo)
                        publicKeySection
                        installSection
                        changeSection(keyInfo)
                    } else if let errorMessage {
                        errorCard(errorMessage)
                    } else if isLoading {
                        loadingCard
                    } else {
                        firstKeyCard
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
            .sheet(isPresented: $showPicker) {
                SSHKeyPickerView(currentKey: keyInfo) { info in
                    keyInfo = info
                    errorMessage = nil
                }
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
                    HStack(spacing: 6) {
                        Text(info.algorithm.title)
                            .font(.headline)
                        Text(info.algorithm.isPostQuantum ? "Post-quantum" : "Classic")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (info.algorithm.isPostQuantum ? Color.green : Color.orange).opacity(0.15),
                                in: Capsule()
                            )
                            .foregroundStyle(info.algorithm.isPostQuantum ? .green : .orange)
                    }
                    Text("\(info.openSSHName) · \(info.protection.label)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(info.protection == .secureEnclave
                 ? "The private key never leaves this device's Secure Enclave."
                 : "The private key is a software key kept in this device's Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(cardBackground)
    }

    private var firstKeyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No SSH key on this device yet")
                .font(.headline)
            Text("Pick a key type first. Post-quantum (ML-DSA-44 + Ed25519) is preferred, and Raemote asks you to confirm before creating a classic key.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                showPicker = true
            } label: {
                Text("Choose Key…")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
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

    private func changeSection(_ info: SSHKeyInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Change Key")
                .font(.headline)
                .foregroundStyle(.secondary)

            Button {
                showPicker = true
            } label: {
                Text("Change Key…")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(isLoading)

            Text(info.algorithm.isPostQuantum
                 ? "Choosing a classic key asks for confirmation first; changing the key signs out every server that trusts the current one."
                 : "Post-quantum (ML-DSA-44 + Ed25519) is preferred, but this build cannot create one yet. Changing the key signs out every server that trusts the current one.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
            .disabled(isLoading)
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
