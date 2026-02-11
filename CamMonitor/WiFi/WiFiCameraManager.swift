import Foundation
import CoreVideo
import UIKit

/// High-level WiFi camera manager
/// Provides similar interface to CameraManager but for WiFi connections
///
/// Uses PTP-IP protocol with Sony Camera Remote Command extensions.
/// Live view is implemented via polling GetObject with handle 0xFFFFC002.
@MainActor
class WiFiCameraManager: ObservableObject {
    @Published var isConnected = false
    @Published var isConnecting = false
    @Published var connectionError: String?
    @Published var currentFrame: UIImage?
    @Published var histogramData: [Float] = Array(repeating: 0, count: 256)

    // Live view stats
    @Published var currentFPS: Double = 0
    @Published var frameResolution: CGSize = .zero
    @Published var frameCount: Int = 0

    // Camera mode (Photo vs Movie)
    @Published var cameraMode: CameraMode = .unknown

    // Exposure settings (Shutter, Aperture, ISO, WB, EV)
    @Published var exposureSettings: ExposureSettings?

    private var camera: SonyPtpCamera?
    private var liveViewTask: Task<Void, Never>?

    // FPS calculation
    private var fpsFrameCount = 0
    private var fpsLastUpdate = Date()

    // Camera IP - could be discovered or manually entered
    @Published var cameraIP: String = "192.168.122.1" // Default Sony camera IP

    // For auto-reconnect
    var lastConnectedIP: String?
    var autoReconnectEnabled = true

    init() {}

    // MARK: - Connection

    func connect() async {
        guard !isConnecting && !isConnected else { return }

        isConnecting = true
        connectionError = nil

        do {
            let sonyCamera = SonyPtpCamera()

            sonyCamera.onDisconnected = { [weak self] in
                Task { @MainActor in
                    self?.handleDisconnection()
                }
            }

            sonyCamera.onModeChanged = { [weak self] newMode in
                Task { @MainActor in
                    guard let self = self else { return }
                    Log.wifi.info("Mode changed to: \(newMode.rawValue)")
                    self.cameraMode = newMode
                }
            }

            sonyCamera.onExposureSettingsChanged = { [weak self] settings in
                Task { @MainActor in
                    self?.exposureSettings = settings
                }
            }

            try await sonyCamera.connect(to: cameraIP)

            self.camera = sonyCamera
            self.isConnected = true
            self.isConnecting = false
            self.lastConnectedIP = cameraIP

            // Start live view first
            await startLiveView()

            // Then detect camera mode (after live view is running)
            self.cameraMode = await sonyCamera.queryMode()
            Log.wifi.info("Camera mode: \(self.cameraMode.rawValue)")

            // Query initial exposure settings
            self.exposureSettings = await sonyCamera.queryExposureSettings()
            Log.wifi.info("Exposure settings loaded")

        } catch {
            Log.wifi.error("Connection failed: \(error)")
            self.connectionError = error.localizedDescription
            self.isConnecting = false
            self.camera = nil
        }
    }

    func disconnect() async {
        liveViewTask?.cancel()
        liveViewTask = nil

        await camera?.disconnect()
        camera = nil

        isConnected = false
        currentFrame = nil
    }

    private func handleDisconnection() {
        isConnected = false
        currentFrame = nil
        currentFPS = 0
        liveViewTask?.cancel()
        liveViewTask = nil
        camera = nil
    }

    /// Try to reconnect to the last known camera
    func tryAutoReconnect() async -> Bool {
        guard autoReconnectEnabled,
              let lastIP = lastConnectedIP,
              !isConnected,
              !isConnecting else {
            return false
        }

        Log.wifi.info("Attempting auto-reconnect to \(lastIP)")
        cameraIP = lastIP
        await connect()
        return isConnected
    }

    // MARK: - Live View

    private func startLiveView() async {
        guard let camera = camera else { return }

        // Reset stats
        fpsFrameCount = 0
        fpsLastUpdate = Date()
        frameCount = 0

        liveViewTask = Task {
            do {
                let frameStream = try await camera.startLiveView()

                for await jpegData in frameStream {
                    if Task.isCancelled { break }

                    // frameStream now yields parsed JPEG data directly
                    if let image = UIImage(data: jpegData) {
                        await MainActor.run {
                            self.currentFrame = image
                            self.frameCount += 1
                            self.updateStats(image: image)
                        }
                    }
                }

                // Stream ended - camera likely disconnected
                if !Task.isCancelled {
                    Log.wifi.info("Live view stream ended unexpectedly")
                    await MainActor.run {
                        self.handleDisconnection()
                    }
                }
            } catch {
                Log.wifi.error("Live view error: \(error)")
                await MainActor.run {
                    self.handleDisconnection()
                }
            }
        }
    }

    private func updateStats(image: UIImage) {
        // Update resolution
        if frameResolution != image.size {
            frameResolution = image.size
        }

        // Update FPS (calculate every second)
        fpsFrameCount += 1
        let now = Date()
        let elapsed = now.timeIntervalSince(fpsLastUpdate)

        if elapsed >= 1.0 {
            currentFPS = Double(fpsFrameCount) / elapsed
            fpsFrameCount = 0
            fpsLastUpdate = now
        }
    }

    // MARK: - Camera Control

    func capturePhoto() async {
        guard let camera = camera, isConnected else { return }

        do {
            try await camera.capturePhoto()
        } catch {
            Log.wifi.error("Capture failed: \(error)")
        }
    }

    func triggerAutofocus() async {
        guard let camera = camera, isConnected else { return }

        do {
            try await camera.autofocus()
        } catch {
            Log.wifi.error("Autofocus failed: \(error)")
        }
    }

    func toggleRecording() async {
        guard let camera = camera, isConnected else { return }

        do {
            try await camera.toggleRecording()
        } catch {
            Log.wifi.error("Toggle recording failed: \(error)")
        }
    }

    /// Refresh the camera mode (call if user changes camera dial)
    func refreshMode() async {
        guard let camera = camera, isConnected else { return }
        cameraMode = await camera.queryMode()
        Log.wifi.debug("Camera mode refreshed: \(self.cameraMode.rawValue)")
    }

    /// Set a camera property (e.g., shutter speed, aperture, ISO)
    func setProperty(code: UInt16, value: UInt32) async {
        guard let camera = camera, isConnected else { return }

        do {
            try await camera.setDeviceProperty(code: code, value: value)
            // Settings will update via event callback
        } catch {
            Log.wifi.error("Failed to set property 0x\(String(format: "%04X", code)): \(error)")
        }
    }
}

// MARK: - Connection Settings View

import SwiftUI

struct WiFiConnectionView: View {
    @ObservedObject var wifiManager: WiFiCameraManager
    @StateObject private var discovery = CameraDiscovery()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                // Discovered cameras section
                Section {
                    if discovery.isSearching {
                        HStack {
                            ProgressView()
                                .padding(.trailing, 8)
                            Text("Searching for cameras...")
                        }
                    } else if discovery.discoveredCameras.isEmpty {
                        Button {
                            discovery.startDiscovery()
                        } label: {
                            HStack {
                                Image(systemName: "magnifyingglass")
                                Text("Search for Cameras")
                            }
                        }
                    }

                    ForEach(discovery.discoveredCameras) { camera in
                        Button {
                            if camera.requiresSSH {
                                // Can't connect directly - show warning
                            } else {
                                wifiManager.cameraIP = camera.ipAddress
                                Task {
                                    await wifiManager.connect()
                                }
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(camera.friendlyName ?? camera.server)
                                        .foregroundColor(camera.requiresSSH ? .secondary : .primary)
                                    HStack(spacing: 4) {
                                        Text(camera.ipAddress)
                                        if camera.requiresSSH {
                                            Text("• SSH Required")
                                                .foregroundColor(.orange)
                                        }
                                        if camera.requiresPairing {
                                            Text("• Pairing Required")
                                                .foregroundColor(.yellow)
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                }
                                Spacer()
                                if camera.requiresSSH {
                                    Image(systemName: "lock.fill")
                                        .foregroundColor(.orange)
                                } else if wifiManager.cameraIP == camera.ipAddress && wifiManager.isConnected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.green)
                                }
                            }
                        }
                        .disabled(wifiManager.isConnecting || camera.requiresSSH)
                    }
                } header: {
                    Text("Discovered Cameras")
                } footer: {
                    if !discovery.discoveredCameras.isEmpty {
                        Button("Search Again") {
                            discovery.startDiscovery()
                        }
                        .font(.caption)
                    }
                }

                // Manual IP entry section
                Section("Manual Connection") {
                    TextField("Camera IP Address", text: $wifiManager.cameraIP)
                        .keyboardType(.decimalPad)
                        .autocorrectionDisabled()

                    if wifiManager.isConnecting {
                        HStack {
                            ProgressView()
                                .padding(.trailing, 8)
                            Text("Connecting...")
                        }
                    } else if wifiManager.isConnected {
                        HStack {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text("Connected to \(wifiManager.cameraIP)")
                        }
                    }

                    if let error = wifiManager.connectionError {
                        Text(error)
                            .foregroundColor(.red)
                            .font(.caption)
                    }
                }

                Section {
                    if wifiManager.isConnected {
                        Button("Disconnect") {
                            Task {
                                await wifiManager.disconnect()
                            }
                        }
                        .foregroundColor(.red)
                    } else {
                        Button("Connect") {
                            Task {
                                await wifiManager.connect()
                            }
                        }
                        .disabled(wifiManager.isConnecting || wifiManager.cameraIP.isEmpty)
                    }
                }

                Section("Instructions") {
                    Text("""
                    1. On camera: Menu → Network → PC Remote Function
                    2. Connect iPad to camera's WiFi network
                    3. Tap "Search for Cameras" or enter IP manually
                    4. Select your camera to connect
                    """)
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
            }
            .navigationTitle("WiFi Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                // Auto-start discovery
                discovery.startDiscovery()
            }
            .onDisappear {
                discovery.stopDiscovery()
            }
        }
    }
}
