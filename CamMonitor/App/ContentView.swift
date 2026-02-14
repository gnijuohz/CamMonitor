import SwiftUI

struct ContentView: View {
    @StateObject private var cameraManager = CameraManager()
    @StateObject private var settings = AppSettings()
    @ObservedObject var storeManager: StoreManager

    @State private var showToolbar = false
    @State private var showSettings = false
    @State private var toolbarHideTask: Task<Void, Never>?

    var body: some View {
        Group {
            if storeManager.hasFullAccess {
                monitorView
            } else {
                PaywallView(storeManager: storeManager)
            }
        }
    }

    private var monitorView: some View {
        GeometryReader { geometry in
            ZStack {
                // Video feed layer
                CameraPreviewView(cameraManager: cameraManager, settings: settings)
                    .ignoresSafeArea()

                // Framing guide overlay
                if settings.framingGuide != .none {
                    FramingGuideOverlay(guide: settings.framingGuide, opacity: settings.guideOpacity)
                        .ignoresSafeArea()
                }

                // Connection status indicator
                VStack {
                    HStack {
                        ConnectionStatusView(isConnected: cameraManager.isConnected)
                            .padding(.leading, 20)
                            .padding(.top, 20)
                        Spacer()

                        // Trial badge
                        if !storeManager.isPurchased && storeManager.isTrialActive {
                            TrialBadgeView(daysRemaining: storeManager.trialDaysRemaining)
                                .padding(.trailing, 20)
                                .padding(.top, 20)
                        }
                    }
                    Spacer()
                }

                // Histogram overlay
                if settings.showHistogram {
                    HistogramOverlay(
                        histogramData: cameraManager.histogramData,
                        position: settings.histogramPosition,
                        size: settings.histogramSize
                    )
                }

                // Toolbar
                if showToolbar {
                    VStack {
                        Spacer()
                        ToolbarView(
                            settings: settings,
                            onSettingsTapped: { showSettings = true }
                        )
                        .padding(.bottom, 30)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                // No camera message
                if !cameraManager.isConnected {
                    NoCameraView()
                }
            }
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showToolbar.toggle()
                }
                scheduleToolbarHide()
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(settings: settings, storeManager: storeManager)
        }
        .onAppear {
            cameraManager.startSession()
        }
        .onDisappear {
            cameraManager.stopSession()
        }
        .statusBarHidden(true)
    }

    private func scheduleToolbarHide() {
        toolbarHideTask?.cancel()
        guard showToolbar else { return }

        toolbarHideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showToolbar = false
                }
            }
        }
    }
}

struct TrialBadgeView: View {
    let daysRemaining: Int

    var body: some View {
        Text("\(daysRemaining)d left in trial")
            .font(.caption)
            .fontWeight(.medium)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(Color.orange.opacity(0.8))
            )
            .foregroundStyle(.white)
    }
}

struct ConnectionStatusView: View {
    let isConnected: Bool

    var body: some View {
        Circle()
            .fill(isConnected ? Color.green : Color.red)
            .frame(width: 12, height: 12)
            .shadow(color: .black.opacity(0.5), radius: 2)
    }
}

struct NoCameraView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "video.slash")
                .font(.system(size: 48))
                .foregroundColor(.gray)

            Text("No Camera Connected")
                .font(.title2)
                .fontWeight(.medium)
                .foregroundColor(.white)

            Text("Connect your camera via USB-C\nand set it to USB Streaming mode")
                .font(.callout)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
        }
        .padding(40)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.black.opacity(0.7))
        )
    }
}

#Preview {
    ContentView(storeManager: StoreManager())
}
