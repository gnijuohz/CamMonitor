import Foundation
import CoreVideo
import UIKit

/// High-level WiFi camera manager
/// Provides similar interface to CameraManager but for WiFi connections
///
/// ## Current Status (January 2026)
/// - PTP-IP connection: ✅ Working
/// - Sony authentication: ✅ Working
/// - Live view streaming: ❌ Not implemented (needs reverse engineering)
///
/// The Sony a6700 uses PTP-IP protocol which we can connect to and authenticate,
/// but live view streaming requires camera-specific operation codes that Sony
/// hasn't publicly documented. See SonyPtpCamera.swift for research notes.
@MainActor
class WiFiCameraManager: ObservableObject {
    @Published var isConnected = false
    @Published var isConnecting = false
    @Published var connectionError: String?
    @Published var currentFrame: UIImage?
    @Published var histogramData: [Float] = Array(repeating: 0, count: 256)

    private var camera: SonyPtpCamera?
    private var liveViewTask: Task<Void, Never>?

    // Camera IP - could be discovered or manually entered
    @Published var cameraIP: String = "192.168.122.1" // Default Sony camera IP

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

            try await sonyCamera.connect(to: cameraIP)

            self.camera = sonyCamera
            self.isConnected = true
            self.isConnecting = false

            // Start live view
            await startLiveView()

        } catch {
            print("WiFi: Connection failed: \(error)")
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
        liveViewTask?.cancel()
        liveViewTask = nil
        camera = nil
    }

    // MARK: - Live View

    private func startLiveView() async {
        guard let camera = camera else { return }

        liveViewTask = Task {
            do {
                let frameStream = try await camera.startLiveView()

                for await frameData in frameStream {
                    if Task.isCancelled { break }

                    // Parse and display frame
                    if let frame = SonyLiveViewFrame.parse(from: frameData),
                       let image = UIImage(data: frame.jpegData) {
                        await MainActor.run {
                            self.currentFrame = image
                        }
                    }
                }
            } catch {
                print("WiFi: Live view error: \(error)")
            }
        }
    }

    // MARK: - Camera Control

    func capturePhoto() async {
        guard let camera = camera, isConnected else { return }

        do {
            try await camera.initiateCapture()
        } catch {
            print("WiFi: Capture failed: \(error)")
        }
    }
}

// MARK: - Connection Settings View

import SwiftUI

struct WiFiConnectionView: View {
    @ObservedObject var wifiManager: WiFiCameraManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera Connection") {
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
                            Text("Connected")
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
                        .disabled(wifiManager.isConnecting)
                    }
                }

                Section("Instructions") {
                    Text("""
                    1. On camera: Menu → Network → Smartphone Connection
                    2. Connect your iPad to the camera's WiFi network
                    3. Enter the camera's IP address above
                    4. Tap Connect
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
        }
    }
}
