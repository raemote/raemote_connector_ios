import StoreKit
import SwiftUI

/// The Raemote Pro subscription offer.
struct ProSubscriptionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var store = RaemoteStoreKitManager.shared
    @State private var planPolicy: RaemotePlanPolicy?

    private let legalText: LocalizedStringKey = "Payment is charged to your Apple ID at confirmation. The subscription renews automatically unless cancelled at least 24 hours before the end of the current period. Manage or cancel it in your Apple ID settings. Refunds immediately return the account to the free plan.\n\nTerms: https://raemote.github.io\nPrivacy: https://raemote.github.io"

    var body: some View {
        if RaemoteFeatures.proEnabled {
            offer
        } else {
            ContentUnavailableView("Not Available", systemImage: "sparkles")
        }
    }

    private var offer: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        RaemoteIcon(systemName: "sparkles", color: .accentColor, size: RaemoteMetrics.iconSizeLarge)
                        Text("Raemote Pro")
                            .font(.title2.weight(.semibold))
                        Text("More notifications, devices and servers for your homelab.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)

                    benefit(
                        notificationTitle,
                        detail: notificationDetail,
                        systemImage: "bell.badge",
                        color: .purple
                    )
                    benefit(
                        devicesTitle,
                        detail: devicesDetail,
                        systemImage: "server.rack",
                        color: .blue
                    )
                } footer: {
                    Text("Core tunnelling, SSH and encryption stay free. Pro only raises push, device and server limits.")
                }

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
                } header: {
                    Text("Choose a Plan")
                } footer: {
                    RaemoteNote(
                        "Auto-renews until cancelled. Manage in your Apple ID.",
                        helpTitle: "Subscription terms",
                        helpMessage: legalText
                    )
                }

                if let entitlement = store.entitlement {
                    Section("Current Plan") {
                        LabeledContent("Plan", value: entitlement.isPro ? String(localized: "Pro") : String(localized: "Free"))
                        if let limits = entitlement.limits {
                            LabeledContent("Daily notifications", value: "\(limits.pushPerDay)")
                            LabeledContent("Devices / servers", value: "\(limits.devices) / \(limits.servers)")
                        }
                    }
                }

                Section {
                    RaemoteSecondaryButton("Restore Purchases", systemImage: "arrow.clockwise") {
                        Task { await store.restore() }
                    }
                    .disabled(store.isLoading || store.isPurchasing)

                    RaemoteSecondaryButton("Manage Subscription", systemImage: "person.crop.circle") {
                        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                            openURL(url)
                        }
                    }
                }

                if let error = store.errorMessage {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
            }
            .raemoteListStyle()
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

    private var notificationTitle: LocalizedStringKey {
        guard let limits = planPolicy?.proLimits else { return "Higher daily notification quota" }
        return "\(limits.pushPerDay.formatted()) notifications per day"
    }

    private var notificationDetail: LocalizedStringKey {
        guard let limits = planPolicy?.freeLimits else { return "More room for notifications from your paired servers." }
        return "Free plan: \(limits.pushPerDay.formatted()) per day."
    }

    private var devicesTitle: LocalizedStringKey {
        guard let limits = planPolicy?.proLimits else { return "More devices and servers" }
        return "\(limits.devices.formatted()) devices and \(limits.servers.formatted()) servers"
    }

    private var devicesDetail: LocalizedStringKey {
        guard let limits = planPolicy?.freeLimits else { return "Connect more devices and servers." }
        if limits.servers == 1 {
            return "Free plan: \(limits.devices.formatted()) devices and 1 server."
        }
        return "Free plan: \(limits.devices.formatted()) devices and \(limits.servers.formatted()) servers."
    }

    private func loadPlanPolicy() async {
        guard planPolicy == nil else { return }
        do {
            let service = try RaemoteEntitlementClient.configured()
            planPolicy = try await service.fetchPlanPolicy()
        } catch {
            // Fall back to generic benefit copy.
        }
    }

    private func benefit(_ title: LocalizedStringKey, detail: LocalizedStringKey, systemImage: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: RaemoteMetrics.spacing) {
            RaemoteIcon(systemName: systemImage, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

#Preview {
    ProSubscriptionView()
}
