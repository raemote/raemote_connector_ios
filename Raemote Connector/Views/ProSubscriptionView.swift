import StoreKit
import SwiftUI

/// The subscription offer for Raemote Pro. Presented from the root menu and
/// About so it can be opened without pairing a server; the notification
/// settings screen also exposes the same StoreKit manager.
struct ProSubscriptionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var store = RaemoteStoreKitManager.shared
    @State private var planPolicy: RaemotePlanPolicy?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Raemote Pro", systemImage: "sparkles")
                            .font(.title2.weight(.semibold))
                        Text("More notifications for the computers you pair with Raemote.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)

                    benefit(
                        notificationTitle,
                        detail: notificationDetail,
                        systemImage: "bell.badge"
                    )
                    benefit(
                        devicesTitle,
                        detail: devicesDetail,
                        systemImage: "server.rack"
                    )
                } header: {
                    Text("What you get")
                }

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
                                HStack(alignment: .center, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(product.displayName)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(product.description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    Text(product.displayPrice)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                }
                            }
                            .disabled(store.isPurchasing)
                        }
                    }
                } header: {
                    Text("Choose your subscription")
                } footer: {
                    Text("Payment is charged to your Apple ID at confirmation. The subscription renews automatically unless cancelled at least 24 hours before the end of the current period. Manage or cancel it in your Apple ID settings. Refunds immediately return the account to the free plan.\n\nTerms: https://raemote.github.io\nPrivacy: https://raemote.github.io")
                }

                if let entitlement = store.entitlement {
                    Section("Current plan") {
                        LabeledContent("Plan", value: entitlement.isPro ? "Pro" : "Free")
                        if let limits = entitlement.limits {
                            LabeledContent("Daily notifications", value: "\(limits.pushPerDay)")
                            LabeledContent("Devices / servers", value: "\(limits.devices) / \(limits.servers)")
                        }
                    }
                }

                Section {
                    Button("Restore Purchases", systemImage: "arrow.clockwise") {
                        Task { await store.restore() }
                    }
                    .disabled(store.isLoading || store.isPurchasing)

                    Button("Manage Subscription", systemImage: "person.crop.circle") {
                        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                            openURL(url)
                        }
                    }
                }

                if let error = store.errorMessage {
                    Section {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Raemote Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                store.start()
                await store.loadProducts()
                await loadPlanPolicy()
            }
        }
    }

    private var notificationTitle: String {
        guard let limits = planPolicy?.proLimits else { return "Higher daily notification quota" }
        return "\(limits.pushPerDay.formatted()) notifications per day"
    }

    private var notificationDetail: String {
        guard let limits = planPolicy?.freeLimits else { return "More notifications for your paired computers." }
        return "The free plan includes \(limits.pushPerDay.formatted()) per day."
    }

    private var devicesTitle: String {
        guard let limits = planPolicy?.proLimits else { return "More devices and servers" }
        return "\(limits.devices.formatted()) devices and \(limits.servers.formatted()) servers"
    }

    private var devicesDetail: String {
        guard let limits = planPolicy?.freeLimits else { return "Connect more devices and computers." }
        let serverWord = limits.servers == 1 ? "server" : "servers"
        return "The free plan includes \(limits.devices.formatted()) devices and \(limits.servers.formatted()) \(serverWord)."
    }

    private func loadPlanPolicy() async {
        guard planPolicy == nil else { return }
        do {
            let service = try RaemoteEntitlementClient.configured()
            planPolicy = try await service.fetchPlanPolicy()
        } catch {
            // The benefits fall back to generic copy when the policy cannot be loaded.
        }
    }

    private func benefit(_ title: String, detail: String, systemImage: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

#Preview {
    ProSubscriptionView()
}
