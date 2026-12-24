import NIOSSH
import SwiftUI

/// The SSH login sheet: username plus either this device's key or a password,
/// then a live terminal.
///
/// Passwords are never persisted — the connection lives only as long as the
/// app process, and `RecentSSHStore` remembers just the destination username.
/// That memory is put to work here: the field arrives pre-filled with the last
/// account used on this server, and once more than one has been used a small
/// clock menu offers the others, so switching accounts is a tap instead of
/// typing.
struct SSHLoginSheet: View {
    let server: Server
    let irohService: IrohService
    let onOpen: (SSHSessionKey, SSHSessionKind) -> Void

    private enum Authentication: String, CaseIterable, Identifiable, Hashable {
        case key = "SSH Key"
        case password = "Password"

        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var username: String
    @State private var knownUsernames: [String]
    @State private var authentication: Authentication = .password
    @State private var keyInfo: SSHKeyInfo?
    @State private var keyLoadError: String?
    @State private var isLoadingKey = true
    @State private var didChooseAuthentication = false
    @State private var showSSHKey = false
    @State private var password = ""
    @State private var showPassword = false
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @State private var tmuxMode: Bool
    @State private var tmuxSessionName: String

    init(
        server: Server,
        irohService: IrohService,
        initialUsername: String? = nil,
        onOpen: @escaping (SSHSessionKey, SSHSessionKind) -> Void
    ) {
        self.server = server
        self.irohService = irohService
        self.onOpen = onOpen
        let known = RecentSSHStore.shared.usernames(for: server.nodeId)
        let initial = initialUsername ?? known.first ?? ""
        let lastEntry = RecentSSHStore.shared.entry(nodeId: server.nodeId, username: initial)
        _username = State(initialValue: initial)
        _knownUsernames = State(initialValue: known)
        _tmuxMode = State(initialValue: lastEntry?.kind == SSHSessionKind.tmux.rawValue)
        _tmuxSessionName = State(initialValue: lastEntry?.tmuxSession ?? "raemote")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    usernameRow

                    if isLoadingKey {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Checking for an SSH key…")
                                .foregroundStyle(.secondary)
                        }
                    } else if let keyInfo {
                        Picker("Authentication", selection: $authentication) {
                            ForEach(Authentication.allCases) { method in
                                Text(method.rawValue).tag(method)
                            }
                        }
                        .pickerStyle(.segmented)

                        switch authentication {
                        case .key:
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(keyInfo.algorithm.title) key")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Text(keyInfo.fingerprint)
                                    .font(.footnote.monospaced())
                                    .textSelection(.enabled)
                                    .lineLimit(2)
                            }
                            RaemoteSecondaryButton("View SSH Key…", systemImage: "key") {
                                showSSHKey = true
                            }
                        case .password:
                            passwordFields
                        }
                    } else {
                        passwordFields
                        RaemoteSecondaryButton("Set Up SSH Key…", systemImage: "key") {
                            showSSHKey = true
                        }
                        if let keyLoadError {
                            Text(keyLoadError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }
                } header: {
                    Text("Log in to \(server.displayName)")
                } footer: {
                    if authentication == .key, let keyInfo {
                        RaemoteNote(
                            keyInfo.protection == .secureEnclave
                                ? "Private key stays in the Secure Enclave."
                                : "Private key stays in this device's Keychain.",
                            helpTitle: "SSH key login",
                            helpMessage: keyInfo.protection == .secureEnclave
                                ? "The private key stays in this device's Secure Enclave. The server account must have this public key in ~/.ssh/authorized_keys. SSH runs through the same encrypted peer-to-peer tunnel as your apps; the server must have sshd forwarding enabled (raemote config set sshd.enabled true)."
                                : "The private key is a software key in this device's Keychain. The server account must have this public key in ~/.ssh/authorized_keys. SSH runs through the same encrypted peer-to-peer tunnel as your apps; the server must have sshd forwarding enabled (raemote config set sshd.enabled true)."
                        )
                    } else {
                        RaemoteNote(
                            "Sent directly to sshd; never stored.",
                            helpTitle: "SSH password login",
                            helpMessage: "The password goes straight to this server's sshd over the paired iroh connection. Raemote does not store it. SSH runs through the same encrypted peer-to-peer tunnel as your apps; the server must have sshd forwarding enabled (raemote config set sshd.enabled true)."
                        )
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .lineLimit(3)
                    }
                }

                Section {
                    Toggle("Open tmux Session", isOn: $tmuxMode)
                    if tmuxMode {
                        TextField("Session name", text: $tmuxSessionName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text("Terminal")
                } footer: {
                    if tmuxMode {
                        RaemoteNote(
                            "Windows become tabs and panes become native splits.",
                            helpTitle: "tmux control mode",
                            helpMessage: "Raemote starts `tmux -CC new-session -A -s <name>` in the SSH shell: it attaches to the named tmux session if it exists, otherwise creates it. The session keeps running on the server while you are away; reconnect to return to it. Splits, tabs and typing are native; tmux prefix key bindings are not forwarded — use the app's window and pane buttons instead."
                        )
                    } else {
                        Text("A plain SSH shell.")
                    }
                }
            }
            .raemoteListStyle()
            .navigationTitle("SSH Shell")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                RaemotePrimaryButton("Connect", systemImage: "terminal", isLoading: isConnecting) {
                    connect()
                }
                .disabled(!canConnect || isConnecting)
                .padding(.horizontal, RaemoteMetrics.cardPadding)
                .padding(.top, 8)
                .padding(.bottom, 6)
                .background(.bar)
            }
            .task {
                await loadKey()
            }
            .sheet(isPresented: $showSSHKey) {
                SSHKeyView()
            }
            .onChange(of: showSSHKey) { _, shown in
                guard !shown else { return }
                Task { await loadKey() }
            }
            .onChange(of: authentication) { _, _ in
                didChooseAuthentication = true
            }
        }
    }

    private var usernameRow: some View {
        HStack(spacing: 10) {
            TextField("Username", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.username)
            if knownUsernames.count > 1 {
                Menu {
                    ForEach(knownUsernames, id: \.self) { name in
                        Button(name) { username = name }
                    }
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Recent usernames")
            }
        }
    }

    private var passwordFields: some View {
        Group {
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
        }
    }

    private var canConnect: Bool {
        guard !username.trimmingCharacters(in: .whitespaces).isEmpty else {
            return false
        }
        switch authentication {
        case .key:
            return keyInfo != nil && !isLoadingKey
        case .password:
            return !password.isEmpty
        }
    }

    private func loadKey() async {
        isLoadingKey = true
        keyLoadError = nil
        do {
            // `nil` means no key was ever created — that is not an error, and it
            // must not be fixed behind the user's back: creating a classic key
            // requires their confirmation, so the sheet offers "Set Up SSH Key…".
            let info = try await SSHKeyStore.shared.keyInfo()
            keyInfo = info
            if !didChooseAuthentication {
                authentication = info == nil ? .password : .key
            }
        } catch {
            keyInfo = nil
            keyLoadError = error.localizedDescription
            if !didChooseAuthentication {
                authentication = .password
            }
        }
        isLoadingKey = false
    }

    private func connect() {
        guard !isConnecting, canConnect else { return }
        isConnecting = true
        errorMessage = nil
        let name = server.displayName
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let method = authentication
        let secret = password
        Task {
            do {
                let privateKey: NIOSSHPrivateKey?
                let password: String?
                switch method {
                case .key:
                    privateKey = try await SSHKeyStore.shared.privateKey()
                    password = nil
                case .password:
                    privateKey = nil
                    password = secret
                }

                let key: SSHSessionKey
                let kind: SSHSessionKind
                if tmuxMode {
                    let tmuxName = tmuxSessionName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedName = TmuxCommands.sanitizedSessionName(tmuxName.isEmpty ? "raemote" : tmuxName)
                    key = try await SSHSessionStore.shared.openTmux(
                        nodeId: server.nodeId,
                        displayName: "\(name) · \(user)",
                        username: user,
                        password: password,
                        privateKey: privateKey,
                        tmuxSessionName: resolvedName,
                        irohService: irohService
                    )
                    RecentSSHStore.shared.record(
                        nodeId: server.nodeId,
                        username: user,
                        kind: .tmux,
                        tmuxSession: resolvedName
                    )
                    kind = .tmux
                } else {
                    key = try await SSHSessionStore.shared.open(
                        nodeId: server.nodeId,
                        displayName: "\(name) · \(user)",
                        username: user,
                        password: password,
                        privateKey: privateKey,
                        irohService: irohService
                    )
                    RecentSSHStore.shared.record(nodeId: server.nodeId, username: user)
                    kind = .shell
                }
                await MainActor.run {
                    isConnecting = false
                    onOpen(key, kind)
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
