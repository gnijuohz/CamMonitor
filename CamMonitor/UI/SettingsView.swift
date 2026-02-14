import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var storeManager: StoreManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                // Focus Peaking Section
                Section("Focus Peaking") {
                    Picker("Color", selection: $settings.focusPeakingColor) {
                        ForEach(FocusPeakingColorOption.allCases, id: \.self) { color in
                            HStack {
                                Circle()
                                    .fill(color.color)
                                    .frame(width: 16, height: 16)
                                Text(color.rawValue)
                            }
                            .tag(color)
                        }
                    }

                    VStack(alignment: .leading) {
                        Text("Sensitivity: \(Int(settings.focusPeakingSensitivity * 100))%")
                        Slider(value: $settings.focusPeakingSensitivity, in: 0.1...1.0)
                    }
                }

                // Zebra Stripes Section
                Section("Zebra Stripes") {
                    VStack(alignment: .leading) {
                        Text("Warning Threshold: \(Int(settings.zebraThresholdWarning * 100))%")
                        Slider(value: $settings.zebraThresholdWarning, in: 0.7...1.0)
                    }

                    VStack(alignment: .leading) {
                        Text("Clip Threshold: \(Int(settings.zebraThresholdClip * 100))%")
                        Slider(value: $settings.zebraThresholdClip, in: 0.9...1.0)
                    }
                }

                // Histogram Section
                Section("Histogram") {
                    Picker("Position", selection: $settings.histogramPosition) {
                        ForEach(HistogramPosition.allCases, id: \.self) { position in
                            Text(position.rawValue).tag(position)
                        }
                    }

                    Picker("Size", selection: $settings.histogramSize) {
                        ForEach(HistogramSize.allCases, id: \.self) { size in
                            Text(size.rawValue).tag(size)
                        }
                    }
                }

                // Framing Guides Section
                Section("Framing Guides") {
                    Picker("Guide", selection: $settings.framingGuide) {
                        ForEach(FramingGuide.allCases, id: \.self) { guide in
                            Text(guide.rawValue).tag(guide)
                        }
                    }

                    VStack(alignment: .leading) {
                        Text("Opacity: \(Int(settings.guideOpacity * 100))%")
                        Slider(value: $settings.guideOpacity, in: 0.1...1.0)
                    }
                }

                // Purchase Section
                Section("CamMonitor Pro") {
                    if storeManager.isPurchased {
                        Label("Purchased", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    } else if storeManager.isTrialActive {
                        Label(
                            "\(storeManager.trialDaysRemaining) days left in trial",
                            systemImage: "clock"
                        )
                        .foregroundStyle(.orange)
                    }

                    if !storeManager.isPurchased {
                        Button("Restore Purchases") {
                            Task {
                                await storeManager.restorePurchases()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

#Preview {
    SettingsView(settings: AppSettings(), storeManager: StoreManager())
}
