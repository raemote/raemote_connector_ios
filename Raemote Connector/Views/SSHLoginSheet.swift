import SwiftUI

/// The SSH login sheet: username + password, then a live terminal.
///
/// Passwords are never persisted — the connection lives only as long as the
/// app process, and `RecentSSHStore` remembers just the destination username.
struct SSHLoginSheet: View {
    let server: Server
    let irohService: IrohService
    let onOpen: (SSHSessionKey) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var username: String
    @State private var password = ""
    @State private var showPassword = false
    @State private var isConnecting = false
    @State private var errorMessage: String?

    init(
        server: Server,
        irohService: IrohService,
        initialUsername: String? = nil,
        onOpen: @escaping (SSHSessionKey) -> Void
    ) {
        self.server = server
        self.irohService = irohService
        self.onOpen = onOpen
        _username = State(initialValue: initialUsername ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    Group {
                        if showPassword {
                            TextField("Password", text: $password)
                        } else {
                            SecureField("Password", text: $password)
                        }
                    }
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Toggle("Show Password", isOn: $showPassword)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Log in to \(server.displayName)")
                } footer: {
                    Text("The password goes straight to this server's sshd over the paired iroh connection. Raemote does not store it.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Text("SSH runs through the same encrypted peer-to-peer tunnel as your apps. The server must have sshd forwarding enabled (raemote config set sshd.enabled true).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("SSH Shell")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isConnecting {
                        ProgressView()
                    } else {
                        Button("Connect") { connect() }
                            .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                    }
                }
            }
        }
    }

    private func connect() {
        guard !isConnecting else { return }
        isConnecting = true
        errorMessage = nil
        let name = server.displayName
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = password
        Task {
            do {
                let key = try await SSHSessionStore.shared.open(
                    nodeId: server.nodeId,
                    displayName: "\(name) · \(user)",
                    username: user,
                    password: secret,
                    irohService: irohService
                )
                RecentSSHStore.shared.record(nodeId: server.nodeId, username: user)
                await MainActor.run {
                    isConnecting = false
                    onOpen(key)
                }
                dismiss()
            } catch {
                await MainActor.run {
                    isConnecting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
