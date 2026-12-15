import SwiftUI

/// A plain-language explanation of what Raemote is, how it trusts devices, and
/// where to name this device.
struct AboutView: View {
    /// Node ids of the bound servers to push a renamed device name to.
    let nodeIds: [String]
    let irohService: IrohService

    @Environment(\.dismiss) private var dismiss
    @State private var deviceName: String = DeviceNameStore.name
    @State private var saveTask: Task<Void, Never>?
    @State private var showSSHKey = false
    @State private var showPro = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Reach the web apps on your own computer — from your phone.")
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)

                    section("What this app does") {
                        Text("It connects to a Raemote server on your computer and shows the web apps it finds there — Jellyfin, Home Assistant, a dev server — so you can open them anywhere.")
                    }

                    section("Your phone is a trusted device") {
                        Text("When you scan the server's pairing code, your phone and the server recognize each other by a private key kept on each device. There is no account and no password.")
                        Text("The server only accepts devices you paired. You can remove any device from the server at any time with `raemote devices revoke <id>`.")
                    }

                    proSection

                    deviceNameSection

                    sshSection

                    section("Private by default") {
                        Text("The connection is end-to-end encrypted. It goes directly between your phone and computer when possible; otherwise a relay forwards the encrypted traffic without being able to read it. Nothing is exposed to the public Internet.")
                    }

                    section("If your apps don't appear") {
                        Text("Make sure they're running on the computer and answer an HTTP request. On the server, run `raemote discover`, or add one by hand with `raemote apps add myserver 8080`.")
                    }

                    section("Seeing a \"Not Secure\" warning?") {
                        Text("Apps open in Safari's own viewer over a plain HTTP connection to your phone's loopback — the actual network hop is end-to-end encrypted by iroh, so nothing is exposed. Safari can still show its \"Not Secure Connection Warning\" page, because that's a Safari setting, not a problem with the connection. To stop it: Settings → Apps → Safari → Privacy & Security → turn off \"Not Secure Connection Warning\".")
                    }

                    Divider()

                    Text(version)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    NavigationLink("Third-party licenses") {
                        ThirdPartyLicensesView()
                    }
                    .font(.footnote)

                    if let url = URL(string: "https://github.com/raemote/raemote_cli") {
                        Link("Setup guide and documentation", destination: url)
                            .font(.footnote)
                    }
                }
                .padding()
            }
            .navigationTitle("About Raemote")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showSSHKey) {
                SSHKeyView()
            }
            .sheet(isPresented: $showPro) {
                ProSubscriptionView()
            }
            .onDisappear { saveTask?.cancel() }
        }
    }

    private var proSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Raemote Pro")
                .font(.headline)
            Button {
                showPro = true
            } label: {
                Label("View Raemote Pro", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            Text("5,000 notifications per day, 10 devices, and 10 servers.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sshSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SSH")
                .font(.headline)
            Button {
                showSSHKey = true
            } label: {
                Label("This device's SSH public key", systemImage: "key")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            Text("Use it for passwordless logins. The private key never leaves this device.")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var deviceNameSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This device")
                .font(.headline)
            TextField("Device name", text: $deviceName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: deviceName) { _, newValue in
                    scheduleSave(newValue)
                }
            Text("Shown on your server so you can tell your devices apart when pairing or revoking them.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            content()
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Persist immediately, then push the name to the servers after a pause so
    /// typing doesn't fire a request per keystroke.
    private func scheduleSave(_ newValue: String) {
        DeviceNameStore.name = newValue
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await irohService.syncDeviceName(to: nodeIds, name: newValue)
        }
    }

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        var text = "Raemote Connector \(short) (\(build))"
        if let commit = Bundle.main.infoDictionary?["GitCommit"] as? String,
           !commit.isEmpty,
           commit != "unknown" {
            text += " · commit \(commit)"
        }
        return text
    }
}

#Preview {
    AboutView(nodeIds: [], irohService: IrohService(monitor: IrohConnectionMonitor()))
}
