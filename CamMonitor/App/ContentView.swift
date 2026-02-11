import SwiftUI

// Set to true to enable demo mode for App Store screenshots
private let demoModeEnabled = false

struct ContentView: View {
    @StateObject private var cameraManager = CameraManager()
    @StateObject private var wifiManager = WiFiCameraManager()
    @StateObject private var settings = AppSettings()

    @State private var showToolbar = false
    @State private var showSettings = false
    @State private var showWiFiSettings = false
    @State private var toolbarHideTask: Task<Void, Never>?

    // Demo mode state
    private var isDemoMode: Bool { demoModeEnabled }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // Video feed layer - prefer USB, fall back to WiFi, or demo mode
                if isDemoMode {
                    // Demo mode - show sample image for screenshots
                    Image("SampleFrame")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .ignoresSafeArea()
                } else if cameraManager.isConnected {
                    // USB camera feed (preferred)
                    CameraPreviewView(cameraManager: cameraManager, settings: settings)
                        .ignoresSafeArea()
                } else if wifiManager.isConnected, let frame = wifiManager.currentFrame {
                    // WiFi camera feed (fallback)
                    Image(uiImage: frame)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .ignoresSafeArea()
                } else {
                    // No camera - black background
                    Color.black.ignoresSafeArea()
                }

                // Framing guide overlay
                if settings.framingGuide != .none {
                    FramingGuideOverlay(guide: settings.framingGuide, opacity: settings.guideOpacity)
                        .ignoresSafeArea()
                }

                // Connection status indicator
                VStack {
                    HStack {
                        ConnectionStatusView(
                            isConnected: isDemoMode || cameraManager.isConnected || wifiManager.isConnected,
                            isWiFi: isDemoMode || (wifiManager.isConnected && !cameraManager.isConnected)
                        )
                        .padding(.leading, 20)
                        .padding(.top, 20)

                        Spacer()

                        // Live view stats (WiFi or demo mode)
                        if (isDemoMode || (wifiManager.isConnected && !cameraManager.isConnected)) && settings.showLiveViewStats {
                            if isDemoMode {
                                DemoStatsView()
                                    .padding(.trailing, 20)
                                    .padding(.top, 20)
                            } else {
                                LiveViewStatsView(wifiManager: wifiManager)
                                    .padding(.trailing, 20)
                                    .padding(.top, 20)
                            }
                        }
                    }
                    Spacer()
                }

                // Histogram overlay
                if settings.showHistogram {
                    HistogramOverlay(
                        histogramData: cameraManager.isConnected ? cameraManager.histogramData : wifiManager.histogramData,
                        position: settings.histogramPosition,
                        size: settings.histogramSize
                    )
                }

                // Camera control overlay (WiFi or demo mode)
                if isDemoMode || (wifiManager.isConnected && !cameraManager.isConnected) {
                    CameraControlOverlay(wifiManager: wifiManager)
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

                // No camera message (hidden in demo mode)
                if !isDemoMode && !cameraManager.isConnected && !wifiManager.isConnected {
                    NoCameraView(onWiFiTapped: { showWiFiSettings = true })
                }
            }
            .background(
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showToolbar.toggle()
                        }
                        scheduleToolbarHide()
                    }
            )
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(settings: settings)
        }
        .sheet(isPresented: $showWiFiSettings) {
            WiFiConnectionView(wifiManager: wifiManager)
        }
        .onAppear {
            cameraManager.startSession()
        }
        .onDisappear {
            cameraManager.stopSession()
        }
        .onChange(of: cameraManager.isConnected) { oldValue, newValue in
            handleConnectionChange(usbConnected: newValue)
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

    private func handleConnectionChange(usbConnected: Bool) {
        if usbConnected {
            // USB connected - disconnect WiFi to prefer USB
            if wifiManager.isConnected {
                Log.camera.info("USB connected - switching from WiFi to USB")
                Task {
                    await wifiManager.disconnect()
                }
            }
        } else {
            // USB disconnected - try to auto-reconnect WiFi
            if !wifiManager.isConnected && wifiManager.lastConnectedIP != nil {
                Log.camera.info("USB disconnected - attempting WiFi auto-reconnect")
                Task {
                    await wifiManager.tryAutoReconnect()
                }
            }
        }
    }
}

// MARK: - Live View Stats

struct LiveViewStatsView: View {
    @ObservedObject var wifiManager: WiFiCameraManager

    var body: some View {
        HStack(spacing: 8) {
            // Resolution
            if wifiManager.frameResolution != .zero {
                Text("\(Int(wifiManager.frameResolution.width))x\(Int(wifiManager.frameResolution.height))")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
            }

            // FPS
            Text("\(Int(wifiManager.currentFPS)) fps")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.5))
        .cornerRadius(4)
    }
}

struct DemoStatsView: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("1920x1280")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
            Text("30 fps")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.5))
        .cornerRadius(4)
    }
}

struct ConnectionStatusView: View {
    let isConnected: Bool
    var isWiFi: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if isWiFi && isConnected {
                Image(systemName: "wifi")
                    .font(.system(size: 10))
                    .foregroundColor(.green)
            }
            Circle()
                .fill(isConnected ? Color.green : Color.red)
                .frame(width: 12, height: 12)
        }
        .shadow(color: .black.opacity(0.5), radius: 2)
    }
}

struct NoCameraView: View {
    var onWiFiTapped: () -> Void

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

            Divider()
                .background(Color.gray.opacity(0.5))
                .padding(.vertical, 8)

            Button(action: onWiFiTapped) {
                HStack {
                    Image(systemName: "wifi")
                    Text("Connect via WiFi")
                }
                .font(.callout)
                .foregroundColor(.blue)
            }
        }
        .padding(40)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.black.opacity(0.7))
        )
    }
}

// MARK: - Camera Control Overlay

struct CameraControlOverlay: View {
    @ObservedObject var wifiManager: WiFiCameraManager
    @State private var isRecording = false
    @State private var isFocusing = false
    @State private var isCapturing = false

    var body: some View {
        VStack {
            Spacer()

            VStack(spacing: 12) {
                // Exposure settings row (swipeable)
                CameraSettingsRow(wifiManager: wifiManager)

                // Control buttons based on camera mode
                HStack(spacing: 20) {
                    // Autofocus button
                    CameraControlButton(
                        icon: "viewfinder",
                        label: "AF",
                        isActive: isFocusing
                    ) {
                        Task {
                            isFocusing = true
                            await wifiManager.triggerAutofocus()
                            isFocusing = false
                        }
                    }

                    // Photo mode or unknown: Show capture button
                    if wifiManager.cameraMode == .photo || wifiManager.cameraMode == .unknown {
                        CaptureButton(isCapturing: isCapturing) {
                            Task {
                                isCapturing = true
                                await wifiManager.capturePhoto()
                                isCapturing = false
                            }
                        }
                    }

                    // Movie mode or unknown: Show record button
                    if wifiManager.cameraMode == .movie || wifiManager.cameraMode == .unknown {
                        RecordButton(isRecording: isRecording) {
                            Task {
                                await wifiManager.toggleRecording()
                                isRecording.toggle()
                            }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.black.opacity(0.6))
                )
            }
            .padding(.bottom, 100)
        }
    }
}

struct CameraControlButton: View {
    let icon: String
    let label: String
    var isActive: Bool = false
    var activeColor: Color = .blue
    var disableWhenActive: Bool = true  // Allow override for toggle buttons like Record

    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 24))
                    .foregroundColor(isActive ? activeColor : .white)
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(isActive ? activeColor : .white.opacity(0.8))
            }
            .frame(width: 50, height: 50)
        }
        .disabled(disableWhenActive && isActive)
    }
}

struct CaptureButton: View {
    var isCapturing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(Color.white, lineWidth: 3)
                    .frame(width: 70, height: 70)

                Circle()
                    .fill(isCapturing ? Color.gray : Color.white)
                    .frame(width: 58, height: 58)
            }
        }
        .disabled(isCapturing)
    }
}

struct RecordButton: View {
    var isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(isRecording ? Color.red : Color.white, lineWidth: 3)
                    .frame(width: 70, height: 70)

                if isRecording {
                    // Stop icon (rounded square)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.red)
                        .frame(width: 28, height: 28)
                } else {
                    // Record icon (red circle)
                    Circle()
                        .fill(Color.red)
                        .frame(width: 58, height: 58)
                }
            }
        }
    }
}

#Preview {
    ContentView()
}

#Preview("No Camera View") {
    NoCameraView(onWiFiTapped: {})
        .preferredColorScheme(.dark)
}

#Preview("Camera Controls") {
    ZStack {
        Color.black
        CameraControlOverlay(wifiManager: WiFiCameraManager())
    }
}
