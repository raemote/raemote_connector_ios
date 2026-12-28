import Foundation
import StoreKit

/// StoreKit 2 purchase/restore surface for the invisible Raemote account.
///
/// A verified `Transaction` is *not* a grant by itself: it is sent to the
/// entitlement service, which verifies the JWS and returns the effective plan.
/// The transaction is finished only after that succeeds, so a failed upload is
/// retried by StoreKit rather than silently losing the purchase.
@MainActor
@Observable
final class RaemoteStoreKitManager {
    static let shared = RaemoteStoreKitManager()

    private(set) var products: [Product] = []
    private(set) var entitlement: RaemoteEntitlement?
    private(set) var isLoading = false
    private(set) var isPurchasing = false
    var errorMessage: String?

    private var updatesTask: Task<Void, Never>?

    func start() {
        guard updatesTask == nil else { return }
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                guard !Task.isCancelled else { break }
                await self?.handle(update)
            }
        }
        Task { await loadProducts() }
        Task { await refreshOwnedTransactions(quietly: true) }
    }

    func loadProducts() async {
        isLoading = true
        defer { isLoading = false }
        do {
            products = try await Product.products(for: RaemotePushConfiguration.productIDs)
                .sorted { lhs, rhs in lhs.price < rhs.price }
        } catch {
            errorMessage = String(format: String(localized: "Could not load subscription options: %@"), error.localizedDescription)
        }
    }

    func purchase(_ product: Product) async {
        guard !isPurchasing else { return }
        isPurchasing = true
        errorMessage = nil
        defer { isPurchasing = false }
        do {
            let account = try RaemotePushAccountStore.loadOrCreate()
            let service = try RaemoteEntitlementClient.configured()
            try await service.createAccount(account)
            let result = try await product.purchase(options: [
                .appAccountToken(account.accountId),
            ])
            switch result {
            case .success(let verification):
                try await apply(verification, account: account, service: service)
            case .pending:
                errorMessage = String(localized: "The purchase is pending approval. Raemote will unlock the subscription after Apple confirms it.")
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restore() async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await AppStore.sync()
            await refreshOwnedTransactions(quietly: false)
        } catch {
            errorMessage = String(format: String(localized: "Could not restore purchases: %@"), error.localizedDescription)
        }
    }

    func deleteAccount() async {
        let account = RaemotePushAccountStore.load()
        if let account {
            do {
                let service = try RaemoteEntitlementClient.configured()
                try await service.deleteAccount(account)
            } catch {
                errorMessage = String(format: String(localized: "Could not delete the Raemote account: %@"), error.localizedDescription)
                return
            }
        }
        RaemotePushAccountStore.delete()
        entitlement = nil
        let shared = RaemotePushSharedStore.shared
        for nodeId in shared.enabledNodes() {
            shared.setPushEnabled(false, nodeId: nodeId)
            try? RaemotePushKeyStore.shared.remove(nodeId: nodeId)
        }
        PushRegistrationManager.shared.syncEnabledNodesFromSharedStore()
    }

    private func refreshOwnedTransactions(quietly: Bool) async {
        do {
            let account = try RaemotePushAccountStore.loadOrCreate()
            let service = try RaemoteEntitlementClient.configured()
            try await service.createAccount(account)
            for await update in Transaction.currentEntitlements {
                if case .verified(let transaction) = update,
                   RaemotePushConfiguration.productIDs.contains(transaction.productID)
                {
                    try await apply(.verified(transaction), account: account, service: service)
                }
            }
        } catch {
            if !quietly { errorMessage = error.localizedDescription }
        }
    }

    private func handle(_ update: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = update,
              RaemotePushConfiguration.productIDs.contains(transaction.productID)
        else { return }
        do {
            let account = try RaemotePushAccountStore.loadOrCreate()
            let service = try RaemoteEntitlementClient.configured()
            try await service.createAccount(account)
            try await apply(.verified(transaction), account: account, service: service)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func apply(
        _ verification: VerificationResult<Transaction>,
        account: RaemotePushAccount,
        service: RaemoteEntitlementClient
    ) async throws {
        switch verification {
        case .unverified:
            throw RaemoteEntitlementError(
                status: nil,
                code: "unverified_transaction",
                message: String(localized: "Apple could not verify this purchase on this device.")
            )
        case .verified(let transaction):
            let result = try await service.verifyPurchase(
                account: account,
                signedTransaction: verification.jwsRepresentation
            )
            entitlement = result
            errorMessage = nil
            await transaction.finish()
        }
    }
}
