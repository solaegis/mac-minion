import StoreKit
import SwiftUI

/// Optional tip jar for the Mac App Store build (Guideline 3.1.1). Consumable tips unlock nothing.
/// Product IDs must exist in App Store Connect before purchases work on a signed MAS build.
@MainActor
final class TipJar: ObservableObject {
    static let shared = TipJar()

    /// Small / medium / large tip product IDs (create matching Consumable IAPs in App Store Connect).
    static let productIDs: [String] = [
        "com.solaegis.macminion.tip.small",
        "com.solaegis.macminion.tip.medium",
        "com.solaegis.macminion.tip.large",
    ]

    @Published private(set) var products: [Product] = []
    @Published private(set) var message: String?
    @Published private(set) var busy = false

    private init() {}

    func load() async {
        guard AppDistribution.isAppStore else { return }
        do {
            products = try await Product.products(for: Self.productIDs)
                .sorted { $0.price < $1.price }
            message = products.isEmpty
                ? String(localized: "Tips aren't available yet. They appear after App Store Connect lists them.")
                : nil
        } catch {
            message = error.localizedDescription
            products = []
        }
    }

    func purchase(_ product: Product) async {
        busy = true
        defer { busy = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try check(verification)
                await transaction.finish()
                message = String(localized: "Thank you for the tip.")
            case .userCancelled, .pending:
                break
            @unknown default:
                break
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func check<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified(_, let error): throw error
        case .verified(let safe): return safe
        }
    }
}

/// Settings / About section: tip buttons when this is an App Store build.
struct TipJarSettings: View {
    @ObservedObject private var tips = TipJar.shared

    var body: some View {
        if AppDistribution.isAppStore {
            Section {
                if tips.products.isEmpty {
                    Text(tips.message ?? String(localized: "Loading tips…"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tips.products, id: \.id) { product in
                        Button {
                            Task { await tips.purchase(product) }
                        } label: {
                            HStack {
                                Text(product.displayName)
                                Spacer()
                                Text(product.displayPrice)
                            }
                        }
                        .disabled(tips.busy)
                    }
                }
                if let message = tips.message, !tips.products.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Support MacMinion")
            } footer: {
                Text("Optional tips unlock nothing. Addon installs, AI, and every feature stay free.")
                    .foregroundStyle(.secondary)
            }
            .task { await tips.load() }
        }
    }
}
