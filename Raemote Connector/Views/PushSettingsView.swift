import StoreKit
import SwiftUI

/// Per-server notification controls plus the invisible-account Pro plan.
/// Kept deliberately small: one toggle, one test send, and a transparent
/// subscription surface with restore and account deletion.
struct PushSettingsView: View {
    let server: Server
    let irohService: IrohService

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var manager = PushRegistrationManager.shared
    @State private var store = RaemoteStoreKitManager.shared
    @State private var enabled = false
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var statusMessage: String?
    @State private var serverStatus: ServerPushStatus?
    @State private var showDeleteAccount = false

    private struct ServerPushStatus: Decodable {
        let enabled: Bool
        let registered: Bool
        let deviceId: String?
        let keyId: String?
        let environment: String?
        let topic: String?
        let relayUrl: String?

        private enum CodingKeys: String, CodingKey {
            case enabled, registered, environment, topic
            case deviceId = "device_id"
            case keyId = "key_id"
            case relayUrl = "relay_url"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { enabled },
                        set: { value in toggle(value) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Notifications")
                            Text(enabled ? "On for this server" : "Off")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(busy || manager.isBusy(nodeId: server.nodeId))

                    if enabled {
                        Button("Send Test Notification", systemImage: "paperplane") {
                            sendTest()
                        }
                        .disabled(busy)
                    }
                } header: {
                    Text("Raemote Notifications")
                } footer: {
                    Text("The title, body, and tap destination are encrypted on this server with a key that only this iPhone holds. The relay sees routing metadata and ciphertext, never the content.")
                }

                Section("Relay") {
                    LabeledContent("Server", value: server.displayName)
                    LabeledContent("Push state", value: serverStatusDescription)
                    LabeledContent("Relay", value: RaemotePushConfiguration.relayURLString ?? "Not configured")
                    LabeledContent("Account", value: RaemotePushConfiguration.entitlementURLString ?? "Not configured")
                    if let deviceId = serverStatus?.deviceId {
                        LabeledContent("Relay device", value: String(deviceId.prefix(8)) + "…")
                    }
                    if manager.authorizationStatus == .denied {
                        Button("Open Notification Settings", systemImage: "gear") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .foregroundStyle(.secondary)
                    }
                }

                proSection

                Section {
                    Button("Delete Raemote Account", role: .destructive) {
                        showDeleteAccount = true
                    }
                } footer: {
                    Text("This deletes the invisible account, server credentials, device bindings, and notification keys held by Raemote. It does not cancel an App Store subscription; manage that from your Apple ID.")
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if busy || manager.isBusy(nodeId: server.nodeId) {
                        ProgressView()
                    }
                }
            }
            .task {
                enabled = manager.isPushEnabled(nodeId: server.nodeId)
                store.start()
                await refreshServerStatus()
            }
            .alert("Delete Raemote account?", isPresented: $showDeleteAccount) {
                Button("Delete", role: .destructive) { deleteAccount() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your App Store subscription stays with Apple. This cannot be undone.")
            }
        }
    }

    private var serverStatusDescription: String {
        guard let serverStatus else { return "Unknown" }
        if !serverStatus.enabled { return "Relay not configured on server" }
        return serverStatus.registered ? "Registered" : "Waiting for this iPhone"
    }

    @ViewBuilder
    private var proSection: some View {
        Section {
            if store.isLoading && store.products.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading plans…")
                        .foregroundStyle(.secondary)
                }
            } else if store.products.isEmpty {
                Text("Subscription options are unavailable right now.")
                    .foregroundStyle(.secondary)
                Button("Reload", systemImage: "arrow.clockwise") {
                    Task { await store.loadProducts() }
                }
            } else {
                ForEach(store.products, id: \.id) { product in
                    Button {
                        Task { await store.purchase(product) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(product.displayName)
                                Text(product.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Text(product.displayPrice)
                                .font(.body.weight(.semibold))
                        }
                    }
                    .disabled(store.isPurchasing)
                }
            }

            if let entitlement = store.entitlement {
                LabeledContent("Plan", value: entitlement.isPro ? "Pro" : "Free")
                if let limits = entitlement.limits {
                    LabeledContent("Daily notifications", value: "\(limits.pushPerDay)")
                    LabeledContent("Devices / servers", value: "\(limits.devices) / \(limits.servers)")
                }
            }

            Button("Restore Purchases", systemImage: "arrow.clockwise") {
                Task { await store.restore() }
            }
            .disabled(store.isLoading || store.isPurchasing)

            Button("Manage Subscription", systemImage: "person.crop.circle") {
                if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                    openURL(url)
                }
            }

            if let error = store.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Raemote Pro")
        } footer: {
            Text("Payment is charged to your Apple ID at confirmation. The subscription renews automatically unless cancelled at least 24 hours before the end of the current period. Manage or cancel it in your Apple ID settings. Refunds immediately return the account to the free plan.\n\nTerms: https://raemote.github.io\nPrivacy: https://raemote.github.io")
        }
    }

    private func toggle(_ value: Bool) {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        statusMessage = nil
        Task {
            defer { busy = false }
            do {
                try await manager.setPushEnabled(value, for: server)
                enabled = value
                statusMessage = value ? "Notification registration updated." : "Notifications turned off."
                await refreshServerStatus()
            } catch {
                enabled = manager.isPushEnabled(nodeId: server.nodeId)
                errorMessage = error.localizedDescription
            }
        }
    }

    private func sendTest() {
        busy = true
        errorMessage = nil
        statusMessage = nil
        Task {
            defer { busy = false }
            do {
                try await manager.sendTest(to: server)
                statusMessage = "Test notification accepted by the relay."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func refreshServerStatus() async {
        do {
            let (status, body) = try await irohService.httpRequest(
                method: "GET",
                path: "/_hub/push",
                nodeId: server.nodeId
            )
            if status == 200 {
                serverStatus = try? JSONDecoder().decode(ServerPushStatus.self, from: body)
            }
        } catch {
            // The toggle still works once the server is reachable; this row is
            // diagnostics, not a precondition.
        }
    }

    private func deleteAccount() {
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            await store.deleteAccount()
            if let error = store.errorMessage {
                errorMessage = error
            } else {
                enabled = false
                statusMessage = "Raemote account deleted. App Store billing is unchanged."
            }
        }
    }
}
