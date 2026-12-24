import StoreKit
import SwiftUI

/// Per-server notification controls, with the invisible-account Pro plan
/// section only when `RaemoteFeatures.proEnabled` is on.
struct PushSettingsView: View {
    let server: Server
    let irohService: IrohService

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var manager = PushRegistrationManager.shared
    @State private var store = RaemoteStoreKitManager.shared
    @State private var busy = false
    @State private var pendingEnableAfterSettings = false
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
                        get: { manager.isPushEnabled(nodeId: server.nodeId) },
                        set: { value in toggle(value) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Notifications")
                            Text(manager.isPushEnabled(nodeId: server.nodeId) ? "On for this server" : "Off")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(busy || manager.isBusy(nodeId: server.nodeId))

                    if manager.isPushEnabled(nodeId: server.nodeId) {
                        RaemotePrimaryButton("Send Test Notification", systemImage: "paperplane") {
                            sendTest()
                        }
                        .disabled(busy)
                    }
                } header: {
                    Text("This Server")
                } footer: {
                    RaemoteNote(
                        "Encrypted end to end. Only this iPhone can read content.",
                        helpTitle: "Private notifications",
                        helpMessage: "The title, body, and tap destination are encrypted on this server with a key that only this iPhone holds. The relay sees routing metadata and ciphertext, never the content."
                    )
                }

                Section("Relay") {
                    LabeledContent("Server", value: server.displayName)
                    LabeledContent("State", value: serverStatusDescription)
                    LabeledContent("Relay", value: RaemotePushConfiguration.relayURLString ?? String(localized: "Not configured"))
                    LabeledContent("Account", value: RaemotePushConfiguration.entitlementURLString ?? String(localized: "Not configured"))
                    if let deviceId = serverStatus?.deviceId {
                        LabeledContent("Device", value: String(deviceId.prefix(8)) + "…")
                    }
                    if manager.authorizationStatus == .denied {
                        RaemoteSecondaryButton("Open Notification Settings", systemImage: "gear") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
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
                if let statusMessage {
                    Section {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }

                if RaemoteFeatures.proEnabled {
                    proSection
                }

                Section {
                    RaemoteSecondaryButton("Delete Raemote Account", role: .destructive) {
                        showDeleteAccount = true
                    }
                } footer: {
                    RaemoteNote(
                        "Removes your invisible account and push keys.",
                        helpTitle: "Delete Raemote account",
                        helpMessage: RaemoteFeatures.proEnabled
                            ? "This deletes the invisible account, server credentials, device bindings, and notification keys held by Raemote. It does not cancel an App Store subscription; manage that from your Apple ID."
                            : "This deletes the invisible account, server credentials, device bindings, and notification keys held by Raemote."
                    )
                }
            }
            .raemoteListStyle()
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
                await manager.refreshAuthorizationStatus()
                if RaemoteFeatures.proEnabled {
                    store.start()
                }
                await refreshServerStatus()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task {
                    await manager.refreshAuthorizationStatus()
                    let status = manager.authorizationStatus
                    let allowed = status == .authorized || status == .provisional || status == .ephemeral
                    if pendingEnableAfterSettings {
                        pendingEnableAfterSettings = false
                        if allowed && !manager.isPushEnabled(nodeId: server.nodeId) {
                            toggle(true)
                        }
                    }
                    await refreshServerStatus()
                }
            }
            .alert("Delete Raemote account?", isPresented: $showDeleteAccount) {
                Button("Delete", role: .destructive) { deleteAccount() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(RaemoteFeatures.proEnabled
                    ? "Your App Store subscription stays with Apple. This cannot be undone."
                    : "This cannot be undone.")
            }
        }
    }

    private var serverStatusDescription: String {
        guard let serverStatus else { return String(localized: "Unknown") }
        if !serverStatus.enabled { return String(localized: "Relay not configured") }
        return serverStatus.registered ? String(localized: "Registered") : String(localized: "Waiting for this iPhone")
    }

    @ViewBuilder
    private var proSection: some View {
        Section {
            if store.isLoading && store.products.isEmpty {
                HStack(spacing: RaemoteMetrics.spacing) {
                    ProgressView()
                    Text("Loading plans…")
                        .foregroundStyle(.secondary)
                }
            } else if store.products.isEmpty {
                Text("Plans unavailable right now.")
                    .foregroundStyle(.secondary)
                RaemoteSecondaryButton("Reload", systemImage: "arrow.clockwise") {
                    Task { await store.loadProducts() }
                }
            } else {
                ForEach(store.products, id: \.id) { product in
                    RaemotePlanButton(
                        title: product.displayName,
                        price: product.displayPrice,
                        detail: product.description
                    ) {
                        Task { await store.purchase(product) }
                    }
                    .disabled(store.isPurchasing)
                }
            }

            if let entitlement = store.entitlement {
                LabeledContent("Plan", value: entitlement.isPro ? String(localized: "Pro") : String(localized: "Free"))
                if let limits = entitlement.limits {
                    LabeledContent("Daily notifications", value: "\(limits.pushPerDay)")
                    LabeledContent("Devices / servers", value: "\(limits.devices) / \(limits.servers)")
                }
            }

            RaemoteSecondaryButton("Restore Purchases", systemImage: "arrow.clockwise") {
                Task { await store.restore() }
            }
            .disabled(store.isLoading || store.isPurchasing)

            RaemoteSecondaryButton("Manage Subscription", systemImage: "person.crop.circle") {
                if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                    openURL(url)
                }
            }

            if let error = store.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        } header: {
            Text("Raemote Pro")
        } footer: {
            RaemoteNote(
                "Auto-renews until cancelled. Manage in your Apple ID.",
                helpTitle: "Subscription terms",
                helpMessage: "Payment is charged to your Apple ID at confirmation. The subscription renews automatically unless cancelled at least 24 hours before the end of the current period. Manage or cancel it in your Apple ID settings. Refunds immediately return the account to the free plan.\n\nTerms: https://raemote.github.io\nPrivacy: https://raemote.github.io"
            )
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
                statusMessage = value ? String(localized: "Notifications on.") : String(localized: "Notifications off.")
                await refreshServerStatus()
            } catch {
                if value,
                   let pushError = error as? RaemotePushRegistrationError,
                   case .permissionDenied = pushError
                {
                    pendingEnableAfterSettings = true
                }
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
                statusMessage = String(localized: "Test notification sent.")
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
            // Diagnostics only.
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
                statusMessage = String(localized: "Raemote account deleted.")
            }
        }
    }
}
