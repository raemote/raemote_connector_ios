import SwiftUI

/// Temporary diagnostic screen: connect to an sshd with NIOSSH over plain
/// TCP, bypassing both iroh and the pipe bridge. If this works while the
/// in-app SSH Shell does not, the problem is in the transport bridge; if it
/// fails the same way, the problem is server auth policy or NIOSSH itself.
@MainActor
@Observable
final class SSHDebugModel {
    var output = ""
    var status = "Not connected"
    var isBusy = false

    func append(_ text: String) {
        output += text
        // Keep a diagnostic session from growing without bound.
        if output.count > 200_000 {
            output = String(output.suffix(150_000))
        }
    }

    func note(_ text: String) {
        append("\n[\(text)]\n")
        status = text
        if text.hasPrefix("Shell open")
            || text.hasPrefix("Disconnected")
            || text.contains("failed")
            || text.contains("rejected")
            || text.contains("did not offer") {
            isBusy = false
        }
    }
}

struct SSHDebugView: View {
    @State private var model = SSHDebugModel()
    @State private var host = ""
    @State private var port = "22"
    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var command = ""
    @State private var client: SSHDebugClient?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case host, port, username, password, command
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Host or IP address", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .focused($focusedField, equals: .host)
                    TextField("Port", text: $port)
                        .keyboardType(.numberPad)
                        .focused($focusedField, equals: .port)
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .username)
                    passwordRow
                } header: {
                    Text("Direct SSH server")
                } footer: {
                    Text("Temporary diagnostic. This connects straight to sshd over TCP — not through iroh — so it only reaches a server on your local network. The password is not stored.")
                }

                Section {
                    HStack {
                        Text(model.status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.isBusy {
                            ProgressView()
                        }
                    }
                    if client != nil {
                        Button("Disconnect", role: .destructive) {
                            client?.close()
                            client = nil
                        }
                    } else {
                        Button("Connect") { connect() }
                            .disabled(!canConnect)
                    }
                }
            }
            .frame(maxHeight: 360)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    Text(model.output.isEmpty ? "Server output appears here." : model.output)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(model.output.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                    Color.clear.frame(height: 1).id("bottom")
                }
                .onChange(of: model.output) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .frame(maxHeight: .infinity)

            Divider()

            HStack(spacing: 8) {
                TextField("Command", text: $command)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .command)
                    .onSubmit(sendCommand)
                    .submitLabel(.send)
                Button("Send", action: sendCommand)
                    .disabled(command.isEmpty || client == nil)
            }
            .padding(12)
        }
        .navigationTitle("SSH Debug")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
            }
        }
        .onDisappear {
            client?.close()
            client = nil
        }
    }

    private var passwordRow: some View {
        HStack {
            Group {
                if showPassword {
                    TextField("Password", text: $password)
                } else {
                    SecureField("Password", text: $password)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focusedField, equals: .password)

            Button(showPassword ? "Hide" : "Show") {
                showPassword.toggle()
            }
            .font(.footnote)
        }
    }

    private var canConnect: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && Int(port).map { (1...65535).contains($0) } == true
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.isBusy
    }

    private func connect() {
        let targetHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let targetPort = Int(port), (1...65535).contains(targetPort) else {
            model.note("Enter a valid port")
            return
        }
        client?.close()
        model.output = ""
        model.isBusy = true
        model.status = "Connecting…"

        let debugModel = model
        let debugClient = SSHDebugClient(
            host: targetHost,
            port: targetPort,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            onData: { data in
                let text = String(decoding: data, as: UTF8.self)
                Task { @MainActor in debugModel.append(text) }
            },
            onStatus: { message in
                Task { @MainActor in debugModel.note(message) }
            }
        )
        client = debugClient
        debugClient.start()
    }

    private func sendCommand() {
        guard let client, !command.isEmpty else { return }
        model.append(command + "\n")
        client.sendLine(command)
        command = ""
    }
}
