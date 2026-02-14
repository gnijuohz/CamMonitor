import StoreKit
import SwiftUI

struct PaywallView: View {
    @ObservedObject var storeManager: StoreManager

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            HStack(spacing: 40) {
                // Left side: branding + features
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 48))
                            .foregroundStyle(.blue)

                        Text("CamMonitor Pro")
                            .font(.largeTitle)
                            .fontWeight(.bold)
                            .foregroundStyle(.white)

                        Text("Your free trial has ended.\nUnlock all features with a one-time purchase.")
                            .font(.title3)
                            .foregroundStyle(.gray)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        FeatureRow(icon: "scope", text: "Focus Peaking")
                        FeatureRow(icon: "line.diagonal", text: "Zebra Stripes")
                        FeatureRow(icon: "chart.bar.fill", text: "Live Histogram")
                        FeatureRow(icon: "grid", text: "Framing Guides")
                        FeatureRow(icon: "magnifyingglass", text: "Punch-in Loupe")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Right side: pricing + CTA
                VStack(spacing: 20) {
                    if let product = storeManager.product {
                        // Price badge
                        VStack(spacing: 4) {
                            Text(product.displayPrice)
                                .font(.system(size: 44, weight: .bold))
                                .foregroundStyle(.white)
                            Text("One-time purchase")
                                .font(.subheadline)
                                .foregroundStyle(.gray)
                        }
                        .padding(.bottom, 8)

                        // Purchase button
                        Button {
                            Task {
                                await storeManager.purchase()
                            }
                        } label: {
                            Group {
                                if storeManager.isLoading {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Text("Buy Now")
                                        .fontWeight(.semibold)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .disabled(storeManager.isLoading)

                        if let error = storeManager.purchaseError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    } else {
                        ProgressView()
                            .tint(.white)
                    }

                    // Restore
                    Button("Restore Purchases") {
                        Task {
                            await storeManager.restorePurchases()
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.gray)
                }
                .frame(maxWidth: 300)
            }
            .padding(40)
        }
    }
}
