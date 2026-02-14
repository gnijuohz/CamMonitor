import StoreKit

@MainActor
class StoreManager: ObservableObject {
    static let productID = "com.cammonitor.pro"
    private static let trialStartKey = "trialStartDate"
    private static let trialDays = 7

    @Published private(set) var isPurchased = false
    @Published private(set) var product: Product?
    @Published private(set) var purchaseError: String?
    @Published private(set) var isLoading = false

    private var transactionListener: Task<Void, Error>?

    var trialStartDate: Date? {
        UserDefaults.standard.object(forKey: Self.trialStartKey) as? Date
    }

    var trialEndDate: Date? {
        trialStartDate.map {
            Calendar.current.date(byAdding: .day, value: Self.trialDays, to: $0)!
        }
    }

    var isTrialActive: Bool {
        guard let endDate = trialEndDate else { return false }
        return Date() < endDate
    }

    var trialDaysRemaining: Int {
        guard let endDate = trialEndDate else { return 0 }
        let remaining = Calendar.current.dateComponents([.day], from: Date(), to: endDate).day ?? 0
        return max(0, remaining)
    }

    var hasFullAccess: Bool {
        isPurchased || isTrialActive
    }

    init() {
        startTrialIfNeeded()
        transactionListener = listenForTransactions()
        Task {
            await loadProducts()
            await updatePurchaseStatus()
        }
    }

    deinit {
        transactionListener?.cancel()
    }

    func loadProducts() async {
        do {
            let storeProducts = try await Product.products(for: [Self.productID])
            product = storeProducts.first
        } catch {
            print("Failed to load products: \(error)")
        }
    }

    func purchase() async {
        guard let product else { return }
        isLoading = true
        purchaseError = nil

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                await transaction.finish()
                await updatePurchaseStatus()
            case .userCancelled:
                break
            case .pending:
                break
            @unknown default:
                break
            }
        } catch {
            purchaseError = error.localizedDescription
        }

        isLoading = false
    }

    func restorePurchases() async {
        isLoading = true
        try? await AppStore.sync()
        await updatePurchaseStatus()
        isLoading = false
    }

    func updatePurchaseStatus() async {
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result {
                if transaction.productID == Self.productID
                    && transaction.revocationDate == nil
                {
                    isPurchased = true
                    return
                }
            }
        }
        isPurchased = false
    }

    private func startTrialIfNeeded() {
        if UserDefaults.standard.object(forKey: Self.trialStartKey) == nil {
            UserDefaults.standard.set(Date(), forKey: Self.trialStartKey)
        }
    }

    private func listenForTransactions() -> Task<Void, Error> {
        Task.detached {
            for await result in Transaction.updates {
                if case .verified(let transaction) = result {
                    await transaction.finish()
                    await self.updatePurchaseStatus()
                }
            }
        }
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw StoreError.verificationFailed
        case .verified(let safe):
            return safe
        }
    }

    enum StoreError: LocalizedError {
        case verificationFailed

        var errorDescription: String? {
            switch self {
            case .verificationFailed:
                return "Transaction verification failed."
            }
        }
    }
}
