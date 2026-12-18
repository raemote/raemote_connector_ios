import SwiftUI

/// Plain-language answers about Raemote, each one line with the long version
/// behind a "?" button, plus this device's name and key shortcuts.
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
            List {
                Section {
                    HStack(spacing: RaemoteMetrics.spacing) {
                        RaemoteIcon(
                            systemName: "house.fill",
                            color: .blue,
                            size: RaemoteMetrics.iconSizeLarge
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Raemote")
                                .font(.headline)
                            Text("Your computer's apps, anywhere.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section("This Device") {
                    HStack(spacing: RaemoteMetrics.spacing) {
                        RaemoteIcon(systemName: "iphone", color: .blue)
                        TextField("Device name", text: $deviceName)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .onChange(of: deviceName) { _, newValue in
                                scheduleSave(newValue)
                            }
                    }
                    Text("Shown on your servers.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                Section("Features") {
                    if RaemoteFeatures.proEnabled {
                        VStack(spacing: 6) {
                            RaemoteSecondaryButton("Raemote Pro", systemImage: "sparkles") {
                                showPro = true
                            }
                            Text("5,000 notifications/day · 10 devices · 10 servers")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }

                    VStack(spacing: 6) {
                        RaemoteSecondaryButton("SSH Public Key", systemImage: "key") {
                            showSSHKey = true
                        }
                        Text("Passwordless logins; key stays on this device.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }

                Section("How It Works") {
                    infoRow(
                        icon: "app.badge.fill",
                        color: .blue,
                        title: "Your Apps",
                        summary: "Open web apps on your computer from your phone.",
                        detail: "It connects to a Raemote server on your computer and shows the web UIs it finds there — dashboards, admin panels, dev servers — so you can open them anywhere. Apps with their own phone app, like Jellyfin or Home Assistant, work too."
                    )
                    infoRow(
                        icon: "lock.shield.fill",
                        color: .green,
                        title: "Trusted Devices",
                        summary: "Only devices you paired can connect.",
                        detail: "When you scan the server's pairing code, your phone and the server recognize each other by a private key kept on each device. There is no account and no password. The server only accepts devices you paired. You can remove any device from the server at any time with `raemote devices revoke <id>`."
                    )
                    infoRow(
                        icon: "network",
                        color: .indigo,
                        title: "Encrypted",
                        summary: "End-to-end encrypted; relays cannot read traffic.",
                        detail: "The connection is end-to-end encrypted. It goes directly between your phone and computer when possible; otherwise a relay forwards the encrypted traffic without being able to read it. Nothing is exposed to the public Internet."
                    )
                    infoRow(
                        icon: "questionmark.circle.fill",
                        color: .orange,
                        title: "Apps Missing?",
                        summary: "Run `raemote discover` or `raemote expose` on the server.",
                        detail: "Make sure they're running on the computer and answer an HTTP or HTTPS request. On the server, run `raemote discover`, add one by hand with `raemote apps add myserver 8080`, or expose a dev server or reverse-proxied vhost with `raemote expose 3000 --name dev` / `raemote expose https://app.example --name app`."
                    )
                    infoRow(
                        icon: "safari.fill",
                        color: .gray,
                        title: "Trusted HTTPS Origins",
                        summary: "Each app opens on its own trusted HTTPS address.",
                        detail: "Every app opens in Safari on its own stable https://…r.pulsealkaid.com origin, backed by a publicly trusted certificate. Logins, Secure cookies, Passkeys and service workers behave as they do on the server, and Safari shows no \"Not Secure\" warning."
                    )
                }

                Section {
                    Text(version)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                    NavigationLink("Third-party Licenses") {
                        ThirdPartyLicensesView()
                    }
                    if let url = URL(string: "https://github.com/raemote/raemote_cli") {
                        Link("Setup Guide & Docs", destination: url)
                    }
                }
            }
            .raemoteListStyle()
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

    private func infoRow(
        icon: String,
        color: Color,
        title: LocalizedStringKey,
        summary: LocalizedStringKey,
        detail: LocalizedStringKey
    ) -> some View {
        HStack(alignment: .center, spacing: RaemoteMetrics.spacing) {
            RaemoteIcon(systemName: icon, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            RaemoteHelpButton(title: title, message: detail)
        }
        .padding(.vertical, 2)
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
        var text = String(format: String(localized: "Raemote Connector %@ (%@)"), short, build)
        if let commit = Bundle.main.infoDictionary?["GitCommit"] as? String,
           !commit.isEmpty,
           commit != "unknown" {
            text += String(format: String(localized: " · commit %@"), commit)
        }
        return text
    }
}

#Preview {
    AboutView(nodeIds: [], irohService: IrohService(monitor: IrohConnectionMonitor()))
}
